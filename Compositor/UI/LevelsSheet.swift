import SwiftUI

struct LevelsSheet: View {
    @Bindable var session: EditorSession
    @Environment(\.colorScheme) private var colorScheme
    private var light: Bool { colorScheme == .light }
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: light) }
    private var edit: LevelsEdit? { session.levels }
    private var settings: LevelsSettings { edit?.settings ?? LevelsSettings() }
    private var current: LevelRange { settings.current }
    private func update(_ change: (inout LevelsSettings) -> Void) {
        var value = settings; change(&value)
        session.updateLevels(value, preview: edit?.preview ?? true)
    }
    private func value(_ key: WritableKeyPath<LevelRange, Double>) -> Binding<Double> {
        Binding(get: { current[keyPath: key] }, set: { newValue in
            update { var range = $0.current; range[keyPath: key] = newValue; $0.current = range }
        })
    }
    var body: some View {
        PanelRows {
            // The channel over the histogram, Reset across from it.
            PanelRow("Channel") {
                StudioPopUp("Channel", selection: Binding(get: { settings.channel }, set: { channel in update { $0.channel = channel } }), shows: settings.channel.title) {
                    ForEach(LevelsChannel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Spacer()
                Button("Reset") { edit?.sampleMode = nil; update { $0 = LevelsSettings() } }
            }
            VStack(spacing: 2) {
                histogram.frame(height: 120).toneGraphWell(palette)
                    .overlay(alignment: .topLeading) {
                        if edit?.histogramReady != true { Text("Loading histogram…").noteStyle().padding(8) }
                    }
                handles(output: false).frame(height: 14)
            }
            .rowGap(4)
            HStack(spacing: 10) {
                field("Input black", value(\.black), decimals: 0)
                field("Gamma", value(\.gamma), decimals: 2)
                field("Input white", value(\.white), decimals: 0)
            }
            .rowGap(2)
            VStack(spacing: 2) {
                ToneGraph.ramp(.black, .white, vertical: false).frame(height: 10)
                handles(output: true).frame(height: 14)
            }
            .rowGap()
            HStack(spacing: 10) {
                field("Output black", value(\.outputBlack), decimals: 0)
                // Under the ends of the ramp they set.
                Color.clear.frame(height: 1).accessibilityHidden(true)
                field("Output white", value(\.outputWhite), decimals: 0)
            }
            .rowGap(2)
            PanelRow("Sample") {
                ForEach(LevelsSample.allCases, id: \.self) { mode in
                    Button {
                        edit?.sampleMode = edit?.sampleMode == mode ? nil : mode
                        session.brushRevision += 1
                    } label: {
                        Label { Text(mode.title) } icon: { Image(systemName: "eyedropper").font(.system(size: 10)) }
                            .labelIconToTitleSpacing(3).minimumScaleFactor(0.85).frame(maxWidth: .infinity)
                    }.buttonStyle(StudioButtonStyle(on: edit?.sampleMode == mode))
                }
            }
            .rowGap()
            if let mode = edit?.sampleMode {
                Text(sampleHint(mode)).noteStyle()
            }
            PanelRow("Auto") {
                ForEach(LevelsAuto.allCases, id: \.self) { mode in
                    Button { session.autoLevels(mode) } label: { Text(shortTitle(mode)).frame(maxWidth: .infinity) }
                        .help(mode.title).accessibilityLabel(mode.title)
                }
            }.disabled(edit?.histogramReady != true)
            if session.adjustmentOriginal == nil, session.selection != nil { Text("Limited to the selection").noteStyle() }
            PanelFooter {
                // Not for an adjustment layer: its eye in the layers panel shows the picture without it.
                if session.adjustmentOriginal == nil {
                    Toggle("Preview", isOn: Binding(get: { edit?.preview ?? true }, set: {
                        session.updateLevels(settings, preview: $0)
                    })).configuredNativeShortcut("p", modifiers: .option)
                }
            } buttons: {
                if edit?.committing == true { ProgressView().controlSize(.small) }
                Button { session.cancelLevels() } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button { Task { await session.commitLevels() } } label: { Text("OK").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.studioPrimary)
            }
            .rowGap()
        }
        .panelFrame(width: 440).fixedSize(horizontal: false, vertical: true)
        .disabled(edit?.committing == true)
    }
    private func field(_ name: String, _ binding: Binding<Double>, decimals: Int) -> some View {
        let range: ClosedRange<Double> = name == "Gamma" ? 0.1...9.99 : 0...255
        return VStack(alignment: .leading, spacing: 3) {
            Text(name.localized).rowLabel(PanelText.note)
                .scrubbable(sensitivity: decimals == 0 ? 1 : 0.01, value: binding, range: range)
            TextField(name.localized, value: binding, format: .number.precision(.fractionLength(decimals)))
                .textFieldStyle(.compositor).multilineTextAlignment(.trailing)
                .arrowSteps(ArrowStep.step(in: range), value: { binding.wrappedValue }, change: { stepped in
                    let step = pow(10, Double(decimals))
                    binding.wrappedValue = min(range.upperBound, max(range.lowerBound, (stepped * step).rounded() / step))
                })
                .accessibilityIdentifier("levels\(name.replacingOccurrences(of: " ", with: ""))")
        }
    }
    /// A name short enough for three buttons in a row; the whole one is each button's help.
    private func shortTitle(_ mode: LevelsAuto) -> String {
        mode == .neutral ? String(localized: "Neutral") : mode.title
    }
    /// Which pixels the histogram counts.
    private var histogramSource: LocalizedStringResource {
        if session.adjustmentOriginal != nil { return "Underlying pixels · alpha-weighted histogram" }
        return session.selection == nil ? "Original pixels · alpha-weighted histogram" : "Original pixels · selection and alpha-weighted histogram"
    }
    /// What a click on the layer sets with each eyedropper.
    private func sampleHint(_ mode: LevelsSample) -> LocalizedStringResource {
        switch mode {
        case .black: "Click the original layer to set black. Click the eyedropper again to stop."
        case .gray: "Click the original layer to set gray. Click the eyedropper again to stop."
        case .white: "Click the original layer to set white. Click the eyedropper again to stop."
        }
    }
    private var histogram: some View {
        Canvas { context, size in
            let plot = CGRect(origin: .zero, size: size)
            ToneGraph.grid(context, in: plot, columns: 4, rows: 1, color: palette.grid)
            let bins = edit?.histogram[settings.channel.index] ?? Array(repeating: 0, count: 256)
            let peak = LevelsHistogramDisplay.scale(for: bins)
            let color = settings.channel == .rgb ? palette.histogram : palette.channel(settings.channel.index)
            ToneGraph.histogramLine(context, ToneGraph.smoothed(bins), peak: peak, in: plot, color: color, width: 1.5)
            // The tones past the input black and white points, which come out as black and white, dimmed, with a line
            // at each point and a dashed one at the midtone.
            let black = current.black / 255 * size.width, white = current.white / 255 * size.width
            let gamma = (current.black + (current.white - current.black) * pow(0.5, current.gamma)) / 255 * size.width
            ToneGraph.hatch(context, in: CGRect(x: 0, y: 0, width: black, height: size.height), color: palette.ink.opacity(0.16))
            ToneGraph.hatch(context, in: CGRect(x: white, y: 0, width: size.width - white, height: size.height), color: palette.ink.opacity(0.16))
            var marks = Path()
            for x in [black, white] where x > 0.5 && x < size.width - 0.5 {
                marks.move(to: CGPoint(x: x, y: 0)); marks.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(marks, with: .color(palette.ink.opacity(0.35)), lineWidth: 1)
            var middle = Path()
            middle.move(to: CGPoint(x: gamma, y: 0)); middle.addLine(to: CGPoint(x: gamma, y: size.height))
            context.stroke(middle, with: .color(palette.ink.opacity(0.22)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }.accessibilityLabel("Original \(settings.channel.title) histogram")
        .help(String(localized: histogramSource) + "\n" + String(localized: "Linear histogram with automatic vertical scaling. Tall spikes may extend beyond the graph; all tones from 0 to 255 remain included."))
    }
    private func handles(output: Bool) -> some View {
        GeometryReader { geometry in
            let gammaPosition = current.black + (current.white - current.black) * pow(0.5, current.gamma)
            let positions = output ? [current.outputBlack, current.outputWhite] : [current.black, gammaPosition, current.white]
            ForEach(positions.indices, id: \.self) { index in
                let names = output ? ["Output black", "Output white"] : ["Input black", "Gamma", "Input white"]
                let fill = index == 0 ? Color(white: 0.04) : index == positions.count - 1 ? Color(white: 0.99) : Color(white: 0.5)
                LevelsHandle().fill(fill)
                    // Outlined in the panel's opposite, so black shows in Dark and white in Light.
                    .overlay { LevelsHandle().stroke(light ? Color.black.opacity(0.45) : Color.white.opacity(0.55), lineWidth: 1) }
                    .frame(width: 11, height: 10)
                    .frame(width: 22, height: 14).contentShape(Rectangle())
                    .position(x: positions[index] / 255 * geometry.size.width, y: 7)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(output ? "levelsOutput" : "levelsInput"))
                        .onChanged { drag in
                            let x = min(255, max(0, drag.location.x / geometry.size.width * 255))
                            update {
                                var range = $0.current
                                if output {
                                    if index == 0 { range.outputBlack = x.rounded() } else { range.outputWhite = x.rounded() }
                                } else if index == 0 { range.black = min(range.white - 1, x.rounded()) }
                                else if index == 2 { range.white = max(range.black + 1, x.rounded()) }
                                else {
                                    let fraction = min(0.999, max(0.001, (x - range.black) / (range.white - range.black)))
                                    range.gamma = log(fraction) / log(0.5)
                                }
                                $0.current = range
                            }
                        })
                    .accessibilityLabel(names[index].localized)
            }
        }.coordinateSpace(name: output ? "levelsOutput" : "levelsInput")
    }
}

/// A Levels slider's handle: a triangle pointing up at its level, its corners eased.
private struct LevelsHandle: Shape {
    func path(in rect: CGRect) -> Path {
        let top = CGPoint(x: rect.midX, y: rect.minY + 0.5)
        let left = CGPoint(x: rect.minX + 0.5, y: rect.maxY - 0.5), right = CGPoint(x: rect.maxX - 0.5, y: rect.maxY - 0.5)
        var path = Path()
        path.move(to: CGPoint(x: (left.x + right.x) / 2, y: left.y))
        path.addArc(tangent1End: right, tangent2End: top, radius: 1.5)
        path.addArc(tangent1End: top, tangent2End: left, radius: 1.5)
        path.addArc(tangent1End: left, tangent2End: right, radius: 1.5)
        path.closeSubpath()
        return path
    }
}
