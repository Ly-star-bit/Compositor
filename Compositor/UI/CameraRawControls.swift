import AppKit
import SwiftUI

/// Draws `content` on its own, so that what it alone reads doesn't have the view around it made again.
struct OnItsOwn<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

/// Camera Raw Filter's adjustment column: the histogram, then Light, Color, Color Grading, Effects, Curve,
/// Color Mixer, Detail, Optics, Geometry, and Calibration.
struct CameraRawControls: View {
    @Bindable var session: EditorSession
    @State private var expanded: Set<Section> = [.light, .color, .colorGrading]
    @State private var optionMonitor: Any?
    /// The scope at the top as it was last left.
    @AppStorage("cameraRaw.scope") private var storedMode = CameraRawScopeMode.histogram.rawValue
    @AppStorage("cameraRaw.scopeRegion") private var storedRegion = ScopeRegion.whole.rawValue
    @AppStorage("cameraRaw.scopeZoom") private var storedZoom = 1
    @AppStorage(ScopeGraph.skinLineKey) private var showsSkinLine = true
    @Environment(\.colorScheme) private var colorScheme
    private var palette: ToneGraph.Palette { ToneGraph.Palette(light: colorScheme == .light) }

    private var settings: FilterSettings { session.filterEdit?.settings ?? FilterSettings() }
    private var raw: CameraRawSettings { settings.cameraRaw }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // The histogram changes with every preview: nothing else in the panel need be made again for it.
            OnItsOwn { histogram }
            CameraRawCompareBar(session: session)
            CameraRawPresetBar(session: session)
            CameraRawLayerBar(session: session)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    CameraRawMaskSection(session: session)
                    // A layer has no pixels of its own for Geometry to move.
                    ForEach(Section.allCases.filter { $0 != .geometry || !session.editsCameraRawLayer }) { section in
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
        let edit = session.filterEdit, mode = edit?.cameraRawScopeMode ?? .histogram, zoom = edit?.cameraRawScopeZoom ?? 1
        return VStack(alignment: .leading, spacing: 4) {
            header(mode)
            ScopeGraph(mode: mode, scope: edit?.cameraRawScope, showsSkinLine: showsSkinLine)
                .frame(height: mode.height)
                .toneGraphWell(palette)
                .overlay { CameraRawToneCursor(session: session, mode: mode, zoom: zoom) }
                .overlay(alignment: .topTrailing) {
                    if mode == .vectorscope { ScopeZoomButton(zoom: zoom) { storedZoom = $0; session.setCameraRawScopeZoom($0) } }
                }
                .contextMenu { scopeChoices(mode) }
                .help(mode.help + " " + String(localized: "Control-click to show another scope."))
            // The clipping keys sit at the ends of the readout's row, where they cover no part of the plot.
            HStack(spacing: 8) {
                clipButton(shadows: true)
                Spacer(minLength: 0)
                CameraRawReadout(session: session)
                Spacer(minLength: 0)
                clipButton(shadows: false)
            }
            if edit?.cameraRawScopeRegion == .skin, let message = edit?.scopeSkinMessage {
                Text("\(message) The whole picture is counted.").font(.caption).foregroundStyle(.secondary)
            }
        }
        // As it was left in the last photo's panel.
        .onChange(of: edit.map(ObjectIdentifier.init), initial: true) { _, _ in
            session.setCameraRawScope(CameraRawScopeMode(rawValue: storedMode) ?? .histogram)
            session.setCameraRawScopeZoom([1, 2, 4].contains(storedZoom) ? storedZoom : 1)
            session.setCameraRawScopeRegion(ScopeRegion(rawValue: storedRegion) ?? .whole)
        }
    }

    /// The scopes to choose from, the one shown ticked.
    @ViewBuilder private func scopeChoices(_ mode: CameraRawScopeMode) -> some View {
        ForEach(CameraRawScopeMode.allCases, id: \.self) { other in
            Toggle(other.title, isOn: Binding(get: { mode == other }, set: { _ in
                storedMode = other.rawValue
                session.setCameraRawScope(other)
            }))
        }
        if mode == .vectorscope {
            Divider()
            Toggle("Skin Line", isOn: $showsSkinLine)
        }
    }

    /// The scope's name with the menu that switches it, as Capture One heads its histogram, and what it is kept to.
    private func header(_ mode: CameraRawScopeMode) -> some View {
        HStack(spacing: 8) {
            Menu { scopeChoices(mode) } label: { Text(mode.title).font(.system(size: 13, weight: .semibold)) }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Choose what the graph shows: the histogram, the waveform, the RGB parade or the vectorscope.")
                .accessibilityLabel("Scope")
                .accessibilityValue(mode.title)
            CameraRawScopeRegionMenu(session: session) { storedRegion = $0.rawValue }
            Spacer(minLength: 0)
            Button("Last Applied") { session.applyLastCameraRaw() }
                .controlSize(.small)
                .disabled(session.lastCameraRaw == nil)
                .help(session.lastCameraRaw == nil
                      ? "Nothing to put on yet: no Camera Raw settings but Skin Tone have been applied in this document since Compositor was opened."
                      : "Put on what was last applied in this document. If the picture already has it, it goes on again on top.")
            Button("Previous Settings") { session.applyPreviousCameraRaw() }
                .controlSize(.small)
                .disabled(session.previousCameraRaw == nil)
                .help(session.previousCameraRaw == nil
                      ? "Nothing to put on yet: no Camera Raw settings but Skin Tone have been applied to another photo since Compositor was opened."
                      : "Put on what was last applied to another photo, except its crop, geometry and Skin Tone")
            Menu {
                Button("Reset All") { session.resetCameraRaw() }.disabled(raw == CameraRawSettings())
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Putting every section back to its defaults.")
            .accessibilityLabel("Camera Raw options")
        }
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

    /// A section as Camera Raw draws its panels: a header band with the name, its eye and reset at the right, and what's
    /// in it under the band while it's open, a hairline closing it off from the next.
    @ViewBuilder private func disclosure(_ section: Section) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if expanded.contains(section) { expanded.remove(section) } else { expanded.insert(section) }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(expanded.contains(section) ? 90 : 0))
                            .foregroundStyle(.secondary)
                            .frame(width: 10)
                        Text(section.title).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(section.title)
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
            .padding(.horizontal, 8).frame(height: 30)
            .background(CompositorAppearance.ink.opacity(expanded.contains(section) ? 0.06 : 0.035),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            if expanded.contains(section) {
                Group {
                    switch section {
                    case .light: lightControls
                    case .color: colorControls
                    case .effects: effectsControls
                    case .curve: CameraRawCurveControls(session: session)
                    case .colorMixer: CameraRawMixerControls(session: session)
                    case .colorGrading: CameraRawGradingControls(session: session)
                    case .detail: CameraRawDetailControls(session: session)
                    case .optics: CameraRawOpticsControls(session: session)
                    case .geometry: CameraRawGeometryControls(session: session)
                    case .calibration: CameraRawCalibrationControls(session: session)
                    }
                }
                .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 14)
            }
        }
    }

    private var lightControls: some View {
        VStack(alignment: .leading, spacing: 10) {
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("White Balance").foregroundStyle(.secondary).frame(minWidth: Self.labelWidth, alignment: .leading)
                    .help("Auto goes by what is likely gray or white in the picture, and keeps faces a natural color. Where it can’t tell, it changes little. Custom follows Temperature and Tint.")
                Picker("White Balance", selection: Binding(get: { raw.whiteBalance }, set: setWhiteBalance)) {
                    ForEach(CameraRawWhiteBalance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .help("Auto goes by what is likely gray or white in the picture, and keeps faces a natural color. Where it can’t tell, it changes little. Custom follows Temperature and Tint.")
                Button {
                    session.filterEdit?.samplesWhiteBalance.toggle()
                    session.brushRevision += 1
                } label: {
                    Image(systemName: "eyedropper")
                }
                .buttonStyle(.borderless)
                .tint(session.filterEdit?.samplesWhiteBalance == true ? Color.accentColor : Color.secondary)
                .help("Click something that should be gray or white, and isn’t blown out. The color is averaged over a small patch.")
                .accessibilityLabel("White Balance Selector")
            }
            if session.filterEdit?.samplesWhiteBalance == true {
                Text(session.filterEdit?.whiteBalanceMissed == true
                     ? "That spot is clear, blown out or nearly black, so there’s no color to go by. Click another one."
                     : "Click the original layer. Click the eyedropper again to stop.")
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
            CameraRawSkinToneRow(session: session)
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
            Text("Vignetting").font(.subheadline)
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
        .help(shown ? "Hide \(name). While it’s hidden, OK leaves it out." : "Show \(name). While it’s hidden, OK leaves it out.")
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
        return RawSliderRow(title: title, value: raw[keyPath: key], range: range, decimals: decimals, track: track,
                            defaultValue: resetValue, help: help,
                            set: { assign(key, $0, clipping: nil) },
                            drag: { assign(key, ($0 * step).rounded() / step, clipping: clipping) },
                            reset: { reset(key, to: resetValue) }, target: key)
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

/// R, G and B of the pixel under the pointer, each in a column of its own so the row keeps its shape as the digits
/// change. It reads the readout in its own body: the pointer moving over the canvas redraws this row alone, not the
/// histogram above it.
private struct CameraRawReadout: View {
    let session: EditorSession

    var body: some View {
        let value = session.filterEdit?.cameraRawReadout
        HStack(spacing: 10) {
            column("R", value?.red)
            column("G", value?.green)
            column("B", value?.blue)
        }
        .help("Red, green, and blue of the pixel under the pointer.")
    }

    private func column(_ name: String, _ value: Int?) -> some View {
        Text(value.map { "\(name) \($0)" } ?? "\(name) —")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 46, alignment: .leading)
    }
}

/// Where the color under the pointer sits in the scope, as Capture One marks it in its histogram. It reads the readout in its
/// own body, like the readout row, so moving the pointer redraws the mark alone.
private struct CameraRawToneCursor: View {
    let session: EditorSession
    let mode: CameraRawScopeMode
    let zoom: Int

    var body: some View {
        if let value = session.filterEdit?.cameraRawReadout {
            let hasColumns = mode == .waveform || mode == .parade
            ScopeMarks(mode: mode, mark: ScopeMark(red: value.red, green: value.green, blue: value.blue,
                                                   column: hasColumns ? session.filterEdit?.cameraRawReadoutColumn : nil), zoom: zoom)
        }
    }
}

/// What of the photo the scope counts. By itself, as it reads the layers for what there is.
private struct CameraRawScopeRegionMenu: View {
    let session: EditorSession
    let remember: (ScopeRegion) -> Void

    var body: some View {
        let edit = session.filterEdit, region = edit?.cameraRawScopeRegion ?? .whole, isKept = region != .whole && session.hasCameraRawScopeRegion(region)
        HStack(spacing: 4) {
            ScopeRegionMenu(region: isKept ? region : .whole, isFinding: edit?.findsScopeSkin == true, isCompact: true, has: { session.hasCameraRawScopeRegion($0) }) {
                remember($0)
                session.setCameraRawScopeRegion($0)
            }
            if region == .skin, edit?.findsScopeSkin == true { ProgressView().controlSize(.mini) }
        }
        .onChange(of: session.cameraRawScopeMask) { _, _ in session.recountCameraRawScope() }
    }
}
