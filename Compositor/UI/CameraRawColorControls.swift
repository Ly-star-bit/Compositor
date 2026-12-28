import SwiftUI

struct CameraRawCurveControls: View {
    @Bindable var session: EditorSession
    private var curveSettings: CameraRawCurveSettings { session.filterEdit?.panelCurve ?? CameraRawCurveSettings() }
    private var edit: FilterEdit? { session.filterEdit }
    /// What a drag on the parametric page is moving, picked when it starts and kept until it ends: a divider, or a tonal
    /// region and the amount it started at. The Point page's drags are the edit's `curveEditor`'s, as Image › Curves' are.
    private enum Drag { case divider(Int), region(WritableKeyPath<CameraRawCurveSettings, Double>, Double) }
    @State private var drag: Drag?
    /// The tones the curve shown is given, once counted.
    @State private var tones: [Double]?
    @FocusState private var graphFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }
    /// Under the parametric curve's plot, the strip its dividers sit in.
    private static let dividerStrip: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The channels beside the pages where they fit, else under them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { pages; channels; Spacer(minLength: 0); target }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) { pages; Spacer(minLength: 0); target }
                    channels
                }
            }
            .onChange(of: edit?.cameraRawPointChannel) { _, _ in edit?.curveEditor.deselect() }
            curveGraph
                .aspectRatio(4 / 3, contentMode: .fit)
                .padding(.vertical, 8)
                .help(edit?.cameraRawCurvePage == .parametric
                      ? "Drag up or down to lift or lower those tones. Drag a divider along the bottom to change which tones each region covers."
                      : "Drag a point, the black and white points too. Click to add one. Double-click a point, drag it off the graph or press Delete to remove it. The arrow keys move the selected point, ten levels at a time with Shift.")
            if edit?.cameraRawCurvePage != .point {
                Text("This page moves whole ranges of tones up and down. For a curve you shape freely, use Point.")
                    .noteStyle().padding(.bottom, 6)
                amount("Highlights", \.highlights, "Lifts or lowers the brightest tones.")
                amount("Lights", \.lights, "Lifts or lowers the light tones.")
                amount("Darks", \.darks, "Lifts or lowers the dark tones.")
                amount("Shadows", \.shadows, "Lifts or lowers the darkest tones.")
            } else {
                if let edit { CurvePointControls(editor: edit.curveEditor, points: currentPoints, change: changeCurve).padding(.bottom, 4) }
                RawChoiceRow(title: "Preset") {
                    let preset = CurvePreset.matching(currentPoints)
                    StudioPopUp("Preset", selection: Binding(get: { preset }, set: applyPreset), shows: preset.title) {
                        ForEach(CurvePreset.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                    }
                }
                .help("Replaces this curve with a straight line or a contrast curve.")
                if edit?.cameraRawPointChannel == .rgb {
                    slider("Refine Saturation", \.refineSaturation, -100...100, 0, "How much the curve also changes color strength. Zero matches Photoshop; lower keeps it to brightness, higher adds more color.")
                }
            }
        }
    }

    private var pages: some View {
        CompositorSegmentedPicker("Curve", selection: Binding(get: { edit?.cameraRawCurvePage ?? .point }, set: { session.filterEdit?.cameraRawCurvePage = $0 }),
                                 options: CameraRawCurvePage.allCases) {
            Text($0.title)
        }
        .fixedSize()
        .help("Parametric lifts tonal regions. Point places anchors on the curve.")
    }

    @ViewBuilder private var channels: some View {
        if edit?.cameraRawCurvePage == .point {
            CompositorSegmentedPicker("Channel", selection: Binding(get: { edit?.cameraRawPointChannel ?? .rgb }, set: { session.filterEdit?.cameraRawPointChannel = $0 }),
                                     options: CameraRawPointChannel.allCases) {
                Text($0.title)
            }
            .fixedSize()
            .help("RGB changes brightness. Red, green, and blue also shift the color.")
        }
    }

    private var target: some View {
        TargetButton(armed: edit?.targetsCameraRawCurve == true, help: "Drag on the picture to move the curve for the tone under the pointer.") {
            session.filterEdit?.targetsCameraRawMixer = false
            session.filterEdit?.targetsCameraRawCurve.toggle()
        }
    }

    private var curveGraph: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, canvasSize in
                let parametric = edit?.cameraRawCurvePage != .point
                let plot = plot(in: canvasSize)
                // Behind the curve, the tones it is given, as in Photoshop: the picture after Light and Color, before the curve
                // moves anything. The histogram above counts the picture as graded, curve and all.
                if let tones {
                    ToneGraph.histogramLine(context, ToneGraph.smoothed(tones), peak: LevelsHistogramDisplay.scale(for: tones), in: plot,
                                            color: palette.histogram)
                }
                ToneGraph.grid(context, in: plot, color: palette.grid)
                ToneGraph.baseline(context, in: plot, color: palette.baseline)
                if parametric {
                    let splits = [curveSettings.shadowSplit, curveSettings.darkSplit, curveSettings.lightSplit]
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
                        context.fill(handle, with: .color(active ? Studio.mark : palette.ink.opacity(0.7)))
                    }
                    ToneGraph.strokeCurve(context, ToneGraph.curve((0..<128).map { curveSettings.parametric(Double($0) / 127) }, in: plot),
                                          color: palette.ink)
                } else {
                    let channel = CameraRawPointChannel.allCases.firstIndex(of: edit?.cameraRawPointChannel ?? .rgb) ?? 0
                    let color = palette.channel(channel)
                    ToneGraph.strokeCurve(context, ToneGraph.curve(curveSettings.channelTable(currentPoints).map(Double.init), in: plot),
                                          color: color)
                    let selected = edit?.curveEditor.selected(in: currentPoints)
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
                    guard edit?.cameraRawCurvePage != .parametric else {
                        if drag == nil { drag = parametricDrag(at: value.startLocation, in: size) }
                        return continueDrag(value, in: size)
                    }
                    graphFocused = true
                    changeCurve { $0.drag(from: value.startLocation, to: value.location, in: plot(in: size), $1) }
                }
                .onEnded { _ in drag = nil; edit?.curveEditor.release() })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { _ in
                guard edit?.cameraRawCurvePage == .point else { return }
                changeCurve { $0.doubleClick($1) }
            })
        }
        .scopeWell(palette)
        // On its own: what the tones are counted from changes with sliders outside the curve.
        .background { OnItsOwn { Color.clear
            .task(id: edit?.curveTones, priority: .utility) {
                // They wait for a slider to rest; drawing the curve doesn't change them.
                if tones != nil { try? await Task.sleep(for: .milliseconds(80)) }
                guard !Task.isCancelled, let counted = await edit?.curveTones.count(), !Task.isCancelled else { return }
                tones = counted
            }
        } }
        .curveKeys($graphFocused, isActive: edit?.cameraRawCurvePage == .point, change: changeCurve)
        .accessibilityElement()
        .accessibilityLabel(edit?.cameraRawCurvePage == .point ? "Curve, \((edit?.cameraRawPointChannel ?? .rgb).title)" : "Parametric curve")
        .accessibilityValue(edit?.cameraRawCurvePage == .point ? edit?.curveEditor.spoken(currentPoints) ?? "" : spokenRegions)
        // A point moved on the picture is the keys' to go on with.
        .onChange(of: edit?.cameraRawDrag == nil) { _, ended in
            if ended, edit?.targetsCameraRawCurve == true, edit?.cameraRawCurvePage == .point { graphFocused = true }
        }
    }

    /// Where the curve is drawn in a graph `size` across, which every drag measures against: on the parametric page,
    /// clear of the dividers' strip along the foot.
    private func plot(in size: CGSize) -> CGRect {
        ToneGraph.plot(in: size, bottom: edit?.cameraRawCurvePage == .point ? 0 : Self.dividerStrip)
    }

    /// What VoiceOver says of the parametric curve. The sliders under it set the same four.
    private var spokenRegions: String {
        let curve = curveSettings
        func whole(_ value: Double) -> Int { Int(value.rounded()) }
        return String(localized: "Highlights \(whole(curve.highlights)), lights \(whole(curve.lights)), darks \(whole(curve.darks)), shadows \(whole(curve.shadows))")
    }

    private var currentPoints: [CurvePoint] { curveSettings[edit?.cameraRawPointChannel ?? .rgb] }

    /// Something done to the point curve through the edit's editor.
    private func changeCurve(_ action: CurveChange) {
        guard let edit else { return }
        let before = currentPoints
        if let after = action(&edit.curveEditor, before), after != before { store(after) }
    }

    private func amount(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawCurveSettings, Double>, _ help: LocalizedStringResource) -> some View {
        slider(title, key, -100...100, 0, help)
    }

    private func slider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawCurveSettings, Double>, _ range: ClosedRange<Double>, _ reset: Double, _ help: LocalizedStringResource) -> some View {
        RawSliderRow(title: title, value: curveSettings[keyPath: key], range: range, defaultValue: reset, help: help,
                     set: { value in update { $0.curve[keyPath: key] = value } },
                     drag: { value in update { $0.curve[keyPath: key] = value } },
                     reset: { update { $0.curve[keyPath: key] = reset } }, target: key)
    }

    /// Parametric: pressing along the bottom takes the nearest divider; anywhere else, the tonal region under the pointer,
    /// raised or lowered as the pointer moves up or down, as Camera Raw's does.
    private func parametricDrag(at start: CGPoint, in size: CGSize) -> Drag {
        let plot = plot(in: size)
        let tone = Double(ToneGraph.level(at: start, in: plot).x) * 100
        let splits = [curveSettings.shadowSplit, curveSettings.darkSplit, curveSettings.lightSplit]
        // The dividers' strip, and the foot of the plot just above it.
        if start.y > plot.maxY - 6 {
            return .divider(splits.indices.min { abs(splits[$0] - tone) < abs(splits[$1] - tone) } ?? 0)
        }
        let key: WritableKeyPath<CameraRawCurveSettings, Double> = tone < splits[0] ? \.shadows : tone < splits[1] ? \.darks
            : tone < splits[2] ? \.lights : \.highlights
        return .region(key, curveSettings[keyPath: key])
    }

    private func continueDrag(_ value: DragGesture.Value, in size: CGSize) {
        let plot = plot(in: size)
        let x = Double(ToneGraph.level(at: value.location, in: plot).x)
        switch drag {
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

    private func store(_ points: [CurvePoint]) { update { $0.curve[edit?.cameraRawPointChannel ?? .rgb] = points } }

    private func applyPreset(_ preset: CurvePreset) {
        guard let points = preset.points else { return }
        edit?.curveEditor.deselect()
        store(points)
    }

    private func update(_ change: (inout CameraRawSettings) -> Void) {
        var settings = session.filterEdit?.settings ?? FilterSettings()
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: session.filterEdit?.preview ?? true)
    }
}

/// Arms dragging on the picture itself, for Curve or for Color Mixer. It ends the section's first row.
private struct TargetButton: View {
    let armed: Bool
    let help: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: "scope") }
            .buttonStyle(StudioButtonStyle(on: armed))
            .help(String(localized: "Targeted Adjustment") + "\n" + String(localized: help))
            .accessibilityLabel("Targeted Adjustment")
    }
}

private enum CurvePreset: CaseIterable {
    case custom, linear, medium, strong
    var title: String {
        switch self {
        case .custom: String(localized: "Custom")
        case .linear: String(localized: "Linear")
        case .medium: String(localized: "Medium Contrast")
        case .strong: String(localized: "Strong Contrast")
        }
    }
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
    private var mixer: CameraRawMixerSettings { session.filterEdit?.panelMixer ?? CameraRawMixerSettings() }
    private var edit: FilterEdit? { session.filterEdit }
    /// What a drag in the graph is moving, picked when it starts and kept until it ends, as Image › Curves does: a
    /// point (by index), a divider, or a tonal region and the amount it started at.
    private enum Drag { case point(Int), divider(Int), region(WritableKeyPath<CameraRawCurveSettings, Double>, Double) }
    @State private var drag: Drag?
    @State private var selected: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                CompositorSegmentedPicker("Mixer", selection: Binding(get: { edit?.cameraRawMixerPage ?? .hsl }, set: { session.filterEdit?.cameraRawMixerPage = $0 }),
                                         options: CameraRawMixerPage.allCases) {
                    Text($0.title)
                }
                .help("HSL lists every color. Color edits one family. Point Color adjusts a color you pick.")
                Spacer(minLength: 0)
                TargetButton(armed: edit?.targetsCameraRawMixer == true, help: "Drag a color in the picture. Nearby color families move together.") {
                    session.filterEdit?.targetsCameraRawCurve = false
                    session.filterEdit?.targetsCameraRawMixer.toggle()
                }
            }
            .padding(.bottom, 8)
            switch edit?.cameraRawMixerPage ?? .hsl {
            case .hsl:
                CompositorSegmentedPicker("Component", selection: Binding(get: { edit?.cameraRawMixerTab ?? .hue }, set: { session.filterEdit?.cameraRawMixerTab = $0 }),
                                         options: CameraRawMixerTab.allCases) {
                    Text($0.title)
                }
                .help("Hue shifts the color, Saturation its strength, and Luminance its brightness.")
                .padding(.bottom, 6)
                ForEach(0..<8, id: \.self) { index in familySlider(index) }
            case .color:
                swatches
                colorSlider("Hue", \.hue, "Shifts the selected color family around the wheel.")
                colorSlider("Saturation", \.saturation, "Makes the selected color family stronger or quieter.")
                colorSlider("Luminance", \.luminance, "Makes the selected color family lighter or darker.")
            case .point:
                pointColor
            }
        }
    }

    private func colorSlider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawMixerSettings, [Double]>, _ help: LocalizedStringResource) -> some View {
        let index = min(7, edit?.cameraRawMixerSwatch ?? 0)
        return RawSliderRow(title: title, value: mixer[keyPath: key][index], range: -100...100, track: familyTrack(index, key), help: help,
                            set: { value in update { $0.mixer[keyPath: key][index] = value } },
                            drag: { value in update { $0.mixer[keyPath: key][index] = value } },
                            reset: { update { $0.mixer[keyPath: key][index] = 0 } }, target: [AnyHashable(key), index])
    }

    private func familySlider(_ index: Int) -> some View {
        let key = mixerKey
        let name = CameraRawMixerSettings.names[index].localized
        let help: LocalizedStringResource = "\((edit?.cameraRawMixerTab ?? .hue).title) of \(name)."
        return RawSliderRow(title: "\(name)", value: mixer[keyPath: key][index], range: -100...100, track: familyTrack(index, key), help: help,
                            set: { value in update { $0.mixer[keyPath: key][index] = value } },
                            drag: { value in update { $0.mixer[keyPath: key][index] = value } },
                            reset: { update { $0.mixer[keyPath: key][index] = 0 } }, target: [AnyHashable(key), index])
    }

    private var mixerKey: WritableKeyPath<CameraRawMixerSettings, [Double]> {
        switch edit?.cameraRawMixerTab ?? .hue {
        case .hue: return \.hue
        case .saturation: return \.saturation
        case .luminance: return \.luminance
        }
    }
    private var swatches: some View {
        HStack(spacing: 4) {
            ForEach(0..<8, id: \.self) { index in
                Button {
                    session.filterEdit?.cameraRawMixerSwatch = index
                } label: {
                    Circle().fill(Color(hue: CameraRawMixerSettings.centers[index] / 360, saturation: 0.64, brightness: 0.82))
                        .frame(width: 18, height: 18)
                        .chosenRing(edit?.cameraRawMixerSwatch == index)
                }
                .buttonStyle(.plain)
                .help("Edit \(CameraRawMixerSettings.names[index].localized).")
            }
        }
        // The colors, not their rings, in line with the names under them.
        .padding(.leading, -3).padding(.bottom, 6)
    }

    private var pointColor: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    let picks = edit?.samplesPointColor == true && edit?.addsPointColor != true
                    session.filterEdit?.samplesPointColor = !picks
                    session.filterEdit?.addsPointColor = false
                    session.brushRevision += 1
                } label: { Image(systemName: "eyedropper") }
                .help(mixer.points.isEmpty ? "Click the picture to pick a color." : "Click the picture to pick another color in place of the one chosen here. Its sliders stay as they are.")
                .buttonStyle(StudioButtonStyle(on: edit?.samplesPointColor == true && edit?.addsPointColor != true))
                .accessibilityLabel("Eyedropper")
                // Close together: all eight have room beside the buttons in the narrowest panel.
                HStack(spacing: 0) { ForEach(mixer.points.indices, id: \.self) { index in
                    let color = mixer.points[index].color
                    Button { session.chooseCameraRawPointColor(index) } label: {
                        Circle().fill(Color(red: color.red, green: color.green, blue: color.blue))
                            .overlay { Circle().strokeBorder(CompositorAppearance.swatchEdge, lineWidth: 0.5) }
                            .frame(width: 16, height: 16)
                            .chosenRing(edit?.cameraRawPointIndex == index)
                    }
                    .buttonStyle(.plain)
                    .help("Select this picked color.")
                } }
                if !mixer.points.isEmpty {
                    Button { session.addCameraRawPointColor() } label: { Image(systemName: "plus") }
                        .buttonStyle(StudioButtonStyle(on: edit?.addsPointColor == true))
                        .disabled(mixer.points.count >= 8)
                        .help("Add a color: the next click on the picture picks it. Up to eight colors.")
                        .accessibilityLabel("Add Color")
                    Spacer(minLength: 0)
                    Button { session.removeCameraRawPointColor() } label: { Image(systemName: "trash") }
                        .disabled(!mixer.points.indices.contains(edit?.cameraRawPointIndex ?? 0))
                        .help("Remove the chosen color and what it does.")
                        .accessibilityLabel("Remove Color")
                }
            }
            .padding(.bottom, 6)
            if mixer.points.indices.contains(edit?.cameraRawPointIndex ?? 0) {
                pointSlider("Hue Shift", \.hueShift, help: "Shifts the picked color around the color wheel.",
                           track: .hue(mixer.points[edit?.cameraRawPointIndex ?? 0].hue))
                pointSlider("Saturation Shift", \.saturationShift, help: "Makes the picked color stronger or quieter.",
                           track: .saturation(mixer.points[edit?.cameraRawPointIndex ?? 0].hue))
                pointSlider("Luminance Shift", \.luminanceShift, help: "Makes the picked color lighter or darker.",
                           track: .luminance(mixer.points[edit?.cameraRawPointIndex ?? 0].hue))
                pointSlider("Uniformity", \.uniformity, help: "Brings the colors around the picked one together, as red cheeks and a pale neck. Light and shade stay. Pick evenly lit skin, not a shiny spot; on a layer, a mask keeps hair, lips and background out.",
                           range: 0...100)
                pointSlider("Hue Range", \.hueRange, help: "How far in hue the adjustment reaches.", range: 5...180, reset: 30)
                pointSlider("Saturation Range", \.saturationRange, help: "How far in saturation the adjustment reaches.", range: 0.05...1, decimals: 2, reset: 0.4)
                pointSlider("Luminance Range", \.luminanceRange, help: "How far in brightness the adjustment reaches.", range: 0.05...1, decimals: 2, reset: 0.4)
                Toggle("Visualize Range", isOn: Binding(get: { mixer.points[edit?.cameraRawPointIndex ?? 0].visualize },
                                                       set: { value in updatePoint { $0.visualize = value } }))
                    .help("Dims the picture outside this color's range. It is not kept when you press OK.")
                    .frame(minHeight: CameraRawControls.rowHeight)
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
                             range: ClosedRange<Double> = -100...100, decimals: Int = 0, reset: Double = 0, track: CameraRawSliderTrack = .plain) -> some View {
        let index = edit?.cameraRawPointIndex ?? 0
        return RawSliderRow(title: title, value: mixer.points[index][keyPath: key], range: range, decimals: decimals, track: track, defaultValue: reset,
                            help: help,
                            set: { value in updatePoint { $0[keyPath: key] = value } },
                            drag: { value in updatePoint { $0[keyPath: key] = value } },
                            reset: { updatePoint { $0[keyPath: key] = reset } }, target: [AnyHashable(key), index])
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

private extension View {
    /// The ring round the color being edited, clear of the color itself so that it shows on any.
    func chosenRing(_ chosen: Bool) -> some View {
        padding(3).overlay { Circle().strokeBorder(chosen ? CompositorAppearance.ink : .clear, lineWidth: 1.5) }.contentShape(Rectangle())
    }
}

struct CameraRawGradingControls: View {
    @Bindable var session: EditorSession
    private var grading: CameraRawGradingSettings { session.filterEdit?.panelGrading ?? CameraRawGradingSettings() }
    private var page: CameraRawGradePage { session.filterEdit?.cameraRawGradePage ?? .threeWay }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelTabs(selection: Binding(get: { page }, set: { session.filterEdit?.cameraRawGradePage = $0 }), options: CameraRawGradePage.allCases) { $0.title }
            .accessibilityElement(children: .contain).accessibilityLabel("Grading")
            .help("Three-Way shows shadows, midtones, and highlights. The other choices show one wheel.")
            if page == .threeWay {
                // As large as the panel has room for: the first and the last end where the rows do.
                HStack(spacing: 14) {
                    wheel("Shadows", \.shadows)
                    wheel("Midtones", \.midtones)
                    wheel("Highlights", \.highlights)
                }
                .padding(.vertical, 8)
            } else {
                wheel(LocalizedStringResource(String.LocalizationValue(page.rawValue)), pageKey).frame(width: 160)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
            }
            slider("Blending", grading.blending, 0...100, 50, "Controls how much the three tonal wheels overlap.") { value in
                update { $0.grading.blending = value }
            }
            slider("Balance", grading.balance, -100...100, 0, "Shifts the wheels toward shadows or highlights.") { value in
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
        let wheel = grading[keyPath: key]
        return VStack(spacing: 4) {
            Text(title).rowLabel().lineLimit(1).minimumScaleFactor(0.8).help("Drag inside the wheel. Angle sets hue, distance sets saturation.")
            GradeWheel(hue: wheel.hue, saturation: wheel.saturation,
                       set: { hue, saturation in update { $0.grading[keyPath: key].hue = hue; $0.grading[keyPath: key].saturation = saturation } },
                       reset: { update { $0.grading[keyPath: key].hue = 0; $0.grading[keyPath: key].saturation = 0 } })
                .aspectRatio(1, contentMode: .fit)
            Text("\(Int(wheel.hue.rounded()))°  \(Int(wheel.saturation.rounded()))")
                .font(PanelText.note.monospacedDigit()).foregroundStyle(wheel.saturation > 0 ? CompositorAppearance.rowText : CompositorAppearance.secondaryText)
                .help("Hue and saturation of this wheel.")
            CameraRawSlider(value: wheel.luminance, range: -100...100, track: .plain, label: "Luminance", help: "Brightness added by this wheel.", moved: wheel.luminance != 0,
                            onChange: { value in update { $0.grading[keyPath: key].luminance = value } },
                            onReset: { update { $0.grading[keyPath: key].luminance = 0 } })
        }
    }

    private func slider(_ title: LocalizedStringResource, _ value: Double, _ range: ClosedRange<Double>, _ reset: Double, _ help: LocalizedStringResource, set: @escaping (Double) -> Void) -> some View {
        RawSliderRow(title: title, value: value, range: range, defaultValue: reset, help: help, set: set, drag: set, reset: { set(reset) })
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
                // Muted, as Camera Raw's wheels are, fading to gray in the middle where there's no color.
                Circle().fill(AngularGradient(gradient: Gradient(colors: stride(from: 360.0, through: 0, by: -30).map {
                    Color(hue: $0.truncatingRemainder(dividingBy: 360) / 360, saturation: 0.5, brightness: 0.72)
                }), center: .center))
                Circle().fill(RadialGradient(colors: [Color(white: 0.48), Color(white: 0.48).opacity(0)], center: .center,
                                             startRadius: 0, endRadius: radius))
                Circle().stroke(CompositorAppearance.ink.opacity(0.35), lineWidth: 1)
                // A cross through the middle, where the wheel adds nothing.
                Path { path in
                    path.move(to: CGPoint(x: side / 2 - 5, y: side / 2)); path.addLine(to: CGPoint(x: side / 2 + 5, y: side / 2))
                    path.move(to: CGPoint(x: side / 2, y: side / 2 - 5)); path.addLine(to: CGPoint(x: side / 2, y: side / 2 + 5))
                }
                .stroke(.black.opacity(0.35), lineWidth: 1)
                Circle().fill(.white).frame(width: 10, height: 10)
                    .shadow(color: .black.opacity(0.5), radius: 1.5)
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
