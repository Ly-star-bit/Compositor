import SwiftUI

/// Reads and writes the open edit's settings, so sampling from the canvas and the panel's
/// own controls always agree.
struct HueSaturationSheet: View {
    @Bindable var session: EditorSession

    private var edit: HueSaturationEdit? { session.hueSaturation }
    private var current: HueSaturationSettings { edit?.settings ?? HueSaturationSettings() }
    private var hueRange: ClosedRange<Double> { current.colorize ? 0...360 : -180...180 }
    private var saturationRange: ClosedRange<Double> { current.colorize ? 0...100 : -100...100 }
    private var showsSpectrum: Bool { current.range != .master && !current.colorize }
    /// What a double-click puts a slider back to: Photoshop's colorize start, or no change.
    private var resetValues: HueSaturationSettings { current.colorize ? .colorizeStart : HueSaturationSettings() }
    /// The middle of the selected color range; Master centers on red.
    private var rangeHue: Double { Double(max(0, ColorRange.colorRanges.firstIndex(of: current.range) ?? 0)) * 60 }
    /// Colorizing picks an absolute hue, red to red; otherwise the track shows the shift around the range's color.
    private var hueTrack: CameraRawSliderTrack { .spectrum(current.colorize ? 180 : rangeHue) }
    private var saturationTrack: CameraRawSliderTrack {
        if current.colorize { return .saturation(current.hue) }
        return current.range == .master ? .chroma : .saturation(rangeHue)
    }

    private var settings: Binding<HueSaturationSettings> {
        Binding(get: { current },
                set: { session.updateHueSaturation($0, preview: session.hueSaturation?.preview ?? true) })
    }
    private var preview: Binding<Bool> {
        Binding(get: { session.hueSaturation?.preview ?? true },
                set: { session.updateHueSaturation(current, preview: $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The range and the tools that pick it from the picture, Reset across from them.
            HStack(spacing: 10) {
                Picker("Range", selection: settings.range) {
                    ForEach(ColorRange.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize().disabled(current.colorize)
                samplingControls
                Spacer()
                Button("Reset") { settings.wrappedValue = current.colorize ? .colorizeStart : HueSaturationSettings() }
            }
            slider("Hue", value: settings.hue, range: hueRange, unit: "°", track: hueTrack, reset: resetValues.hue)
            slider("Saturation", value: settings.saturation, range: saturationRange, unit: "", track: saturationTrack,
                   reset: resetValues.saturation)
            slider("Lightness", value: settings.lightness, range: -100...100, unit: "",
                   track: .opposing(.black, .white), reset: resetValues.lightness)
            if showsSpectrum {
                SpectrumEditor(settings: settings)
                Toggle("Apply outside this range instead", isOn: settings.invertRange)
            }
            Toggle("Colorize", isOn: Binding(get: { current.colorize }, set: { colorize in
                // Photoshop starts colorizing at hue 0, saturation 25.
                settings.wrappedValue = colorize ? .colorizeStart : HueSaturationSettings()
            }))
            if session.adjustmentOriginal == nil && session.selection != nil {
                Text("Limited to the selection").noteStyle()
            }
            PanelFooter {
                // Not for an adjustment layer: its eye in the layers panel shows the picture without it.
                if session.adjustmentOriginal == nil { Toggle("Preview", isOn: preview) }
            } buttons: {
                Button { session.cancelHueSaturation() } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button { Task { await session.commitHueSaturation() } } label: { Text("OK").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 460).fixedSize()
    }

    /// The targeted tool drags on the image; eyedroppers set the selected range from it.
    private var samplingControls: some View {
        HStack(spacing: 6) {
            if !current.colorize {
                Button {
                    session.hueSampleMode = nil
                    session.hueTargeting.toggle()
                } label: {
                    Image(systemName: "hand.point.up.left").frame(width: 28, height: 24)
                }
                .buttonStyle(.plain)
                .background(session.hueTargeting ? Color.accentColor.opacity(0.25) : CompositorAppearance.ink.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
                .help("Targeted adjustment: drag on the image to change that color's saturation, or its hue with Command held")
                .accessibilityLabel("Targeted adjustment")
            }
            // Only shown once they do something: a color range is selected, and not Colorize.
            if showsSpectrum {
                Divider().frame(height: 16)
                ForEach(HueSampleMode.allCases, id: \.self) { mode in
                    Button {
                        session.hueTargeting = false
                        session.hueSampleMode = session.hueSampleMode == mode ? nil : mode
                    } label: {
                        eyedropper(mode)
                    }
                    .buttonStyle(.plain)
                    .background(session.hueSampleMode == mode ? Color.accentColor.opacity(0.25) : CompositorAppearance.ink.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
                    .help(mode.help)
                    .accessibilityLabel(mode.label)
                }
            }
        }
    }

    /// The eyedropper, with a plus or minus badge for Add and Remove.
    private func eyedropper(_ mode: HueSampleMode) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(systemName: mode.symbol)
            if let badge = mode.badge {
                Image(systemName: badge)
                    .font(.system(size: 8, weight: .semibold))
                    .offset(x: 3, y: 1)
            }
        }
        .frame(width: 28, height: 24)
    }

    /// A colored slider plus an exact field. A double-click on the title or knob resets that one value.
    private func slider(_ title: LocalizedStringResource, value: Binding<Double>, range: ClosedRange<Double>, unit: String,
                        track: CameraRawSliderTrack, reset: Double) -> some View {
        HStack(spacing: 10) {
            Text(title).rowLabel(.body).frame(width: 76, alignment: .leading)
                .onTapGesture(count: 2) { value.wrappedValue = reset }
                .scrubbable(sensitivity: 1, value: value, range: range)
            CameraRawSlider(value: value.wrappedValue, range: range, track: track, help: "\(String(localized: title)). Double-click to reset.",
                            onChange: { value.wrappedValue = $0.rounded() }, onReset: { value.wrappedValue = reset })
            TextField(title, value: value, format: .number.precision(.fractionLength(0)))
                .frame(width: CompositorFieldStyle.sliderWidth).textFieldStyle(.compositor).multilineTextAlignment(.trailing)
                .arrowSteps(value: { value.wrappedValue },
                            change: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0.rounded())) })
                // A field's own submit swallows Return, so it confirms the window itself, as OK does.
                .onSubmit {
                    value.wrappedValue = min(range.upperBound, max(range.lowerBound, value.wrappedValue))
                    Task { await session.commitHueSaturation() }
                }
                .unitSuffix(unit)
        }
    }
}

/// Photoshop's two spectrum bars: the hues as they are, the handles for the selected
/// range's band, and the hues as the adjustment leaves them.
struct SpectrumEditor: View {
    @Binding var settings: HueSaturationSettings
    @State private var dragging: Int?
    private let slices = 72

    var body: some View {
        VStack(spacing: 5) {
            spectrum(after: false)
            handles
            spectrum(after: true)
            Text(settings.band.handles.map { "\(Int($0.rounded()))°" }.joined(separator: "   "))
                .font(PanelText.note.monospacedDigit()).foregroundStyle(CompositorAppearance.secondaryText)
        }
    }

    private func spectrum(after: Bool) -> some View {
        Canvas { context, size in
            let width = size.width / CGFloat(slices)
            for slice in 0..<slices {
                let hue = Double(slice) / Double(slices) * 360
                let shown = after ? HueSaturationFilter.shiftedHue(hue, settings: settings) : hue
                context.fill(Path(CGRect(x: CGFloat(slice) * width, y: 0, width: width + 0.5, height: size.height)),
                             with: .color(Color(hue: shown / 360, saturation: 1, brightness: 1)))
            }
        }
        .frame(height: 16)
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    /// Outer marks are the falloff shoulders; inner bars are the full-strength range.
    private var handles: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            Canvas { context, size in
                for (index, degrees) in settings.band.handles.enumerated() {
                    let x = CGFloat(degrees / 360) * width
                    let isInner = index == 1 || index == 2
                    let rect = isInner ? CGRect(x: x - 1, y: 0, width: 2, height: size.height)
                                       : CGRect(x: x - 3.5, y: size.height / 2 - 2.5, width: 7, height: 5)
                    context.fill(Path(rect), with: .color(.primary))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard width > 0 else { return }
                    let degrees = Double(min(max(0, value.location.x), width) / width) * 360
                    let index = dragging ?? nearestHandle(to: degrees)
                    dragging = index
                    settings.band.setHandle(index, to: degrees)
                }
                .onEnded { _ in dragging = nil })
        }
        .frame(height: 12)
    }

    private func nearestHandle(to degrees: Double) -> Int {
        let distances = settings.band.handles.map { handle -> Double in
            let gap = abs(handle - degrees).truncatingRemainder(dividingBy: 360)
            return min(gap, 360 - gap)
        }
        return distances.firstIndex(of: distances.min() ?? 0) ?? 0
    }
}
