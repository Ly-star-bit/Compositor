import AppKit
import SwiftUI

/// The open filter's panel: its settings, Preview, and Cancel / OK.
struct FilterSheet: View {
    @Bindable var session: EditorSession
    private var edit: FilterEdit? { session.filterEdit }
    private var settings: FilterSettings { edit?.settings ?? FilterSettings() }
    private func update(_ change: (inout FilterSettings) -> Void) {
        var value = settings
        change(&value)
        session.updateFilter(value, preview: edit?.preview ?? true)
    }

    @State private var showsExclusions = false
    /// Lighting Effects' realism sliders, folded away until asked for.
    @State private var showsRelightRealism = false
    /// Diffusion Filter's six finer sliders, folded away likewise.
    @State private var showsDiffusionAdvanced = false
    /// Face-Aware Liquify's group of sliders on show.
    @State private var faceGroup = FaceLiquifyGroup.eyes
    @State private var eyeSide = FaceEyeSide.both
    private var isCameraRaw: Bool { edit?.kind == .cameraRaw }
    /// The widest slider title in the panel, so every slider starts and ends in the same place.
    @State private var labelWidth: CGFloat = 70

    var body: some View {
        let rows = isCameraRaw ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(PanelRowStack())
        rows {
            switch edit?.kind ?? .gaussianBlur {
            case .curves:
                CurvesControls(settings: Binding(get: { settings.curves }, set: { new in update { $0.curves = new } }),
                               editor: Binding(get: { edit?.curveEditor ?? CurveGraphEditor(rule: .curves) }, set: { edit?.curveEditor = $0 }),
                               histogram: edit?.histogram)
            case .exposure:
                control("Exposure", \.exposure.exposure, range: ExposureSettings.exposureRange, unit: "", decimals: 2, logarithmic: false)
                control("Offset", \.exposure.offset, range: ExposureSettings.offsetRange, unit: "", decimals: 4, logarithmic: false)
                control("Gamma", \.exposure.gamma, range: ExposureSettings.gammaRange, unit: "", decimals: 2, logarithmic: true, neutral: 1)
            case .gradientMap:
                GradientMapControls(settings: Binding(get: { settings.gradientMap }, set: { new in update { $0.gradientMap = new } }),
                                    pick: { session.openGradientMapColorPicker(highlights: $0) })
            case .blackWhite:
                // Each slider says how bright that family of colors becomes, as Photoshop's do.
                control("Reds", \.blackWhite.reds, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(0))
                control("Yellows", \.blackWhite.yellows, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(60))
                control("Greens", \.blackWhite.greens, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(120))
                control("Cyans", \.blackWhite.cyans, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(180))
                control("Blues", \.blackWhite.blues, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(240))
                control("Magentas", \.blackWhite.magentas, range: BlackWhiteSettings.range, unit: "%", decimals: 0, logarithmic: false, track: .luminance(300))
                Toggle("Tint", isOn: flag(\.blackWhite.tint))
                    .help("Color the result while keeping its tones, for a sepia or a cyanotype")
                if settings.blackWhite.tint {
                    control("Hue", \.blackWhite.tintHue, range: 0...360, unit: "°", decimals: 0, logarithmic: false, track: .plain)
                    control("Saturation", \.blackWhite.tintSaturation, range: 0...100, unit: "%", decimals: 0, logarithmic: false,
                            track: .saturation(settings.blackWhite.tintHue))
                }
            case .cameraRaw:
                CameraRawControls(session: session)
                    .frame(maxHeight: .infinity, alignment: .top)
            case .colorLookup:
                ColorLookBrowser(settings: Binding(get: { settings.colorLook }, set: { new in update { $0.colorLook = new } }),
                                 source: edit?.previewSource)
                control("Strength", \.colorLook.amount, range: ColorLookSettings.range, unit: "%", decimals: 0, logarithmic: false)
                control("Skin Protection", \.colorLook.skinProtection, range: ColorLookSettings.range, unit: "%", decimals: 0,
                        logarithmic: false)
                    .disabled(ColorLook.recipe(settings.colorLook.look)?.mono != nil)
                    .help("Keep skin tones their own color: they still take the look's light, but not the cast it gives everything else")
            case .colorBalance:
                Text("Shadows").groupTitle(first: true)
                control("Cyan / Red", \.colorBalance.shadowCyanRed, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.cyanRedTrack)
                control("Magenta / Green", \.colorBalance.shadowMagentaGreen, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.magentaGreenTrack)
                control("Yellow / Blue", \.colorBalance.shadowYellowBlue, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.yellowBlueTrack)
                Text("Midtones").groupTitle(first: true).rowGap(6)
                control("Cyan / Red", \.colorBalance.midCyanRed, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.cyanRedTrack)
                control("Magenta / Green", \.colorBalance.midMagentaGreen, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.magentaGreenTrack)
                control("Yellow / Blue", \.colorBalance.midYellowBlue, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.yellowBlueTrack)
                Text("Highlights").groupTitle(first: true).rowGap(6)
                control("Cyan / Red", \.colorBalance.highlightCyanRed, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.cyanRedTrack)
                control("Magenta / Green", \.colorBalance.highlightMagentaGreen, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.magentaGreenTrack)
                control("Yellow / Blue", \.colorBalance.highlightYellowBlue, range: ColorBalanceSettings.range, unit: "", decimals: 0, logarithmic: false, track: Self.yellowBlueTrack)
                Toggle("Preserve Luminosity", isOn: flag(\.colorBalance.preserveLuminosity))
                    .help("Put each pixel's brightness back afterwards, so only the color moves")
            case .grain:
                control("Amount", \.grain.amount, range: GrainSettings.amountRange, unit: "", decimals: 0, logarithmic: false)
                control("Size", \.grain.size, range: GrainSettings.sizeRange, unit: "px", decimals: 1, logarithmic: true)
                control("Roughness", \.grain.roughness, range: GrainSettings.roughnessRange, unit: "", decimals: 0, logarithmic: false)
            case .removeBackground:
                CompositorSegmentedPicker("Quality", selection: Binding(get: { settings.backgroundQuality },
                                                     set: { new in update { $0.backgroundQuality = new } }),
                                         options: BackgroundQuality.allCases) {
                    Text($0.title)
                }
                .help("Basic is quick; Advanced refines the mask against the layer's own detail, for hair and fur")
                if settings.backgroundQuality == .advanced {
                    control("Refine", \.refineEdges, range: 0...40, unit: "px", decimals: 0, logarithmic: false)
                        .help("Pull the mask onto the image's own edges, which recovers hair and fur")
                    control("Contrast", \.matteContrast, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                        .help("Clear the haze that leaves background showing through thin areas")
                    control("Shift Edge", \.shiftEdge, range: -10...10, unit: "px", decimals: 0, logarithmic: false)
                        .help("Shrink the mask to drop the rim of background color around the subject, or grow it")
                }
            case .contentAwareFill:
                if let edit {
                    HStack {
                        Button("Exclude Areas…") { showsExclusions = true }
                            .popover(isPresented: $showsExclusions) {
                                FillExclusions(image: edit.previewSource, boxes: Binding(
                                    get: { settings.fillExclusions },
                                    set: { boxes in update { $0.fillExclusions = boxes } }))
                                    .frame(width: 440).padding(16)
                            }
                        if !settings.fillExclusions.isEmpty {
                            Button("Clear Exclusions") { update { $0.fillExclusions = [] } }
                        }
                    }
                }
            case .gaussianBlur:
                control("Radius", \.radius, range: 0.1...250, unit: "px", decimals: 1, logarithmic: true)
                Toggle("Preserve Transparency", isOn: flag(\.preserveTransparency))
                    .help("Blur only the colors, keeping the layer's outline and transparency as they are")
            case .progressiveBlur:
                Text("Click and drag two points on canvas")
                    .noteStyle()
                row("Shape") {
                    CompositorSegmentedPicker("Shape", selection: flag(\.progressiveRadial),
                                             options: [false, true]) {
                        $0 ? Text("Radial") : Text("Linear")
                    }
                    .help("Linear blurs along the line; Radial keeps the start sharp and blurs outwards")
                }
                control("From", \.progressiveFrom, range: 0...250, unit: "px", decimals: 1, logarithmic: false)
                    .help("The blur where the line starts")
                control("To", \.progressiveTo, range: 0...250, unit: "px", decimals: 1, logarithmic: false)
                    .help("The blur where the line ends, and past it")
                Toggle("Invert", isOn: flag(\.progressiveInverted))
                    .help("Swap From and To: blur the start and sharpen toward the end")
            case .rgbSplit:
                row("Shape") {
                    CompositorSegmentedPicker("Shape", selection: flag(\.rgbSplitRadial),
                                             options: [false, true]) {
                        $0 ? Text("Radial") : Text("Linear")
                    }
                    .help("Linear splits along one direction; Radial splits outwards from a center, sharp there")
                }
                if settings.rgbSplitRadial {
                    Text("Click or drag on the canvas to move the center")
                        .noteStyle()
                }
                control("Distance", \.rgbSplitDistance, range: 0...200, unit: "px", decimals: 0, logarithmic: false)
                    .help("How far the colors spread apart, red one way and blue the other")
                control("Blur", \.rgbSplitBlur, range: 0...400, unit: "px", decimals: 0, logarithmic: false)
                    .help("Smear the split into streaks along its direction")
                if !settings.rgbSplitRadial {
                    control("Angle", \.rgbSplitAngle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
                        .help("Which way the colors spread")
                }
            case .lensEffects:
                lensEffectsControls
            case .diffusionFilter:
                diffusionControls
            case .rimLight:
                rimLightControls
            case .lightWrap:
                control("Amount", \.lightWrap.amount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much of the background's light spills onto the layer's edges")
                control("Width", \.lightWrap.width, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How far in from the edges the light reaches")
            case .relight:
                relightControls
            case .volumetricLight:
                volumetricLightControls
            case .motionBlur:
                control("Angle", \.angle, range: -90...90, unit: "°", decimals: 0, logarithmic: false)
                control("Distance", \.distance, range: 1...2000, unit: "px", decimals: 0, logarithmic: true)
            case .addNoise:
                control("Amount", \.amount, range: 0.1...400, unit: "%", decimals: 1, logarithmic: true)
                row("Distribution") {
                    CompositorSegmentedPicker("Distribution", selection: flag(\.gaussian),
                                             options: [false, true]) {
                        $0 ? Text("Gaussian") : Text("Uniform")
                    }
                }
                Toggle("Monochromatic", isOn: flag(\.monochromatic))
            case .dither:
                ditherControls
            case .retroPrint:
                retroPrintControls
            case .scanlines:
                scanlinesControls
            case .pixelate:
                control("Cell Size", \.pixelSize, range: Pixelate.sizeRange, unit: "px", decimals: 0, logarithmic: true)
            case .vignette:
                row("Color") {
                    Button { session.openVignetteColorPicker() } label: {
                        ColorSwatch(color: Color(.sRGB, red: settings.vignetteColor.red,
                                                 green: settings.vignetteColor.green, blue: settings.vignetteColor.blue))
                    }
                    .buttonStyle(.plain)
                    .help("Choose the vignette color")
                }
                control("Amount", \.vignetteAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Blend the chosen color into the edges while keeping the center unchanged")
                control("Midpoint", \.vignetteMidpoint, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Roundness", \.vignetteRoundness, range: -100...100, unit: "", decimals: 0, logarithmic: false)
                control("Feather", \.vignetteFeather, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Highlights", \.vignetteHighlights, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Protect bright areas near the edge")
            case .sharpen:
                control("Amount", \.sharpenAmount, range: 0...300, unit: "%", decimals: 0, logarithmic: false)
                    .help("How strongly edges and fine detail are brought out")
                control("Radius", \.sharpenRadius, range: 0.1...20, unit: "px", decimals: 1, logarithmic: true)
                    .help("How fine the detail it sharpens: small for crisp texture, larger for a punchier look")
            case .reduceNoise:
                control("Strength", \.reduceNoiseLuminance, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much grain is smoothed from the picture's brightness")
                control("Preserve Details", \.reduceNoiseDetail, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much fine texture and edges are kept while the grain is smoothed")
                control("Color Noise", \.reduceNoiseColor, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much colored speckle is smoothed into the colors around it")
            case .bloomGlow:
                row("Style") {
                    CompositorSegmentedPicker("Style", selection: Binding(get: { settings.bloomStyle }, set: { new in update { $0.setBloomStyle(new) } }),
                                             options: BloomStyle.allCases) { Text($0.title) }
                }
                .help("Soft spreads the whole picture's light a little. Light Sources makes lamps and other lights shine, each in its own color")
                control("Amount", \.bloomAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Radius", \.bloomRadius, range: 1...150, unit: "px", decimals: 0, logarithmic: true)
                control("Threshold", \.bloomThreshold, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Raise the threshold to make only the brightest areas cast a glow")
            case .tonalContrast:
                control("Amount", \.tonalAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                control("Shadows", \.tonalShadows, range: -100...100, unit: "%", decimals: 0, logarithmic: false)
                control("Midtones", \.tonalMidtones, range: -100...100, unit: "%", decimals: 0, logarithmic: false)
                control("Highlights", \.tonalHighlights, range: -100...100, unit: "%", decimals: 0, logarithmic: false)
                control("Radius", \.tonalRadius, range: 1...100, unit: "px", decimals: 0, logarithmic: true)
            case .lensCorrection:
                control("Remove Distortion", \.distortion, range: -100...100, unit: "", decimals: 0, logarithmic: false)
            case .faceLiquify:
                faceLiquifyControls
            case .bodyLiquify:
                bodyLiquifyControls
            }
            if let error = edit?.previewError {
                Text(error).font(PanelText.note).foregroundStyle(CompositorAppearance.warning).fixedSize(horizontal: false, vertical: true)
            }
            if hasUtility { utility }
            if showsPreview, session.selection != nil {
                Text(isCameraRaw ? "Changes the selected pixels" : "Limited to the selection").noteStyle()
            }
            // Camera Raw's foot has a button more: where the column is too narrow for their full width, all are a little narrower.
            if isCameraRaw { ViewThatFits(in: .horizontal) { foot(isTight: false); foot(isTight: true) } } else { foot(isTight: false).rowGap() }
        }
        // The scope's name lies as far under the edge as the rows do from the sides; its row is taller than it is.
        .padding(.top, isCameraRaw ? -8 : 0)
        // A long name gets smaller rather than making every slider shorter.
        .onPreferenceChange(LabelWidthKey.self) { labelWidth = min(112, max(70, $0)) }
        // A little wider where the foot says what it waits for between Preview and Cancel.
        .panelFrame(width: isCameraRaw ? FloatingPanelController.dockedWidth : [.volumetricLight, .relight, .rimLight].contains(edit?.kind) ? 440 : 380)
        .frame(maxHeight: isCameraRaw ? .infinity : nil, alignment: .top)
        .fixedSize(horizontal: false, vertical: !isCameraRaw)

        .disabled(edit?.committing == true)
        // Filter colors preview live while the app's color picker is open.
        .onChange(of: session.colorPicker?.color) { _, _ in
            session.previewGradientMapColor()
            session.previewVignetteColor()
            session.previewRimLightColor()
            session.previewVolumetricLightColor()
            session.previewRelightColor()
            session.previewDitherColor()
        }
    }

    // MARK: The foot

    private func foot(isTight: Bool) -> some View {
        PanelFooter {
            if isCameraRaw {
                // Nor is there room beside the buttons for what it is busy with: that takes Preview's place.
                if showsPreview { previewToggle.opacity(status == nil ? 1 : 0).overlay(alignment: .leading) { progress } } else { progress }
            } else if showsPreview { previewToggle }
            if let about { StudioInfo(about) }
        } buttons: {
            if !isCameraRaw, let status {
                progress
                Text(status).font(PanelText.note).foregroundStyle(CompositorAppearance.secondaryText)
                    .lineLimit(1).minimumScaleFactor(0.8).help(status)
            }
            cancelButton(isTight: isTight)
            if isCameraRaw, showsPreview { CameraRawAsLayerButton(session: session, isTight: isTight).fixedSize() }
            Button { Task { await session.commitFilter() } } label: { Text("OK").footerTitle().padding(.horizontal, isTight ? -3 : 0) }
                .configuredNativeShortcut(.return).buttonStyle(.studioPrimary)
                .disabled(edit?.kind.isAutomatic == true && (edit?.preparing == true || edit?.previewError != nil) || volumetricWaiting)
                .help(isCameraRaw && showsPreview ? "Changes the layer’s pixels" : "")
                .fixedSize()
        }
    }

    @ViewBuilder private var progress: some View {
        if let status { ProgressView().controlSize(.small).help(status).accessibilityLabel(Text(status)) }
    }

    /// Not for an adjustment layer: its eye in the layers panel shows the picture without it.
    private var showsPreview: Bool { session.adjustmentOriginal == nil }

    private var previewToggle: some View {
        Toggle("Preview", isOn: Binding(get: { edit?.preview ?? true },
                                        set: { session.updateFilter(settings, preview: $0) }))
            .fixedSize()
    }

    private func cancelButton(isTight: Bool) -> some View {
        Button { session.cancelFilter() } label: { Text("Cancel").footerTitle().padding(.horizontal, isTight ? -3 : 0) }
            .configuredNativeShortcut(.escape).fixedSize()
    }

    /// What the filter does, where its controls don't say.
    private var about: LocalizedStringKey? {
        switch edit?.kind {
        case .removeBackground: "Hide the background behind a layer mask, keeping the foreground subjects. The pixels stay, so the background can be painted back at any time."
        case .contentAwareFill: "Fill the selection using surrounding pixels from this layer."
        case .lensCorrection: "Positive straightens lines that bow outward (barrel); negative, lines that bow inward (pincushion)."
        default: nil
        }
    }

    /// Whether there's something else to do with the layer: a button over the foot.
    /// Not on an RGB Split adjustment layer, which has no pixels of its own to split.
    private var hasUtility: Bool { edit?.kind == .volumetricLight || edit?.kind == .rgbSplit && session.adjustmentOriginal == nil }

    @ViewBuilder private var utility: some View {
        if edit?.kind == .volumetricLight {
            Button("Extract Depth") { Task { await session.extractDepth() } }
                .help("Close the filter and add the depth the haze goes by as a new layer: white is near, black is far")
                .disabled(volumetricWaiting).fixedSize()
        } else {
            // The utility beside the effect: the layer's own channels, unshifted, as layers for Export As › Channel Pack.
            Button("Split to Layers") {
                session.cancelFilter()
                session.splitChannels()
            }
            .help("Split the layer's original channels into four grayscale layers, Red, Green, Blue and Alpha, for Export As › Channel Pack. Color under fully transparent pixels can't be recovered")
            .fixedSize()
        }
    }

    /// While the preview is being worked out (Remove Background's mask, Content-Aware Fill) OK waits, so the panel says what
    /// it is waiting for rather than showing a disabled button and nothing else.
    /// Only the slow filters say so: a quick preview (Dither, a blur) toggling this at every slider step would make the
    /// foot flicker.
    private var status: LocalizedStringResource? {
        guard let edit else { return nil }
        let source = edit.hdrPreviewSource ?? edit.previewSource
        if edit.committing { return "Applying…" }
        if edit.preparing, edit.kind.isAutomatic { return "Working…" }
        // The first time only: the depth model is downloading (about 2.6 MB).
        if edit.kind == .volumetricLight || edit.kind == .relight, session.preparingDepth { return "Getting depth…" }
        // Detailed Shape's model: downloading the first time (about 190 MB), then loading.
        if edit.kind == .relight, session.preparingShape { return "Getting the detailed shape…" }
        // Only the first preview, which finds the subject: relighting it afterwards is quick.
        if edit.preparing, edit.kind == .rimLight && !RimLighting.hasOutline(for: source) || edit.kind == .relight && !Relighting.hasShape(for: source)
            || edit.kind == .volumetricLight && !VolumetricLighting.hasLooked(for: source) { return "Finding the subject…" }
        return nil
    }

    // MARK: The rows

    /// A control's name, in the column every slider starts after. Measured at its full size, whatever it is drawn at.
    private func label(_ title: LocalizedStringResource, quiet: Bool = false) -> some View {
        Text(title).lineLimit(1).minimumScaleFactor(0.75)
            .background {
                Text(title).fixedSize().hidden()
                    .background(GeometryReader { Color.clear.preference(key: LabelWidthKey.self, value: $0.size.width) })
            }
            .frame(width: labelWidth, alignment: .leading)
            .rowLabel().opacity(quiet ? 0.7 : 1)
    }

    /// A row for a menu, segments or a color, which start where the sliders do.
    private func row(_ title: LocalizedStringResource, @ViewBuilder choice: () -> some View) -> some View {
        HStack(spacing: 10) {
            label(title)
            HStack(spacing: 8) { choice().labelsHidden() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var ditherControls: some View {
        let dither = settings.dither
        row("Style") {
            StudioPopUp("Style", selection: Binding(get: { dither.style }, set: { new in update { $0.dither.style = new } }), shows: dither.style.title) {
                ForEach(DitherStyle.groups.indices, id: \.self) { group in
                    if group > 0 { Divider() }
                    ForEach(DitherStyle.groups[group], id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
        if dither.style.usesPixelSize {
        control("Pixel Size", \.dither.pixelSize, range: DitherSettings.pixelSizeRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Make each dithered pixel this many pixels across, for a chunky old-screen look")
        }
        if dither.style == .ascii {
            control("Text Size", \.dither.textSize, range: DitherSettings.textSizeRange, unit: "px", decimals: 0, logarithmic: false)
                .help("The height of each line of characters")
        }
        if dither.style.isHalftone {
            control("Cell Size", \.dither.cellSize, range: DitherSettings.cellSizeRange, unit: "px", decimals: 0, logarithmic: false)
        }
        if dither.style.isHalftone {
            control("Angle", \.dither.angle, range: -90...90, unit: "°", decimals: 0, logarithmic: false)
        }
        if dither.style == .ascii {
            HStack(spacing: 10) {
                label("Characters")
                TextField("Characters", text: Binding(get: { dither.characters }, set: { new in update { $0.dither.characters = new } }))
                    .textFieldStyle(.compositor).font(PanelText.row.monospaced())
            }
            .help("The characters to draw with, in any order: each spot gets the one whose ink best matches its tone")
        }
        if dither.style.hasTones {
            control("Tones", \.dither.levels, range: DitherSettings.levelsRange, unit: "", decimals: 0, logarithmic: false)
                .help("Tones per channel: 2 is pure black and white")
        }
        if dither.style.diffuses {
            control("Diffusion", \.dither.diffusion, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How much of each pixel's error spreads to its neighbors. Less gives flatter areas")
        }
        control("Density", \.dither.density, range: -100...100, unit: "", decimals: 0, logarithmic: false)
            .help("More ink (darker) or less before dithering")
        control("Contrast", \.dither.contrast, range: -100...100, unit: "", decimals: 0, logarithmic: false)
        // A menu, like Style: the three choices as segments are wider than the panel, which then flips between
        // squeezing the row and wrapping it, resizing itself at every slider step.
        row("Colors") {
            StudioPopUp("Colors", selection: Binding(get: { dither.colors }, set: { new in update { $0.dither.colors = new } }), shows: dither.colors.title) {
                ForEach(DitherColors.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        if dither.colors == .twoColors {
            row("Dark") {
                swatch(dither.dark, help: "Choose the dark color") { session.openDitherColorPicker(light: false) }
                Text("Light").rowLabel().padding(.leading, 10)
                swatch(dither.light, help: "Choose the light color") { session.openDitherColorPicker(light: true) }
            }
        }
        if dither.pixelSize > 1, dither.style.usesPixelSize {
            row("Pixel Shape") {
                StudioPopUp("Pixel Shape", selection: Binding(get: { dither.pixelShape }, set: { new in update { $0.dither.pixelShape = new } }), shows: dither.pixelShape.title) {
                    ForEach(DitherPixelShape.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            .help("Draw each chunky pixel as a solid square, or as a round dot like a dot-matrix screen")
        }
        if dither.style.drawsMarks {
            Toggle("Light on Dark", isOn: flag(\.dither.lightOnDark))
                .help("Draw the marks for the light tones on the dark color, like a glowing screen")
        }
    }

    @ViewBuilder private var retroPrintControls: some View {
        control("Dot Size", \.retroPrint.dotSize, range: RetroPrintSettings.dotRange, unit: "px", decimals: 1, logarithmic: true)
            .help("Spacing of the diagonal halftone dots in layer pixels")
        control("Ink", \.retroPrint.ink, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Strength of the halftone, deep shadows and warm paper highlights")
        control("Grain", \.retroPrint.grain, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Fine colored grain, strongest in the midtones")
        control("Color Separation", \.retroPrint.separation, range: RetroPrintSettings.separationRange, unit: "px", decimals: 1, logarithmic: false)
            .help("Offset the printing plates to give dots and edges colored fringes")
        control("Distress", \.retroPrint.distress, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Add flecks and fine scratches where the ink has worn away")
        control("Glow", \.retroPrint.glow, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Spread light from bright areas beneath the printed texture")
    }

    @ViewBuilder private var scanlinesControls: some View {
        let lines = settings.scanlines
        control("Line Spacing", \.scanlines.lineSpacing, range: ScanlinesSettings.lineSpacingRange, unit: "px", decimals: 0, logarithmic: false)
            .help("How far apart the screen's lines are")
        control("Thickness", \.scanlines.thickness, range: 5...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How much of the gap a bright line fills; dimmer parts draw it thinner")
        control("Glow", \.scanlines.glow, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Light blooming around the lines, like a CRT's phosphors")
        control("Dots", \.scanlines.dots, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Break the lines into beads where the picture is darker than this, blending into solid lines where it's brighter")
        control("Displace", \.scanlines.displace, range: ScanlinesSettings.displaceRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Lift the lines where the picture is bright, or lower them when negative, so they swell into its shapes")
        control("Smoothness", \.scanlines.smoothness, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far the brightness is smoothed before it displaces the lines, from sharp ridges to rounded hills")
        control("Threshold", \.scanlines.threshold, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Draw no line where the picture is darker than this, leaving the screen dark")
        control("Wobble", \.scanlines.wobble, range: ScanlinesSettings.wobbleRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Make the lines waver sideways down the screen, like a CRT losing sync")
        control("Color Split", \.scanlines.split, range: ScanlinesSettings.splitRange, unit: "px", decimals: 0, logarithmic: false)
            .help("Move the red and blue apart, for colored fringes on the lines")
        control("Density", \.scanlines.density, range: -100...100, unit: "", decimals: 0, logarithmic: false)
            .help("Darker or lighter before the lines are drawn")
        control("Contrast", \.scanlines.contrast, range: -100...100, unit: "", decimals: 0, logarithmic: false)
        control("Black Level", \.scanlines.blackLevel, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How bright the lines are where the picture is black, so they show even over black")
        row("Colors") {
            StudioPopUp("Colors", selection: Binding(get: { lines.colors }, set: { new in update { $0.scanlines.colors = new } }), shows: lines.colors.title) {
                ForEach(DitherColors.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        if lines.colors == .twoColors {
            row("Dark") {
                swatch(lines.dark, help: "Choose the screen's color") { session.openDitherColorPicker(light: false) }
                Text("Light").rowLabel().padding(.leading, 10)
                swatch(lines.light, help: "Choose the lines' color") { session.openDitherColorPicker(light: true) }
            }
        }
    }

    private func swatch(_ color: AdjustmentColor, help: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ColorSwatch(color: Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// Lens Effects: which effect, then its own settings.
    /// Rim Light: Glow, then each light's color, angle, strength, width and choke, with room for up to three.
    /// Volumetric Light's and Lighting Effects' first preview, while it fetches the depth model or finds the subject: Extract
    /// Depth and OK wait for it (the spinner says what for), and Cancel stays.
    private var volumetricWaiting: Bool {
        guard let edit, edit.kind == .volumetricLight || edit.kind == .relight else { return false }
        let source = edit.hdrPreviewSource ?? edit.previewSource
        return session.preparingDepth || edit.preparing
            && !(edit.kind == .relight ? Relighting.hasShape(for: source) : VolumetricLighting.hasLooked(for: source))
    }

    /// Lighting Effects: where the lamp stands on the canvas and how far in front of the picture, how fast it falls off,
    /// how much it brightens and darkens, how far it wraps, the shape it falls on, and its color.
    @ViewBuilder private var relightControls: some View {
        Text("Click or drag on the canvas to move the light")
            .noteStyle()
        row("Preset") {
            StudioPopUp("Preset", selection: Binding<RelightSettings.Preset?>(get: { settings.relight.preset }, set: { chosen in
                guard let chosen else { return }
                update { $0.relight = $0.relight.applying(chosen) }
            }), shows: settings.relight.preset?.title ?? String(localized: "Custom")) {
                Text("Custom").tag(RelightSettings.Preset?.none)
                ForEach(RelightSettings.Preset.allCases, id: \.self) { preset in
                    Text(preset.title).tag(Optional(preset))
                }
            }
        }
        .help("A look to start from: Natural, Warm Light, Subject Only or Sculpted Portrait, after Camera Raw's lighting masks")
        let lamps = settings.relight.lamps
        let selected = min(max(0, edit?.relightLamp ?? 0), max(0, lamps.count - 1))
        let lamp = lamps[min(selected, lamps.count - 1)]
        // Which lamp the sliders below and a drag on the canvas work on; up to three are lit at once.
        row("Light Source") {
            StudioPopUp("Light Source", selection: Binding<Int>(get: { selected }, set: { session.selectRelightLight($0) }), shows: String(localized: "Light \(selected + 1)")) {
                ForEach(Array(lamps.enumerated()), id: \.element.id) { index, _ in
                    Text("Light \(index + 1)").tag(index)
                }
            }
            if lamps.count > 1 {
                Button {
                    if case .relightLight = session.colorPicker?.target { session.closeColorPicker(commit: true) }
                    update { $0.relight.lamps.removeAll { $0.id == lamp.id } }
                    edit?.relightLamp = max(0, min(selected, lamps.count - 2))
                } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Remove this light")
            }
            if lamps.count < RelightSettings.maximumLamps {
                Button {
                    if case .relightLight = session.colorPicker?.target { session.closeColorPicker(commit: true) }
                    var fresh = settings.relight.nextLamp
                    fresh.position = relightArea.map { Relighting.corner(of: $0, awayFrom: lamps.compactMap(\.position)) }
                    update { $0.relight.lamps.append(fresh) }
                    edit?.relightLamp = lamps.count
                } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless)
                .help("Add another light: tap or drag on the canvas to place it")
            }
        }
        if let area = relightArea {
            relightDirection(around: area, lamp: lamp)
        }
        control("Height", \.relight[lamp: lamp.id].height, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far in front of the picture the light stands: close, its rays fan out and it falls off quickly; far, they come nearly parallel")
        control("Falloff", \.relight[lamp: lamp.id].falloff, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How fast the light's effect fades with distance: none lights the whole picture alike; strong leaves what is far from it nearly as it was")
        control("Strength", \.relight[lamp: lamp.id].strength, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How much brighter what faces the light becomes")
        control("Shadows", \.relight[lamp: lamp.id].shadows, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How much darker what turns away from the light becomes")
        control("Softness", \.relight.softness, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far the light wraps round before it gives way to shadow")
        control("Depth", \.relight.depth, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How much the photo's depth shapes the light: noses, brows and folds")
        control("Roundness", \.relight.roundness, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How round the subject and its faces are: what turns away from the camera at their edges")
            .disabled(settings.relight.detailedShape && NormalModel.isReady)
        Toggle("Detailed Shape", isOn: Binding(get: { settings.relight.detailedShape }, set: { on in
            update { $0.relight.detailedShape = on }
            // Asked for only here, by turning it on: the model is never fetched when the panel opens.
            if on, !NormalModel.isReady { Task { await session.prepareShapeModel() } }
        }))
        .disabled(session.preparingShape)
        .help(NormalModel.isDownloaded
              ? LocalizedStringKey("Take the shape the light falls on from a model of which way each part faces: a nose, brows, lips and a jaw, more finely than the depth gives them")
              : LocalizedStringKey("Take the shape the light falls on from a model of which way each part faces: a nose, brows, lips and a jaw, more finely than the depth gives them. The model, about 190 MB, downloads the first time"))
        row("Color") {
            Button { session.openRelightColorPicker(index: selected) } label: {
                ColorSwatch(color: Color(.sRGB, red: lamp.color.red, green: lamp.color.green, blue: lamp.color.blue))
            }
            .buttonStyle(.plain)
            .help("Choose this light's color")
        }
        Toggle("Subject Only", isOn: flag(\.relight.subjectOnly))
            .help("Light only the subject and leave the scene behind it as it was; off, the scene is lit by its depth too")
        control("Edge", \.relight.edge, range: -100...100, unit: "", decimals: 0, logarithmic: false)
            .help("Grow or shrink the subject mask: above 0 reaches past the subject's outline, below pulls it in, and the edge softens as it moves")
            .disabled(!settings.relight.subjectOnly)
        // What makes it look like a real lamp, folded away so the panel keeps its height: on at their own settings.
        DisclosureGroup("Realism", isExpanded: $showsRelightRealism) {
            PanelRowStack {
                control("Cast Shadows", \.relight.castShadows, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How dark the shadows are that what stands out casts on what lies behind it: an arm on the body, or the subject on the wall with Subject Only off. They come from the photo's depth")
                control("Skin", \.relight.skin, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Skin's own answer to the light: a sheen where it glances off toward the camera, a warm edge where light gives way to shadow, and shade that keeps its color")
                control("Catch Lights", \.relight.catchLights, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("A small bright spot in each open eye, on the side toward the light. Eyes that have one already, or lie in the dark, are left as they are")
                control("Ambient", \.relight.ambient, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("How much of the shade is given back in the colors round the subject, as the surroundings light it")
                control("Even Out Original Light", \.relight.flatten, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                    .help("Even out the photo's own broad light first, so the new light isn't laid over the old one's shadows. It evens out color that is darker on its own too, such as blush or a dark collar")
            }
            .padding(.top, 2)
        }
        .font(PanelText.group)
    }

    /// Lighting Effects: the layer's visible part, which the lamp's direction turns round — the box it starts in.
    private var relightArea: CGRect? {
        guard let edit, let document = session.document,
              let layer = document.layers.first(where: { $0.id == edit.layerID }) else { return nil }
        return Relighting.area(of: layer.transform, on: document.size)
    }

    /// Lighting Effects' direction: an angle and field that turn the lamp round the middle of the layer's visible part,
    /// at the radius it stands at, so it can be aimed from the keyboard as well as dragged on the canvas.
    private func relightDirection(around area: CGRect, lamp: RelightLamp) -> some View {
        let center = CGPoint(x: area.midX, y: area.midY)
        let here = settings.relight[lamp: lamp.id].position ?? center
        let radius = max(hypot(here.x - center.x, here.y - center.y), 0.1 * max(area.width, area.height))
        let degrees = Binding<Double>(get: { Relighting.degrees(of: settings.relight[lamp: lamp.id].position, around: center) },
                                      set: { value in
            // The panel writes its fields back as it opens, rounded; the same whole degree leaves the lamp where it is.
            let whole = value.rounded()
            guard whole != Relighting.degrees(of: settings.relight[lamp: lamp.id].position, around: center).rounded() else { return }
            update { $0.relight[lamp: lamp.id].position = Relighting.light(degrees: whole, around: center, radius: radius) }
        })
        return HStack(spacing: 10) {
            label("Direction")
                .scrubbable(sensitivity: 1, value: degrees, range: -180...180)
            AppSlider(value: Binding(get: { degrees.wrappedValue }, set: { degrees.wrappedValue = $0 }), in: -180...180, origin: 0)
                .accessibilityLabel("Direction")
            TextField("Direction", value: Binding(get: { degrees.wrappedValue.rounded() }, set: { degrees.wrappedValue = $0 }),
                      format: .number.precision(.fractionLength(0...0)))
                .sliderField("°")
                .arrowSteps(ArrowStep.step(in: -180...180), value: { degrees.wrappedValue }, change: { stepped in
                    degrees.wrappedValue = min(180, max(-180, stepped.rounded()))
                })
        }
        .help("Where the light stands round the picture: 0° to the right, 90° above, 180° to the left, at the distance it was dragged to")
    }

    @ViewBuilder private var volumetricLightControls: some View {
        let color = settings.volumetric.color
        Text("Click or drag on the canvas to move the light").noteStyle()
        row("Color") {
            Button { session.openVolumetricLightColorPicker() } label: {
                ColorSwatch(color: Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
            }
            .buttonStyle(.plain)
            .help("Choose the light's color")
        }
        control("Haze", \.volumetric.haze, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How thick the air is: haze lit by the light, thinner in front of the subject")
        control("Distance", \.volumetric.distance, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far into the scene the haze begins: low reaches up to the camera, high leaves all but the farthest parts clear")
        control("Depth Contrast", \.volumetric.depthContrast, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Spread out depths bunched together, such as a distant city, so the haze builds through them in steps; 0 keeps the depth as the model sees it")
        control("Size", \.volumetric.size, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How big the light is")
        control("Intensity", \.volumetric.intensity, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How bright the beams are")
        control("Length", \.volumetric.length, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How far from the light the beams reach")
        control("Shafts", \.volumetric.shafts, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("How much the beams break up into separate shafts")
        Toggle("Keep Subject Clear", isOn: flag(\.volumetric.keepsSubjectClear))
            .help("Keep the subject clear of the haze; off, it's hazed by its own distance, so a figure far off is misted")
    }

    @ViewBuilder private var rimLightControls: some View {
        let rim = settings.rimLight
        control("Glow", \.rimLight.glow, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            .help("Let the lights glow in the air around the subject, blending them into the background")
        ForEach(Array(rim.lights.enumerated()), id: \.element.id) { index, light in
            HStack(spacing: 8) {
                Text("Light \(index + 1)").groupTitle(first: true)
                Spacer()
                if rim.lights.count > 1 {
                    Button {
                        // A color still being picked belongs to the lights as they were numbered.
                        if case .rimLight = session.colorPicker?.target { session.closeColorPicker(commit: true) }
                        update { $0.rimLight.lights.removeAll { $0.id == light.id } }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("Remove this light")
                }
            }
            .rowGap(4)
            row("Color") {
                let color = light.color
                Button { session.openRimLightColorPicker(index: index) } label: {
                    ColorSwatch(color: Color(.sRGB, red: color.red, green: color.green, blue: color.blue))
                }
                .buttonStyle(.plain)
                .help("Choose this light's color")
            }
            control("Angle", \.rimLight[light: light.id].angle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
                .help("Where the light comes from, behind the subject: 0° from the right, 90° from above")
            control("Strength", \.rimLight[light: light.id].strength, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Width", \.rimLight[light: light.id].width, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the light wraps around the subject's edges")
            control("Choke", \.rimLight[light: light.id].choke, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How the light ends on the inside: low feathers it off softly from the edge, high holds it bright and ends it crisply")
        }
        if rim.lights.count < RimLightSettings.maximumLights {
            Button("Add Light") {
                if case .rimLight = session.colorPicker?.target { session.closeColorPicker(commit: true) }
                update { $0.rimLight.lights.append($0.rimLight.nextLight) }
            }
            .help("Light the subject from another side as well")
        }
    }

    @ViewBuilder private var diffusionControls: some View {
        row("Filter type") {
            StudioPopUp("Filter type", selection: Binding(get: { settings.diffusion.family },
                                                     set: { new in update { $0.diffusion.family = new } }), shows: settings.diffusion.family.title) {
                ForEach(DiffusionFilterSettings.Family.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        control("Strength", \.diffusion.strength, range: 0...2, unit: "", decimals: 2, logarithmic: false)
            .help("How much of the light the filter spreads. 0.5 is a moderate filter")
        control("Spread", \.diffusion.spread, range: 0.25...4, unit: "", decimals: 2, logarithmic: true)
            .help("How far the light goes")
        control("Halo warmth", \.diffusion.warmth, range: -1.5...1.5, unit: "", decimals: 2, logarithmic: false)
            .help("The color of the halo, from cool to warm")
        DisclosureGroup("Advanced", isExpanded: $showsDiffusionAdvanced) {
            PanelRowStack {
                control("Core intensity", \.diffusion.coreIntensity, range: 0...4, unit: "", decimals: 2, logarithmic: false)
                control("Core size", \.diffusion.coreSize, range: 0.25...4, unit: "", decimals: 2, logarithmic: true)
                control("Halo intensity", \.diffusion.haloIntensity, range: 0...4, unit: "", decimals: 2, logarithmic: false)
                control("Halo size", \.diffusion.haloSize, range: 0.25...4, unit: "", decimals: 2, logarithmic: true)
                control("Bloom intensity", \.diffusion.bloomIntensity, range: 0...4, unit: "", decimals: 2, logarithmic: false)
                control("Bloom size", \.diffusion.bloomSize, range: 0.25...4, unit: "", decimals: 2, logarithmic: true)
            }
            .padding(.top, 2)
        }
        .font(PanelText.group)
    }

    @ViewBuilder private var lensEffectsControls: some View {
        row("Effect") {
            StudioPopUp("Effect", selection: Binding(get: { settings.lens.effect }, set: { new in update { $0.lens.effect = new } }), shows: settings.lens.effect.title) {
                ForEach(LensEffect.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        switch settings.lens.effect {
        case .anamorphicFlare:
            control("Amount", \.lens.flareAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Length", \.lens.flareLength, range: 1...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the streaks reach across the picture")
            control("Threshold", \.lens.threshold, range: 50...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How bright a light has to be to flare; near 100, only the biggest, brightest spots")
            control("Blue Tint", \.lens.flareBlue, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the lens's coatings turn each streak blue along its length; none keeps the light's own color")
        case .starburst:
            control("Amount", \.lens.starAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Length", \.lens.starLength, range: 2...40, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the spikes reach")
            control("Threshold", \.lens.threshold, range: 50...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How bright a light has to be to sparkle; near 100, only the biggest, brightest spots")
            control("Angle", \.lens.starAngle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
            row("Points") {
                CompositorSegmentedPicker("Points", selection: Binding(get: { settings.lens.starPoints }, set: { new in update { $0.lens.starPoints = new } }),
                                         options: LensEffectSettings.starPointChoices) {
                    Text("\($0)")
                }
                .help("How many spikes each light has, as the lens's aperture blades make them")
            }
        case .mist:
            control("Strength", \.lens.mistStrength, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How much light scatters: a soft halo around bright areas, and gently lifted shadows")
            control("Size", \.lens.mistSize, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How far the light spreads")
        case .prism:
            control("Amount", \.lens.prismAmount, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
            control("Copies", \.lens.prismCopies, range: 1...8, unit: "", decimals: 0, logarithmic: false)
                .help("How many times the picture echoes, each fainter")
            control("Offset", \.lens.prismOffset, range: 0...50, unit: "%", decimals: 0, logarithmic: false)
                .help("How far apart the copies are")
            control("Angle", \.lens.prismAngle, range: -180...180, unit: "°", decimals: 0, logarithmic: false)
                .help("Which way the copies step")
            control("Blur", \.lens.prismBlur, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("Soften the copies, more the farther they're pushed")
            control("Fringe", \.lens.prismFringe, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("Split each copy's red and blue apart, as glass does; 0 keeps the copies crisp")
            row("Direction") {
                CompositorSegmentedPicker("Direction", selection: Binding(get: { settings.lens.prismBothWays }, set: { new in update { $0.lens.prismBothWays = new } }),
                                         options: [false, true]) {
                    $0 ? Text("Both Ways") : Text("One Way")
                }
                .help("Copies to one side of the picture, or out to both")
            }
        case .bokeh:
            control("Size", \.lens.bokehRadius, range: LensEffectSettings.bokehSizes, unit: "%", decimals: 1, logarithmic: false)
                .help("How far out of focus: the size of each disc")
            control("Brightness", \.lens.bokehBrightness, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("How brightly lights open into discs")
            control("Ring", \.lens.bokehRing, range: 0...100, unit: "%", decimals: 0, logarithmic: false)
                .help("Light gathered at each disc's rim, as some lenses draw it")
            row("Shape") {
                StudioPopUp("Shape", selection: Binding(get: { settings.lens.bokehShape }, set: { new in update { $0.lens.bokehShape = new } }), shows: settings.lens.bokehShape.title) {
                    ForEach(BokehShape.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help("The aperture's shape: round wide open, a hexagon of blades, an anamorphic oval, or a cat's eye toward the edges")
            }
        }
    }

    private func flag(_ key: WritableKeyPath<FilterSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } })
    }

    /// The setting put back to its filter's default, as a double-click on a colored slider does.
    /// Face-Aware Liquify's sliders for the face chosen, Photoshop's, one group at a time: all sixteen in a column ran
    /// past the bottom of a laptop's screen. The groups lie one over another, so changing group doesn't resize the panel.
    /// Body Liquify's six sliders: positive slims or lengthens, negative the other way.
    private var bodyLiquifyControls: some View {
        PanelRowStack {
            ForEach(BodyLiquifySliders.all, id: \.key) { slider in
                control(slider.title, slider.key, range: BodyAdjustments.range, unit: "", decimals: 0, logarithmic: false, track: .plain)
            }
            Button("Reset") { update { $0.bodyLiquify = BodyAdjustments() } }.disabled(settings.bodyLiquify.isNeutral)
        }
    }

    private var faceLiquifyControls: some View {
        let count = settings.faceLiquify.faces.count
        return PanelRowStack {
            if count > 1 {
                row("Face") {
                    StudioPopUp("Face", selection: Binding(get: { settings.faceLiquify.selected },
                                                      set: { index in update { $0.faceLiquify.selected = index } }), shows: String(localized: "Face \(settings.faceLiquify.selected + 1)")) {
                        ForEach(0..<count, id: \.self) { Text("Face \($0 + 1)") }
                    }
                }
                .help("The faces are numbered from the picture’s left; each has its own settings")
            }
            Toggle("Show Face Overlay", isOn: Binding(get: { edit?.showsFaceOverlay ?? true },
                                                      set: { edit?.showsFaceOverlay = $0; session.brushRevision += 1 }))
                .help("Outline each face found on the picture, following the sliders; click a face there to choose it")
            // Starting points: each sets a few sliders of the face shown, and the sliders take it from there.
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(FacePreset.all) { preset in
                        Button(preset.title) { update { $0.faceLiquify.current = preset.adjustments } }
                            .buttonStyle(.studio).controlSize(.small)
                    }
                }
                .padding(.bottom, 2).padding(.trailing, 18)
            }
            .scrollIndicators(.never)
            // Those with no room fade out at the edge, which says there are more.
            .mask { HStack(spacing: 0) { Color.black; LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 18) } }
            .help("Presets set this face’s sliders to a starting point; adjust any slider afterwards")
            CompositorSegmentedPicker("Group", selection: $faceGroup, options: FaceLiquifyGroup.allCases) { Text($0.title) }
            ZStack(alignment: .topLeading) {
                ForEach(FaceLiquifyGroup.allCases, id: \.self) { group in
                    PanelRowStack {
                        if group == .eyes {
                            CompositorSegmentedPicker("Eye", selection: $eyeSide, options: FaceEyeSide.allCases) { Text($0.title) }
                                .help("Both eyes together, or one eye’s own share on top: left and right are the picture’s")
                        }
                        ForEach(group.sliders(eye: eyeSide), id: \.key) { slider in
                            control(slider.title, slider.key, range: FaceAdjustments.range, unit: "", decimals: 0, logarithmic: false, track: .plain)
                        }
                    }
                    // Hidden, and out of the way of clicks and Tab.
                    .opacity(group == faceGroup ? 1 : 0)
                    .disabled(group != faceGroup)
                    .accessibilityHidden(group != faceGroup)
                }
            }
            HStack {
                Button("Reset Face") { update { $0.faceLiquify.current = FaceAdjustments() } }
                    .disabled(settings.faceLiquify.current.isNeutral)
                if count > 1 {
                    Button("Reset All") { update { $0.faceLiquify.faces = Array(repeating: FaceAdjustments(), count: count) } }
                        .disabled(settings.faceLiquify.faces.allSatisfy(\.isNeutral))
                }
            }
        }
    }

    static func resetting(_ key: WritableKeyPath<FilterSettings, Double>, in settings: FilterSettings) -> FilterSettings {
        var value = settings
        value[keyPath: key] = FilterSettings()[keyPath: key]
        return value
    }

    static let cyanRedTrack = CameraRawSliderTrack.opposing(NSColor(srgbRed: 0.33, green: 0.58, blue: 0.62, alpha: 1),
                                                            NSColor(srgbRed: 0.73, green: 0.40, blue: 0.38, alpha: 1))
    static let magentaGreenTrack = CameraRawSliderTrack.opposing(NSColor(srgbRed: 0.66, green: 0.44, blue: 0.65, alpha: 1),
                                                                 NSColor(srgbRed: 0.38, green: 0.60, blue: 0.44, alpha: 1))
    static let yellowBlueTrack = CameraRawSliderTrack.opposing(NSColor(srgbRed: 0.77, green: 0.68, blue: 0.38, alpha: 1),
                                                               NSColor(srgbRed: 0.36, green: 0.49, blue: 0.74, alpha: 1))

    /// A slider plus an exact field. Logarithmic sliders give the small values used most most of the travel.
    /// A colored track draws the slider as Camera Raw's, where a double-click on the title or knob resets it. At `neutral` it
    /// changes nothing: the number is faint there, and the track is filled from there.
    private func control(_ title: LocalizedStringResource, _ key: WritableKeyPath<FilterSettings, Double>, range: ClosedRange<Double>,
                         unit: String, decimals: Int, logarithmic: Bool, neutral: Double = 0, track: CameraRawSliderTrack? = nil) -> some View {
        let step = pow(10, Double(decimals))
        let reset = { update { $0 = Self.resetting(key, in: $0) } }
        let quiet = settings[keyPath: key] == neutral
        return HStack(spacing: 10) {
            label(title, quiet: quiet)
                .onTapGesture(count: 2) { if track != nil { reset() } }
                .scrubbable(sensitivity: 1 / step,
                            value: Binding(get: { settings[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } }),
                            range: range)
            if let track {
                CameraRawSlider(value: settings[keyPath: key], range: range, track: track, label: title,
                                help: "\(String(localized: title)). Double-click to reset.", moved: !quiet,
                                onChange: { value in update { $0[keyPath: key] = (value * step).rounded() / step } },
                                onReset: reset)
            } else {
                AppSlider(value: Binding(get: { logarithmic ? log(settings[keyPath: key]) : settings[keyPath: key] },
                                      set: { value in update { $0[keyPath: key] = ((logarithmic ? exp(value) : value) * step).rounded() / step } }),
                       in: logarithmic ? log(range.lowerBound)...log(range.upperBound) : range,
                       origin: !range.contains(neutral) ? nil : !logarithmic ? neutral : neutral > 0 ? log(neutral) : nil)
                    .accessibilityLabel(title)
            }
            TextField(title, value: Binding(get: { settings[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } }),
                      format: .number.precision(.fractionLength(0...decimals)))
                .sliderField(unit, quiet: quiet)
                // Up and Down step it by 1, or less where the range is narrow.
                .arrowSteps(ArrowStep.step(in: range), value: { settings[keyPath: key] }, change: { stepped in
                    update { $0[keyPath: key] = min(range.upperBound, max(range.lowerBound, (stepped * step).rounded() / step)) }
                })
        }
    }
}

/// Gradient Map's two colors, the gradient they make, and Reverse. The colors are swatches like the
/// tool rail's, and open the app's own color picker.
struct GradientMapControls: View {
    @Binding var settings: GradientMapSettings
    /// Opens the color picker on an end: false for Shadows, true for Highlights.
    let pick: (Bool) -> Void

    var body: some View {
        PanelRowStack {
            let ends = settings.ends
            LinearGradient(colors: [color(ends.dark), color(ends.light)], startPoint: .leading, endPoint: .trailing)
                .frame(height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.black.opacity(0.35)) }
                .accessibilityHidden(true)
            HStack(spacing: 20) {
                swatch("Shadows", settings.shadows, help: "Choose the shadows color", label: "Shadows color") { pick(false) }
                swatch("Highlights", settings.highlights, help: "Choose the highlights color", label: "Highlights color") { pick(true) }
                Spacer()
            }
            Toggle("Reverse", isOn: $settings.reversed)
        }
    }

    private func color(_ value: AdjustmentColor) -> Color { Color(.sRGB, red: value.red, green: value.green, blue: value.blue) }

    private func swatch(_ title: LocalizedStringResource, _ value: AdjustmentColor, help: LocalizedStringResource,
                        label: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        return HStack(spacing: 8) {
            Button(action: action) {
                ColorSwatch(color: color(value))
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(label)
            Text(title).rowLabel()
        }
    }
}

private struct LabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// Work in the layer's pixel space even if it is rotated on the canvas.
private struct FillExclusions: View {
    let image: CGImage
    @Binding var boxes: [CGRect]
    @GestureState private var draft: CGRect?

    private func box(_ drag: DragGesture.Value, in size: CGSize) -> CGRect {
        let start = drag.startLocation, end = drag.location
        let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        return rect.standardized.intersection(CGRect(origin: .zero, size: size))
            .applying(CGAffineTransform(scaleX: 1 / size.width, y: 1 / size.height))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Drag over anything the fill should avoid copying.").noteStyle()
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                .background(.black.opacity(0.2))
                .overlay {
                    GeometryReader { proxy in
                        let size = proxy.size
                        Canvas { context, size in
                            for box in boxes + (draft.map { [$0] } ?? []) {
                                let path = Path(box.applying(CGAffineTransform(scaleX: size.width, y: size.height)))
                                context.fill(path, with: .color(.red.opacity(0.4)))
                                context.stroke(path, with: .color(.white), lineWidth: 1)
                            }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 2)
                            .updating($draft) { drag, state, _ in state = box(drag, in: size) }
                            .onEnded { drag in
                                let area = box(drag, in: size)
                                if !area.isEmpty { boxes.append(area) }
                            })
                    }
                }
                .frame(maxHeight: 300)
            HStack {
                Button("Undo Last") { boxes.removeLast() }
                Button("Clear All") { boxes = [] }
            }
            .disabled(boxes.isEmpty)
        }
        .padding(.top, 6)
    }
}

/// Face-Aware Liquify's sliders, in Photoshop's groups.
enum FaceLiquifyGroup: String, CaseIterable {
    case eyes = "Eyes", nose = "Nose", mouth = "Mouth", faceShape = "Face Shape"
    var title: String { rawValue.localized }

    /// The group's sliders; the eyes' are both eyes' own, or one eye's share on top of them.
    func sliders(eye: FaceEyeSide = .both) -> [(title: LocalizedStringResource, key: WritableKeyPath<FilterSettings, Double>)] {
        switch self {
        case .eyes:
            switch eye {
            case .both: [("Eye Size", \.faceLiquify.current.eyeSize), ("Eye Height", \.faceLiquify.current.eyeHeight),
                         ("Eye Width", \.faceLiquify.current.eyeWidth), ("Eye Tilt", \.faceLiquify.current.eyeTilt),
                         ("Eye Distance", \.faceLiquify.current.eyeDistance)]
            case .left: [("Eye Size", \.faceLiquify.current.leftEye.size), ("Eye Height", \.faceLiquify.current.leftEye.height),
                         ("Eye Width", \.faceLiquify.current.leftEye.width), ("Eye Tilt", \.faceLiquify.current.leftEye.tilt)]
            case .right: [("Eye Size", \.faceLiquify.current.rightEye.size), ("Eye Height", \.faceLiquify.current.rightEye.height),
                          ("Eye Width", \.faceLiquify.current.rightEye.width), ("Eye Tilt", \.faceLiquify.current.rightEye.tilt)]
            }
        case .nose: [("Nose Height", \.faceLiquify.current.noseHeight), ("Nose Width", \.faceLiquify.current.noseWidth)]
        case .mouth: [("Smile", \.faceLiquify.current.smile), ("Upper Lip", \.faceLiquify.current.upperLip),
                      ("Lower Lip", \.faceLiquify.current.lowerLip), ("Mouth Width", \.faceLiquify.current.mouthWidth),
                      ("Mouth Height", \.faceLiquify.current.mouthHeight)]
        case .faceShape: [("Forehead", \.faceLiquify.current.forehead), ("Chin Height", \.faceLiquify.current.chinHeight),
                          ("Jawline", \.faceLiquify.current.jawline), ("Face Width", \.faceLiquify.current.faceWidth)]
        }
    }
}

/// Which eye the Eyes sliders move: both, or the one on the picture's left or right.
enum FaceEyeSide: String, CaseIterable {
    case both = "Both", left = "Left", right = "Right"
    var title: String { rawValue.localized }
}

/// Body Liquify's sliders.
enum BodyLiquifySliders {
    static let all: [(title: LocalizedStringResource, key: WritableKeyPath<FilterSettings, Double>)] = [
        ("Waist", \.bodyLiquify.waist), ("Shoulders", \.bodyLiquify.shoulders), ("Arms", \.bodyLiquify.arms),
        ("Legs", \.bodyLiquify.legs), ("Leg Length", \.bodyLiquify.legLength), ("Head Size", \.bodyLiquify.headSize)]
}
