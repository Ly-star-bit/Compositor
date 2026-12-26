import AppKit
import SwiftUI

struct CameraRawDetailControls: View {
    @Bindable var session: EditorSession
    private var settings: FilterSettings { session.filterEdit?.settings ?? FilterSettings() }
    private var detail: CameraRawDetailSettings { session.filterEdit?.panelDetail ?? CameraRawDetailSettings() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sharpening").font(.subheadline)
            sharpenSlider("Amount", \.sharpenAmount, range: CameraRawDetailSettings.sharpenAmountRange, decimals: 0, reset: 0,
                          help: "Controls how strong the sharpening is.")
            sharpenSlider("Radius", \.sharpenRadius, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 10,
                          help: "How far from each edge the sharpening reaches, in pixels.")
            sharpenSlider("Detail", \.sharpenDetail, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 25,
                          help: "Emphasizes fine texture over broader edges.")
            sharpenSlider("Masking", \.sharpenMasking, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                          maskingPreview: true, help: "Limits sharpening to stronger edges. Hold Option to see the mask.")
            Text("Noise Reduction").font(.subheadline)
            slider("Luminance", \.noiseLuminance, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                   help: "Smooths grain and noise in brightness.")
            Group {
                slider("Luminance Detail", \.noiseLuminanceDetail, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 50,
                       help: "Preserves fine texture while luminance noise is reduced.")
                slider("Luminance Contrast", \.noiseLuminanceContrast, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                       help: "Keeps local contrast after luminance smoothing.")
            }
            .opacity(detail.noiseLuminance > 0 ? 1 : 0.45)
            .disabled(detail.noiseLuminance <= 0)
            slider("Color", \.noiseColor, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 0,
                   help: "Smooths colored speckles.")
            Group {
                slider("Color Detail", \.noiseColorDetail, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 50,
                       help: "Preserves colored edges while color noise is reduced.")
                slider("Color Smoothness", \.noiseColorSmoothness, range: CameraRawDetailSettings.unitRange, decimals: 0, reset: 50,
                       help: "Makes the color smoothing softer or tighter.")
            }
            .opacity(detail.noiseColor > 0 ? 1 : 0.45)
            .disabled(detail.noiseColor <= 0)
        }
    }

    private func sharpenSlider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawDetailSettings, Double>, range: ClosedRange<Double>,
                               decimals: Int, reset: Double, maskingPreview: Bool = false, help: LocalizedStringResource) -> some View {
        let step = pow(10, Double(decimals))
        return RawSliderRow(title: title, value: detail[keyPath: key], range: range, decimals: decimals, defaultValue: reset, help: help,
                            set: { assignDetail(key, $0, maskingPreview: false) },
                            drag: { assignDetail(key, ($0 * step).rounded() / step, maskingPreview: maskingPreview) },
                            reset: { assignDetail(key, reset, maskingPreview: false) }, target: key)
    }

    private func slider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawDetailSettings, Double>, range: ClosedRange<Double>,
                        decimals: Int, reset: Double, help: LocalizedStringResource) -> some View {
        sharpenSlider(title, key, range: range, decimals: decimals, reset: reset, help: help)
    }

    private func assignDetail(_ key: WritableKeyPath<CameraRawDetailSettings, Double>, _ newValue: Double, maskingPreview: Bool) {
        if maskingPreview {
            session.filterEdit?.cameraRawSharpenMask = NSEvent.modifierFlags.contains(.option)
        } else {
            session.filterEdit?.cameraRawSharpenMask = false
        }
        update { settings in settings.cameraRaw.detail[keyPath: key] = newValue }
    }

    private func update(_ change: (inout FilterSettings) -> Void) {
        var value = settings
        change(&value)
        session.updateFilter(value, preview: session.filterEdit?.preview ?? true)
    }
}

struct CameraRawOpticsControls: View {
    @Bindable var session: EditorSession
    @State private var search: Task<Void, Never>?
    private var settings: FilterSettings { session.filterEdit?.settings ?? FilterSettings() }
    private var optics: CameraRawOpticsSettings { session.filterEdit?.panelOptics ?? CameraRawOpticsSettings() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The profile's measured fringing is taken out in its place.
            let isMeasured = optics.usesLens && optics.lens?.red.isEmpty == false
            Toggle("Remove Chromatic Aberration", isOn: binding(\.removeChromaticAberration))
                .disabled(isMeasured)
                .help(isMeasured ? "The lens profile already takes out the color fringing measured for this lens."
                      : "Pulls red and blue fringes apart toward the center to reduce color edging.")
            Toggle("Enable Lens Profile Corrections", isOn: enablesProfile)
                .help("Corrects by the measurements of the lens the photo was taken with, or generically when none is chosen.")
            if optics.enableLensProfile {
                CameraRawLensControls(session: session)
                opticsSlider("Distortion", \.profileDistortion, range: CameraRawOpticsSettings.unitRange, reset: 100,
                             help: "How much of the profile distortion correction is applied.")
                    .disabled(optics.lens?.distortion.isEmpty == true)
                opticsSlider("Vignetting", \.profileVignetting, range: CameraRawOpticsSettings.unitRange, reset: 100,
                             help: "How much of the profile vignetting correction is applied.")
                    .disabled(optics.lens?.vignetting.isEmpty == true)
            }
            Text("Manual").font(.subheadline)
            opticsSlider("Distortion", \.distortion, range: CameraRawOpticsSettings.toneRange, reset: 0,
                         help: "Straightens barrel or pincushion bending.")
            HStack(spacing: 10) {
                Text("Defringe").frame(minWidth: CameraRawControls.labelWidth, alignment: .leading)
                    .help("Click a purple or green fringe to set its hue range.")
                Button {
                    session.filterEdit?.samplesDefringe.toggle()
                    session.brushRevision += 1
                } label: {
                    Image(systemName: "eyedropper")
                }
                .buttonStyle(.borderless)
                .tint(session.filterEdit?.samplesDefringe == true ? Color.accentColor : Color.secondary)
                .help("Click a purple or green fringe to set its hue range.")
            }
            if session.filterEdit?.samplesDefringe == true {
                Text("Click the fringe on the layer. Click the eyedropper again to stop.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            opticsSlider("Purple Amount", \.purpleAmount, range: CameraRawOpticsSettings.unitRange, reset: 0,
                         help: "Weakens purple fringes inside the purple hue range.")
            hueRange("Purple Hue", low: \.purpleHueLow, high: \.purpleHueHigh,
                     help: "Hue range where purple defringe runs.")
            opticsSlider("Green Amount", \.greenAmount, range: CameraRawOpticsSettings.unitRange, reset: 0,
                         help: "Weakens green fringes inside the green hue range.")
            hueRange("Green Hue", low: \.greenHueLow, high: \.greenHueHigh,
                     help: "Hue range where green defringe runs.")
            opticsSlider("Vignetting", \.vignetteAmount, range: CameraRawOpticsSettings.toneRange, reset: 0,
                         help: "Brightens or darkens the corners to counter lens falloff.")
            opticsSlider("Midpoint", \.vignetteMidpoint, range: CameraRawOpticsSettings.unitRange, reset: 50,
                         help: "Moves the vignette correction inward or outward.")
        }
    }

    /// Switched on, it looks for the photo's lens first; the switch doesn't wait for it to be found.
    private var enablesProfile: Binding<Bool> {
        Binding(get: { optics.enableLensProfile || search != nil }, set: { on in
            search?.cancel()
            search = nil
            guard on else { update { $0.cameraRaw.optics.enableLensProfile = false }; return }
            search = Task {
                await session.enableLensProfile()
                if !Task.isCancelled { search = nil }
            }
        })
    }

    private func binding(_ key: WritableKeyPath<CameraRawOpticsSettings, Bool>) -> Binding<Bool> {
        Binding(get: { optics[keyPath: key] }, set: { newValue in update { $0.cameraRaw.optics[keyPath: key] = newValue } })
    }

    private func opticsSlider(_ title: LocalizedStringResource, _ key: WritableKeyPath<CameraRawOpticsSettings, Double>, range: ClosedRange<Double>,
                              reset: Double, help: LocalizedStringResource) -> some View {
        RawSliderRow(title: title, value: optics[keyPath: key], range: range, defaultValue: reset, help: help,
                     set: { newValue in update { $0.cameraRaw.optics[keyPath: key] = newValue } },
                     drag: { rawValue in
                         let stepped = range.lowerBound < 0 ? rawValue : rawValue.rounded()
                         update { $0.cameraRaw.optics[keyPath: key] = stepped }
                     },
                     reset: { update { $0.cameraRaw.optics[keyPath: key] = reset } }, target: key)
    }

    private func hueRange(_ title: LocalizedStringResource, low: WritableKeyPath<CameraRawOpticsSettings, Double>,
                          high: WritableKeyPath<CameraRawOpticsSettings, Double>, help: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary).help(help)
            HStack(spacing: 8) {
                Text("Low").font(.caption2).help("Start of the hue range, in degrees.")
                CameraRawSlider(value: optics[keyPath: low], range: CameraRawOpticsSettings.hueRange, track: .plain, label: "Low",
                                help: "Start of the hue range, in degrees.",
                                onChange: { value in update { $0.cameraRaw.optics[keyPath: low] = value.rounded() } },
                                onReset: { update { $0.cameraRaw.optics[keyPath: low] = low == \.purpleHueLow ? 270 : 60 } })
                Text("High").font(.caption2).help("End of the hue range, in degrees.")
                CameraRawSlider(value: optics[keyPath: high], range: CameraRawOpticsSettings.hueRange, track: .plain, label: "High",
                                help: "End of the hue range, in degrees.",
                                onChange: { value in update { $0.cameraRaw.optics[keyPath: high] = value.rounded() } },
                                onReset: { update { $0.cameraRaw.optics[keyPath: high] = high == \.purpleHueHigh ? 310 : 120 } })
            }
        }
    }

    private func update(_ change: (inout FilterSettings) -> Void) {
        var value = settings
        change(&value)
        session.updateFilter(value, preview: session.filterEdit?.preview ?? true)
    }
}
