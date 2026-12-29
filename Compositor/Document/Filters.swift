import AppKit
import CoreImage
import Observation

/// Filters from the Filter menu. Each runs on the active image layer, inside the selection if
/// there is one, with a live preview and one undo step on OK.
nonisolated enum FilterKind: String, CaseIterable, Sendable {
    case gaussianBlur = "Gaussian Blur"
    case motionBlur = "Motion Blur"
    case progressiveBlur = "Progressive Blur"
    case sharpen = "Sharpen"
    case reduceNoise = "Reduce Noise"
    case addNoise = "Add Noise"
    case vignette = "Vignette"
    case bloomGlow = "Bloom / Glow"
    case diffusionFilter = "Diffusion Filter"
    case pixelate = "Pixelate"
    case dither = "Dither"
    case retroPrint = "Retro Print"
    case scanlines = "Scanlines"
    case rgbSplit = "RGB Split"
    case lensEffects = "Lens Effects"
    case tonalContrast = "Tonal Contrast"
    case volumetricLight = "Volumetric Light"
    case rimLight = "Rim Light"
    case lightWrap = "Light Wrap"
    case relight = "Lighting Effects"
    case lensCorrection = "Lens Correction"
    case faceLiquify = "Face-Aware Liquify"
    case bodyLiquify = "Body Liquify"
    case cameraRaw = "Camera Raw Filter"
    case removeBackground = "Remove Background"
    case contentAwareFill = "Content-Aware Fill"
    case curves = "Curves"
    case exposure = "Exposure"
    case gradientMap = "Gradient Map"
    case grain = "Grain"
    case blackWhite = "Black & White"
    case colorBalance = "Color Balance"
    case colorLookup = "Color Lookup"
    var title: String { rawValue.localized }
    var isAutomatic: Bool { self == .contentAwareFill || self == .removeBackground }
    /// The Filter menu's own filters, which Last Filter can run again; not Content-Aware Fill or the Image menu's.
    var repeatsAsLastFilter: Bool { self != .contentAwareFill && !isImageAdjustment }
    /// Filters made wholly in Core Image, which works at 16 bits as readily as at 8, and those whose own code does too: a
    /// 16-bit layer runs them once, on its 16-bit pixels, rather than several times through `DeepLayer.run`.
    var runsAtSixteenBits: Bool {
        self == .gaussianBlur || self == .motionBlur || self == .progressiveBlur || self == .bloomGlow || self == .lensEffects
            || self == .sharpen || self == .diffusionFilter || self == .tonalContrast || self == .reduceNoise || self == .rimLight || self == .lightWrap || self == .relight || self == .volumetricLight || self == .faceLiquify || self == .bodyLiquify
    }
    /// Filters whose output channels each depend on all three input channels (Camera Raw with Geometry, and the ones that
    /// work from brightness), which a 16-bit layer runs the slower, channel-by-channel way (`DeepLayer.run`).
    var mixesChannels: Bool {
        self == .cameraRaw || self == .scanlines || self == .retroPrint
    }
    /// For the color adjustments whose channels mix, their color lookup, to apply to a 16-bit layer
    /// (`LayerAdjustment.sixteenBitLookup`); nil for the rest.
    func sixteenBitLookup(_ settings: FilterSettings) -> (cube: Data, dimension: Int)? {
        var adjustment: LayerAdjustment
        switch self {
        case .blackWhite: adjustment = LayerAdjustment(kind: .blackWhite); adjustment.blackWhite = settings.blackWhite
        case .colorBalance: adjustment = LayerAdjustment(kind: .colorBalance); adjustment.colorBalance = settings.colorBalance
        case .gradientMap: adjustment = LayerAdjustment(kind: .gradientMap); adjustment.gradientMap = settings.gradientMap
        case .colorLookup: adjustment = LayerAdjustment(kind: .colorLookup); adjustment.colorLook = settings.colorLook
        default: return nil
        }
        return adjustment.sixteenBitLookup
    }
    /// Color adjustments: in the Image menu (and editable as adjustment layers), not under Filter.
    var isImageAdjustment: Bool {
        self == .curves || self == .exposure || self == .gradientMap || self == .grain
            || self == .blackWhite || self == .colorBalance || self == .colorLookup
    }
}

/// Remove Background's two ways of working: Apple's own subject mask on its own, or that mask refined against the
/// layer's detail, which recovers hair and fur but takes longer.
nonisolated enum BackgroundQuality: String, CaseIterable, Sendable {
    case basic = "Basic"
    case advanced = "Advanced"
    var title: String { rawValue.localized }
}

/// Bloom / Glow's ways of glowing: the picture's own light spread evenly, or its light sources shining, each with a bright
/// core and a long, thinning halo in its own color.
nonisolated enum BloomStyle: String, Codable, CaseIterable, Sendable {
    case soft = "Soft"
    case lights = "Light Sources"
    var title: String { rawValue.localized }
}

/// Every filter's settings; each filter reads only its own.
nonisolated struct FilterSettings: Equatable, Sendable {
    /// Rectangles in the fill preview's unit square, local to this edit.
    var fillExclusions: [CGRect] = []
    /// Gaussian Blur radius in layer pixels (the blur's standard deviation), 0.1–250.
    var radius: Double = 5
    /// Gaussian Blur keeps every pixel's transparency: only the colors blur, from the layer's own pixels, so its
    /// outline stays where it is instead of softening and spreading.
    var preserveTransparency = false
    /// Motion Blur direction in degrees, counterclockwise from horizontal as in Photoshop, −90–90.
    var angle: Double = 0
    /// Motion Blur streak length in layer pixels, 1–2000.
    var distance: Double = 10
    /// Progressive Blur: the blur at the start of its line and at its end, in layer pixels (a Gaussian blur's radius),
    /// 0–250, changing evenly between them.
    var progressiveFrom: Double = 0
    var progressiveTo: Double = 20
    /// Where it runs, in document coordinates, set by dragging on the canvas: `progressiveFrom` at `progressiveStart`,
    /// `progressiveTo` at `progressiveEnd` and past it. Nil until the filter places it on the layer.
    var progressiveStart: CGPoint?
    var progressiveEnd: CGPoint?
    /// Radial: from the start outwards to the circle through the end, rather than along the line.
    var progressiveRadial = false
    /// From and To the other way round.
    var progressiveInverted = false
    /// Add Noise strength as Photoshop's percentage, 0.1–400.
    var amount: Double = 10
    /// Add Noise distribution: Gaussian (more speckled) instead of Uniform.
    var gaussian = false
    /// Add Noise changes brightness only, the same amount on every channel.
    var monochromatic = false
    /// Standalone vignette: edge color, strength, and shape of its falloff.
    var vignetteAmount: Double = 35
    var vignetteColor = AdjustmentColor(red: 0, green: 0, blue: 0)
    var vignetteMidpoint: Double = 50
    var vignetteRoundness: Double = 100
    var vignetteFeather: Double = 60
    var vignetteHighlights: Double = 25
    /// Bloom / Glow: strength, blur radius in layer pixels and the brightness that starts the glow.
    var bloomAmount: Double = 40
    var bloomRadius: Double = 24
    var bloomThreshold: Double = 0
    var bloomStyle = BloomStyle.soft
    /// Sharpen: how much of the detail to add back, 0–300%, and how fine it is, 0.1–20 layer pixels.
    var sharpenAmount: Double = 100
    var sharpenRadius: Double = 1
    /// Reduce Noise, as Camera Raw's noise reduction: how much grain is smoothed from the brightness, how much fine
    /// texture is kept from it, and how much colored speckle is smoothed, each 0–100.
    var reduceNoiseLuminance: Double = 50
    var reduceNoiseDetail: Double = 50
    var reduceNoiseColor: Double = 50
    /// Tonal Contrast: one local-detail radius and separate tonal strengths.
    var tonalAmount: Double = 50
    var tonalRadius: Double = 16
    var tonalShadows: Double = 40
    var tonalMidtones: Double = 60
    var tonalHighlights: Double = 30
    /// RGB Split: how far the spectrum spreads (red one way, blue the other, green staying), and how far it smears into
    /// streaks, in layer pixels; for Radial, at `rgbSplitReach` from the center, less nearer it and more beyond.
    var rgbSplitDistance: Double = 10
    var rgbSplitBlur: Double = 0
    /// Linear's direction, in degrees counterclockwise from horizontal.
    var rgbSplitAngle: Double = 0
    /// Radial: outwards from `rgbSplitCenter` (document coordinates, set by clicking the canvas) instead of along the
    /// angle. Reach is how far from the center the full distance applies, in document pixels: half the layer's
    /// visible diagonal when the filter opens.
    var rgbSplitRadial = false
    var rgbSplitCenter: CGPoint?
    var rgbSplitReach: Double = 1000
    /// Lens Correction's Remove Distortion, −100–100: positive straightens barrel distortion
    /// (lines bowing outward), negative straightens pincushion (lines bowing inward).
    var distortion: Double = 0
    var lens = LensEffectSettings()
    var diffusion = DiffusionFilterSettings()
    var rimLight = RimLightSettings()
    var lightWrap = LightWrapSettings()
    var relight = RelightSettings()
    var volumetric = VolumetricLightSettings()
    var curves = CurvesSettings()
    var exposure = ExposureSettings()
    var gradientMap = GradientMapSettings()
    var grain = GrainSettings()
    var blackWhite = BlackWhiteSettings()
    var colorBalance = ColorBalanceSettings()
    var colorLook = ColorLookSettings()
    var dither = DitherSettings()
    var retroPrint = RetroPrintSettings()
    var scanlines = ScanlinesSettings()
    /// Pixelate: a block's side, in canvas pixels.
    var pixelSize: Double = 16
    var cameraRaw = CameraRawSettings()
    /// The preset last put on in Camera Raw's panel, for its Amount to change.
    var cameraRawPreset: CameraRawPresetUse?
    /// Remove Background: Basic is the quick subject mask; Advanced refines it (see the three settings below).
    var backgroundQuality: BackgroundQuality = .basic
    /// Remove Background: how far the mask is pulled onto the image's own edges (0 off, in layer pixels).
    var refineEdges: Double = 12
    /// Remove Background: pushes the mask's grays toward black and white, 0–100, clearing haze in thin areas.
    var matteContrast: Double = 25
    /// Remove Background: contracts (negative) or expands (positive) the mask edge, in layer pixels.
    var shiftEdge: Double = 0
    /// Face-Aware Liquify: each face's sliders. The faces themselves are found as the panel opens (`FilterEdit.faces`).
    var faceLiquify = FaceLiquifySettings()
    /// Body Liquify's sliders, for every body found as the panel opens (`FilterEdit.bodies`).
    var bodyLiquify = BodyAdjustments()
    /// Light Sources starts with a threshold that picks lights out, unless there's one already; Soft lets every brightness
    /// glow, as it always has.
    mutating func setBloomStyle(_ style: BloomStyle) {
        guard style != bloomStyle else { return }
        bloomStyle = style
        if style == .lights, bloomThreshold == 0 { bloomThreshold = Self.lightsThreshold }
        else if style == .soft, bloomThreshold == Self.lightsThreshold { bloomThreshold = 0 }
    }
    static let lightsThreshold: Double = 70
    var normalized: Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        var result = self
        result.radius = clamp(radius, 0.1...250, 5)
        result.angle = clamp(angle, -90...90, 0)
        result.distance = clamp(distance, 1...2000, 10)
        result.progressiveFrom = clamp(progressiveFrom, 0...250, 0)
        result.progressiveTo = clamp(progressiveTo, 0...250, 20)
        result.amount = clamp(amount, 0.1...400, 10)
        result.vignetteAmount = clamp(vignetteAmount, 0...100, 35)
        result.vignetteColor = vignetteColor.clamped
        result.vignetteMidpoint = clamp(vignetteMidpoint, 0...100, 50)
        result.vignetteRoundness = clamp(vignetteRoundness, -100...100, 100)
        result.vignetteFeather = clamp(vignetteFeather, 0...100, 60)
        result.vignetteHighlights = clamp(vignetteHighlights, 0...100, 25)
        result.bloomAmount = clamp(bloomAmount, 0...100, 40)
        result.bloomRadius = clamp(bloomRadius, 1...150, 24)
        result.bloomThreshold = clamp(bloomThreshold, 0...100, 0)
        result.sharpenAmount = clamp(sharpenAmount, 0...300, 100)
        result.sharpenRadius = clamp(sharpenRadius, 0.1...20, 1)
        result.reduceNoiseLuminance = clamp(reduceNoiseLuminance, 0...100, 50)
        result.reduceNoiseDetail = clamp(reduceNoiseDetail, 0...100, 50)
        result.reduceNoiseColor = clamp(reduceNoiseColor, 0...100, 50)
        result.colorLook = colorLook.normalized
        result.tonalAmount = clamp(tonalAmount, 0...100, 50)
        result.tonalRadius = clamp(tonalRadius, 1...100, 16)
        result.tonalShadows = clamp(tonalShadows, -100...100, 40)
        result.tonalMidtones = clamp(tonalMidtones, -100...100, 60)
        result.tonalHighlights = clamp(tonalHighlights, -100...100, 30)
        result.distortion = clamp(distortion, -100...100, 0)
        result.rgbSplitDistance = clamp(rgbSplitDistance, 0...200, 10)
        result.rgbSplitBlur = clamp(rgbSplitBlur, 0...400, 0)
        result.rgbSplitAngle = clamp(rgbSplitAngle, -180...180, 0)
        result.rgbSplitReach = clamp(rgbSplitReach, 1...100_000, 1000)
        result.refineEdges = clamp(refineEdges, 0...40, 12)
        result.matteContrast = clamp(matteContrast, 0...100, 25)
        result.shiftEdge = clamp(shiftEdge, -10...10, 0)
        result.pixelSize = clamp(pixelSize, Pixelate.sizeRange, 16)
        result.exposure = exposure.normalized
        result.gradientMap = gradientMap.normalized
        result.grain = grain.normalized
        result.dither = dither.normalized
        result.retroPrint = retroPrint.normalized
        result.scanlines = scanlines.normalized
        result.lens = lens.normalized
        result.diffusion = diffusion.normalized
        result.rimLight = rimLight.normalized
        result.lightWrap = lightWrap.normalized
        result.relight = relight.normalized
        result.volumetric = volumetric.normalized
        result.cameraRaw = cameraRaw.normalized
        result.faceLiquify = faceLiquify.normalized
        result.bodyLiquify = bodyLiquify.normalized
        return result
    }
}

/// Sides of a layer, in its own pixels (top is row 0).
nonisolated struct LayerSides: OptionSet, Sendable {
    let rawValue: Int
    static let left = Self(rawValue: 1), right = Self(rawValue: 2), top = Self(rawValue: 4), bottom = Self(rawValue: 8)
}

nonisolated struct FilterJob: @unchecked Sendable {
    let kind: FilterKind
    var image: CGImage
    var settings: FilterSettings
    /// Pixels in `image` per original layer pixel, so a downscaled preview blurs proportionally less.
    var scale: CGFloat
    let selection: SelectionClip?
    var mapping: CGAffineTransform
    /// One seed for the whole edit so previews and OK give the same grain.
    var seed: UInt32 = 0
    /// Lens Effects' measure, in this image's pixels: the whole document's longer side, when the image is only part of
    /// it. Nil: the image's own.
    var lensSide: CGFloat?
    /// Vignette on an empty layer: the canvas, in the document, which it frames and fills. Otherwise the vignette
    /// frames the layer's own pixels and recolors only those.
    var canvas: CGRect? = nil
    /// The image's sides at the canvas's edge, which Gaussian and Motion Blur carry on past instead of fading.
    var canvasSides: LayerSides = []
    /// For an adjustment layer, the part of `image` within the canvas, when it isn't all of it: `canvasSides` are this
    /// part's, and nothing past them is blurred in.
    var canvasPart: CGRect? = nil
    /// Canvas-space origin used by live adjustment layers so partial redraws keep one noise field.
    var noiseOrigin: CGPoint = .zero
    /// A 16-bit layer's pixels, for a filter that works on them as they are (`FilterKind.runsAtSixteenBits`): rendered at 16 bits.
    var sixteenBit = false
    /// Face-Aware Liquify: the faces, in the layer's own pixels (`scale` takes them into `image`'s).
    var faces: [FaceLandmarks] = []
    /// Body Liquify: the bodies, in the layer's own pixels (`scale` takes them into `image`'s).
    var bodies: [BodyPose] = []
    /// Light Wrap: the picture beneath the layer, and the layer's shape on it.
    var backdrop: LightWrapBackdrop? = nil
    /// Camera Raw's Option-drag clipping view. Preview only; committing leaves this nil.
    var cameraRawClipping: CameraRawClipping? = nil
    /// Persistent histogram clipping indicators. Preview only; committing leaves these off.
    var showsShadowClipping = false
    var showsHighlightClipping = false
    /// What Camera Raw's adaptive sliders read from `image`, when known already: measured once for a session's previews.
    var cameraRawBrightness: CameraRawTables.Brightness? = nil
    /// The photo with its lens's faults taken out, kept for the panel's other sliders. Preview only.
    var cameraRawLensCache: CameraRawLensCache? = nil
    /// Preview only: the CPU remains the reference for OK, export, and unsupported GPU paths.
    var cameraRawUsesGPU = false
    /// Point-color range preview. −1 leaves the grade alone.
    var visualizesPointColor = -1
    /// Option-drag on Sharpening Masking. Preview only.
    var showsSharpenMask = false
    /// What Camera Raw's scope is to count of the picture. Preview only.
    var scopes = ScopeRequest()

    /// Reads a copy of its picture `factor` the size instead, and returns it: `kept` when that's near enough the size. One made
    /// is made by `smoothing` as the canvas would show the picture that small: with every third pixel only, hair was drawn
    /// harder and broken while a slider was held, and jumped back once it was let go.
    mutating func shrink(by factor: CGFloat, or kept: CGImage?, smoothing: GPUCanvasRenderer?) throws -> CGImage {
        let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
        let small: CGImage
        if let kept, kept.width >= width * 9 / 10, kept.width <= width * 5 / 4 {
            small = kept
        } else if let made = smoothing?.smaller(image, width: width, height: height) {
            small = made
        } else {
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            context.interpolationQuality = .high
            context.setBlendMode(.copy)
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let made = context.makeImage() else { throw ExportError.render }
            small = made
        }
        read(small)
        return small
    }
    /// Reads `small`, a copy of its picture, in its place.
    mutating func read(_ small: CGImage) {
        let across = CGFloat(image.width) / CGFloat(small.width), down = CGFloat(image.height) / CGFloat(small.height)
        if kind == .cameraRaw { settings.cameraRaw = settings.cameraRaw.forCopy(at: scale / across, of: scale) }
        scale /= across
        mapping = CGAffineTransform(scaleX: across, y: down).concatenating(mapping)
        image = small
        cameraRawUsesGPU = small.width * small.height >= MetalCameraRawLookup.minimumPixels
    }
}

nonisolated enum PixelFilter {
    /// The filter and the live adjustment layer use the same light sources and falloff.
    static func bloom(_ image: CIImage, radius: CGFloat, amount: Double, threshold: Double, style: BloomStyle = .soft,
                      onCanvas: Bool = false) throws -> CIImage {
        guard amount > 0 else { return image }
        if style == .lights { return try MetalGlow.bloom(image, radius: radius, amount: amount, threshold: threshold, inSteps: !onCanvas) }
        let extent = image.extent, intensity = amount / 50
        guard threshold > 0 else {
            return image.applyingFilter("CIBloom", parameters: [
                kCIInputRadiusKey: radius, kCIInputIntensityKey: intensity
            ]).cropped(to: extent)
        }

        // Fade in over ten percentage points above the cutoff. At 100% keep white and HDR lights.
        let cutoff = min(0.999, threshold / 100), gain = 1 / min(0.1, 1 - cutoff)
        let luminance = CIVector(x: 0.2126 * gain, y: 0.7152 * gain, z: 0.0722 * gain, w: 0)
        let bias = -cutoff * gain
        let mask = image.settingAlphaOne(in: extent).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": luminance, "inputGVector": luminance, "inputBVector": luminance,
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
        ]).applyingFilter("CIColorClamp")

        // Mask the sources before blurring so a light can still spill onto a dark neighbor. Fill the
        // excluded part of each blur with the original pixel, keeping even a faint halo over midtones.
        let lights = image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: mask
        ]).applyingGaussianBlur(sigma: radius)
        let coverage = mask.applyingGaussianBlur(sigma: radius).settingAlphaOne(in: extent)
        let kept = CIImage.empty().applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: coverage
        ])
        let spread = lights.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: kept])
            .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: image])
        // Amount goes up to twice the spread. A constant CIColor would clip it at one.
        let strength = CIImage.black.applyingFilter("CIColorMatrix", parameters: [
            "inputBiasVector": CIVector(x: intensity, y: intensity, z: intensity, w: 0)
        ])
        let result = spread.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: strength
        ]).cropped(to: extent)
        // A strong halo can fill a transparent gap. Cap its coverage without clipping HDR light.
        guard intensity > 1 else { return result }
        return result.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: -65504, y: -65504, z: -65504, w: 0),
            "inputMaxComponents": CIVector(x: 65504, y: 65504, z: 65504, w: 1)
        ])
    }

    /// How much smaller `addGlow` works: as far as its blur allows, but never less than a pixel across. A picture a few
    /// pixels wide and very tall squeezed to a sliver can hang the GPU, as it did Lens Effects' (`LensSize`).
    static func glowShrink(sigma: Double, width: Int, height: Int) -> Double {
        max(1, min((sigma / 4).rounded(.down), Double(min(width, height))))
    }

    /// Blur the light at a fraction of its size, then add it back within the layer's original alpha.
    static func addGlow(to result: CGContext, from source: CIImage, sigma: Double, amount: Double) throws {
        let shrink = glowShrink(sigma: sigma, width: result.width, height: result.height)
        let blurred = source.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: 1 / shrink, y: 1 / shrink))
            .applyingGaussianBlur(sigma: sigma / shrink)
            .transformed(by: CGAffineTransform(scaleX: shrink, y: shrink))
            .cropped(to: source.extent)
        let bloom = try BrushRaster.copy(try PixelAdjust.render(blurred, width: result.width, height: result.height, isMask: false))
        guard let pixels = result.data, let light = bloom.data, bloom.bytesPerRow == result.bytesPerRow else { throw ExportError.render }
        dither_glow(pixels.assumingMemoryBound(to: UInt8.self), light.assumingMemoryBound(to: UInt8.self),
                    result.width, result.height, result.bytesPerRow, Float(amount))
    }

    /// `image` cropped to the pixels that are actually there, with the transform that keeps them in place: a blur
    /// is given generous room to spread, and whatever it leaves empty is cut away again.
    static func trimmed(_ image: CGImage, placed: LayerTransform) throws -> (image: CGImage, transform: LayerTransform) {
        guard let crop = try trimCrop(image), let cropped = image.cropping(to: crop) else { return (image, placed) }
        return (cropped, trimmedTransform(placed, crop: crop, width: image.width, height: image.height))
    }
    /// The part of `image` with anything in it, or nil when that's all of it (or nothing).
    static func trimCrop(_ image: CGImage) throws -> CGRect? {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: full, mask: false, context: context)
        guard let data = context.data else { throw ExportError.render }
        var edges = [Int](repeating: 0, count: 4)
        brush_alpha_bounds(data.assumingMemoryBound(to: UInt8.self), image.width, image.height, context.bytesPerRow, &edges)
        let crop = CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1])
        return crop.width >= 1 && crop.height >= 1 && crop != full ? crop : nil
    }
    /// The transform placing `crop` of an image `width` × `height` that was placed by `placed`.
    static func trimmedTransform(_ placed: LayerTransform, crop: CGRect, width: Int, height: Int) -> LayerTransform {
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        var result = placed
        result.size = CGSize(width: crop.width * placed.size.width / full.width,
                             height: crop.height * placed.size.height / full.height)
        let toDocument = BrushRaster.pixelToDocument(placed, width: width, height: height)
        let middle = CGPoint(x: crop.midX, y: crop.midY).applying(toDocument)
        result.origin = CGPoint(x: middle.x - result.size.width / 2, y: middle.y - result.size.height / 2)
        return result
    }

    /// `CIMotionBlur`'s radius per pixel of streak length. Photoshop smears evenly along the whole
    /// distance; Core Image tapers like a Gaussian whose spread is about its radius (measured on a
    /// single dot). An even streak of length d spreads d / √12, so this radius matches its spread.
    static let motionRadiusPerPixel = 1 / 12.0.squareRoot()
    /// Remove Distortion at ±100 moves the image's corners by this share of their distance from the center.
    static let lensStrength = 0.35

    /// The image with its edge pixels carried on past `sides`, as Photoshop's blurs do at the canvas's edge: there
    /// is nothing clear beyond it to blur into, so a picture filling the canvas keeps solid edges. Past its other
    /// sides it stays clear, and a blur spreads into that.
    static func extending(_ image: CIImage, past sides: LayerSides, of extent: CGRect) -> CIImage {
        guard !sides.isEmpty else { return image }
        // Far enough for any blur; Core Image's y axis points up, so the layer's top is the extent's maxY.
        let far: CGFloat = 100_000
        var region = extent
        if sides.contains(.left) { region.origin.x -= far; region.size.width += far }
        if sides.contains(.right) { region.size.width += far }
        if sides.contains(.bottom) { region.origin.y -= far; region.size.height += far }
        if sides.contains(.top) { region.size.height += far }
        return image.clampedToExtent().cropped(to: region)
    }

    /// RGB Split: the layer dispersed on the GPU (see `MetalDispersion`), in the job's pixels.
    static func rgbSplit(_ job: FilterJob, settings: FilterSettings) throws -> CGImage {
        let width = job.image.width, height = job.image.height
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(job.image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        let distance = settings.rgbSplitDistance * job.scale, blur = settings.rgbSplitBlur * job.scale
        guard distance > 0 || blur > 0 else { return job.image }
        guard let gpu = MetalDispersion.shared else { throw ExportError.render }
        // The center and reach, from the document into this image's pixels (rows top-down).
        let toPixels = job.mapping.inverted()
        let center = settings.rgbSplitCenter?.applying(toPixels) ?? CGPoint(x: Double(width) / 2, y: Double(height) / 2)
        let reach = settings.rgbSplitReach * hypot(toPixels.a, toPixels.b)
        let angle = settings.rgbSplitAngle * .pi / 180
        let sides = job.canvasSides
        // Enough samples that neighbors sit a pixel or two apart, within what the GPU does at once.
        let spread = settings.rgbSplitRadial ? distance * 2 : distance, smear = settings.rgbSplitRadial ? blur * 2 : blur
        try gpu.run(context, MetalDispersion.Parameters(
            center: SIMD2(Float(center.x), Float(center.y)),
            // Rows run top-down here, so up on screen is a smaller row.
            direction: SIMD2(Float(cos(angle)), Float(-sin(angle))),
            distance: Float(distance), blur: Float(blur), reach: Float(reach), radial: settings.rgbSplitRadial ? 1 : 0,
            sides: (sides.contains(.left) ? 1 : 0) | (sides.contains(.right) ? 2 : 0) | (sides.contains(.top) ? 4 : 0)
                | (sides.contains(.bottom) ? 8 : 0),
            spectral: distance > 0 ? UInt32(min(32, max(3, Int(spread)))) : 1,
            smear: blur > 0 ? UInt32(min(24, max(2, Int(smear / 2)))) : 1))
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// Reduce Noise on premultiplied RGBA, 8 bits a channel or 16, in place: Camera Raw's noise reduction on its own, its contrast and color
    /// smoothness at their defaults. The filter, and a Reduce Noise layer on the canvas (`GPUReduceNoise`).
    static func reduceNoise(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, settings: FilterSettings,
                            scale: CGFloat, sixteenBit: Bool = false) {
        _ = MetalNonlocalMeans.installed
        (sixteenBit ? adjust_camera_raw_detail_16 : adjust_camera_raw_detail)(
                                 pixels, width, height, bytesPerRow, 0, 0, 0, 0, settings.reduceNoiseLuminance, settings.reduceNoiseDetail,
                                 0, settings.reduceNoiseColor, 50, 50, scale)
    }

    /// `image`, a 16-bit layer's pixels, through `operation`, which works at 16 bits; an HDR layer's with each highlight
    /// divided down to within white for it.
    private static func atSixteenBits(_ image: CGImage, _ operation: (CGImage) throws -> CGImage) throws -> CGImage {
        DeepLayer.isHDR(image) ? try DeepLayer.normalizing(image, through: operation) : try operation(image)
    }

    static func run(_ job: FilterJob) throws -> CGImage {
        let settings = job.settings.normalized
        let width = job.image.width, height = job.image.height
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        // Not clamped: a blur softens the layer's edges and spreads into the room made for it, rather than
        // smearing the border outwards and stopping at it.
        var edges = CIImage(cgImage: job.image), area = extent
        if let part = job.canvasPart {
            // Rows count down from the top; Core Image's y points up.
            area = CGRect(x: part.minX, y: CGFloat(height) - part.maxY, width: part.width, height: part.height)
            edges = edges.cropped(to: area)
        }
        let image: CGImage
        switch job.kind {
        case .faceLiquify:
            // Held still outside a selection, a soft edge partly, as Liquify is, rather than blended back in through it
            // after (below), which would leave a seam where a moved edge met the unmoved picture.
            let freedom = try job.selection.map {
                try FaceLiquify.freedom($0, width: job.image.width, height: job.image.height, pixelToDocument: job.mapping)
            }
            return try FaceLiquify.apply(settings.faceLiquify, faces: job.faces.map { $0.scaled(by: job.scale) }, to: job.image,
                                         freedom: freedom)
        case .bodyLiquify:
            let freedom = try job.selection.map {
                try FaceLiquify.freedom($0, width: job.image.width, height: job.image.height, pixelToDocument: job.mapping)
            }
            return try BodyLiquify.apply(settings.bodyLiquify, bodies: job.bodies.map { $0.scaled(by: job.scale) }, to: job.image,
                                         freedom: freedom)
        case .curves: image = try settings.curves.apply(job.image)
        case .exposure: image = try settings.exposure.apply(job.image)
        case .gradientMap: image = try settings.gradientMap.apply(job.image)
        case .blackWhite: image = try settings.blackWhite.apply(job.image)
        case .colorBalance: image = try settings.colorBalance.apply(job.image)
        case .colorLookup: image = try ColorLook.apply(settings.colorLook, to: job.image)
        case .cameraRaw: image = try settings.cameraRaw.apply(job.image, clipping: job.cameraRawClipping, scale: job.scale, seed: job.seed,
                                                                visualizePointColor: job.visualizesPointColor, sharpenMask: job.showsSharpenMask,
                                                                brightness: job.cameraRawBrightness, usesGPU: job.cameraRawUsesGPU,
                                                                sixteenBit: job.sixteenBit, place: job.mapping, lensCache: job.cameraRawLensCache)
        // Grain sits in layer pixels; the job's seed gives each application its own pattern.
        case .grain: image = try settings.grain.apply(job.image, unitsPerPixel: 1 / job.scale, seed: job.seed)
        case .dither: image = try settings.dither.apply(job.image)
        case .retroPrint: image = try settings.retroPrint.apply(job.image, seed: job.seed)
        case .scanlines: image = try settings.scanlines.apply(job.image)
        case .pixelate:
            // The canvas's grid in this image's pixels: its corner, and a canvas pixel's width here.
            let toPixels = job.mapping.inverted()
            image = try Pixelate.apply(job.image, cell: settings.pixelSize * hypot(toPixels.a, toPixels.b),
                                       origin: CGPoint.zero.applying(toPixels))
        case .removeBackground:
            image = try SubjectRemoval.run(job.image, settings: settings)
        case .contentAwareFill:
            image = try ContentFill.run(job)
        case .gaussianBlur:
            let source = settings.preserveTransparency ? edges : extending(edges, past: job.canvasSides, of: area)
            var blurred = source.applyingGaussianBlur(sigma: settings.radius * job.scale)
            if settings.preserveTransparency {
                // Each color from the layer's own pixels: dividing by the blurred alpha takes out the pull of the
                // clear ones around them, which would otherwise darken and thin the colors near the outline. Then
                // the original alpha, so the outline doesn't move.
                blurred = blurred.unpremultiplyingAlpha().settingAlphaOne(in: extent)
                    .applyingFilter("CIBlendWithAlphaMask", parameters: [
                        kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: edges,
                    ])
            }
            image = try render(blurred.cropped(to: extent), job: job)
        case .progressiveBlur:
            image = try render(progressivelyBlurred(edges, job: job, settings: settings, extent: extent, area: area).cropped(to: extent), job: job)
        case .rgbSplit: image = try rgbSplit(job, settings: settings)
        case .lensEffects:
            let side = job.lensSide ?? CGFloat(max(job.image.width, job.image.height))
            image = try settings.lens.apply(to: job.image, side: side) { try render($0, width: $1, height: $2, job: job) }
        case .diffusionFilter:
            image = try DiffusionFiltering.apply(settings.diffusion, to: job.image, sixteenBit: job.sixteenBit)
        case .rimLight:
            image = try render(RimLighting.apply(to: CIImage(cgImage: job.image), source: job.image, settings: settings.rimLight), job: job)
        case .lightWrap:
            // With nothing beneath the layer there is no light to wrap it in.
            guard let backdrop = job.backdrop else { return job.image }
            image = try render(LightWrapping.apply(to: CIImage(cgImage: job.image), mapping: job.mapping, backdrop: backdrop,
                                                   settings: settings.lightWrap), job: job)
        case .relight:
            // Each lamp from the document into this image's unit square (across, rows running down).
            let lights = settings.relight.lamps.map { lamp -> CGPoint in
                guard let position = lamp.position else { return Relighting.defaultLight }
                let pixel = position.applying(job.mapping.inverted())
                return CGPoint(x: pixel.x / CGFloat(width), y: pixel.y / CGFloat(height))
            }
            image = try render(Relighting.apply(to: CIImage(cgImage: job.image), source: job.image, settings: settings.relight,
                                                lights: lights), job: job)
        case .volumetricLight:
            // The light from the document into this image's pixels (rows top-down), then Core Image's (y up).
            let pixel = settings.volumetric.center?.applying(job.mapping.inverted())
                ?? VolumetricLighting.brightestPoint(in: job.image)
            image = try render(VolumetricLighting.apply(to: CIImage(cgImage: job.image), source: job.image, settings: settings.volumetric,
                                                        light: CGPoint(x: pixel.x, y: Double(height) - pixel.y)), job: job)
        case .motionBlur:
            // Core Image's y axis points up, so its counterclockwise angle matches Photoshop's.
            let streaked = extending(edges, past: job.canvasSides, of: area).applyingFilter("CIMotionBlur", parameters: [
                kCIInputRadiusKey: settings.distance * job.scale * motionRadiusPerPixel,
                kCIInputAngleKey: settings.angle * .pi / 180,
            ])
            image = try render(streaked.cropped(to: extent), job: job)
        case .addNoise:
            // C, not Core Image: its random generator is uniform only, and Gaussian noise is needed too.
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            guard let data = context.data else { throw ExportError.render }
            noise_add_at(data.assumingMemoryBound(to: UInt8.self), width, height, context.bytesPerRow,
                         Float(settings.amount), settings.gaussian ? 1 : 0, settings.monochromatic ? 1 : 0, job.seed,
                         Int64(job.noiseOrigin.x.rounded(.down)), Int64(job.noiseOrigin.y.rounded(.down)))
            guard let noisy = context.makeImage() else { throw ExportError.render }
            image = noisy
        case .vignette:
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            guard let data = context.data else { throw ExportError.render }
            // The canvas in this image's pixels; bottom-up, as the context's rows are.
            let frame = job.canvas.map { $0.applying(job.mapping.inverted()) } ?? extent
            adjust_colored_vignette(data.assumingMemoryBound(to: UInt8.self), width, height, context.bytesPerRow,
                                    frame.minX, CGFloat(height) - frame.maxY, frame.width, frame.height, job.canvas == nil ? 0 : 1,
                                    settings.vignetteAmount, settings.vignetteMidpoint, settings.vignetteRoundness,
                                    settings.vignetteFeather, settings.vignetteHighlights,
                                    settings.vignetteColor.red, settings.vignetteColor.green, settings.vignetteColor.blue)
            guard let result = context.makeImage() else { throw ExportError.render }
            image = result
        case .sharpen:
            // An unsharp mask: the difference from a blur of `sharpenRadius` added back, `sharpenAmount` percent of it.
            // Edge pixels carry on past the canvas's sides, so the picture's border doesn't darken.
            let sharpened = extending(edges, past: job.canvasSides, of: area).applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: settings.sharpenRadius * job.scale,
                kCIInputIntensityKey: settings.sharpenAmount / 100,
            ])
            image = try render(sharpened.cropped(to: extent), job: job)
        case .reduceNoise where job.sixteenBit:
            image = try atSixteenBits(job.image) { deep in
                try DeepLayer.adjusting(deep) { pixels, width, height, stride in
                    reduceNoise(pixels, width: width, height: height, bytesPerRow: stride, settings: settings, scale: job.scale, sixteenBit: true)
                }
            }
        case .reduceNoise:
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            guard let data = context.data else { throw ExportError.render }
            reduceNoise(data.assumingMemoryBound(to: UInt8.self), width: width, height: height, bytesPerRow: context.bytesPerRow,
                        settings: settings, scale: job.scale)
            guard let result = context.makeImage() else { throw ExportError.render }
            image = result
        case .bloomGlow:
            let bloomed = try bloom(edges, radius: settings.bloomRadius * job.scale, amount: settings.bloomAmount,
                                    threshold: settings.bloomThreshold, style: settings.bloomStyle)
            image = try render(bloomed, job: job)
        case .tonalContrast where job.sixteenBit:
            image = try atSixteenBits(job.image) { deep in
                let source = CIImage(cgImage: deep)
                let blurred = (job.canvasPart == nil ? source : source.cropped(to: area)).applyingGaussianBlur(sigma: settings.tonalRadius * job.scale)
                let base = try DeepLayer.canonical(try DeepLayer.render(blurred.cropped(to: extent), width: width, height: height))
                guard let baseData = base.data else { throw ExportError.render }
                return try withExtendedLifetime(base) {
                    try DeepLayer.adjusting(deep) { pixels, width, height, stride in
                        adjust_tonal_contrast_16(pixels, baseData.assumingMemoryBound(to: UInt8.self), width, height, stride, base.bytesPerRow,
                                                 settings.tonalAmount, settings.tonalShadows, settings.tonalMidtones, settings.tonalHighlights)
                    }
                }
            }
        case .tonalContrast:
            let blurred = edges.applyingGaussianBlur(sigma: settings.tonalRadius * job.scale)
            let base = try PixelAdjust.render(blurred.cropped(to: extent), width: width, height: height, isMask: false)
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            let baseContext = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: context)
            BrushRaster.draw(base, in: extent, mask: false, context: baseContext)
            guard let data = context.data, let baseData = baseContext.data else { throw ExportError.render }
            adjust_tonal_contrast(data.assumingMemoryBound(to: UInt8.self),
                                  baseData.assumingMemoryBound(to: UInt8.self),
                                  width, height, context.bytesPerRow, baseContext.bytesPerRow,
                                  settings.tonalAmount, settings.tonalShadows,
                                  settings.tonalMidtones, settings.tonalHighlights)
            guard let result = context.makeImage() else { throw ExportError.render }
            image = result
        case .lensCorrection:
            // The warp is relative to the image's own size, so a downscaled preview bends the same way.
            let source = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(job.image, in: extent, mask: false, context: source)
            let destination = try BrushRaster.context(width: width, height: height, mask: false)
            guard let from = source.data, let into = destination.data else { throw ExportError.render }
            lens_distort(from.assumingMemoryBound(to: UInt8.self), into.assumingMemoryBound(to: UInt8.self),
                         width, height, source.bytesPerRow, settings.distortion / 100 * lensStrength)
            guard let corrected = destination.makeImage() else { throw ExportError.render }
            image = corrected
        }
        guard let selection = job.selection else { return image }
        return try PixelAdjust.blend(image, over: job.image, through: selection, pixelToDocument: job.mapping, isMask: false,
                                     sixteenBit: job.sixteenBit)
    }

    /// A filter's preview on an HDR layer's pixels (`hdr`, at the preview's size), made the way OK makes the result: the
    /// Core Image filters on them as they are, Exposure exactly, the rest with highlights divided down to within white
    /// and multiplied back (`DeepLayer.normalizing`) — run once here, where OK runs them several times and reads
    /// between, too slow for every slider move and too fine to see.
    static func previewHDR(_ job: FilterJob, from hdr: CGImage) throws -> CGImage {
        var run = job
        run.image = hdr
        if job.kind.runsAtSixteenBits {
            run.sixteenBit = true
            return try PixelFilter.run(run)
        }
        if job.kind == .exposure {
            let result = try DeepLayer.exposure(hdr, job.settings.exposure)
            guard let selection = job.selection else { return result }
            return try PixelAdjust.blend(result, over: hdr, through: selection, pixelToDocument: job.mapping, isMask: false, sixteenBit: true)
        }
        return try DeepLayer.normalizing(hdr) { normal in
            run.image = normal
            return try PixelFilter.run(run)
        }
    }

    /// Progressive Blur: sharp at the start of its line, blurring to the full amount at the end (or, radial, outwards from
    /// the start to the circle through the end), by a mask Core Image blurs through. Past the canvas's edge the layer's
    /// edge pixels carry on, as Gaussian Blur's do.
    static func progressivelyBlurred(_ edges: CIImage, job: FilterJob, settings: FilterSettings, extent: CGRect, area: CGRect) -> CIImage {
        // The line in the image's pixels, then in Core Image's, whose y axis points up.
        let toPixels = job.mapping.inverted()
        func point(_ document: CGPoint) -> CGPoint {
            let pixel = document.applying(toPixels)
            return CGPoint(x: pixel.x, y: extent.height - pixel.y)
        }
        let start = point(settings.progressiveStart ?? CGPoint(x: extent.midX, y: extent.minY).applying(job.mapping))
        var end = point(settings.progressiveEnd ?? CGPoint(x: extent.midX, y: extent.maxY).applying(job.mapping))
        if hypot(end.x - start.x, end.y - start.y) < 1 { end = CGPoint(x: start.x, y: start.y - 1) }
        // The mask gives each place its share of the strongest blur: From's at the start, To's at the end.
        var from = settings.progressiveFrom, to = settings.progressiveTo
        if settings.progressiveInverted { swap(&from, &to) }
        let strongest = max(from, to)
        guard strongest > 0 else { return edges }
        func share(_ radius: Double) -> CIColor { CIColor(red: radius / strongest, green: radius / strongest, blue: radius / strongest) }
        let mask = settings.progressiveRadial
            ? CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(cgPoint: start), "inputRadius0": 0,
                "inputRadius1": hypot(end.x - start.x, end.y - start.y), "inputColor0": share(from), "inputColor1": share(to)])!.outputImage!
            : CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(cgPoint: start), "inputPoint1": CIVector(cgPoint: end),
                "inputColor0": share(from), "inputColor1": share(to)])!.outputImage!
        return extending(edges, past: job.canvasSides, of: area).applyingFilter("CIMaskedVariableBlur", parameters: [
            "inputMask": mask, kCIInputRadiusKey: strongest * job.scale,
        ])
    }

    /// A Core Image filter's result, at 16 bits for a 16-bit layer's pixels.
    private static func render(_ image: CIImage, job: FilterJob) throws -> CGImage {
        try render(image, width: job.image.width, height: job.image.height, job: job)
    }

    private static func render(_ image: CIImage, width: Int, height: Int, job: FilterJob) throws -> CGImage {
        if job.sixteenBit { return try DeepLayer.render(image, width: width, height: height, hdr: DeepLayer.isHDR(job.image)) }
        return try PixelAdjust.render(image, width: width, height: height, isMask: false)
    }
}

/// Which press of the mouse is going on, if one is: each change made while it's held is part of one gesture, so a
/// dragged slider or light is one step of a filter panel's undo.
@MainActor enum MouseGesture {
    private static var presses = 0
    private static var monitor: Any?
    /// Counts presses from now on; once is enough.
    static func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            presses += 1
            return event
        }
    }
    /// The press going on, or nil with no button held.
    static var current: Int? { NSEvent.pressedMouseButtons == 0 ? nil : presses }
}

@Observable
final class FilterEdit {
    /// The panel's own undo, apart from the document's: the settings before each change, newest last, and those undone,
    /// to redo. A change made while the mouse is held joins the one before it in the same press, and a digit typed for a
    /// curve's point the ones before it.
    var settingsPast: [FilterSettings] = []
    var settingsFuture: [FilterSettings] = []
    @ObservationIgnored var changePress: Int?
    /// How long the first of a Camera Raw layer's previews took since the mouse went down for `press`, and whether one of
    /// the next, which give way to the canvas, came late for it (`renderFilterPreview`). And how many presses in a row had one.
    @ObservationIgnored var previewPace: (press: Int, first: Duration, isLate: Bool)?
    @ObservationIgnored var latePresses = 0
    /// Undoing or redoing: the change isn't another step.
    @ObservationIgnored var restoringSettings = false
    let kind: FilterKind
    /// Filter › Last Filter, applied straight away with the settings it had.
    var repeating = false
    let layerID: UUID
    let original: ImportedImage
    let transform: LayerTransform
    let selection: SelectionClip?
    var mapping: CGAffineTransform
    var previewSource: CGImage
    /// An HDR layer's pixels at the preview's size and grid, which its preview is made from, as OK makes the result from
    /// the layer's own: from `previewSource`, clipped to white, a blur or Exposure would preview something else.
    var hdrPreviewSource: CGImage?
    var previewScale: CGFloat
    var previewMapping: CGAffineTransform
    /// A filter reaching past the layer's edge — Content-Aware Fill over a selection, a blur spreading outwards —
    /// works on the layer's pixels padded out, and on the transform placing that larger grid.
    var grownImage: CGImage? = nil
    var grownTransform: LayerTransform? = nil
    /// Where the layer's own pixels sit within `grownImage`, so a 16-bit layer's pixels can be padded the same way.
    var grownInside: CGRect? = nil
    /// How far the padding reaches beyond the layer on every side, in layer pixels.
    var grownMargin: CGFloat = 0
    /// The layer's sides at or past the canvas's edge, where Gaussian and Motion Blur carry its edge pixels on rather
    /// than spreading into clear ones: they're given no padding.
    private(set) var canvasSides: LayerSides = []
    var settings: FilterSettings { didSet { sharePanelParts() } }
    /// The parts of `settings.cameraRaw` that sections of the Camera Raw panel show, each set only when it changes: a section
    /// that read `settings` itself would be made again for every slider anywhere in the panel.
    private(set) var panelCurve = CameraRawCurveSettings()
    private(set) var panelMixer = CameraRawMixerSettings()
    private(set) var panelGrading = CameraRawGradingSettings()
    private(set) var panelDetail = CameraRawDetailSettings()
    private(set) var panelOptics = CameraRawOpticsSettings()
    private(set) var panelGeometry = CameraRawGeometrySettings()
    private(set) var panelCalibration = CameraRawCalibrationSettings()
    private func sharePanelParts() {
        let raw = settings.cameraRaw
        if panelCurve != raw.curve { panelCurve = raw.curve }
        if panelMixer != raw.mixer { panelMixer = raw.mixer }
        if panelGrading != raw.grading { panelGrading = raw.grading }
        if panelDetail != raw.detail { panelDetail = raw.detail }
        if panelOptics != raw.optics { panelOptics = raw.optics }
        if panelGeometry != raw.geometry { panelGeometry = raw.geometry }
        if panelCalibration != raw.calibration { panelCalibration = raw.calibration }
    }
    var preview = true
    var committing = false
    var previewError: String?
    var preparing = false
    /// Add Noise's grain, fixed while the panel is open so changing Amount doesn't reshuffle it.
    var seed = UInt32.random(in: .min ... .max)
    /// Lighting Effects: which of its lamps the panel shows and the canvas drags.
    var relightLamp = 0
    /// Setting a Lighting Effects layer: what was read in the picture under it while the panel was open, and where that
    /// picture lies, and the read going on.
    @ObservationIgnored var lighting: (analysis: LightingAnalysis, place: CGAffineTransform)?
    @ObservationIgnored var lightingTask: Task<Void, Never>?
    /// Face-Aware Liquify: the faces found as the panel opened, in the layer's pixels, which the preview and OK both
    /// reshape, so OK makes what the preview showed.
    var faces: [FaceLandmarks] = []
    /// Body Liquify: the bodies found as the panel opened, in the layer's pixels.
    var bodies: [BodyPose] = []
    /// Light Wrap: the picture beneath the layer as the panel opened.
    @ObservationIgnored var backdrop: LightWrapBackdrop?
    /// Setting a liquify layer: its faces or bodies in the cells of its field, as the layer keeps them.
    var liquifyFaces: [FaceLandmarks] = []
    var liquifyBodies: [BodyPose] = []
    /// Camera Raw panel eyes. Off drops that group's amounts from the preview and from OK, without clearing the sliders.
    var showsCameraRawLight = true
    var showsCameraRawColor = true
    var showsCameraRawEffects = true
    var showsCameraRawCurve = true
    var showsCameraRawMixer = true
    var showsCameraRawGrading = true
    var showsCameraRawDetail = true
    var showsCameraRawOptics = true
    var showsCameraRawGeometry = true
    var showsCameraRawCalibration = true
    var cameraRawCurvePage: CameraRawCurvePage = .lastUsed { didSet { CameraRawCurvePage.lastUsed = cameraRawCurvePage } }
    var cameraRawPointChannel: CameraRawPointChannel = .rgb
    var cameraRawMixerPage: CameraRawMixerPage = .hsl
    var cameraRawMixerTab: CameraRawMixerTab = .hue
    var cameraRawMixerSwatch = 0
    var cameraRawPointIndex = 0
    var cameraRawGradePage: CameraRawGradePage = .threeWay
    var targetsCameraRawCurve = false { didSet { if targetsCameraRawCurve { samplesSkinTone = false } } }
    var targetsCameraRawMixer = false { didSet { if targetsCameraRawMixer { samplesSkinTone = false } } }
    var samplesPointColor = false { didSet { if samplesPointColor { samplesSkinTone = false } } }
    /// The next color picked is one more, rather than in place of the one chosen.
    var addsPointColor = false
    /// Skin Tone's eyedropper, which the others and it put away; its search is on; why that found nothing.
    var samplesSkinTone = false {
        didSet {
            guard samplesSkinTone else { return }
            samplesPointColor = false; addsPointColor = false; samplesWhiteBalance = false; samplesDefringe = false
            targetsCameraRawCurve = false; targetsCameraRawMixer = false
            cameraRawMask?.samplesColor = false
        }
    }
    var findsSkinTone = false
    var skinToneMessage: String?
    /// Whom of several people its controls are for, by number; nil for everyone.
    var skinTonePerson: Int?
    /// The layer's own pixels, for what the filter looks for in them.
    @ObservationIgnored lazy var photo = CameraRawMaskPicture(original.image)
    var cameraRawDrag: CameraRawDrag?
    var pointColorVisualizeIndex: Int {
        let points = settings.cameraRaw.mixer.points
        guard showsCameraRawMixer, points.indices.contains(cameraRawPointIndex), points[cameraRawPointIndex].visualize else { return -1 }
        return cameraRawPointIndex
    }
    /// White-balance eyedropper, armed from the Color section.
    var samplesWhiteBalance = false { didSet { whiteBalanceMissed = false; if samplesWhiteBalance { samplesSkinTone = false } } }
    /// The white-balance eyedropper was last clicked where there's no color to go by.
    var whiteBalanceMissed = false
    /// Defringe eyedropper, armed from Optics. Sets purple or green hue range from the clicked fringe.
    var samplesDefringe = false { didSet { defringeMissed = false; if samplesDefringe { samplesSkinTone = false } } }
    /// The Defringe eyedropper was last clicked where there's no purple or green to go by.
    var defringeMissed = false
    /// Guided Upright: drag lines on the preview.
    var drawingCameraRawGeometryGuide = false
    var cameraRawGuideDraft: (start: CGPoint, end: CGPoint)?
    /// Where what shows under the line being drawn came from; nil while everything shows where it was.
    @ObservationIgnored var cameraRawGuideMoves: CameraRawMoves?
    /// Set while Option is held on Exposure, Highlights, Shadows, Whites, or Blacks.
    var cameraRawClipping: CameraRawClipping?
    /// Set while Option is held on Sharpening Masking.
    var cameraRawSharpenMask = false
    /// Camera Raw's before and after on the canvas.
    var compare = CameraRawCompare()
    /// Its preview's picture with the picked lens's faults taken out.
    @ObservationIgnored let lensCache = CameraRawLensCache()
    /// Set while the canvas draws the picture as it was, for `compare`: nothing previews then.
    @ObservationIgnored var drawsBefore = false
    /// The layer's mask as the panel's Mask section makes it; nil for the filter.
    var cameraRawMask: CameraRawMaskEdit?
    /// Histogram clipping indicators. They paint the preview and are not baked in on OK.
    var showsShadowClipping = false
    var showsHighlightClipping = false
    /// The curve's graph, in Curves and in Camera Raw: the point selected in it, and the drag going on.
    var curveEditor: CurveGraphEditor
    /// The histogram, or the scope chosen in its place.
    var cameraRawScopeMode: CameraRawScopeMode = .histogram
    var cameraRawScope: CameraRawScope?
    /// What of the picture it counts, as chosen; of what there is none, all.
    var cameraRawScopeRegion: ScopeRegion = .whole
    /// How many times larger the vectorscope is.
    var cameraRawScopeZoom = 1
    /// Skin is being looked for, to count that alone; why there is none to count.
    var findsScopeSkin = false
    var scopeSkinMessage: String?
    /// The region it's kept to by now, and what that was made from.
    @ObservationIgnored var scopeCoverage: (of: ScopeCoverageSource, made: ScopeCoverage)?
    var scopeRequest: ScopeRequest { ScopeRequest(modes: [cameraRawScopeMode], zoom: cameraRawScopeZoom, coverage: scopeCoverage?.made) }
    /// Counts the picture shown again, without grading it again; another count asked for meanwhile goes next.
    @ObservationIgnored var scopeTask: Task<Void, Never>?
    @ObservationIgnored var recountsScope = false
    /// Face-Aware Liquify: the faces' outlines drawn over the picture, as Photoshop's Show Face Overlay.
    var showsFaceOverlay = true
    /// Curves' histogram, to show behind the curve: what the layer holds inside the selection, measured as Levels does,
    /// per channel (RGB, red, green, blue); nil until measured, and for every other filter.
    var histogram: [[Double]]?
    /// RGB of the pixel under the pointer, in the adjusted preview.
    var cameraRawReadout: (red: Int, green: Int, blue: Int)?
    /// Where in the photo that is, across it from 0 to 1: its column of the waveforms.
    var cameraRawReadoutColumn: Double?
    /// Where the pointer is in the document, to read what comes to be there.
    @ObservationIgnored var cameraRawReadoutPoint: CGPoint?
    /// The preview pixel the readout was measured from, so the pointer moving within it measures nothing again.
    @ObservationIgnored var cameraRawReadoutSample: (image: CGImage, rect: CGRect)?
    /// Vignette on an empty layer: the canvas it frames and fills.
    @ObservationIgnored var canvas: CGRect?
    /// The layer had no pixels yet (an empty layer); the filter started it from clear ones.
    @ObservationIgnored var startedEmpty = false
    @ObservationIgnored var preparedPreview: CGImage?
    /// The grade of `preparedPreview` where the panel has painted over it, or shows something in its place: what's clipped, a
    /// mask. Nothing but the canvas goes by the paint.
    @ObservationIgnored var unpaintedPreview: CGImage?
    /// Set while a picture of the document is made to be measured: it takes that one.
    @ObservationIgnored var drawsUnpainted = false
    /// Whether `preparedPreview` only stands in for the filter's own picture, as while a slider is held: made on the GPU
    /// (`CameraRawQuickPreviews`), or from a smaller copy of the source. It's shown, but nothing reads its pixels or keeps it.
    @ObservationIgnored var preparedIsQuick = false
    /// A quick picture of only what's on screen of a large photo, newer than `preparedPreview`: shown in its place in that one.
    @ObservationIgnored var livePart: CameraRawLivePart?
    /// Whether what shows only stands in for the filter's own picture.
    var showsQuick: Bool { preparedIsQuick || livePart != nil }
    /// `preparedPreview` where it is what the filter makes of the whole source, and what shows.
    var wholePreview: CGImage? { showsQuick ? nil : preparedPreview }
    /// The newest picture the filter made of the whole source, with its settings, also while a quick one shows newer ones in its
    /// place or in a part of it. What's under the pointer is read from it: the photo itself has none of the grade.
    var lastWholePreview: (image: CGImage, settings: FilterSettings?)? {
        if !preparedIsQuick, let preparedPreview { return (unpaintedPreview ?? preparedPreview, preparedSettings) }
        guard let setAside, setAside.version == previewSourceVersion else { return nil }
        return (setAside.image, setAside.settings)
    }
    @ObservationIgnored private var setAside: (image: CGImage, settings: FilterSettings?, version: UInt64)?
    /// Before a quick picture takes the place of `preparedPreview`.
    func setPreviewAside() {
        if !preparedIsQuick { setAside = (unpaintedPreview ?? preparedPreview).map { ($0, preparedSettings, previewSourceVersion) } }
    }
    /// Once there's one of the filter's own again, or none is to show.
    func dropPreviewSetAside() { setAside = nil }
    /// The part of the document the canvas's last frame showed, in its pixels; nil when that isn't one upright piece of it, or
    /// not the GPU drew it.
    @ObservationIgnored var onCanvas: CGRect?
    /// Camera Raw's quick pictures, while its panel is open.
    @ObservationIgnored let quick = CameraRawQuickPreviews()
    /// Whether the newest settings have a quick picture, there or on its way: nothing needs to follow them until it comes.
    @ObservationIgnored var goesQuick = false
    /// That copy, and what it was made from.
    @ObservationIgnored var dragSource: (of: CGImage, image: CGImage)?
    /// Its own, so a lens profile isn't worked over the whole picture again each time the slider is let go.
    @ObservationIgnored let dragLensCache = CameraRawLensCache()
    /// Set when a slider has rested while held: its preview is made whole.
    @ObservationIgnored var dragRests = false
    /// Waits for the slider to be let go, or to rest, after a small preview.
    @ObservationIgnored var wholeTask: Task<Void, Never>?
    /// How long a slider stays where it is under the pointer to have rested. Set by tests.
    @ObservationIgnored var restsAfter = Duration.milliseconds(250)
    /// Where `preparedPreview` goes: the grown layer it was made from, or nil for the layer's own place. A blur grows
    /// the layer as it gets bigger; the last preview stays up where it belongs until the next one replaces it.
    @ObservationIgnored var preparedTransform: LayerTransform?
    /// The grown layer `pending` is made from.
    @ObservationIgnored var pendingTransform: LayerTransform?
    /// Reject a render started before the blur's padded pixel grid changed.
    @ObservationIgnored var previewSourceVersion: UInt64 = 0
    /// Carries `preparedPreview` on to newer settings on the canvas until the next one is made.
    @ObservationIgnored let following = CameraRawFilterFollowing()
    /// Whether that can be done color by color: the Camera Raw filter on a large picture, with nothing keeping parts of
    /// it as they were.
    var canBeFollowed: Bool {
        kind == .cameraRaw && selection == nil && cameraRawMask == nil && hdrPreviewSource == nil
            && previewSource.width * previewSource.height > 2_500_000
    }
    /// Whether the picture showing now is one to carry on from: a whole preview of the grade itself.
    var showsFollowable: Bool {
        preview && !drawsBefore && preparedPreview != nil && preparedIsGrade && !showsQuick && !showsCameraRawView && canBeFollowed
    }
    /// Camera Raw's adaptive sliders read the picture before any change, which stays the same while the panel is open:
    /// measured once from the preview's source, again only when that changes.
    @ObservationIgnored private var cameraRawBrightness: (version: UInt64, value: CameraRawTables.Brightness)?
    var previewBrightness: CameraRawTables.Brightness? {
        guard let cached = cameraRawBrightness, cached.version == previewSourceVersion else { return nil }
        return cached.value
    }
    func cachePreviewBrightness(_ value: CameraRawTables.Brightness) {
        cameraRawBrightness = (previewSourceVersion, value)
    }
    /// The settings `preparedPreview` was made with, for the automatic filters that have settings of their own.
    @ObservationIgnored var preparedSettings: FilterSettings?
    /// What of its clipping is painted over `preparedPreview`; nil where that is another of the panel's views, in the grade's place.
    @ObservationIgnored var preparedPaint: CameraRawClipPaint?
    /// Whether `preparedPreview` is Camera Raw's grade, with nothing of the panel's painted over it or in its place.
    var preparedIsGrade: Bool { preparedPaint?.isOn == false }
    /// Whether what shows is that grade, painted like that, quick or whole.
    func shows(_ shown: CameraRawShown) -> Bool {
        if let livePart { return livePart.shown == shown }
        return preparedPreview != nil && preparedPaint == shown.paint && preparedSettings == shown.settings
    }
    @ObservationIgnored var pending: FilterJob?
    @ObservationIgnored var previewTask: Task<Void, Never>?
    /// What `previewTask` is making the whole preview of; nil when that's not what it makes.
    @ObservationIgnored var wholeUnderWay: CameraRawShown?
    /// The settings of that when it's the grade itself, with nothing painted over it.
    var settingsUnderWay: FilterSettings? { wholeUnderWay.flatMap { $0.paint.isOn ? nil : $0.settings } }
    /// What it's making a quick picture of; nil when that's not what it makes.
    @ObservationIgnored var quickUnderWay: CameraRawShown?
    var isQuickUnderWay: Bool { quickUnderWay != nil }
    /// The last picture begun off the main thread. One given up still runs to its end, and the next waits for it.
    @ObservationIgnored var work: Task<Void, Never>?
    /// Whether the preview is what OK makes of `settings`: Camera Raw's whole grade, from the layer's own 8-bit pixels. With
    /// those at 16 bits OK works on them instead.
    func isWhatOKMakes(_ made: FilterSettings?, _ settings: FilterSettings) -> Bool {
        kind == .cameraRaw && preview && made == settings && previewSource === original.image && original.deep == nil
    }
    /// Volumetric Light's first preview, held for the depth model (`beginFilter`).
    @ObservationIgnored var waitsForDepth = false
    /// Previews render from a copy no larger than this on its longest side.
    static let previewLimit: CGFloat = 2048

    /// `growingTo`: a document area the layer's grid should cover (Content-Aware Fill's selection on the canvas).
    /// A blur grows the grid by its own reach instead, and again if its amount is raised.
    init(kind: FilterKind, layer: ImageLayer, selection: SelectionClip?, settings: FilterSettings, growingTo area: CGRect? = nil,
         canvas: CGSize? = nil) throws {
        guard let asset = layer.asset else { throw ProjectError.invalid }
        self.kind = kind
        self.settings = settings.normalized
        curveEditor = CurveGraphEditor(rule: kind == .cameraRaw ? .cameraRaw : .curves)
        layerID = layer.id; original = asset; transform = layer.transform; self.selection = selection
        let ready = try Self.prepared(kind: kind, from: asset.image, placed: layer.transform)
        mapping = ready.mapping
        previewSource = ready.previewSource
        previewScale = ready.previewScale
        previewMapping = ready.previewMapping
        hdrPreviewSource = try Self.hdrPreview(of: asset, inside: nil, grid: nil, size: ready.previewSource)
        // A rotated layer's sides don't run along the canvas's, so it has none at its edge.
        if let canvas, kind == .gaussianBlur || kind == .motionBlur || kind == .progressiveBlur, layer.transform.rotation == 0 {
            let inPixels = CGRect(origin: .zero, size: canvas).applying(ready.mapping.inverted())
            let width = CGFloat(asset.image.width), height = CGFloat(asset.image.height)
            if inPixels.minX >= -0.5 { canvasSides.insert(.left) }
            if inPixels.maxX <= width + 0.5 { canvasSides.insert(.right) }
            if inPixels.minY >= -0.5 { canvasSides.insert(.top) }
            if inPixels.maxY <= height + 0.5 { canvasSides.insert(.bottom) }
        }
        if let area {
            let toPixels = BrushRaster.pixelToDocument(layer.transform, width: asset.image.width, height: asset.image.height).inverted()
            try grow(to: area.applying(toPixels).integral)
        }
        try growForBlur()
        // Not set by `didSet` here.
        sharePanelParts()
    }

    /// The room a blur needs around the layer: about three standard deviations, or half a streak.
    static func blurMargin(_ kind: FilterKind, _ settings: FilterSettings) -> CGFloat {
        switch kind {
        case .gaussianBlur: return settings.preserveTransparency ? 0 : CGFloat(settings.radius * 3 + 2)
        case .motionBlur: return CGFloat(settings.distance / 2 + 2)
        // Radial reaches farther than its distance past `rgbSplitReach` from the center.
        case .rgbSplit: return CGFloat((settings.rgbSplitDistance + settings.rgbSplitBlur) * (settings.rgbSplitRadial ? 2 : 1) + 2)
        case .progressiveBlur: return CGFloat(max(settings.progressiveFrom, settings.progressiveTo) * 3 + 2)
        // Light Sources' widest halo is twice as wide.
        case .bloomGlow: return CGFloat(settings.bloomRadius * (settings.bloomStyle == .lights ? 6 : 3) + 2)
        default: return 0
        }
    }

    /// Pads the layer out so the blur has somewhere to spread; only ever grows, so easing the amount back off
    /// doesn't rebuild anything.
    func growForBlur() throws {
        let margin = Self.blurMargin(kind, settings)
        guard margin > grownMargin else { return }
        let bounds = CGRect(x: 0, y: 0, width: original.image.width, height: original.image.height)
        let room = margin.rounded(.up)
        var target = bounds
        if !canvasSides.contains(.left) { target.origin.x -= room; target.size.width += room }
        if !canvasSides.contains(.right) { target.size.width += room }
        if !canvasSides.contains(.top) { target.origin.y -= room; target.size.height += room }
        if !canvasSides.contains(.bottom) { target.size.height += room }
        try grow(to: target)
        // Measured over the padded sides only, or a side left unpadded would have every change pad it again.
        grownMargin = room
    }

    /// The layer's pixels drawn into a grid covering `extent` (layer pixels), with the transform that places it.
    private func grow(to extent: CGRect) throws {
        let bounds = CGRect(x: 0, y: 0, width: original.image.width, height: original.image.height)
        let target = bounds.union(extent).integral
        guard target != bounds else { return }
        guard target.width <= DocumentLimits.maxSideExtent, target.height <= DocumentLimits.maxSideExtent, target.width * target.height <= DocumentLimits.maxSurfaceExtent else { throw ProjectError.tooLarge }
        let context = try BrushRaster.context(width: Int(target.width), height: Int(target.height), mask: false)
        let inside = bounds.offsetBy(dx: -target.minX, dy: -target.minY)
        if let raster = original.raster { raster.draw(in: inside, context: context) }
        else { BrushRaster.draw(original.image, in: inside, mask: false, context: context) }
        guard let image = context.makeImage() else { throw ExportError.render }
        let toDocument = BrushRaster.pixelToDocument(transform, width: original.image.width, height: original.image.height)
        var expanded = transform
        expanded.size = CGSize(width: target.width * transform.size.width / bounds.width,
                               height: target.height * transform.size.height / bounds.height)
        let middle = CGPoint(x: target.midX, y: target.midY).applying(toDocument)
        expanded.origin = CGPoint(x: middle.x - expanded.size.width / 2, y: middle.y - expanded.size.height / 2)
        grownImage = image
        grownTransform = expanded
        grownInside = inside
        grownMargin = min(bounds.minX - target.minX, bounds.minY - target.minY,
                          target.maxX - bounds.maxX, target.maxY - bounds.maxY)
        try prepare(from: image, placed: expanded)
    }

    /// What the filter and its preview read: the full-size grid, and a copy no larger than `previewLimit` for
    /// everything but the filters that must be made at full size.
    private static func prepared(kind: FilterKind, from source: CGImage, placed: LayerTransform) throws
        -> (mapping: CGAffineTransform, previewSource: CGImage, previewScale: CGFloat, previewMapping: CGAffineTransform) {
        let mapping = BrushRaster.pixelToDocument(placed, width: source.width, height: source.height)
        // Camera Raw previews at native detail; while a slider is held it reads a smaller copy (`dragFactor`). Pixel
        // patterns need full-size previews so their spacing and placement match what OK makes.
        let fullSize: [FilterKind] = [.cameraRaw, .addNoise, .grain, .dither, .retroPrint, .scanlines,
                                      .pixelate, .contentAwareFill, .removeBackground]
        let factor = fullSize.contains(kind) ? 1 : min(1, previewLimit / CGFloat(max(source.width, source.height)))
        guard factor < 1 else { return (mapping, source, 1, mapping) }
        let w = max(1, Int(CGFloat(source.width) * factor)), h = max(1, Int(CGFloat(source.height) * factor))
        let context = try BrushRaster.context(width: w, height: h, mask: false)
        BrushRaster.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h), mask: false, context: context)
        guard let small = context.makeImage() else { throw ExportError.render }
        return (mapping, small, CGFloat(w) / CGFloat(source.width),
                BrushRaster.pixelToDocument(placed, width: w, height: h))
    }
    private func prepare(from source: CGImage, placed: LayerTransform) throws {
        let ready = try Self.prepared(kind: kind, from: source, placed: placed)
        mapping = ready.mapping
        previewSource = ready.previewSource
        previewScale = ready.previewScale
        previewMapping = ready.previewMapping
        hdrPreviewSource = try Self.hdrPreview(of: original, inside: grownInside,
                                               grid: CGSize(width: source.width, height: source.height), size: ready.previewSource)
        previewSourceVersion &+= 1
    }

    /// An HDR layer's pixels laid out as `size` (the preview's source) is: padded onto `grid` at `inside` when the layer
    /// has grown, then scaled to its size. Nil for any other layer.
    private static func hdrPreview(of asset: ImportedImage, inside: CGRect?, grid: CGSize?, size: CGImage) throws -> CGImage? {
        guard asset.isHDR, let deep = try DeepLayer.flattened(asset) else { return nil }
        guard let grid, let inside else { return try DeepLayer.hdrPreview(of: asset, matching: size) }
        let whole = try DeepLayer.padded(deep, to: grid, inside: inside)
        guard whole.width != size.width || whole.height != size.height else { return whole }
        let context = try DeepLayer.context(width: size.width, height: size.height, hdr: true)
        context.interpolationQuality = .high
        BrushRaster.draw(whole, in: CGRect(x: 0, y: 0, width: size.width, height: size.height), mask: false, context: context)
        return context.makeImage()
    }

    func previewImage(for id: UUID) -> CGImage? {
        guard preview, !drawsBefore, id == layerID else { return nil }
        return drawsUnpainted ? unpaintedPreview ?? preparedPreview : preparedPreview
    }
    func livePart(for id: UUID) -> CameraRawLivePart? { preview && !drawsBefore && id == layerID ? livePart : nil }
    /// Sliders as they will be rendered: a hidden Camera Raw group contributes nothing.
    /// False for a Camera Raw layer's panel: a layer keeps no Geometry, so its preview shows none.
    var keepsGeometry = true
    func renderSettings() -> FilterSettings {
        var value = settings
        if kind == .cameraRaw {
            value.cameraRaw = value.cameraRaw.applying(showsLight: showsCameraRawLight, showsColor: showsCameraRawColor,
                                                        showsEffects: showsCameraRawEffects, showsCurve: showsCameraRawCurve,
                                                        showsMixer: showsCameraRawMixer, showsGrading: showsCameraRawGrading,
                                                        showsDetail: showsCameraRawDetail, showsOptics: showsCameraRawOptics,
                                                        showsGeometry: showsCameraRawGeometry && keepsGeometry, showsCalibration: showsCameraRawCalibration)
        }
        return value
    }
    var previewJob: FilterJob {
        var job = FilterJob(kind: kind, image: previewSource, settings: renderSettings(), scale: previewScale, selection: selection,
                            mapping: previewMapping, seed: seed)
        job.canvas = canvas
        job.canvasSides = canvasSides
        job.faces = faces
        job.bodies = bodies
        job.backdrop = backdrop
        job.cameraRawClipping = cameraRawClipping
        job.showsShadowClipping = showsShadowClipping
        job.showsHighlightClipping = showsHighlightClipping
        job.visualizesPointColor = pointColorVisualizeIndex
        job.showsSharpenMask = cameraRawSharpenMask
        if kind == .cameraRaw {
            job.cameraRawBrightness = previewBrightness
            job.scopes = scopeRequest
            job.cameraRawUsesGPU = previewSource.width * previewSource.height >= MetalCameraRawLookup.minimumPixels
        }
        return job
    }
}

extension EditorSession {
    var canContentAwareFill: Bool {
        canAdjustColors && !isMaskSelected && selection?.isEmpty == false && filterEdit == nil && hueSaturation == nil
    }
    func canBeginFilter(_ kind: FilterKind) -> Bool {
        if kind == .contentAwareFill { return canContentAwareFill }
        if canSetLiquifyLayer(kind) { return true }
        return hueSaturation == nil && (kind == .vignette ? canVignette : canAdjustColors)
    }
    /// `repeating` is Last Filter: the settings go on as they are, without a preview or the panel.
    func beginFilter(_ kind: FilterKind, repeating: Bool = false) {
        guard canBeginFilter(kind) else {
            if kind != .contentAwareFill { NSSound.beep() }
            return
        }
        MouseGesture.watch()
        if gradientEdit != nil {
            Task { await commitGradient(); beginFilter(kind) }
            return
        }
        commitTransform(); cancelCrop(); cancelLasso()
        // A liquify layer keeps its own faces and bodies, and is set over the picture under it.
        if canSetLiquifyLayer(kind) {
            liquifyEditKind = kind
            adjustmentEditingID = activeLayerID
            return
        }
        guard var layer = activeLayer, let document else { return }
        pauseGIFForEditing(for: layer.id)
        layer = pixelEditingLayer(for: layer)
        do {
            // An empty layer has no pixels until something is put on it; Vignette starts it with clear ones.
            let startedEmpty = layer.asset == nil
            if startedEmpty {
                let width = max(1, Int(layer.transform.size.width.rounded())), height = max(1, Int(layer.transform.size.height.rounded()))
                guard let clear = try BrushRaster.context(width: width, height: height, mask: false).makeImage() else { throw ExportError.render }
                layer.asset = ImportedImage(image: clear, thumbnail: try PixelAdjust.thumbnail(of: clear), name: layer.name)
            }
            var settings = repeating ? filterMemory.repeating(kind, filterSettings, in: document.id, photo: lensPhoto) : filterMemory.opening(filterSettings)
            // Last Filter goes where it was on this picture; one not used on it yet is placed as it is on opening.
            let places = !repeating || !filtersPlaced.contains(kind)
            // Face-Aware Liquify finds the faces first: none, and there's nothing for it to do. Each opens with its
            // sliders at 0; Last Filter gives each the sliders of the face in its place last time.
            var faces: [FaceLandmarks] = []
            if kind == .faceLiquify {
                guard !isMaskSelected else {
                    brushError = String(localized: "Face-Aware Liquify reshapes a layer’s pixels, not its mask.")
                    return
                }
                if let image = layer.asset?.image { faces = try FaceLiquify.detect(in: image) }
                guard !faces.isEmpty else {
                    brushError = String(localized: "No face found on this layer. Select the photo’s layer: the faces in it should be large enough to see clearly, and not turned far away.")
                    return
                }
                settings.faceLiquify = repeating ? settings.faceLiquify.fitted(to: faces.count) : FaceLiquifySettings(faces: faces.count)
            }
            // Body Liquify finds the bodies first, as Face-Aware Liquify the faces.
            var bodies: [BodyPose] = []
            if kind == .bodyLiquify {
                guard !isMaskSelected else {
                    brushError = String(localized: "Body Liquify reshapes a layer’s pixels, not its mask.")
                    return
                }
                if let image = layer.asset?.image { bodies = try BodyLiquify.detect(in: image) }
                guard !bodies.isEmpty else {
                    brushError = String(localized: "No body found on this layer. Select the photo’s layer: the person should show at least their shoulders or hips clearly.")
                    return
                }
                if !repeating { settings.bodyLiquify = BodyAdjustments() }
            }
            // Light Wrap takes its light from the picture beneath the layer.
            var backdrop: LightWrapBackdrop?
            if kind == .lightWrap {
                backdrop = lightWrapBackdrop(for: layer.id)
                guard backdrop != nil else {
                    brushError = String(localized: "There’s nothing beneath this layer to take the light from. Put the background under it, then try again.")
                    return
                }
            }
            // Camera Raw starts from its defaults: what it applied before is in the pixels. Undone, the layer holds the
            // pixels that grade was made on, and it opens with it, to go on from there.
            if kind == .cameraRaw, !repeating {
                settings.cameraRaw = layer.asset.flatMap { filterMemory.undoneGrade(on: layer.id, holding: $0.image) } ?? CameraRawSettings()
                settings.cameraRawPreset = nil
            }
            // Progressive Blur starts sharp at the top of the layer's visible part, blurring to its foot; Last Filter
            // keeps the line it had.
            if kind == .progressiveBlur, places {
                let shown = CGRect(origin: layer.transform.origin, size: layer.transform.size)
                    .intersection(CGRect(origin: .zero, size: document.size))
                let area = shown.isNull || shown.isEmpty ? CGRect(origin: .zero, size: document.size) : shown
                settings.progressiveStart = CGPoint(x: area.midX, y: area.minY + area.height * 0.35)
                settings.progressiveEnd = CGPoint(x: area.midX, y: area.maxY)
            }
            // RGB Split's center starts in the middle of the layer's visible part, reaching to its corners.
            if kind == .rgbSplit, places {
                let shown = CGRect(origin: layer.transform.origin, size: layer.transform.size)
                    .intersection(CGRect(origin: .zero, size: document.size))
                let area = shown.isNull || shown.isEmpty ? CGRect(origin: .zero, size: document.size) : shown
                settings.rgbSplitCenter = CGPoint(x: area.midX, y: area.midY)
                settings.rgbSplitReach = max(1, hypot(area.width, area.height) / 2)
            }
            // Volumetric Light starts on the layer's brightest spot: a window, the sky, a lamp.
            if kind == .volumetricLight, places, let image = layer.asset?.image {
                settings.volumetric.center = VolumetricLighting.brightestPoint(in: image)
                    .applying(BrushRaster.pixelToDocument(layer.transform, width: image.width, height: image.height))
            }
            // Lighting Effects' lamps start on the layer's visible part, the first above and to the left, where a light from
            // the upper left would stand.
            let relightArea = Relighting.area(of: layer.transform, on: document.size)
            if kind == .relight, places { settings.relight.place(in: relightArea) }
            // Detailed Shape left on from before: its model loaded again, if it was downloaded; never fetched here.
            if kind == .relight, settings.relight.detailedShape, NormalModel.isDownloaded, !NormalModel.isReady {
                Task { await prepareShapeModel() }
            }
            // Gradient Map starts from the foreground and background colors, as in Photoshop.
            if kind == .gradientMap {
                settings.gradientMap = GradientMapSettings(shadows: AdjustmentColor(foregroundColor), highlights: AdjustmentColor(backgroundColor))
            }
            // Content-Aware Fill extends the layer over any of the selection on the canvas past its edge; Vignette on
            // an empty layer covers the whole canvas, which it frames and fills.
            let canvas = CGRect(origin: .zero, size: document.size)
            let fillsCanvas = kind == .vignette && startedEmpty
            let area = kind == .contentAwareFill
                ? selection.map { $0.path.boundingBoxOfPath.intersection(canvas) }.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
                : fillsCanvas ? canvas : nil
            let edit = try FilterEdit(kind: kind, layer: layer, selection: selection?.clip(canvas: document.size), settings: settings,
                                      growingTo: area, canvas: document.size)
            if fillsCanvas { edit.canvas = canvas }
            edit.faces = faces
            edit.bodies = bodies
            edit.backdrop = backdrop
            edit.startedEmpty = startedEmpty
            edit.repeating = repeating
            filterEdit = edit
            measureCurvesHistogram(edit)
            // The first lamp moves above and to the left of the subject once one has been found, so the light falls across
            // it rather than beside it. Its first place stands until then, and without a subject. Looked for in the pixels
            // the preview is made from, so the two share one search.
            if kind == .relight, !repeating, let first = settings.relight.position {
                let source = edit.hdrPreviewSource ?? edit.previewSource, mapping = edit.previewMapping
                Task { [weak self, weak edit] in
                    let place = await Task.detached(priority: .userInitiated) {
                        (try? RimLighting.outline(source)).flatMap {
                            Relighting.startingPlace(beside: $0, width: source.width, height: source.height, mapping: mapping, in: relightArea)
                        }
                    }.value
                    guard let self, let edit, let place else { return }
                    self.settleRelightLight(in: edit, from: first, to: place)
                }
            }
            // Volumetric Light's and Lighting Effects' depth model, downloaded the first time: the first preview waits for it,
            // so the fog doesn't draw from its own guess and then jump to the depth. Fetching and compiling it takes about
            // 3 seconds; a slow connection holds it only 5: then the fog guesses (Lighting Effects goes by the subject's outline
            // and faces) until the model is here, and redraws. Without a connection it fails at once, and the fog guesses
            // straight away.
            let waitsForDepth = (kind == .volumetricLight || kind == .relight) && !repeating && !DepthModel.isReady
            if waitsForDepth {
                preparingDepth = true
                edit.waitsForDepth = true
                let guess = Task<Bool, Never> { [weak self, weak edit] in
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled, let self, let edit, self.filterEdit === edit, !edit.committing else { return false }
                    edit.waitsForDepth = false
                    self.updateFilter(edit.settings, preview: edit.preview)
                    return true
                }
                Task { [weak self, weak edit] in
                    let ready = await DepthModel.prepare()
                    guess.cancel()
                    let guessed = await guess.value
                    guard let self else { return }
                    self.preparingDepth = false
                    edit?.waitsForDepth = false
                    if ready || !guessed, let edit, self.filterEdit === edit, !edit.committing {
                        self.updateFilter(edit.settings, preview: edit.preview)
                    }
                }
            }
            if kind == .cameraRaw, edit.previewSource.width * edit.previewSource.height >= MetalCameraRawLookup.minimumPixels {
                Task.detached(priority: .utility) { _ = MetalCameraRawLookup.shared }
            }
            if !repeating { prepareQuickPreviews(of: edit) }
            // An automatic filter commits what its preview made, so it still needs one.
            if !waitsForDepth { updateFilter(edit.settings, preview: !repeating || kind.isAutomatic) }
        } catch { brushError = error.localizedDescription }
    }

    /// Filter › Last Filter (⌃⌘F): the last filter applied, again, with the same settings and no panel, as in Photoshop.
    var canRepeatLastFilter: Bool {
        guard let lastFilter else { return false }
        return canBeginFilter(lastFilter)
    }
    func repeatLastFilter() async {
        guard let kind = lastFilter, canRepeatLastFilter else { NSSound.beep(); return }
        if gradientEdit != nil { await commitGradient() }
        beginFilter(kind, repeating: true)
        guard let edit = filterEdit, edit.repeating else { return }
        await commitFilter()
        // Nothing to apply (a zero amount), or it couldn't be: don't leave it open with no panel to close it.
        if filterEdit === edit { cancelFilter() }
    }

    /// RGB Split's Radial center, clicked or dragged on the canvas (document coordinates).
    func moveRGBSplitCenter(to point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .rgbSplit, edit.settings.rgbSplitRadial, !edit.committing else { return }
        var settings = edit.settings
        settings.rgbSplitCenter = point
        updateFilter(settings, preview: edit.preview)
    }

    /// Face-Aware Liquify: the face clicked on the canvas (document coordinates) becomes the one the sliders change.
    /// Whether a face outlined on the canvas was there to click: with the overlay hidden, or away from every face, the
    /// click is left to the tool.
    @discardableResult func selectFace(at point: CGPoint) -> Bool {
        guard let edit = filterEdit, edit.kind == .faceLiquify, !edit.committing, edit.showsFaceOverlay,
              let index = FaceLiquify.face(at: point.applying(edit.mapping.inverted()), in: edit.faces) else { return false }
        guard index != edit.settings.faceLiquify.selected else { return true }
        var settings = edit.settings
        settings.faceLiquify.selected = index
        updateFilter(settings, preview: edit.preview)
        brushRevision += 1
        return true
    }

    /// Volumetric Light's light, clicked or dragged on the canvas (document coordinates).
    func moveVolumetricLight(to point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .volumetricLight, !edit.committing else { return }
        var settings = edit.settings
        settings.volumetric.center = point
        updateFilter(settings, preview: edit.preview)
    }

    /// Lighting Effects' Detailed Shape turned on: its model (`NormalModel`) fetched the first time and loaded, then the
    /// preview drawn again with it. Fetching it is only ever asked for by turning Detailed Shape on.
    func prepareShapeModel() async {
        guard !NormalModel.isReady, !preparingShape else { return }
        preparingShape = true
        let ready = await NormalModel.prepare()
        preparingShape = false
        guard ready, let edit = filterEdit, edit.kind == .relight, !edit.committing else { return }
        updateFilter(edit.settings, preview: edit.preview)
    }

    /// Lighting Effects' first lamp moved from `first`, where the panel put it, to `place`, beside the subject found since;
    /// one dragged or placed in the meantime stays. It isn't a step of the panel's undo, and undoing a step taken before
    /// it leaves the lamp here.
    func settleRelightLight(in edit: FilterEdit, from first: CGPoint, to place: CGPoint) {
        guard filterEdit === edit, !edit.committing, edit.settings.relight.position == first else { return }
        func settled(_ settings: FilterSettings) -> FilterSettings {
            var settings = settings
            if settings.relight.position == first { settings.relight.position = place }
            return settings
        }
        edit.settingsPast = edit.settingsPast.map(settled)
        edit.settingsFuture = edit.settingsFuture.map(settled)
        // While the first preview waits for the depth model, only the marker moves: that preview draws with the lamp here.
        if edit.waitsForDepth {
            edit.settings = settled(edit.settings)
            brushRevision += 1
            return
        }
        edit.restoringSettings = true
        updateFilter(settled(edit.settings), preview: edit.preview)
        edit.restoringSettings = false
    }

    /// One of Lighting Effects' lamps, clicked or dragged on the canvas (document coordinates), where it stands on the
    /// picture.
    func moveRelightLight(to point: CGPoint, lamp index: Int = 0) {
        guard let edit = filterEdit, edit.kind == .relight, !edit.committing,
              edit.settings.relight.lamps.indices.contains(index) else { return }
        var settings = edit.settings
        settings.relight.lamps[index].position = point
        updateFilter(settings, preview: edit.preview)
    }

    /// Lighting Effects: makes `index` the lamp the panel shows and a click or drag on the canvas moves, as a click on
    /// its marker does.
    func selectRelightLight(_ index: Int) {
        guard let edit = filterEdit, edit.kind == .relight,
              edit.settings.relight.lamps.indices.contains(index) else { return }
        edit.relightLamp = index
    }

    /// Progressive Blur's line, dragged on the canvas: either end moved (document coordinates).
    func moveProgressiveBlur(start: CGPoint? = nil, end: CGPoint? = nil) {
        guard let edit = filterEdit, edit.kind == .progressiveBlur, !edit.committing else { return }
        var settings = edit.settings
        if let start { settings.progressiveStart = start }
        if let end { settings.progressiveEnd = end }
        updateFilter(settings, preview: edit.preview)
    }

    func updateFilter(_ settings: FilterSettings, preview: Bool) {
        guard let edit = filterEdit, !edit.committing else { return }
        // The panel's sliders write their values back as it opens; while the first preview waits for the depth model,
        // that isn't a change to draw (only one that changes something is).
        if edit.waitsForDepth, settings.normalized == edit.settings, preview == edit.preview { return }
        let settings = settings.normalized
        if settings != edit.settings, !edit.restoringSettings {
            let press = MouseGesture.current ?? edit.curveEditor.typing
            if press == nil || press != edit.changePress {
                edit.settingsPast.append(edit.settings)
                edit.settingsFuture.removeAll()
                edit.cameraRawMask?.recordStep(ofSettings: true)
            }
            edit.changePress = press
            edit.dragRests = false
            edit.wholeTask?.cancel()
        }
        edit.settings = settings
        let turnsOff = edit.preview && !preview
        edit.preview = preview
        // A bigger blur needs more room around the layer than it was given.
        if FilterEdit.blurMargin(edit.kind, edit.settings) > edit.grownMargin {
            do { try edit.growForBlur() }
            catch { brushError = error.localizedDescription }
        }
        // An adjustment layer shows its settings itself; Camera Raw's panel also needs the picture they make.
        if previewAdjustmentEditing(preview: preview), edit.kind != .cameraRaw {
            // A lighting layer set to light the scene too, or by a finer shape, reads the picture again.
            if edit.kind == .relight { readLighting(for: edit) }
            return
        }
        if edit.kind == .contentAwareFill && !preview {
            // Keep the full-resolution fill ready for OK even with Preview off.
            brushRevision += 1
        }
        if edit.kind.isAutomatic, edit.previewTask == nil, edit.preparedPreview != nil, edit.preparedSettings == edit.settings { brushRevision += 1; return }
        guard preview || edit.kind == .contentAwareFill else {
            releasePreview(of: edit)
            // Nor is there a quick one left: taken for one, a layer waited for the filter's to come, and its own was never made.
            edit.dropPreviewSetAside()
            edit.pending = nil; edit.preparedPreview = nil; edit.unpaintedPreview = nil; edit.preparedIsQuick = false; brushRevision += 1
            if turnsOff { recountCameraRawScope() }
            return
        }
        let job = edit.previewJob
        // A drag says where it is many times over for each value it comes to, and that one's picture is there or on its way.
        if edit.pending == nil, isSaidAgain(job, edit) { return }
        edit.pending = job
        edit.pendingTransform = edit.grownTransform
        edit.goesQuick = quickSize(for: edit, job) != nil
        // The filter's own picture takes up to a third of a second and more, and these settings can be shown at once: one that
        // others wait behind is given up.
        if edit.goesQuick, edit.wholeUnderWay != job.shown { giveUpWholePreview(edit) }
        // Until that's made, the canvas carries the preview there is on to these settings, unless a quick one comes as soon.
        if adjustmentEditingID == nil, edit.canBeFollowed, !edit.goesQuick, dragFactor(for: edit) == nil, let brightness = edit.previewBrightness,
           let settings = edit.pending?.settings.cameraRaw, settings.keepsPixelsInPlace {
            edit.following.follow(settings.asLayer, brightness: brightness) { [weak self] in self?.cameraRawPictures.whenReady?() }
        }
        renderFilterPreview(edit)
    }

    /// Gives up the filter's own picture, if that is what's on its way.
    private func giveUpWholePreview(_ edit: FilterEdit) {
        guard edit.previewTask != nil, !edit.isQuickUnderWay else { return }
        edit.previewTask?.cancel()
        edit.previewTask = nil
        edit.preparing = false
    }

    /// Renders the newest settings; changes that arrive mid-render wait for it rather than
    /// cancelling it, so dragging a slider keeps the canvas updating.
    private func renderFilterPreview(_ edit: FilterEdit) {
        guard filterEdit === edit, edit.previewTask == nil, var job = edit.pending else { return }
        if job.kind == .cameraRaw { job.cameraRawBrightness = edit.previewBrightness; job.cameraRawLensCache = edit.lensCache }
        if let size = quickSize(for: edit, job) { renderQuickPreview(edit, job, size); return }
        edit.pending = nil
        let factor = dragFactor(for: edit), source = edit.previewSource
        let kept = edit.dragSource.flatMap { $0.of === source ? $0.image : nil }
        if factor != nil { job.cameraRawLensCache = edit.dragLensCache }
        let placement = edit.pendingTransform
        let sourceVersion = edit.previewSourceVersion
        let hdrSource = edit.kind.isAutomatic ? nil : edit.hdrPreviewSource
        if !edit.preparing { edit.preparing = true }
        if edit.previewError != nil { edit.previewError = nil }
        edit.wholeUnderWay = factor == nil ? job.shown : nil
        // With all cores at work on a preview as urgent as Core Image's own threads, every few frames of the canvas wait 60
        // to 120 ms for one of them. A Camera Raw layer's canvas follows the slider meanwhile, so while one is dragged only
        // the first preview is: the others give way until one comes late, and no more once that happened twice in a row, as
        // on a Mac with much else to do.
        // A whole preview brings the table its settings make of each color, for the canvas to follow the sliders from.
        let change = edit.following.changes
        let followed = adjustmentEditingID == nil && factor == nil && edit.canBeFollowed && !edit.showsQuick && job.settings.cameraRaw.keepsPixelsInPlace
            ? job.settings.cameraRaw.asLayer : nil
        let table = followed.flatMap { settings in
            job.cameraRawBrightness.map { brightness in
                Task.detached(priority: .userInitiated) { try? settings.perPixelCube(brightness: brightness) }
            }
        }
        let renderer = GPUCanvasRenderer.shared
        let press = adjustmentEditingID != nil && edit.latePresses < 2 ? edit.changePress : nil
        let pace = edit.previewPace.flatMap { $0.press == press ? $0 : nil }, givesWay = pace?.isLate == false
        // So does one made while a slider only rests: it may go on any moment, with a quick picture for every step.
        let rests = edit.showsQuick && edit.dragRests && MouseGesture.current != nil
        edit.previewTask = Task { @MainActor [weak self, weak edit] in
            let before = edit?.work
            let work = Task.detached(priority: givesWay || rests ? .utility : .userInitiated) { () -> (CGImage?, CameraRawScope?, String?, CameraRawTables.Brightness?, Duration, CGImage?, unpainted: CGImage?) in
                await before?.value
                let start = ContinuousClock.now
                if Task.isCancelled { return (nil, nil, nil, nil, .zero, nil, nil) }
                var run = job
                // Measure once on the worker, then reuse it for every slider update in this session.
                if run.kind == .cameraRaw, run.cameraRawBrightness == nil {
                    run.cameraRawBrightness = CameraRawTables.brightness(of: run.image)
                }
                do {
                    var small: CGImage?
                    if let factor { small = try run.shrink(by: factor, or: kept, smoothing: renderer) }
                    // An HDR layer previews from its HDR pixels, as OK makes it, shown clipped to white.
                    if let hdrSource {
                        func shown(_ job: FilterJob) throws -> CGImage { try DeepLayer.dithered(PixelFilter.previewHDR(job, from: hdrSource)) }
                        guard run.kind == .cameraRaw else { return (try shown(run), nil, nil, run.cameraRawBrightness, .now - start, nil, nil) }
                        // Nothing is painted over what's clipped here: the layer keeps it.
                        run.showsShadowClipping = false
                        run.showsHighlightClipping = false
                        let made = try CameraRawScope.preview(run, by: shown)
                        return (made.image, made.scope, nil, run.cameraRawBrightness, .now - start, nil, made.graded === made.image ? nil : made.graded)
                    }
                    if run.kind == .cameraRaw {
                        let made = try CameraRawScope.preview(run)
                        return (made.image, made.scope, nil, run.cameraRawBrightness, .now - start, small, made.graded === made.image ? nil : made.graded)
                    }
                    return (try PixelFilter.run(run), nil, nil, run.cameraRawBrightness, .now - start, small, nil)
                } catch {
                    return (nil, nil, error.localizedDescription, run.cameraRawBrightness, .now - start, nil, nil)
                }
            }
            edit?.work = Task.detached(priority: .utility) { _ = await work.value }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            if let self, let edit, edit.preview, !Task.isCancelled, let image = result.0 { await self.sendPreview(image, of: edit, at: placement) }
            let cube = await table?.value
            guard let self, let edit, self.filterEdit === edit, !Task.isCancelled else {
                if let image = result.0, image !== job.image { GPUCanvasRenderer.shared?.release(image) }
                if job.cameraRawUsesGPU { Task.detached(priority: .utility) { MetalCameraRawLookup.shared?.discardBuffers() } }
                return
            }
            if givesWay, let pace, result.4 > pace.first * 1.5 {
                edit.previewPace?.isLate = true
                edit.latePresses += 1
            } else if pace == nil, let press {
                if edit.previewPace?.isLate == false { edit.latePresses = 0 }
                edit.previewPace = (press, result.4, false)
            }
            edit.previewTask = nil
            edit.wholeUnderWay = nil
            edit.preparing = false
            // Made before the layer grew for a bigger blur: it still shows, in the place it was made for, until the
            // render from the grown layer replaces it.
            let current = sourceVersion == edit.previewSourceVersion
            if current, let brightness = result.3 { edit.cachePreviewBrightness(brightness) }
            if let small = result.5 { edit.dragSource = (source, small) }
            if edit.previewError != result.2 { edit.previewError = result.2 }
            if let scope = result.1, edit.preview { self.showCameraRawScope(scope, counted: job.scopes, in: edit) }
            if (edit.preview || edit.kind.isAutomatic), current || !edit.kind.isAutomatic {
                if result.5 != nil { edit.setPreviewAside() } else { edit.dropPreviewSetAside() }
                self.releasePreview(of: edit)
                edit.preparedPreview = result.0
                edit.unpaintedPreview = result.unpainted
                edit.preparedIsQuick = result.5 != nil
                edit.preparedTransform = placement
                edit.preparedSettings = current ? job.settings : nil
                edit.preparedPaint = job.shown?.paint
                edit.following.shown = followed.flatMap { settings in
                    cube.map { CameraRawFilterFollowing.Table(settings: settings, cube: $0, change: change) }
                }
                self.brushRevision += 1
                if edit.recountsScope { self.recountCameraRawScope() }
                // The pointer rests on another color now.
                if result.5 == nil, let point = edit.cameraRawReadoutPoint { self.updateCameraRawReadout(at: point) }
            }
            self.renderFilterPreview(edit)
            if edit.previewTask == nil, edit.showsQuick { self.makeWholeWhenLetGo(edit) }
        }
    }

    /// Shows Camera Raw's newest settings by a quick picture (`CameraRawQuickPreviews`). One at a time: the newest there are
    /// when it's done go next. While a slider is held it's quick ones alone; after any other change the filter's own picture
    /// is made right behind it, in the same task, which is over only once that one is there.
    private func renderQuickPreview(_ edit: FilterEdit, _ job: FilterJob, _ size: CameraRawQuickPreviews.Size) {
        guard let canvas = GPUCanvasRenderer.shared else { return }
        edit.pending = nil
        let quick = edit.quick, isHeld = holdsSlider(of: edit), version = edit.previewSourceVersion
        let shown = edit.transform.sampling == .nearest ? nil : onScreen(edit)
        edit.quickUnderWay = job.shown
        edit.wholeUnderWay = nil
        // Until the panel's first picture, a part goes into the photo as it is.
        let raw = job.settings.cameraRaw, last = edit.preparedPreview, lasts = edit.preparedSettings?.cameraRaw
        let keepsPlaces = raw.keepsPixels(where: last == nil ? CameraRawSettings() : lasts ?? raw), over = keepsPlaces && last != nil && edit.preparedPaint == job.paint ? lasts : nil
        // Begun right here: the task below comes to run only once the panel has been drawn again, 4 to 5 ms later.
        let work = Task.detached(priority: .userInitiated) { quick.make(job, size, shown: shown, isHeld: isHeld, over: over, canvas: canvas) }
        edit.previewTask = Task { @MainActor [weak self, weak edit] in
            let made = await work.value
            guard let self, let edit, filterEdit === edit, !Task.isCancelled else { return }
            edit.previewTask = nil
            edit.quickUnderWay = nil
            if let made, edit.preview, version == edit.previewSourceVersion {
                edit.cachePreviewBrightness(made.brightness)
                if let ready = made.ready { canvas.take(ready) }
                if let part = made.part {
                    releaseLivePart(of: edit)
                    edit.livePart = CameraRawLivePart(image: made.image, around: part.around, before: part.before.flatMap { small in last.map { (small, $0) } },
                                                      keepsPlaces: keepsPlaces, region: part.region,
                                                      photo: CGSize(width: job.image.width, height: job.image.height), settings: job.settings, paint: job.paint)
                } else {
                    edit.setPreviewAside()
                    releasePreview(of: edit)
                    edit.preparedPreview = made.image
                    edit.unpaintedPreview = made.unpainted
                    edit.preparedIsQuick = true
                    edit.preparedTransform = nil
                    edit.preparedSettings = job.settings
                    edit.preparedPaint = job.paint
                }
                edit.following.shown = nil
                if let scope = made.scope { showCameraRawScope(scope, counted: job.scopes, in: edit) }
                brushRevision += 1
            }
            if made == nil { edit.goesQuick = false }
            guard edit.preview else { return }
            if edit.pending != nil {
                renderFilterPreview(edit)
            } else if made != nil, isHeld {
                makeWholeWhenLetGo(edit)
            } else {
                edit.pending = job
                renderFilterPreview(edit)
                await edit.previewTask?.value
            }
        }
    }

    /// Whether `job` is what Camera Raw's preview shows, or is being made to show, with the slider that asked for it still held.
    private func isSaidAgain(_ job: FilterJob, _ edit: FilterEdit) -> Bool {
        guard edit.kind == .cameraRaw, let shown = job.shown, let press = edit.changePress, press == MouseGesture.current ?? edit.curveEditor.typing
        else { return false }
        if edit.previewTask != nil { return (edit.quickUnderWay ?? edit.wholeUnderWay) == shown }
        return edit.shows(shown)
    }
    /// Whether the last change came from a slider still being held, and moving.
    private func holdsSlider(of edit: FilterEdit) -> Bool {
        !edit.dragRests && edit.changePress != nil && edit.changePress == (MouseGesture.current ?? edit.curveEditor.typing)
    }
    /// How many of the screen's pixels one of the preview's takes.
    private func onScreen(_ edit: FilterEdit) -> CGFloat {
        (edit.grownTransform ?? edit.transform).size.width * viewport.pointsPerPixel * viewport.backingScale / CGFloat(edit.previewSource.width)
    }

    /// Whether the panel's photo can have quick pictures. Not with HDR, and neither a photo the filter is quick
    /// enough with nor one too long for a texture.
    private func hasQuickPreviews(_ edit: FilterEdit) -> Bool {
        let width = edit.previewSource.width, height = edit.previewSource.height
        return edit.kind == .cameraRaw && edit.hdrPreviewSource == nil && GPUCanvasRenderer.shared != nil
            && width * height > CameraRawQuickPreviews.minimumPixels && max(width, height) <= 16_384
    }
    /// The size to make `job`'s quick picture at: as sharp as the screen shows it, and reduced as the canvas reduces it. Nil
    /// where it goes by the filter alone, slower but right: what the chain doesn't do, and anything shown in the grade's
    /// place; and once one is there.
    private func quickSize(for edit: FilterEdit, _ job: FilterJob) -> CameraRawQuickPreviews.Size? {
        guard hasQuickPreviews(edit), !edit.committing, let wanted = job.shown else { return nil }
        let photo = edit.previewSource, size = quickSize(for: edit)
        var width = photo.width, height = photo.height, region: MetalCameraRawChain.Region?
        switch size {
        case .whole: break
        case .part(let part): region = part
        case .halved(let level): (width, height) = (photo.width >> level, photo.height >> level)
        case .reduced(let factor): (width, height) = (Int(CGFloat(photo.width) * factor), Int(CGFloat(photo.height) * factor))
        }
        if edit.shows(wanted) {
            guard edit.showsQuick else { return nil }
            // The view may have moved since, to near the edge of the part that is there, or come closer than the small one was
            // made for.
            if let live = edit.livePart {
                if partOnScreen(edit, andPast: Self.workedPastScreen / 2)?.isInside(live.region) == true { return nil }
            } else if let shown = edit.preparedPreview, shown.width >= width * 9 / 10 { return nil }
        }
        return edit.quick.handles(job.settings.cameraRaw, width: width, height: height, part: region) ? size : nil
    }
    private func quickSize(for edit: FilterEdit) -> CameraRawQuickPreviews.Size {
        let shown = onScreen(edit)
        guard shown < 0.8, edit.transform.sampling != .nearest else { return partOnScreen(edit, andPast: Self.workedPastScreen).map { .part($0) } ?? .whole }
        var level = DownsampleCache.level(for: shown)
        // Too small a copy has too little left of the photo for what reads around a pixel.
        while level > 0, max(edit.previewSource.width, edit.previewSource.height) >> level < 1024 { level -= 1 }
        return level > 0 ? .halved(level) : shown < 0.5 ? .whole : .reduced(shown)
    }
    /// So many of the photo's pixels past the edge of the screen are worked along with those on it. The next part is begun with
    /// half of them left, so moving the view uncovers none unless it's quicker than that.
    private static let workedPastScreen: CGFloat = 64
    /// The part of a large photo that's on screen, and `margin` pixels past the edge. Nil where all of it has to be worked: what
    /// shows isn't one upright piece of the document, or is most of the photo; or something reads pixels from past the edge of
    /// the screen, as effects do, and layers over it that blur or bend what's under them.
    private func partOnScreen(_ edit: FilterEdit, andPast margin: CGFloat) -> MetalCameraRawChain.Region? {
        guard let onCanvas = edit.onCanvas, edit.quick.worksInParts(edit.previewSource), let layers = document?.renderLayers,
              let index = layers.firstIndex(where: { $0.id == adjustmentEditingID ?? edit.layerID }), layers[index].effects?.visible.isEmpty != false,
              layers[(index + 1)...].allSatisfy({ $0.adjustment?.kind.readsNoNeighbors ?? true }) else { return nil }
        let photo = CGRect(x: 0, y: 0, width: edit.previewSource.width, height: edit.previewSource.height)
        let part = onCanvas.applying(edit.previewMapping.inverted()).insetBy(dx: -margin, dy: -margin).integral.intersection(photo)
        guard !part.isEmpty, part.width * part.height < photo.width * photo.height * 0.75 else { return nil }
        return MetalCameraRawChain.Region(x: Int(part.minX), y: Int(part.minY), width: Int(part.width), height: Int(part.height))
    }

    /// The canvas has a frame that shows `part` of the document (see `FilterEdit.onCanvas`). Where the view has moved past what
    /// the last quick picture was made of, or closer, the next one is made at once: until it's there, the last whole picture
    /// shows beyond that, in the new settings' colors (`GPUPlacement.place`).
    func cameraRawCanvasShowed(_ part: CGRect?) {
        guard let edit = filterEdit, edit.kind == .cameraRaw else { return }
        edit.onCanvas = part
        guard edit.showsQuick, !edit.isQuickUnderWay else { return }
        // Not in the middle of drawing: whatever is read there, the settings here, has the canvas drawn again once it changes.
        // A frame for each step of the slider, and one for its picture, had each picture wait for the screen one frame longer.
        DispatchQueue.main.async { [weak self, weak edit] in
            guard let self, let edit, filterEdit === edit, edit.preview, edit.showsQuick, !edit.isQuickUnderWay else { return }
            let job = edit.previewJob
            guard quickSize(for: edit, job) != nil else { return }
            giveUpWholePreview(edit)
            edit.pending = job
            edit.goesQuick = true
            renderFilterPreview(edit)
        }
    }

    /// As Camera Raw's panel opens: what the first touch of a slider would wait for.
    func prepareQuickPreviews(of edit: FilterEdit) {
        guard hasQuickPreviews(edit) else { return }
        let quick = edit.quick, canvas = GPUCanvasRenderer.shared, size = quickSize(for: edit)
        var job = edit.previewJob
        job.cameraRawLensCache = edit.lensCache
        let first = job
        Task.detached(priority: .utility) { quick.prepare(first, size, smoothing: canvas) }
    }

    /// While a slider of Camera Raw's is held and there are no quick pictures, its preview is made only as sharp as the
    /// screen shows the layer, and whole once the slider is let go or rests: grading all of a 24-megapixel photo takes 20 to
    /// 125 ms a step, and about as long again to reach the GPU. How small to make it, or nil for a whole one.
    private func dragFactor(for edit: FilterEdit) -> CGFloat? {
        guard edit.kind == .cameraRaw, edit.hdrPreviewSource == nil, holdsSlider(of: edit) else { return nil }
        let image = edit.previewSource, shown = onScreen(edit)
        // A picture this small is quick whole, and a copy near its own size would save little.
        guard image.width * image.height > 2_500_000, shown < 0.8 else { return nil }
        return max(shown, 1024 / CGFloat(max(image.width, image.height)))
    }

    /// Makes the whole preview once the slider is let go, or has rested under the pointer.
    private func makeWholeWhenLetGo(_ edit: FilterEdit) {
        edit.wholeTask?.cancel()
        edit.wholeTask = Task { @MainActor [weak self, weak edit] in
            let start = ContinuousClock.now
            while (MouseGesture.current ?? edit?.curveEditor.typing) != nil, let wait = edit?.restsAfter, .now - start < wait {
                try? await Task.sleep(for: .milliseconds(30))
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled, let self, let edit, self.filterEdit === edit, !edit.committing, edit.preview, edit.showsQuick else { return }
            edit.dragRests = true
            let job = edit.previewJob
            // Letting go may have asked for it already.
            guard edit.previewTask == nil || job.shown == nil || edit.wholeUnderWay != job.shown else { return }
            edit.pending = job
            edit.pendingTransform = edit.grownTransform
            self.renderFilterPreview(edit)
        }
    }

    /// An adjustment layer's preview goes into its texture by its canvas (`CameraRawPictures`).
    private func sendPreview(_ image: CGImage, of edit: FilterEdit, at placement: LayerTransform?) async {
        guard adjustmentEditingID == nil, filterEdit === edit else { return }
        await sendPreview(image, at: placement ?? edit.transform)
    }
    private func releaseLivePart(of edit: FilterEdit) {
        guard let part = edit.livePart else { return }
        edit.livePart = nil
        cameraRawPictures.letGo(of: part.image)
    }
    private func releasePreview(of edit: FilterEdit) {
        releaseLivePart(of: edit)
        guard adjustmentEditingID == nil else {
            // The canvas lets go of the ones it has shown.
            if edit.preparedIsQuick, let image = edit.preparedPreview { cameraRawPictures.letGo(of: image) }
            return
        }
        releasePreview(edit.preparedPreview, madeFrom: edit.previewSource)
    }
    /// Puts a large preview into its texture before it's shown, so no frame waits for that: 25 ms for 24 megapixels.
    func sendPreview(_ image: CGImage, at transform: LayerTransform) async {
        guard image.width * image.height > 2_500_000, let renderer = GPUCanvasRenderer.shared else { return }
        let factor = transform.size.width * viewport.pointsPerPixel * viewport.backingScale / CGFloat(image.width)
        await renderer.send(image, level: transform.sampling == .nearest ? 0 : DownsampleCache.level(for: factor))
    }
    /// Lets go of the textures of a panel's preview, which nothing draws once another is up or the panel closes: kept as
    /// long as other pictures' are, the last ones of a drag came to gigabytes.
    func releasePreview(_ image: CGImage?, madeFrom source: CGImage) {
        guard let image, image !== source else { return }
        GPUCanvasRenderer.shared?.release(image)
    }

    var canUndoFilterChange: Bool { filterEdit.map { !$0.committing && !$0.settingsPast.isEmpty } ?? false }
    var canRedoFilterChange: Bool { filterEdit.map { !$0.committing && !$0.settingsFuture.isEmpty } ?? false }
    /// Steps the open filter's settings back, or on again, in its panel's own undo; the document's history waits until
    /// it closes.
    func undoFilterChange() {
        guard let edit = filterEdit, !edit.committing, let before = edit.settingsPast.popLast() else { return }
        edit.settingsFuture.append(edit.settings)
        edit.cameraRawMask?.stepBack()
        restoreFilterSettings(before, in: edit)
    }
    func redoFilterChange() {
        guard let edit = filterEdit, !edit.committing, let after = edit.settingsFuture.popLast() else { return }
        edit.settingsPast.append(edit.settings)
        edit.cameraRawMask?.stepForward()
        restoreFilterSettings(after, in: edit)
    }
    private func restoreFilterSettings(_ settings: FilterSettings, in edit: FilterEdit) {
        edit.changePress = nil
        edit.restoringSettings = true
        let people = edit.settings.cameraRaw.skinTone?.group?.map
        updateFilter(settings, preview: edit.preview)
        edit.restoringSettings = false
        // Whoever was chosen in Skin Tone may be someone else in this one, or not evened yet.
        if settings.cameraRaw.skinTone?.group?.map != people || edit.chosenInSkinTone?.person.color == nil { edit.skinTonePerson = nil }
        // The point color chosen may have come with the step taken back.
        edit.cameraRawPointIndex = max(0, min(edit.cameraRawPointIndex, settings.cameraRaw.mixer.points.count - 1))
        if settings.cameraRaw.skinTone == nil { edit.samplesSkinTone = false }
        renderCameraRawMask()
    }

    func cancelFilter() {
        // A filter color still being picked goes with the panel.
        if case .gradientMap = colorPicker?.target { closeColorPicker(commit: false) }
        if case .vignette = colorPicker?.target { closeColorPicker(commit: false) }
        if case .rimLight = colorPicker?.target { closeColorPicker(commit: false) }
        if case .volumetricLight = colorPicker?.target { closeColorPicker(commit: false) }
        if case .relightLight = colorPicker?.target { closeColorPicker(commit: false) }  // any lamp
        if case .dither = colorPicker?.target { closeColorPicker(commit: false) }
        if finishAdjustmentEditing(commit: false) { return }
        guard let edit = filterEdit, !edit.committing else { return }
        edit.previewTask?.cancel()
        edit.wholeTask?.cancel()
        if edit.kind == .cameraRaw, edit.previewJob.cameraRawUsesGPU {
            Task.detached(priority: .utility) { MetalCameraRawLookup.shared?.discardBuffers() }
        }
        releasePreview(of: edit)
        edit.quick.close()
        filterEdit = nil
        brushRevision += 1
    }

    /// Measures Curves' histogram in the background, from the pixels its preview is made from: the layer, or under an
    /// adjustment layer what lies beneath it.
    func measureCurvesHistogram(_ edit: FilterEdit) {
        guard edit.kind == .curves else { return }
        let job = LevelsJob(image: edit.previewSource, settings: LevelsSettings(), selection: edit.selection, mapping: edit.previewMapping)
        Task { @MainActor [weak self, weak edit] in
            let bins = await Task.detached(priority: .userInitiated) { try? LevelsFilter.histogram(job) }.value
            guard let self, let edit, self.filterEdit === edit, !Task.isCancelled else { return }
            edit.histogram = bins
        }
    }

    func commitFilter() async {
        if case .gradientMap = colorPicker?.target { closeColorPicker(commit: true) }
        if case .vignette = colorPicker?.target { closeColorPicker(commit: true) }
        if case .rimLight = colorPicker?.target { closeColorPicker(commit: true) }
        if case .volumetricLight = colorPicker?.target { closeColorPicker(commit: true) }
        if case .relightLight = colorPicker?.target { closeColorPicker(commit: true) }
        if case .dither = colorPicker?.target { closeColorPicker(commit: true) }
        // The panel may have been closed, and another opened, while its mask was waited for: this OK wasn't for that one.
        let pressed = filterEdit
        await settleCameraRawMask()
        guard filterEdit === pressed else { return }
        if finishAdjustmentEditing(commit: true) { return }
        guard let edit = filterEdit, !edit.committing else { return }
        if edit.kind.isAutomatic {
            await edit.previewTask?.value
            guard filterEdit === edit, !edit.committing, edit.preparedPreview != nil, edit.previewError == nil else { return }
            // Remove Background masks from the full-size image, so a preview made at preview size is fine to discard.
        }
        // A hidden Camera Raw group is absent from the layer. Remember that rendered grade, so undoing it and opening
        // the panel again doesn't put the hidden sliders back.
        let rendered = edit.renderSettings()
        if edit.kind == .cameraRaw {
            filterMemory.remember(rendered.cameraRaw.isIdentity ? nil : rendered.cameraRaw, on: edit.layerID, holding: edit.original.image)
        }
        // No distortion to remove: close as Cancel does, without an undo step.
        if (edit.kind == .lensCorrection && edit.settings.distortion == 0)
            || (edit.kind == .vignette && edit.settings.vignetteAmount == 0)
            || (edit.kind == .bloomGlow && edit.settings.bloomAmount == 0)
            || (edit.kind == .sharpen && edit.settings.sharpenAmount == 0)
            || (edit.kind == .reduceNoise && edit.settings.reduceNoiseLuminance == 0 && edit.settings.reduceNoiseColor == 0)
            || (edit.kind == .lensEffects && edit.settings.lens.isIdentity)
            || (edit.kind == .diffusionFilter && edit.settings.diffusion.isIdentity)
            || (edit.kind == .rimLight && edit.settings.rimLight.isIdentity)
            || (edit.kind == .lightWrap && edit.settings.lightWrap.isIdentity)
            || (edit.kind == .relight && edit.settings.relight.isIdentity)
            || (edit.kind == .volumetricLight && edit.settings.volumetric.isIdentity)
            || (edit.kind == .tonalContrast && (edit.settings.tonalAmount == 0 ||
                (edit.settings.tonalShadows == 0 && edit.settings.tonalMidtones == 0 && edit.settings.tonalHighlights == 0)))
            || (edit.kind == .exposure && edit.settings.exposure == ExposureSettings())
            || (edit.kind == .grain && edit.settings.grain.amount == 0)
            || (edit.kind == .colorLookup && edit.settings.colorLook.isIdentity)
            || (edit.kind == .retroPrint && edit.settings.retroPrint.isIdentity)
            || (edit.kind == .cameraRaw && rendered.cameraRaw.isIdentity) { cancelFilter(); return }
        edit.committing = true
        // A preview on its way that is what OK would make is waited for; any other is given up.
        let comes = edit.previewTask != nil && edit.pending == nil && edit.isWhatOKMakes(edit.settingsUnderWay, rendered)
        if !comes { edit.previewTask?.cancel() }
        edit.wholeTask?.cancel()
        if edit.kind != .cameraRaw {
            filterSettings = edit.settings
            filterSettings.fillExclusions = []
        }
        filtersPlaced.insert(edit.kind)
        if let document { filterMemory.remember(edit.kind, edit.kind == .cameraRaw ? rendered : filterSettings, in: document.id) }
        isProjectBusy = true
        // The preview stays up until the result is on the layer, so the canvas never flashes the original.
        defer {
            // It may be the layer's picture now.
            if !edit.kind.isAutomatic, document?.layers.first(where: { $0.id == edit.layerID })?.asset?.image !== edit.preparedPreview { releasePreview(of: edit) }
            edit.quick.close()
            filterEdit = nil; isProjectBusy = false; brushRevision += 1
            if edit.kind == .cameraRaw, edit.previewJob.cameraRawUsesGPU {
                Task.detached(priority: .utility) { MetalCameraRawLookup.shared?.discardBuffers() }
            }
        }
        // Remove Background masks the background out rather than erasing it, so it can be brought back at any time
        // by painting the mask, disabling it, or deleting it.
        if edit.kind == .removeBackground { await commitBackgroundMask(edit); return }
        // A blur that keeps the layer's transparency has no use for room around it (opening the panel may have made
        // some for the blur it started with): it's applied to the layer as it was, which leaves its size alone.
        let keepsOutline = edit.kind == .gaussianBlur && edit.settings.preserveTransparency
        let mapping = keepsOutline
            ? BrushRaster.pixelToDocument(edit.transform, width: edit.original.image.width, height: edit.original.image.height)
            : edit.mapping
        var job = FilterJob(kind: edit.kind, image: keepsOutline ? edit.original.image : edit.grownImage ?? edit.original.image,
                            settings: edit.renderSettings(), scale: 1, selection: edit.selection, mapping: mapping, seed: edit.seed)
        job.canvas = edit.canvas
        job.canvasSides = edit.canvasSides
        job.faces = edit.faces
        job.bodies = edit.bodies
        job.backdrop = edit.backdrop
        if comes { await edit.previewTask?.value }
        // Grading a 24-megapixel photo again takes a third of a second, and comes to the same bytes.
        let cached = edit.kind.isAutomatic && edit.preparedSettings == edit.settings ? edit.preparedPreview
            : edit.preparedIsGrade && edit.isWhatOKMakes(edit.preparedSettings, rendered) ? edit.wholePreview : nil
        do {
            let grown = keepsOutline ? nil : edit.grownTransform
            let spreads = edit.kind == .gaussianBlur || edit.kind == .motionBlur || edit.kind == .progressiveBlur || edit.kind == .bloomGlow
            // A 16-bit layer runs the filter on its 16-bit pixels, padded as the 8-bit ones were (`DeepLayer.run`).
            // These work on the 8-bit pixels instead, and the layer is made 16-bit again after (`keepLayerDepths`):
            // Content-Aware Fill makes new pixels from scratch; Dither's result is a few levels by design (three runs read
            // between would mix its patterns into colors); Remove Background would find the subject three times over.
            let rasterizes = edit.kind == .contentAwareFill || edit.kind == .dither || edit.kind == .removeBackground
            let deep = rasterizes ? nil : try DeepLayer.flattened(edit.original)
            let deepGrid = keepsOutline ? nil : edit.grownImage.flatMap { grownImage in
                edit.grownInside.map { (size: CGSize(width: grownImage.width, height: grownImage.height), inside: $0) }
            }
            let brightness = edit.previewBrightness
            let made = try await Task.detached(priority: .userInitiated) { () -> (asset: ImportedImage, transform: LayerTransform?) in
                // Exposure on an HDR layer, exactly: turned down, it brings highlights into view.
                if let deep, DeepLayer.isHDR(deep), job.kind == .exposure {
                    var result = try DeepLayer.exposure(deep, job.settings.exposure)
                    if let selection = job.selection {
                        result = try PixelAdjust.blend(result, over: deep, through: selection, pixelToDocument: job.mapping,
                                                       isMask: false, sixteenBit: true)
                    }
                    return (try DeepLayer.asset(result, name: job.kind.rawValue), grown)
                }
                if let deep, let lookup = job.kind.sixteenBitLookup(job.settings) {
                    // Channels that mix go through the adjustment's color lookup at 16 bits.
                    var result = try DeepLayer.lookup(deep, cube: lookup.cube, dimension: lookup.dimension)
                    if let selection = job.selection {
                        result = try PixelAdjust.blend(result, over: deep, through: selection, pixelToDocument: job.mapping,
                                                       isMask: false, sixteenBit: true)
                    }
                    return (try DeepLayer.asset(result, name: job.kind.rawValue), grown)
                }
                if let deep {
                    let input = try deepGrid.map { try DeepLayer.padded(deep, to: $0.size, inside: $0.inside) } ?? deep
                    var result: CGImage
                    if job.kind.runsAtSixteenBits || (job.kind == .cameraRaw && job.settings.cameraRaw.runsAtSixteenBits) {
                        var run = job
                        run.image = input
                        run.sixteenBit = true
                        result = try PixelFilter.run(run)
                    } else {
                        result = try DeepLayer.run(input, mixesChannels: job.kind.mixesChannels) { half in
                            var run = job
                            run.image = half
                            return try PixelFilter.run(run)
                        }
                    }
                    var placed = grown
                    if spreads, let grown, let crop = try PixelFilter.trimCrop(try DeepLayer.dithered(result)),
                       let cropped = result.cropping(to: crop) {
                        placed = PixelFilter.trimmedTransform(grown, crop: crop, width: result.width, height: result.height)
                        result = cropped
                    }
                    return (try DeepLayer.asset(result, name: job.kind.rawValue), placed)
                }
                var run = job
                // Contrast and Highlights go by how bright the photo is before Geometry moves it, as in the preview: measured
                // after, clear corners and all, OK left a slightly different picture from the one shown.
                if cached == nil, run.kind == .cameraRaw, run.settings.cameraRaw.adjustsGeometry {
                    run.cameraRawBrightness = brightness ?? CameraRawTables.brightness(of: run.image)
                }
                var image = try cached ?? PixelFilter.run(run)
                var placed = grown
                if spreads, let grown {
                    let trimmed = try PixelFilter.trimmed(image, placed: grown)
                    image = trimmed.image
                    placed = trimmed.transform
                }
                return (ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: job.kind.rawValue), placed)
            }.value
            let asset = made.asset
            guard let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }),
                  let current = document?.layers[index],
                  displayedAsset(for: current)?.image === edit.original.image || (edit.startedEmpty && current.asset == nil),
                  pixelEditTransformMatches(current, transform: edit.transform) else { return }
            // A grown layer's mask (covering the old grid) is carried onto the new one, its edge tone past the old edge.
            var mask = current.mask
            if current.gifAnimation == nil, let grown, let owned = current.mask, owned.placement == nil,
               owned.asset.image.width > 1 || owned.asset.image.height > 1 {
                var enabled = owned
                enabled.isEnabled = true
                guard let carried = enabled.clipImage(placement: current.transform, over: grown,
                                                      width: asset.image.width, height: asset.image.height) else { throw ExportError.render }
                mask = owned.replacing(try LayerMask.asset(from: carried))
            }
            let edited = try layerByEditingPixels(current, asset: asset, transform: made.transform ?? current.transform, mask: mask)
            beginEdit(edit.kind.rawValue)
            document?.layers[index] = edited
            endEdit()
        } catch { brushError = error.localizedDescription }
    }

    /// Remove Background as a layer mask: the subject stays white, the background black. A mask already on the layer
    /// (in the layer's own grid) is kept, hiding whatever either one hides; with a selection, only the selected part
    /// of the mask changes.
    private func commitBackgroundMask(_ edit: FilterEdit) async {
        let source = edit.original.image
        let current = document?.layers.first(where: { $0.id == edit.layerID })
        let existing = current?.mask.flatMap { owned in
            owned.placement == nil && owned.asset.image.width == source.width && owned.asset.image.height == source.height
                ? owned.asset.image : nil
        }
        let selection = edit.selection, mapping = edit.mapping, settings = edit.settings.normalized
        do {
            let made = try await Task.detached(priority: .userInitiated) { () -> CGImage in
                var mask = try SubjectRemoval.subjectMask(source, under: existing, settings: settings)
                if let selection, let base = existing {
                    mask = try PixelAdjust.blend(mask, over: base, through: selection, pixelToDocument: mapping, isMask: true)
                } else if let selection {
                    let white = try BrushRaster.context(width: source.width, height: source.height, mask: true)
                    white.setFillColor(gray: 1, alpha: 1)
                    white.fill(CGRect(x: 0, y: 0, width: source.width, height: source.height))
                    guard let opaque = white.makeImage() else { throw ExportError.render }
                    mask = try PixelAdjust.blend(mask, over: opaque, through: selection, pixelToDocument: mapping, isMask: true)
                }
                return mask
            }.value
            guard let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }),
                  let layer = document?.layers[index], displayedAsset(for: layer)?.image === edit.original.image,
                  pixelEditTransformMatches(layer, transform: edit.transform) else { return }
            let asset = try LayerMask.asset(from: made)
            beginEdit(edit.kind.rawValue)
            document?.layers[index].mask = layer.mask.map { $0.replacing(asset) } ?? LayerMask(asset: asset)
            document?.layers[index].mask?.isEnabled = true
            isMaskSelected = true
            endEdit()
        } catch { brushError = error.localizedDescription }
    }
}
