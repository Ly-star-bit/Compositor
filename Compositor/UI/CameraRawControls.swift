import AppKit
import SwiftUI

/// Camera Raw Filter's adjustment column: the histogram, then Light, Color, Color Grading, Effects, Curve,
/// Color Mixer, Detail, Optics, Geometry, and Calibration.
struct CameraRawControls: View {
    @Bindable var session: EditorSession
    @State private var expanded: Set<Section> = [.light, .color, .colorGrading]
    @State private var optionMonitor: Any?
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }

    private var settings: FilterSettings { session.filterEdit?.settings ?? FilterSettings() }
    private var raw: CameraRawSettings { settings.cameraRaw }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            histogram
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Section.allCases) { section in
                        disclosure(section)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 20)
            }
            .padding(.trailing, -20)
            .frame(maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { installOptionMonitor() }
        .onDisappear { removeOptionMonitor() }
    }

    private var histogram: some View {
        let scope = session.filterEdit?.cameraRawScope
        let mode = session.filterEdit?.cameraRawScopeMode ?? .histogram
        return VStack(alignment: .leading, spacing: 4) {
            graph(scope, mode: mode)
                .frame(height: 110)
                .toneGraphWell(palette)
                .overlay(alignment: .top) {
                    HStack {
                        clipButton(shadows: true)
                        Spacer()
                        clipButton(shadows: false)
                    }
                    .padding(5)
                }
            .contextMenu {
                Button("Histogram") { session.filterEdit?.cameraRawScopeMode = .histogram }
                Button("Vectorscope") { session.filterEdit?.cameraRawScopeMode = .vectorscope }
            }
            .help(mode == .histogram
                  ? "Tones from black on the left to white on the right: blacks, shadows, midtones, highlights, whites. Control-click to show the vectorscope."
                  : "Hue around the wheel, saturation outward from the center. Control-click to show the histogram.")
            Text(readout)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .help("Red, green, and blue of the pixel under the pointer.")
        }
    }

    private var readout: String {
        guard let value = session.filterEdit?.cameraRawReadout else { return "R —   G —   B —" }
        return "R \(value.red)   G \(value.green)   B \(value.blue)"
    }

    private func clipButton(shadows: Bool) -> some View {
        let on = shadows ? session.filterEdit?.showsShadowClipping == true : session.filterEdit?.showsHighlightClipping == true
        return Button {
            if shadows { session.filterEdit?.showsShadowClipping.toggle() }
            else { session.filterEdit?.showsHighlightClipping.toggle() }
            if let edit = session.filterEdit { session.updateFilter(edit.settings, preview: edit.preview) }
        } label: {
            // A small key in its corner: lit in the color it paints the clipped pixels when on.
            let tint = shadows ? Color(red: 0.24, green: 0.48, blue: 1) : Color(red: 1, green: 0.28, blue: 0.26)
            Image(systemName: "triangle.fill")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(on ? Color.white : palette.ink.opacity(0.6))
                .frame(width: 18, height: 14)
                .background(on ? tint : palette.ink.opacity(0.1), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(shadows ? "Show clipped shadows in blue on the preview." : "Show clipped highlights in red on the preview.")
        .accessibilityLabel(shadows ? "Shadow Clipping Indicator" : "Highlight Clipping Indicator")
    }

    private func graph(_ scope: CameraRawScope?, mode: CameraRawScopeMode) -> some View {
        Canvas { context, size in
            switch mode {
            case .histogram:
                // Five zones, as Camera Raw's: blacks, shadows, exposure, highlights, whites.
                ToneGraph.grid(context, in: CGRect(origin: .zero, size: size), columns: 5, rows: 1, color: palette.grid)
                guard let scope else { return }
                let peak = scope.peak
                guard peak > 0 else { return }
                // Clear of the top edge and the clipping keys, peaks included.
                let plot = CGRect(x: 0, y: 8, width: size.width, height: size.height - 8)
                ToneGraph.rgbHistogram(context, red: ToneGraph.smoothed(scope.red), green: ToneGraph.smoothed(scope.green),
                                       blue: ToneGraph.smoothed(scope.blue), peak: peak, in: plot, light: palette.light)
            case .vectorscope:
                // The scope square in the middle of the strip, saturation 1 on its ring, each hue in its own color.
                let side = min(size.width, size.height) - 8
                let origin = CGPoint(x: (size.width - side) / 2, y: (size.height - side) / 2)
                let center = CGPoint(x: size.width / 2, y: size.height / 2), radius = side * 0.48
                var guides = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                guides.move(to: CGPoint(x: center.x - radius, y: center.y)); guides.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                guides.move(to: CGPoint(x: center.x, y: center.y - radius)); guides.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                context.stroke(guides, with: .color(palette.ink.opacity(0.14)), lineWidth: 1)
                for sixth in 0..<6 {
                    let angle = Double(sixth) / 6 * 2 * .pi
                    let mark = CGPoint(x: center.x + cos(angle) * radius, y: center.y - sin(angle) * radius)
                    context.fill(Path(ellipseIn: CGRect(x: mark.x - 2.5, y: mark.y - 2.5, width: 5, height: 5)),
                                 with: .color(Color(hue: Double(sixth) / 6, saturation: 0.85, brightness: palette.light ? 0.8 : 0.95)))
                }
                guard let scope else { return }
                let peak = scope.vectorscope.max() ?? 0
                guard peak > 0 else { return }
                let count = CameraRawScope.scopeSide
                let cell = side / CGFloat(count)
                for index in scope.vectorscope.indices where scope.vectorscope[index] > 0 {
                    let column = index % count
                    let row = index / count
                    let amount = min(1, scope.vectorscope[index] / peak)
                    let dx = (Double(column) + 0.5) / Double(count) - 0.5, dy = (Double(row) + 0.5) / Double(count) - 0.5
                    var hue = atan2(dy, dx) / (2 * .pi)
                    if hue < 0 { hue += 1 }
                    let saturation = min(1, hypot(dx, dy) / 0.48)
                    let color = Color(hue: hue, saturation: 0.2 + 0.7 * saturation, brightness: palette.light ? 0.7 : 1)
                    let rect = CGRect(x: origin.x + CGFloat(column) * cell, y: origin.y + side - CGFloat(row + 1) * cell,
                                      width: cell + 0.2, height: cell + 0.2)
                    context.fill(Path(rect), with: .color(color.opacity(0.3 + 0.7 * sqrt(amount))))
                }
            }
        }
        .accessibilityLabel(mode == .histogram ? "RGB histogram" : "Vectorscope")
    }

    @ViewBuilder private func disclosure(_ section: Section) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    if expanded.contains(section) { expanded.remove(section) } else { expanded.insert(section) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded.contains(section) ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .frame(width: 12)
                        Text(section.title).font(.headline)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(section.title)
                Spacer(minLength: 0)
                if section == .light, raw.adjustsLight {
                    eye(shown: session.filterEdit?.showsCameraRawLight ?? true, name: "Light", group: .light)
                    resetButton(section.group)
                }
                if section == .color, raw.adjustsColor {
                    eye(shown: session.filterEdit?.showsCameraRawColor ?? true, name: "Color", group: .color)
                    resetButton(section.group)
                }
                if section == .effects, raw.adjustsEffects {
                    eye(shown: session.filterEdit?.showsCameraRawEffects ?? true, name: "Effects", group: .effects)
                    resetButton(section.group)
                }
                if section == .curve, raw.adjustsCurve {
                    eye(shown: session.filterEdit?.showsCameraRawCurve ?? true, name: "Curve", group: .curve)
                    resetButton(section.group)
                }
                if section == .colorMixer, raw.adjustsMixer {
                    eye(shown: session.filterEdit?.showsCameraRawMixer ?? true, name: "Color Mixer", group: .mixer)
                    resetButton(section.group)
                }
                if section == .colorGrading, raw.adjustsGrading {
                    eye(shown: session.filterEdit?.showsCameraRawGrading ?? true, name: "Color Grading", group: .grading)
                    resetButton(section.group)
                }
                if section == .detail, raw.adjustsDetail {
                    eye(shown: session.filterEdit?.showsCameraRawDetail ?? true, name: "Detail", group: .detail)
                    resetButton(section.group)
                }
                if section == .optics, raw.adjustsOptics {
                    eye(shown: session.filterEdit?.showsCameraRawOptics ?? true, name: "Optics", group: .optics)
                    resetButton(section.group)
                }
                if section == .geometry, raw.adjustsGeometry {
                    eye(shown: session.filterEdit?.showsCameraRawGeometry ?? true, name: "Geometry", group: .geometry)
                    resetButton(section.group)
                }
                if section == .calibration, raw.adjustsCalibration {
                    eye(shown: session.filterEdit?.showsCameraRawCalibration ?? true, name: "Calibration", group: .calibration)
                    resetButton(section.group)
                }
            }
            if expanded.contains(section) {
                switch section {
                case .light: lightControls.padding(.leading, 18)
                case .color: colorControls.padding(.leading, 18)
                case .effects: effectsControls.padding(.leading, 18)
                case .curve: CameraRawCurveControls(session: session).padding(.leading, 18)
                case .colorMixer: CameraRawMixerControls(session: session).padding(.leading, 18)
                case .colorGrading: CameraRawGradingControls(session: session).padding(.leading, 18)
                case .detail: CameraRawDetailControls(session: session).padding(.leading, 18)
                case .optics: CameraRawOpticsControls(session: session).padding(.leading, 18)
                case .geometry: CameraRawGeometryControls(session: session).padding(.leading, 18)
                case .calibration: CameraRawCalibrationControls(session: session).padding(.leading, 18)
                }
            }
        }
    }

    private var lightControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            slider("Exposure", \.exposure, range: CameraRawSettings.exposureRange, decimals: 2, clipping: .highlights,
                   help: "Brightens or darkens the whole picture, in stops of light. Hold Option to see clipped highlights.")
            slider("Contrast", \.contrast, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   help: "Makes light and dark tones more or less different, mostly around the middle.")
            slider("Highlights", \.highlights, range: CameraRawSettings.toneRange, decimals: 0, clipping: .highlights,
                   help: "Adjusts the bright parts of the picture. Hold Option to see clipped highlights.")
            slider("Shadows", \.shadows, range: CameraRawSettings.toneRange, decimals: 0, clipping: .shadows,
                   help: "Adjusts the dark parts of the picture. Hold Option to see clipped shadows.")
            slider("Whites", \.whites, range: CameraRawSettings.toneRange, decimals: 0, clipping: .highlights,
                   help: "Sets the brightest point. Hold Option to see clipped highlights.")
            slider("Blacks", \.blacks, range: CameraRawSettings.toneRange, decimals: 0, clipping: .shadows,
                   help: "Sets the darkest point. Hold Option to see clipped shadows.")
        }
    }

    private var colorControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("White Balance").frame(minWidth: Self.labelWidth, alignment: .leading)
                    .help("Auto balances the average color. Custom follows Temperature and Tint.")
                Picker("White Balance", selection: Binding(get: { raw.whiteBalance }, set: setWhiteBalance)) {
                    ForEach(CameraRawWhiteBalance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .help("Auto balances the average color. Custom follows Temperature and Tint.")
                Button {
                    session.filterEdit?.samplesWhiteBalance.toggle()
                    session.brushRevision += 1
                } label: {
                    Image(systemName: "eyedropper")
                }
                .buttonStyle(.borderless)
                .tint(session.filterEdit?.samplesWhiteBalance == true ? Color.accentColor : Color.secondary)
                .help("Click a pixel that should be neutral.")
                .accessibilityLabel("White Balance Selector")
            }
            if session.filterEdit?.samplesWhiteBalance == true {
                Text("Click the original layer. Click the eyedropper again to stop.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            slider("Temperature", \.temperature, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   track: .temperature, help: "Shifts the picture from blue to yellow.")
            slider("Tint", \.tint, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   track: .tint, help: "Shifts the picture from green to mauve.")
            slider("Vibrance", \.vibrance, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   track: .chroma, help: "Strengthens quiet colors more than colors that are already strong, and protects skin tones.")
            slider("Saturation", \.saturation, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   track: .chroma, help: "Strengthens or weakens every color by the same amount.")
        }
    }

    private var effectsControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            slider("Texture", \.texture, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   help: "Adds or softens small detail.")
            slider("Clarity", \.clarity, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   help: "Adds or softens contrast along broader shapes.")
            slider("Dehaze", \.dehaze, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   help: "Clears haze when raised, and adds haze when lowered.")
            Text("Glow").font(.subheadline)
            slider("Glow", \.glow, range: CameraRawSettings.unitRange, decimals: 0, clipping: nil,
                   help: "Spreads a glow from the bright areas.")
            Picker("Style", selection: Binding(get: { raw.glowStyle }, set: { style in update { $0.cameraRaw.glowStyle = style } })) {
                ForEach(CameraRawGlowStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Diffusion is soft and wide, Bloom is tighter, and Halation is a red fringe.")
            VStack(alignment: .leading, spacing: 8) {
                slider("Range", \.glowRange, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                       help: "Chooses how bright an area must be to glow. Has no effect until Glow is raised.")
                slider("Spread", \.glowSpread, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                       help: "Sets how far the glow reaches. Has no effect until Glow is raised.")
                slider("Warmth", \.glowWarmth, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                       help: "Shifts the glow from cool to warm. Halation stays red. Has no effect until Glow is raised.")
            }
            .padding(.leading, 16)
            Text("Vignette").font(.subheadline)
            slider("Amount", \.vignetteAmount, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                   help: "Darkens or lightens the edges. The center does not change.")
            Picker("Style", selection: Binding(get: { raw.vignetteStyle }, set: { style in update { $0.cameraRaw.vignetteStyle = style } })) {
                ForEach(CameraRawVignetteStyle.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Highlight Priority protects bright edges. Color Priority also reduces color. Paint Overlay covers the edges evenly.")
            VStack(alignment: .leading, spacing: 8) {
                slider("Midpoint", \.vignetteMidpoint, range: CameraRawSettings.unitRange, decimals: 0, clipping: nil,
                       reset: 50, help: "Sets where the vignette begins, from the center outward.")
                slider("Roundness", \.vignetteRoundness, range: CameraRawSettings.toneRange, decimals: 0, clipping: nil,
                       help: "Makes the vignette rounder or more square.")
                slider("Feather", \.vignetteFeather, range: CameraRawSettings.unitRange, decimals: 0, clipping: nil,
                       reset: 50, help: "Softens the edge of the vignette.")
                slider("Highlights", \.vignetteHighlights, range: CameraRawSettings.unitRange, decimals: 0, clipping: nil,
                       help: "Protects bright pixels while a dark vignette is applied. Used by Highlight Priority.")
            }
            .padding(.leading, 16)
            Text("Grain").font(.subheadline)
            slider("Amount", \.grainAmount, range: CameraRawSettings.unitRange, decimals: 0, clipping: nil,
                   help: "Adds film grain, strongest in the middle tones.")
            slider("Size", \.grainSize, range: CameraRawSettings.unitRange, decimals: 0, clipping: nil,
                   reset: 25, help: "Makes the grain coarser or finer.")
            slider("Roughness", \.grainRoughness, range: CameraRawSettings.unitRange, decimals: 0, clipping: nil,
                   reset: 50, help: "Makes the grain smoother or more uneven.")
        }
    }

    private func eye(shown: Bool, name: LocalizedStringResource, group: PanelEye) -> some View {
        let name = String(localized: name)
        return Button {
            switch group {
            case .light: session.filterEdit?.showsCameraRawLight.toggle()
            case .color: session.filterEdit?.showsCameraRawColor.toggle()
            case .effects: session.filterEdit?.showsCameraRawEffects.toggle()
            case .curve: session.filterEdit?.showsCameraRawCurve.toggle()
            case .mixer: session.filterEdit?.showsCameraRawMixer.toggle()
            case .grading: session.filterEdit?.showsCameraRawGrading.toggle()
            case .detail: session.filterEdit?.showsCameraRawDetail.toggle()
            case .optics: session.filterEdit?.showsCameraRawOptics.toggle()
            case .geometry: session.filterEdit?.showsCameraRawGeometry.toggle()
            case .calibration: session.filterEdit?.showsCameraRawCalibration.toggle()
            }
            if let edit = session.filterEdit { session.updateFilter(edit.settings, preview: edit.preview) }
        } label: {
            Image(systemName: shown ? "eye" : "eye.slash")
        }
        .buttonStyle(.borderless)
        .help(shown ? "Hide \(name) in the preview" : "Show \(name) in the preview")
        .accessibilityLabel(shown ? "Hide \(name)" : "Show \(name)")
    }

    /// Puts an adjusted section back to its defaults.
    private func resetButton(_ group: CameraRawGroup) -> some View {
        Button { session.resetCameraRaw(group) } label: {
            Image(systemName: "arrow.counterclockwise")
        }
        .buttonStyle(.borderless)
        .disabled(session.filterEdit?.committing == true)
        .help("Reset \(group.title) to its defaults")
        .accessibilityLabel("Reset \(group.title)")
    }

    private func slider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawSettings, Double>, range: ClosedRange<Double>,
                        decimals: Int, clipping: CameraRawClipping?, track: CameraRawSliderTrack = .plain,
                        reset resetValue: Double = 0, help: LocalizedStringResource) -> some View {
        let step = pow(10, Double(decimals))
        return HStack(spacing: 10) {
            Text(title)
                .frame(minWidth: Self.labelWidth, alignment: .leading)
                .help(help)
                .onTapGesture(count: 2) { reset(key, to: resetValue) }
                .scrubbable(sensitivity: 1 / step,
                            value: Binding(get: { raw[keyPath: key] }, set: { assign(key, $0, clipping: nil) }),
                            range: range)
            CameraRawSlider(value: raw[keyPath: key], range: range, track: track, help: help,
                            onChange: { rawValue in assign(key, (rawValue * step).rounded() / step, clipping: clipping) },
                            onReset: { reset(key, to: resetValue) })
            TextField(title, value: Binding(get: { raw[keyPath: key] }, set: { assign(key, $0, clipping: nil) }),
                      format: .number.precision(.fractionLength(0...decimals)))
                .frame(width: 56).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
                .help(help)
                .arrowSteps(ArrowStep.step(in: range), value: { raw[keyPath: key] }, change: { stepped in
                    assign(key, min(range.upperBound, max(range.lowerBound, (stepped * step).rounded() / step)), clipping: nil)
                })
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func setWhiteBalance(_ mode: CameraRawWhiteBalance) {
        if mode == .auto {
            Task { await session.applyCameraRawAutoWhiteBalance() }
            return
        }
        update { settings in
            settings.cameraRaw.whiteBalance = mode
        }
    }

    private func assign(_ key: WritableKeyPath<CameraRawSettings, Double>, _ newValue: Double, clipping: CameraRawClipping?) {
        let showClipping = clipping != nil && NSEvent.modifierFlags.contains(.option)
        session.filterEdit?.cameraRawClipping = showClipping ? clipping : nil
        update { settings in
            settings.cameraRaw[keyPath: key] = newValue
            if key == \.temperature || key == \.tint { settings.cameraRaw.whiteBalance = .custom }
        }
    }

    private func reset(_ key: WritableKeyPath<CameraRawSettings, Double>, to resetValue: Double) {
        session.filterEdit?.cameraRawClipping = nil
        assign(key, resetValue, clipping: nil)
    }

    private enum PanelEye { case light, color, effects, curve, mixer, grading, detail, optics, geometry, calibration }

    private func update(_ change: (inout FilterSettings) -> Void) {
        var value = settings
        change(&value)
        session.updateFilter(value, preview: session.filterEdit?.preview ?? true)
    }

    private func installOptionMonitor() {
        removeOptionMonitor()
        optionMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            if !event.modifierFlags.contains(.option) {
                let edit = session.filterEdit
                if edit?.cameraRawClipping != nil || edit?.cameraRawSharpenMask == true {
                    edit?.cameraRawClipping = nil
                    edit?.cameraRawSharpenMask = false
                    if let edit { session.updateFilter(edit.settings, preview: edit.preview) }
                }
            }
            return event
        }
    }

    private func removeOptionMonitor() {
        if let optionMonitor { NSEvent.removeMonitor(optionMonitor) }
        optionMonitor = nil
    }

    static let labelWidth: CGFloat = 96

    private enum Section: String, CaseIterable, Identifiable {
        case light = "Light"
        case color = "Color"
        case colorGrading = "Color Grading"
        case effects = "Effects"
        case curve = "Curve"
        case colorMixer = "Color Mixer"
        case detail = "Detail"
        case optics = "Optics"
        case geometry = "Geometry"
        case calibration = "Calibration"
        var id: String { rawValue }
        var title: String { rawValue.localized }
        var group: CameraRawGroup {
            switch self {
            case .light: return .light
            case .color: return .color
            case .colorGrading: return .grading
            case .effects: return .effects
            case .curve: return .curve
            case .colorMixer: return .mixer
            case .detail: return .detail
            case .optics: return .optics
            case .geometry: return .geometry
            case .calibration: return .calibration
            }
        }
    }
}
