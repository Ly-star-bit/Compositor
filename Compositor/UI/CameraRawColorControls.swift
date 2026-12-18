import SwiftUI

struct CameraRawCurveControls: View {
    @Bindable var session: EditorSession
    private var raw: CameraRawSettings { session.filterEdit?.settings.cameraRaw ?? CameraRawSettings() }
    private var edit: FilterEdit? { session.filterEdit }
    /// What a drag in the graph is moving, picked when it starts and kept until it ends, as Image › Curves does: a
    /// point (by index), a divider, or a tonal region and the amount it started at.
    private enum Drag { case point(Int), divider(Int), region(WritableKeyPath<CameraRawCurveSettings, Double>, Double) }
    @State private var drag: Drag?
    @State private var selected: Int?
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }
    /// Under the parametric curve's plot, the strip its dividers sit in.
    private static let dividerStrip: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CompositorSegmentedPicker("Curve", selection: Binding(get: { edit?.cameraRawCurvePage ?? .parametric }, set: { session.filterEdit?.cameraRawCurvePage = $0 }),
                                     options: CameraRawCurvePage.allCases) {
                Text($0.title)
            }
            .help("Parametric lifts tonal regions. Point places anchors on the curve.")
            if edit?.cameraRawCurvePage == .point {
                CompositorSegmentedPicker("Channel", selection: Binding(get: { edit?.cameraRawPointChannel ?? .rgb }, set: { session.filterEdit?.cameraRawPointChannel = $0 }),
                                         options: CameraRawPointChannel.allCases) {
                    Text($0.title)
                }
                .help("RGB changes brightness. Red, green, and blue also shift the color.")
                .onChange(of: edit?.cameraRawPointChannel) { _, _ in selected = nil; drag = nil }
            }
            curveGraph
                .aspectRatio(4 / 3, contentMode: .fit)
                .help(edit?.cameraRawCurvePage == .parametric
                      ? "Drag up or down to lift or lower those tones. Drag a divider along the bottom to change which tones each region covers."
                      : "Drag a point. Click to add one. Double-click a point to remove it.")
            if edit?.cameraRawCurvePage != .point {
                amount("Highlights", \.highlights, "Lifts or lowers the brightest tones.")
                amount("Lights", \.lights, "Lifts or lowers the light tones.")
                amount("Darks", \.darks, "Lifts or lowers the dark tones.")
                amount("Shadows", \.shadows, "Lifts or lowers the darkest tones.")
            } else {
                if let point = selectedPoint {
                    Text("In \(Int((point.x * 255).rounded()))   Out \(Int((point.y * 255).rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help("Input and output of the selected curve point.")
                }
                Picker("Preset", selection: Binding(get: { CurvePreset.matching(currentPoints) }, set: applyPreset)) {
                    Text("Custom").tag(CurvePreset.custom)
                    Text("Linear").tag(CurvePreset.linear)
                    Text("Medium Contrast").tag(CurvePreset.medium)
                    Text("Strong Contrast").tag(CurvePreset.strong)
                }
                .help("Replaces this curve with a straight line or a contrast curve.")
                if edit?.cameraRawPointChannel == .rgb {
                    slider("Refine Saturation", \.refineSaturation, -100...100, 0, "How much the curve also changes color strength. Zero matches Photoshop; lower keeps it to brightness, higher adds more color.")
                }
            }
            targetButton(armed: edit?.targetsCameraRawCurve == true, help: "Drag on the picture to move the curve for the tone under the pointer.") {
                session.filterEdit?.targetsCameraRawMixer = false
                session.filterEdit?.targetsCameraRawCurve.toggle()
            }
        }
    }

    private var curveGraph: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, canvasSize in
                let parametric = edit?.cameraRawCurvePage != .point
                let plot = plot(in: canvasSize)
                // Behind the curve, the tones the histogram above counts: the picture as graded, curve and all.
                if let scope = edit?.cameraRawScope {
                    let count = min(scope.red.count, scope.green.count, scope.blue.count)
                    var tones = [Double](repeating: 0, count: count)
                    for index in 0..<count {
                        let sum: Double = scope.red[index] + scope.green[index] + scope.blue[index]
                        tones[index] = sum / 3
                    }
                    ToneGraph.histogram(context, ToneGraph.smoothed(tones), peak: LevelsHistogramDisplay.scale(for: tones), in: plot,
                                        color: palette.histogram, fill: 0.3, edge: 0.35)
                }
                ToneGraph.grid(context, in: plot, color: palette.grid)
                ToneGraph.baseline(context, in: plot, color: palette.baseline)
                if parametric {
                    let splits = [raw.curve.shadowSplit, raw.curve.darkSplit, raw.curve.lightSplit]
                    func x(_ split: Double) -> CGFloat { plot.minX + split / 100 * plot.width }
                    // The region being dragged, shaded across the plot.
                    if case .region(let key, _) = drag {
                        let bounds: (Double, Double) = key == \.shadows ? (0, splits[0]) : key == \.darks ? (splits[0], splits[1])
                            : key == \.lights ? (splits[1], splits[2]) : (splits[2], 100)
                        context.fill(Path(CGRect(x: x(bounds.0), y: plot.minY, width: x(bounds.1) - x(bounds.0), height: plot.height)),
                                     with: .color(palette.ink.opacity(0.07)))
                    }
                    // Each divider: a faint line up through the plot, and a handle in the strip under it.
                    var lines = Path()
                    for split in splits {
                        lines.move(to: CGPoint(x: x(split), y: plot.minY)); lines.addLine(to: CGPoint(x: x(split), y: plot.maxY))
                    }
                    context.stroke(lines, with: .color(palette.ink.opacity(0.13)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    for (index, split) in splits.enumerated() {
                        let tip = CGPoint(x: x(split), y: plot.maxY + 3), foot = plot.maxY + Self.dividerStrip - 2
                        var handle = Path()
                        handle.move(to: tip)
                        handle.addLine(to: CGPoint(x: tip.x + 5, y: foot)); handle.addLine(to: CGPoint(x: tip.x - 5, y: foot))
                        handle.closeSubpath()
                        var active = false
                        if case .divider(index) = drag { active = true }
                        context.fill(handle, with: .color(active ? Color.accentColor : palette.ink.opacity(0.7)))
                    }
                    ToneGraph.strokeCurve(context, ToneGraph.curve((0..<128).map { raw.curve.parametric(Double($0) / 127) }, in: plot),
                                          color: palette.ink)
                } else {
                    let channel = CameraRawPointChannel.allCases.firstIndex(of: edit?.cameraRawPointChannel ?? .rgb) ?? 0
                    let color = palette.channel(channel)
                    ToneGraph.strokeCurve(context, ToneGraph.curve(raw.curve.channelTable(currentPoints).map(Double.init), in: plot),
                                          color: color)
                    for (index, point) in currentPoints.enumerated() {
                        ToneGraph.point(context, at: ToneGraph.location(of: CGPoint(x: point.x, y: point.y), in: plot), color: color,
                                        selected: selected == index, palette: palette)
                    }
                }
            }
            .contentShape(Rectangle())
            // One drag does everything, as in Image › Curves: two separate drags left the second never firing, so
            // nothing could be dragged, and picking the nearest point afresh at every step jumped between points.
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if drag == nil { drag = edit?.cameraRawCurvePage == .parametric ? parametricDrag(at: value.startLocation, in: size)
                                                                                     : pointDrag(at: value.startLocation, in: size) }
                    continueDrag(value, in: size)
                }
                .onEnded { _ in drag = nil })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                guard edit?.cameraRawCurvePage == .point else { return }
                removePoint(at: value.location, in: size)
            })
        }
        .toneGraphWell(palette)
    }

    /// Where the curve is drawn in a graph `size` across, which every drag measures against: on the parametric page,
    /// clear of the dividers' strip along the foot.
    private func plot(in size: CGSize) -> CGRect {
        ToneGraph.plot(in: size, bottom: edit?.cameraRawCurvePage == .point ? 0 : Self.dividerStrip)
    }

    private var currentPoints: [CurvePoint] {
        switch edit?.cameraRawPointChannel ?? .rgb {
        case .rgb: return raw.curve.rgb
        case .red: return raw.curve.red
        case .green: return raw.curve.green
        case .blue: return raw.curve.blue
        }
    }

    private var selectedPoint: CurvePoint? { selected.flatMap { currentPoints.indices.contains($0) ? currentPoints[$0] : nil } }

    private func amount(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawCurveSettings, Double>, _ help: LocalizedStringResource) -> some View {
        slider(title, key, -100...100, 0, help)
    }

    private func slider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawCurveSettings, Double>, _ range: ClosedRange<Double>, _ reset: Double, _ help: LocalizedStringResource) -> some View {
        HStack {
            Text(title).frame(width: 88, alignment: .leading).help(help)
                .scrubbable(sensitivity: 1,
                            value: Binding(get: { raw.curve[keyPath: key] },
                                           set: { value in update { $0.curve[keyPath: key] = value } }), range: range)
            CameraRawSlider(value: raw.curve[keyPath: key], range: range, track: .plain, help: help,
                            onChange: { value in update { $0.curve[keyPath: key] = value } },
                            onReset: { update { $0.curve[keyPath: key] = reset } })
            TextField(title, value: Binding(get: { raw.curve[keyPath: key] }, set: { value in update { $0.curve[keyPath: key] = value } }),
                      format: .number.precision(.fractionLength(0...0)))
                .frame(width: 48).help(help)
                .arrowSteps(value: { raw.curve[keyPath: key] }, change: { stepped in
                    update { $0.curve[keyPath: key] = min(range.upperBound, max(range.lowerBound, stepped.rounded())) }
                })
        }
    }

    /// Parametric: pressing along the bottom takes the nearest divider; anywhere else, the tonal region under the pointer,
    /// raised or lowered as the pointer moves up or down, as Camera Raw's does.
    private func parametricDrag(at start: CGPoint, in size: CGSize) -> Drag {
        let plot = plot(in: size)
        let tone = Double(ToneGraph.level(at: start, in: plot).x) * 100
        let splits = [raw.curve.shadowSplit, raw.curve.darkSplit, raw.curve.lightSplit]
        // The dividers' strip, and the foot of the plot just above it.
        if start.y > plot.maxY - 6 {
            return .divider(splits.indices.min { abs(splits[$0] - tone) < abs(splits[$1] - tone) } ?? 0)
        }
        let key: WritableKeyPath<CameraRawCurveSettings, Double> = tone < splits[0] ? \.shadows : tone < splits[1] ? \.darks
            : tone < splits[2] ? \.lights : \.highlights
        return .region(key, raw.curve[keyPath: key])
    }

    /// Point: pressing on a point takes it; anywhere else adds one there and takes that.
    private func pointDrag(at start: CGPoint, in size: CGSize) -> Drag? {
        let level = ToneGraph.level(at: start, in: plot(in: size))
        let x = Double(level.x), y = Double(level.y)
        var points = currentPoints
        let near = points.indices.min { hypot(points[$0].x - x, points[$0].y - y) < hypot(points[$1].x - x, points[$1].y - y) }
        if let near, hypot(points[near].x - x, points[near].y - y) < 0.055 { selected = near; return .point(near) }
        guard points.count < 16, x > 0.01, x < 0.99, points.allSatisfy({ abs($0.x - x) > 0.01 }) else { return nil }
        let point = CurvePoint(x: x, y: min(1, max(0, y)))
        points.append(point)
        points.sort { $0.x < $1.x }
        store(points)
        let index = points.firstIndex(of: point)
        selected = index
        return index.map { .point($0) }
    }

    private func continueDrag(_ value: DragGesture.Value, in size: CGSize) {
        let plot = plot(in: size)
        let level = ToneGraph.level(at: value.location, in: plot)
        let x = Double(level.x), y = Double(level.y)
        switch drag {
        case .point(let index):
            var points = currentPoints
            guard points.indices.contains(index) else { return }
            points[index].y = min(1, max(0, y))
            // The ends stay at the ends; the rest keep their order.
            if index > 0, index < points.count - 1 { points[index].x = min(points[index + 1].x - 0.01, max(points[index - 1].x + 0.01, x)) }
            store(points)
        case .divider(let index):
            let value = min(98, max(2, x * 100))
            update {
                // Dividers keep their order: shadows before darks before lights.
                switch index {
                case 0: $0.curve.shadowSplit = min(value, $0.curve.darkSplit - 2)
                case 1: $0.curve.darkSplit = min($0.curve.lightSplit - 2, max($0.curve.shadowSplit + 2, value))
                default: $0.curve.lightSplit = max(value, $0.curve.darkSplit + 2)
                }
            }
        case .region(let key, let start):
            let amount = min(100, max(-100, start - Double(value.translation.height / plot.height) * 200))
            update { $0.curve[keyPath: key] = amount.rounded() }
        case nil: break
        }
    }

    private func removePoint(at location: CGPoint, in size: CGSize) {
        var points = currentPoints
        let x = ToneGraph.level(at: location, in: plot(in: size)).x
        guard let index = points.indices.dropFirst().dropLast().min(by: { abs(points[$0].x - x) < abs(points[$1].x - x) }),
              abs(points[index].x - x) < 0.04 else { return }
        points.remove(at: index)
        selected = nil
        store(points)
    }

    private func store(_ points: [CurvePoint]) {
        update {
            switch edit?.cameraRawPointChannel ?? .rgb {
            case .rgb: $0.curve.rgb = points
            case .red: $0.curve.red = points
            case .green: $0.curve.green = points
            case .blue: $0.curve.blue = points
            }
        }
    }

    private func applyPreset(_ preset: CurvePreset) {
        guard let points = preset.points else { return }
        store(points)
    }

    private func targetButton(armed: Bool, help: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        Button(action: action) { Label("Targeted Adjustment", systemImage: "scope") }
            .buttonStyle(.bordered)
            .tint(armed ? Color.accentColor : Color.secondary)
            .help(help)
    }

    private func update(_ change: (inout CameraRawSettings) -> Void) {
        var settings = session.filterEdit?.settings ?? FilterSettings()
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: session.filterEdit?.preview ?? true)
    }
}

private enum CurvePreset: Hashable {
    case custom, linear, medium, strong
    var points: [CurvePoint]? {
        switch self {
        case .custom: return nil
        case .linear: return CameraRawCurveSettings.linear
        case .medium: return CameraRawCurveSettings.mediumContrast
        case .strong: return CameraRawCurveSettings.strongContrast
        }
    }
    static func matching(_ points: [CurvePoint]) -> Self {
        if points == CameraRawCurveSettings.linear { return .linear }
        if points == CameraRawCurveSettings.mediumContrast { return .medium }
        if points == CameraRawCurveSettings.strongContrast { return .strong }
        return .custom
    }
}

struct CameraRawMixerControls: View {
    @Bindable var session: EditorSession
    private var raw: CameraRawSettings { session.filterEdit?.settings.cameraRaw ?? CameraRawSettings() }
    private var edit: FilterEdit? { session.filterEdit }
    /// What a drag in the graph is moving, picked when it starts and kept until it ends, as Image › Curves does: a
    /// point (by index), a divider, or a tonal region and the amount it started at.
    private enum Drag { case point(Int), divider(Int), region(WritableKeyPath<CameraRawCurveSettings, Double>, Double) }
    @State private var drag: Drag?
    @State private var selected: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CompositorSegmentedPicker("Mixer", selection: Binding(get: { edit?.cameraRawMixerPage ?? .hsl }, set: { session.filterEdit?.cameraRawMixerPage = $0 }),
                                     options: CameraRawMixerPage.allCases) {
                Text($0.title)
            }
            .help("HSL lists every color. Color edits one family. Point Color adjusts a color you pick.")
            switch edit?.cameraRawMixerPage ?? .hsl {
            case .hsl:
                CompositorSegmentedPicker("Component", selection: Binding(get: { edit?.cameraRawMixerTab ?? .hue }, set: { session.filterEdit?.cameraRawMixerTab = $0 }),
                                         options: CameraRawMixerTab.allCases) {
                    Text($0.title)
                }
                .help("Hue shifts the color, Saturation its strength, and Luminance its brightness.")
                ForEach(0..<8, id: \.self) { index in familySlider(index) }
            case .color:
                swatches
                colorSlider("Hue", \.hue, "Shifts the selected color family around the wheel.")
                colorSlider("Saturation", \.saturation, "Makes the selected color family stronger or quieter.")
                colorSlider("Luminance", \.luminance, "Makes the selected color family lighter or darker.")
            case .point:
                pointColor
            }
            Button {
                session.filterEdit?.targetsCameraRawCurve = false
                session.filterEdit?.targetsCameraRawMixer.toggle()
            } label: { Label("Targeted Adjustment", systemImage: "scope") }
            .buttonStyle(.bordered)
            .tint(edit?.targetsCameraRawMixer == true ? Color.accentColor : Color.secondary)
            .help("Drag a color in the picture. Nearby color families move together.")
        }
    }

    private func colorSlider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawMixerSettings, [Double]>, _ help: LocalizedStringResource) -> some View {
        let index = min(7, edit?.cameraRawMixerSwatch ?? 0)
        return HStack {
            Text(title).frame(width: 88, alignment: .leading).help(help)
            CameraRawSlider(value: raw.mixer[keyPath: key][index], range: -100...100, track: familyTrack(index, key), help: help,
                            onChange: { value in update { $0.mixer[keyPath: key][index] = value } },
                            onReset: { update { $0.mixer[keyPath: key][index] = 0 } })
        }
    }

    private func familySlider(_ index: Int) -> some View {
        let key = mixerKey
        let name = CameraRawMixerSettings.names[index].localized
        let help: LocalizedStringResource = "\((edit?.cameraRawMixerTab ?? .hue).title) of \(name)."
        return HStack {
            Text(name).frame(width: 78, alignment: .leading).help(help)
                .scrubbable(sensitivity: 1,
                            value: Binding(get: { raw.mixer[keyPath: key][index] },
                                           set: { value in update { $0.mixer[keyPath: key][index] = value } }), range: -100...100)
            CameraRawSlider(value: raw.mixer[keyPath: key][index], range: -100...100, track: familyTrack(index, key), help: help,
                            onChange: { value in update { $0.mixer[keyPath: key][index] = value } },
                            onReset: { update { $0.mixer[keyPath: key][index] = 0 } })
            TextField(name, value: Binding(get: { raw.mixer[keyPath: key][index] }, set: { value in update { $0.mixer[keyPath: key][index] = value } }),
                      format: .number.precision(.fractionLength(0...0)))
                .frame(width: 48).help(help)
                .arrowSteps(value: { raw.mixer[keyPath: key][index] }, change: { stepped in
                    update { $0.mixer[keyPath: key][index] = min(100, max(-100, stepped.rounded())) }
                })
        }
    }

    private var mixerKey: WritableKeyPath<CameraRawMixerSettings, [Double]> {
        switch edit?.cameraRawMixerTab ?? .hue {
        case .hue: return \.hue
        case .saturation: return \.saturation
        case .luminance: return \.luminance
        }
    }
    private var swatches: some View {
        HStack {
            ForEach(0..<8, id: \.self) { index in
                Button {
                    session.filterEdit?.cameraRawMixerSwatch = index
                } label: {
                    Circle().fill(Color(hue: CameraRawMixerSettings.centers[index] / 360, saturation: 0.8, brightness: 0.9))
                        .frame(width: 18, height: 18)
                        .overlay { Circle().stroke(edit?.cameraRawMixerSwatch == index ? Color.white : Color.clear, lineWidth: 2) }
                }
                .buttonStyle(.plain)
                .help("Edit \(CameraRawMixerSettings.names[index].localized).")
            }
        }
    }

    private var pointColor: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button {
                    session.filterEdit?.samplesPointColor.toggle()
                    session.brushRevision += 1
                } label: { Image(systemName: "eyedropper") }
                .help("Click the picture to save a color. Up to eight colors.")
                .tint(edit?.samplesPointColor == true ? Color.accentColor : Color.secondary)
                ForEach(raw.mixer.points.indices, id: \.self) { index in
                    let point = raw.mixer.points[index]
                    Button { session.filterEdit?.cameraRawPointIndex = index } label: {
                        Circle().fill(Color(hue: point.hue / 360, saturation: point.saturation, brightness: point.luminance))
                            .frame(width: 16, height: 16)
                            .overlay { Circle().stroke(edit?.cameraRawPointIndex == index ? Color.white : Color.clear, lineWidth: 2) }
                    }
                    .buttonStyle(.plain)
                    .help("Select this picked color.")
                }
            }
            if raw.mixer.points.indices.contains(edit?.cameraRawPointIndex ?? 0) {
                pointSlider("Hue Shift", \.hueShift, help: "Shifts the picked color around the color wheel.",
                           track: .hue(raw.mixer.points[edit?.cameraRawPointIndex ?? 0].hue))
                pointSlider("Saturation Shift", \.saturationShift, help: "Makes the picked color stronger or quieter.",
                           track: .saturation(raw.mixer.points[edit?.cameraRawPointIndex ?? 0].hue))
                pointSlider("Luminance Shift", \.luminanceShift, help: "Makes the picked color lighter or darker.",
                           track: .luminance(raw.mixer.points[edit?.cameraRawPointIndex ?? 0].hue))
                pointSlider("Hue Range", \.hueRange, help: "How far in hue the adjustment reaches.", range: 5...180, reset: 30)
                pointSlider("Saturation Range", \.saturationRange, help: "How far in saturation the adjustment reaches.", range: 0.05...1, reset: 0.4)
                pointSlider("Luminance Range", \.luminanceRange, help: "How far in brightness the adjustment reaches.", range: 0.05...1, reset: 0.4)
                Toggle("Visualize Range", isOn: Binding(get: { raw.mixer.points[edit?.cameraRawPointIndex ?? 0].visualize },
                                                       set: { value in updatePoint { $0.visualize = value } }))
                    .help("Dims the picture outside this color's range. It is not kept when you press OK.")
            }
        }
    }

    private func familyTrack(_ index: Int, _ key: WritableKeyPath<CameraRawMixerSettings, [Double]>) -> CameraRawSliderTrack {
        let hue = CameraRawMixerSettings.centers[index]
        if key == \.saturation { return .saturation(hue) }
        if key == \.luminance { return .luminance(hue) }
        return .hue(hue)
    }

    private func pointSlider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawPointColor, Double>, help: LocalizedStringResource,
                             range: ClosedRange<Double> = -100...100, reset: Double = 0, track: CameraRawSliderTrack = .plain) -> some View {
        let index = edit?.cameraRawPointIndex ?? 0
        return HStack {
            Text(title).frame(width: 110, alignment: .leading).help(help)
            CameraRawSlider(value: raw.mixer.points[index][keyPath: key], range: range, track: track, help: help,
                            onChange: { value in updatePoint { $0[keyPath: key] = value } },
                            onReset: { updatePoint { $0[keyPath: key] = reset } })
        }
    }

    private func updatePoint(_ change: (inout CameraRawPointColor) -> Void) {
        let index = edit?.cameraRawPointIndex ?? 0
        update {
            guard $0.mixer.points.indices.contains(index) else { return }
            change(&$0.mixer.points[index])
        }
    }

    private func update(_ change: (inout CameraRawSettings) -> Void) {
        var settings = session.filterEdit?.settings ?? FilterSettings()
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: session.filterEdit?.preview ?? true)
    }
}

struct CameraRawGradingControls: View {
    @Bindable var session: EditorSession
    private var raw: CameraRawSettings { session.filterEdit?.settings.cameraRaw ?? CameraRawSettings() }
    private var page: CameraRawGradePage { session.filterEdit?.cameraRawGradePage ?? .threeWay }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Five segments spelled out want 453 points and the docked panel has 374, so the
            // choice is a menu rather than a row that runs past the panel's edge.
            Picker("Grading", selection: Binding(get: { page }, set: { session.filterEdit?.cameraRawGradePage = $0 })) {
                ForEach(CameraRawGradePage.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
            .help("Three-Way shows shadows, midtones, and highlights. The other choices show one wheel.")
            if page == .threeWay {
                HStack(spacing: 30) {
                    wheel("Shadows", \.shadows)
                    wheel("Midtones", \.midtones)
                    wheel("Highlights", \.highlights)
                }
            } else {
                wheel(LocalizedStringResource(String.LocalizationValue(page.rawValue)), pageKey)
            }
            slider("Blending", raw.grading.blending, 0...100, 50, "Controls how much the three tonal wheels overlap.") { value in
                update { $0.grading.blending = value }
            }
            slider("Balance", raw.grading.balance, -100...100, 0, "Shifts the wheels toward shadows or highlights.") { value in
                update { $0.grading.balance = value }
            }
        }
    }

    private var pageKey: WritableKeyPath<CameraRawGradingSettings, CameraRawGradeWheel> {
        switch page {
        case .threeWay, .shadows: return \.shadows
        case .midtones: return \.midtones
        case .highlights: return \.highlights
        case .global: return \.global
        }
    }

    private func wheel(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawGradingSettings, CameraRawGradeWheel>) -> some View {
        let wheel = raw.grading[keyPath: key]
        return VStack(spacing: 4) {
            Text(title).font(.caption).help("Drag inside the wheel. Angle sets hue, distance sets saturation.")
            GradeWheel(hue: wheel.hue, saturation: wheel.saturation,
                       set: { hue, saturation in update { $0.grading[keyPath: key].hue = hue; $0.grading[keyPath: key].saturation = saturation } },
                       reset: { update { $0.grading[keyPath: key].hue = 0; $0.grading[keyPath: key].saturation = 0 } })
                .frame(width: 86, height: 86)
            Text("\(Int(wheel.hue.rounded()))°  \(Int(wheel.saturation.rounded()))")
                .font(.caption2.monospacedDigit())
                .help("Hue and saturation of this wheel.")
            // A slider asks for 120 on its own, which put three columns past the panel's edge.
            CameraRawSlider(value: wheel.luminance, range: -100...100, track: .plain, help: "Brightness added by this wheel.",
                            onChange: { value in update { $0.grading[keyPath: key].luminance = value } },
                            onReset: { update { $0.grading[keyPath: key].luminance = 0 } })
                .frame(width: 96)
        }
    }

    private func slider(_ title: LocalizedStringResource, _ value: Double, _ range: ClosedRange<Double>, _ reset: Double, _ help: LocalizedStringResource, set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).frame(width: 78, alignment: .leading).help(help)
            CameraRawSlider(value: value, range: range, track: .plain, help: help, onChange: set, onReset: { set(reset) })
        }
    }

    private func update(_ change: (inout CameraRawSettings) -> Void) {
        var settings = session.filterEdit?.settings ?? FilterSettings()
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: session.filterEdit?.preview ?? true)
    }
}

private struct GradeWheel: View {
    var hue: Double
    var saturation: Double
    var set: (Double, Double) -> Void
    var reset: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let radius = side / 2 - 6
            let angle = hue * Double.pi / 180
            let distance = CGFloat(saturation / 100) * radius
            ZStack {
                // Hue runs counterclockwise from red at the right, as the drag and the dot measure it. SwiftUI's
                // angular gradient runs clockwise, so its stops go through the hues backwards.
                Circle().fill(AngularGradient(gradient: Gradient(colors: stride(from: 360.0, through: 0, by: -30).map {
                    Color(hue: $0.truncatingRemainder(dividingBy: 360) / 360, saturation: 1, brightness: 1)
                }), center: .center))
                    .opacity(0.85)
                Circle().stroke(.white.opacity(0.8), lineWidth: 1)
                Circle().fill(.white).frame(width: 10, height: 10)
                    .offset(x: CGFloat(cos(angle) * distance), y: CGFloat(-sin(angle) * distance))
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let dx = value.location.x - side / 2
                let dy = side / 2 - value.location.y
                var degrees = Double(atan2(dy, dx)) * 180 / .pi
                if degrees < 0 { degrees += 360 }
                set(degrees, min(100, Double(hypot(dx, dy) / radius) * 100))
            })
            .onTapGesture(count: 2) { reset() }
            .help("Drag to set hue and saturation. Double-click to reset this wheel.")
        }
    }
}
