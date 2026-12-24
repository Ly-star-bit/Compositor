import CoreGraphics
import CoreImage

/// Filter › Lens Effects: what light does inside a camera's lens and the filters in front of it. Each effect is made from
/// the picture's own light, in linear light as optics work, so only real light sources flare and nothing is pasted on.
nonisolated enum LensEffect: String, CaseIterable, Codable, Sendable {
    case anamorphicFlare = "Anamorphic Flare"
    case starburst = "Starburst"
    case mist = "Mist"
    case prism = "Prism"
    case bokeh = "Bokeh"
    var title: String { rawValue.localized }
}

/// The shape a lens draws its out-of-focus lights in.
nonisolated enum BokehShape: String, CaseIterable, Codable, Sendable {
    /// Wide open.
    case round = "Round"
    /// Stopped down, its aperture's blades showing as straight sides.
    case hexagon = "Hexagon"
    /// An anamorphic lens's tall ovals.
    case oval = "Oval"
    /// Clipped into a lemon shape toward the frame's edges, as fast and vintage lenses draw them.
    case catsEye = "Cat's Eye"
    var title: String { rawValue.localized }

    var index: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}

/// The sizes Lens Effects lets the GPU work at. A streak is the picture squeezed along its line to a sliver, blurred and
/// stretched back, and the openings before it reach over a share of the longer side: on a picture 2 pixels wide and 20,000
/// tall that never came back, and took the whole Mac's display with it, where one of 12,000 took a moment. Metal's
/// textures end between the two, at 16,384 pixels. So a longer picture has its light made from a smaller copy, and no
/// streak is squeezed to next to nothing.
nonisolated struct LensSize: Equatable, Sendable {
    /// The longest side worked at, of a picture and of the whole one it's measured by.
    static let longestSide: CGFloat = 12_000
    /// The least a streak's picture is squeezed to, in pixels. Down to 1:4, no picture's streak gets there.
    static let narrowest: CGFloat = 0.125
    /// The widest opening along a line, in pixels.
    static let widestOpening = 301

    /// The copy's size, and how much smaller it is than the picture: 1 for the picture itself.
    let width: Int
    let height: Int
    let scale: CGFloat

    /// For a picture `size` large, its sizes proportions of `side`. `longest`: the longest side allowed, for the tests.
    init(_ size: CGSize, side: CGFloat, longest: CGFloat = longestSide) {
        // Starburst turns the picture, which is then as long as its diagonal: 16,000 pixels, with room for a thin blur.
        let scale = min(1, longest / max(size.width, size.height, side, 1), longest * 4 / 3 / max(1, hypot(size.width, size.height)))
        self.scale = scale
        // Never thinner than a picture already 2 pixels wide.
        func reduced(_ length: CGFloat) -> Int { scale < 1 ? max(2, Int((length * scale).rounded(.down))) : Int(length.rounded(.up)) }
        width = reduced(size.width)
        height = reduced(size.height)
    }

    /// `length` pixels in parts of at most `longest`.
    static func parts(of length: Int, longest: CGFloat = longestSide) -> [Range<Int>] {
        let count = max(1, Int((CGFloat(length) / longest).rounded(.up)))
        return (0..<count).map { length * $0 / count..<length * ($0 + 1) / count }
    }

    /// How far to squeeze a picture `width` pixels wide for a streak `along` pixels long and `across` thick, and how much of
    /// its light is left: a streak much longer than the picture is wide is even over it, and only fainter the longer it is.
    static func squeeze(width: CGFloat, along: CGFloat, across: CGFloat) -> (by: CGFloat, strength: CGFloat) {
        let wanted = max(1, along / across), most = max(1, width / narrowest)
        return wanted <= most ? (wanted, 1) : (most, most / wanted)
    }

    /// An opening `length` pixels long as a whole, odd number of them.
    static func opening(_ length: CGFloat) -> Int { max(3, Int(min(CGFloat(widestOpening), length)) | 1) }

    /// How far around itself a light past Threshold 95 is gathered from, in pixels.
    static func gather(side: CGFloat, density: Double) -> CGFloat { min(side, longestSide) * 0.03 * density }
}

nonisolated struct LensEffectSettings: Codable, Equatable, Sendable {
    static let starPointChoices = [4, 6, 8, 12, 14]
    static let bokehSizes: ClosedRange<Double> = 0.5...6

    var effect: LensEffect = .anamorphicFlare
    /// Anamorphic Flare and Starburst: how bright a light has to be to flare, 50–100%; past 95, how big and solid too
    /// (see `LensOptics.sources`).
    var threshold: Double = 90
    /// Anamorphic Flare: strength 0–100, and the streak's reach as a percentage of the layer's longer side.
    var flareAmount: Double = 50
    var flareLength: Double = 60
    /// How much the lens's coatings turn the streak blue along its length, 0–100: none keeps every streak the color of
    /// its light all the way.
    var flareBlue: Double = 80
    /// Starburst: strength, the spikes' reach (percent of the longer side), how many, and their angle in degrees.
    var starAmount: Double = 50
    var starLength: Double = 12
    var starPoints = 6
    var starAngle: Double = 15
    /// Mist: how much light scatters, and how far, 0–100.
    var mistStrength: Double = 50
    var mistSize: Double = 30
    /// Prism: how strong the ghosted copies are, how many, how far apart (percent of the longer side), which way in
    /// degrees (counterclockwise from right), how much they're softened, 0–100, and how far the glass splits each copy's
    /// red and blue apart, 0–100 (0 keeps them crisp; 30, the default, splits them 0.3% of the longer side).
    var prismAmount: Double = 80
    var prismCopies: Double = 5
    var prismOffset: Double = 6
    var prismAngle: Double = 180
    /// Copies on both sides of the picture rather than one, Copies of them each side.
    var prismBothWays = false
    var prismBlur: Double = 0
    var prismFringe: Double = 30
    /// Bokeh, always a full lens blur: the discs' size (percent of the longer side), how brightly lights open into
    /// them, how much of a disc's light gathers at its rim, as many lenses draw it, and the aperture's shape.
    var bokehRadius: Double = 2
    var bokehBrightness: Double = 50
    var bokehRing: Double = 100
    var bokehShape: BokehShape = .round

    init() {}

    /// Each setting read if it's there, its default if not, so settings added later don't make older files unreadable.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T { try values.decodeIfPresent(T.self, forKey: key) ?? fallback }
        let base = Self()
        effect = try read(.effect, base.effect); threshold = try read(.threshold, base.threshold)
        flareAmount = try read(.flareAmount, base.flareAmount); flareLength = try read(.flareLength, base.flareLength)
        flareBlue = try read(.flareBlue, base.flareBlue)
        starAmount = try read(.starAmount, base.starAmount); starLength = try read(.starLength, base.starLength)
        starPoints = try read(.starPoints, base.starPoints); starAngle = try read(.starAngle, base.starAngle)
        mistStrength = try read(.mistStrength, base.mistStrength); mistSize = try read(.mistSize, base.mistSize)
        prismAmount = try read(.prismAmount, base.prismAmount); prismCopies = try read(.prismCopies, base.prismCopies)
        prismOffset = try read(.prismOffset, base.prismOffset); prismAngle = try read(.prismAngle, base.prismAngle)
        prismBothWays = try read(.prismBothWays, base.prismBothWays); prismBlur = try read(.prismBlur, base.prismBlur)
        prismFringe = try read(.prismFringe, base.prismFringe)
        bokehRadius = try read(.bokehRadius, base.bokehRadius); bokehBrightness = try read(.bokehBrightness, base.bokehBrightness)
        bokehRing = try read(.bokehRing, base.bokehRing); bokehShape = try read(.bokehShape, base.bokehShape)
    }

    /// Nothing to do: OK closes as Cancel does.
    var isIdentity: Bool {
        switch effect {
        case .anamorphicFlare: flareAmount == 0
        case .starburst: starAmount == 0
        case .mist: mistStrength == 0
        case .prism: prismAmount == 0
        case .bokeh: false
        }
    }

    var normalized: Self {
        var result = self
        result.threshold = ImageAdjustmentPixels.clamp(threshold, 50...100, 90)
        result.flareAmount = ImageAdjustmentPixels.clamp(flareAmount, 0...100, 50)
        result.flareLength = ImageAdjustmentPixels.clamp(flareLength, 1...100, 60)
        result.flareBlue = ImageAdjustmentPixels.clamp(flareBlue, 0...100, 80)
        result.starAmount = ImageAdjustmentPixels.clamp(starAmount, 0...100, 50)
        result.starLength = ImageAdjustmentPixels.clamp(starLength, 2...40, 12)
        result.starPoints = Self.starPointChoices.contains(starPoints) ? starPoints : 6
        result.starAngle = ImageAdjustmentPixels.clamp(starAngle, -180...180, 15)
        result.mistStrength = ImageAdjustmentPixels.clamp(mistStrength, 0...100, 50)
        result.mistSize = ImageAdjustmentPixels.clamp(mistSize, 0...100, 30)
        result.prismAmount = ImageAdjustmentPixels.clamp(prismAmount, 0...100, 80)
        result.prismCopies = ImageAdjustmentPixels.clamp(prismCopies, 1...8, 5).rounded()
        result.prismOffset = ImageAdjustmentPixels.clamp(prismOffset, 0...50, 6)
        result.prismAngle = ImageAdjustmentPixels.clamp(prismAngle, -180...180, 180)
        result.prismBlur = ImageAdjustmentPixels.clamp(prismBlur, 0...100, 0)
        result.prismFringe = ImageAdjustmentPixels.clamp(prismFringe, 0...100, 30)
        result.bokehRadius = ImageAdjustmentPixels.clamp(bokehRadius, Self.bokehSizes.lowerBound...Self.bokehSizes.upperBound, 2)
        result.bokehBrightness = ImageAdjustmentPixels.clamp(bokehBrightness, 0...100, 50)
        result.bokehRing = ImageAdjustmentPixels.clamp(bokehRing, 0...100, 100)
        return result
    }

    /// The effect on `pixels`, an 8- or 16-bit layer's sRGB pixels. Sizes are proportions of the image, so a preview at
    /// a smaller size looks as the result will. `side` is the longer side of the whole picture `pixels` are of (see below),
    /// and `render` draws an image that many pixels wide and tall.
    /// A picture too big for the GPU to work on whole (`LensSize`) keeps its own pixels: only its light is made from a
    /// smaller copy, and laid over them part by part. `longest`: how big that is, for the tests.
    func apply(to pixels: CGImage, side: CGFloat, longest: CGFloat = LensSize.longestSide,
               render: (CIImage, Int, Int) throws -> CGImage) throws -> CGImage {
        let width = pixels.width, height = pixels.height
        let size = LensSize(CGSize(width: width, height: height), side: side, longest: longest)
        guard size.scale < 1 else { return try render(apply(to: CIImage(cgImage: pixels), side: side), width, height) }
        let settings = normalized
        // By Core Graphics: the picture itself never gets to Core Image.
        let small = CIImage(cgImage: try LensOptics.reduced(pixels, width: size.width, height: size.height))
        let made = try LensOptics.light(of: small.unpremultiplyingAlpha().settingAlphaOne(in: small.extent), settings, side: side * size.scale)
        let light = CIImage(cgImage: try DeepLayer.render(made, width: size.width, height: size.height, hdr: true)).clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / CGFloat(size.width), y: CGFloat(height) / CGFloat(size.height)))
        var whole: CGContext?
        for rows in LensSize.parts(of: height, longest: longest) {
            for columns in LensSize.parts(of: width, longest: longest) {
                try autoreleasepool {
                    let rect = CGRect(x: columns.lowerBound, y: rows.lowerBound, width: columns.count, height: rows.count)
                    guard let part = pixels.cropping(to: rect) else { throw ExportError.render }
                    // Rows count down from the top; Core Image's y points up.
                    let laid = LensOptics.laid(light.transformed(by: CGAffineTransform(translationX: -rect.minX, y: rect.maxY - CGFloat(height))),
                                               over: CIImage(cgImage: part), settings)
                    let drawn = try render(laid, columns.count, rows.count)
                    let context = try whole ?? (drawn.bitsPerComponent == 16
                        ? DeepLayer.context(width: width, height: height, hdr: DeepLayer.isHDR(drawn))
                        : BrushRaster.context(width: width, height: height, mask: false))
                    BrushRaster.draw(drawn, in: rect, mask: false, context: context)
                    whole = context
                }
            }
        }
        guard let image = whole?.makeImage() else { throw ExportError.render }
        return image
    }

    /// The effect on `original`, its sizes proportions of `side` pixels: the longer side of the whole picture, which an
    /// adjustment layer drawn a part at a time is only a piece of.
    func apply(to original: CIImage, side: CGFloat) throws -> CIImage {
        return try apply(to: original, side: side, size: LensSize(original.extent.size, side: side))
    }

    /// `size`: how big a picture of `original` its light is made from.
    func apply(to original: CIImage, side: CGFloat, size: LensSize) throws -> CIImage {
        let settings = normalized
        let extent = original.extent
        guard !extent.isEmpty else { return original }
        guard !extent.isInfinite else { throw ExportError.render }
        // The light arithmetic runs on opaque colors, and the layer's own transparency goes back on at the end: Core
        // Image's blends weigh light by its alpha, which a thin streak hardly has.
        let image = original.unpremultiplyingAlpha().settingAlphaOne(in: extent)
        guard size.scale == 1 else {
            // The canvas zoomed far in: its light from a smaller copy, over what's there.
            let shrink = CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
                .concatenating(CGAffineTransform(scaleX: CGFloat(size.width) / extent.width, y: CGFloat(size.height) / extent.height))
            let small = image.clampedToExtent().transformed(by: shrink).cropped(to: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            let light = try LensOptics.light(of: small, settings, side: side * size.scale).cropped(to: small.extent).clampedToExtent()
            return LensOptics.laid(light.transformed(by: shrink.inverted()), over: original, settings)
        }
        let result = settings.effect == .prism ? LensOptics.gamma(LensOptics.prism(image, settings, side: side, over: LensOptics.linear(image)))
            : LensOptics.lit(try LensOptics.light(of: image, settings, side: side), over: image, settings)
        return LensOptics.covered(result, by: original)
    }
}

/// The light arithmetic behind the lens effects, in Core Image.
private nonisolated enum LensOptics {
    static func linear(_ image: CIImage) -> CIImage { image.applyingFilter("CISRGBToneCurveToLinear") }
    static func gamma(_ image: CIImage) -> CIImage { image.applyingFilter("CILinearToSRGBToneCurve") }

    /// `pixels` drawn smaller, at their own depth.
    static func reduced(_ pixels: CGImage, width: Int, height: Int) throws -> CGImage {
        let context = pixels.bitsPerComponent == 16 ? try DeepLayer.context(width: width, height: height, hdr: DeepLayer.isHDR(pixels))
            : try BrushRaster.context(width: width, height: height, mask: false)
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(pixels, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// The light an effect makes of `image`, linear: what `lit` lays over a picture, or for Bokeh all that shows.
    static func light(of image: CIImage, _ settings: LensEffectSettings, side: CGFloat) throws -> CIImage {
        switch settings.effect {
        case .anamorphicFlare: anamorphic(image, settings, side: side)
        case .starburst: starburst(image, settings, side: side)
        case .mist: mist(image, settings, side: side)
        case .prism: prism(image, settings, side: side, over: CIImage(color: .black).cropped(to: image.extent))
        case .bokeh: try bokeh(image, settings, side: side)
        }
    }

    /// `image`, opaque, with an effect's `light` on it.
    static func lit(_ light: CIImage, over image: CIImage, _ settings: LensEffectSettings) -> CIImage {
        switch settings.effect {
        case .anamorphicFlare, .starburst: gamma(lay(light, over: linear(image)))
        case .mist: gamma(lay(light, over: scaled(linear(image), 1 - scatter(settings))))
        case .prism: gamma(lighten(light, linear(image)))
        case .bokeh: gamma(light)
        }
    }

    /// `result` where `original` is, with its transparency.
    static func covered(_ result: CIImage, by original: CIImage) -> CIImage {
        result.cropped(to: original.extent).applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: original])
    }

    /// `light` made from a smaller copy of `original`, on it.
    static func laid(_ light: CIImage, over original: CIImage, _ settings: LensEffectSettings) -> CIImage {
        let image = original.unpremultiplyingAlpha().settingAlphaOne(in: original.extent)
        return covered(lit(light, over: image, settings), by: original)
    }

    /// Red, green and blue scaled, alpha left as it is.
    static func scaled(_ image: CIImage, _ red: Double, _ green: Double, _ blue: Double) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: red, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: green, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: blue, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    static func scaled(_ image: CIImage, _ amount: Double) -> CIImage { scaled(image, amount, amount, amount) }

    /// Light added to light, both laid over black first: the blend weighs light by its alpha, which a thin streak
    /// hardly has. Not `CIAdditionCompositing`, which adds the alphas too, past one.
    static func add(_ light: CIImage, to image: CIImage) -> CIImage {
        let black = CIImage(color: .black)
        return light.composited(over: black).applyingFilter("CILinearDodgeBlendMode", parameters: [
            kCIInputBackgroundImageKey: image.composited(over: black)])
    }

    /// Light added to a picture that may be brighter than white itself, as an HDR layer is: `add` cuts all of it off at
    /// white. Up to white the two are the same; past it the picture keeps what it has, and the further past, the more of
    /// the light it takes as well, so nothing jumps where white is passed.
    static func lay(_ light: CIImage, over image: CIImage) -> CIImage {
        let black = CIImage(color: .black), light = light.composited(over: black), image = image.composited(over: black)
        let past = raised(image, by: -1).applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: black])
        let most = raised(past.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: raised(light, by: 1)]), by: 1)
        return sum(light, image).applyingFilter("CIMinimumCompositing", parameters: [kCIInputBackgroundImageKey: most])
    }

    /// Two opaque lights added, however bright: it's the alphas that are kept at one.
    static func sum(_ light: CIImage, _ other: CIImage) -> CIImage {
        let sum = light.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: other])
        return sum.settingAlphaOne(in: sum.extent)
    }

    static func raised(_ image: CIImage, by amount: Double) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: amount, y: amount, z: amount, w: 0)])
    }

    /// The light brighter than `threshold` (0–1, on the picture's own tones), in linear light, fading in above it.
    static func highlights(_ image: CIImage, threshold: Double) -> CIImage {
        // Over black, not clear: a tone curve or blend reads a dim light divided by its alpha.
        linear(image).applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .black), kCIInputMaskImageKey: brightness(image, above: threshold),
        ]).cropped(to: image.extent)
    }

    /// How far each pixel is above `threshold` in brightness, 0–1, as a gray mask.
    static func brightness(_ image: CIImage, above threshold: Double) -> CIImage {
        let t = min(0.95, max(0, threshold)), k = 1 - t
        let luminance = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let gray = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": luminance, "inputGVector": luminance, "inputBVector": luminance,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
        return gray.applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: t, y: 0),
            "inputPoint2": CIVector(x: t + k * 0.4, y: 0.25), "inputPoint3": CIVector(x: t + k * 0.75, y: 0.7),
            "inputPoint4": CIVector(x: 1, y: 1)])
    }

    /// The lights a flare or starburst is made from, by Threshold (0.5–1). Up to 0.95 it's how bright a light is. Past
    /// that, a photo's brightest lights are all clipped to white, so it's how big and solid a bright spot is: a pixel
    /// stays only where its surroundings are lit too, over a wider area the higher Threshold goes, until only the
    /// strongest one or two sources are left.
    static func sources(_ image: CIImage, threshold: Double, side: CGFloat) -> CIImage {
        guard threshold > 0.95 else { return highlights(image, threshold: threshold) }
        let extent = image.extent
        let density = min(1, (threshold - 0.95) / 0.05)
        let lit = brightness(image, above: 0.95)
        let around = lit.clampedToExtent().applyingGaussianBlur(sigma: side * 0.03 * density).cropped(to: extent)
        // Measured against the photo's own strongest source, so the top of the range always leaves it.
        var peak: Float = 0
        PixelAdjust.ciContext.render(around.applyingFilter("CIAreaMaximum", parameters: [kCIInputExtentKey: CIVector(cgRect: extent)]),
                                     toBitmap: &peak, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .Rf, colorSpace: nil)
        guard peak > 0.001 else { return highlights(image, threshold: 0.95) }
        // Scaled so the strongest is 1 first: a tone curve works at 8-bit steps, too coarse for these small values.
        let cut = 0.25 + 0.6 * density, soft = 0.05
        let solid = scaled(around, 1 / Double(peak)).applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: max(0, cut - soft), y: 0),
            "inputPoint2": CIVector(x: cut, y: 0.5), "inputPoint3": CIVector(x: cut + soft, y: 1),
            "inputPoint4": CIVector(x: max(1, cut + soft * 2), y: 1)])
        // A light that qualifies keeps all of itself, not just its middle.
        let whole = solid.applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: LensSize.gather(side: side, density: density)]).cropped(to: extent)
        let mask = lit.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: whole])
        return linear(image).applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .black), kCIInputMaskImageKey: mask]).cropped(to: extent)
    }

    /// Only the lights shorter than `height` pixels: the light less its vertical opening, so a wide bright area drops
    /// out and a lamp or a glint stays.
    static func compact(_ light: CIImage, height: CGFloat) -> CIImage {
        let size = LensSize.opening(height)
        let opened = light.applyingFilter("CIMorphologyRectangleMinimum", parameters: ["inputWidth": 1, "inputHeight": size])
            .applyingFilter("CIMorphologyRectangleMaximum", parameters: ["inputWidth": 1, "inputHeight": size])
        return light.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: light, kCIInputImageKey: opened])
    }

    /// `image` blurred along `angle` (radians) with a standard deviation of `along` pixels and `across` pixels across
    /// it: squeezed along the line, blurred evenly and stretched back, so a long streak costs no more than a short one.
    /// `spread` first draws each light out along the line, which lifts a small light far more than a wide bright area.
    static func streak(_ image: CIImage, angle: CGFloat, along: CGFloat, across: CGFloat, spread: CGFloat = 0) -> CIImage {
        let across = max(0.5, across)
        var turned = angle == 0 ? image : image.transformed(by: CGAffineTransform(rotationAngle: -angle))
        if spread >= 3 {
            turned = turned.applyingFilter("CIMorphologyRectangleMaximum", parameters: [
                "inputWidth": LensSize.opening(spread), "inputHeight": 1])
        }
        let origin = turned.extent.origin
        let (squeeze, strength) = LensSize.squeeze(width: turned.extent.width, along: along, across: across)
        let small = turned.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 1, kCIInputAspectRatioKey: 1 / squeeze])
        var back = small.applyingGaussianBlur(sigma: across)
            .transformed(by: CGAffineTransform(scaleX: squeeze, y: 1))
            .transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
        if strength < 1 { back = scaled(back, strength) }
        return angle == 0 ? back : back.transformed(by: CGAffineTransform(rotationAngle: angle))
    }

    /// Horizontal streaks as an anamorphic lens's cylindrical glass draws them, made from the picture's own light.
    /// Lights brighter than Threshold flare, the more the brighter they are, and concentrated ones — a lamp, the sun,
    /// daylight through an opening — count for far more than the same light scattered in glints. Each throws a thin line across the frame inside a softer band, a white core and a veil.
    /// Near the light a streak keeps the light's own color; along it the coatings turn it blue, reaching farthest in
    /// blue and least in red, as much as Blue asks. Each color is eased off before it's tinted, so a strong streak stays
    /// saturated rather than whitening.
    static func anamorphic(_ image: CIImage, _ settings: LensEffectSettings, side: CGFloat) -> CIImage {
        let extent = image.extent
        let reach = side * settings.flareLength / 100, thin = max(0.5, side * 0.0008)
        let amount = settings.flareAmount / 50, blue = settings.flareBlue / 100
        let spread = sources(image, threshold: settings.threshold / 100, side: side).clampedToExtent()
            .applyingGaussianBlur(sigma: side * 0.004).cropped(to: extent)
        let lifted = add(spread, to: CIImage(color: CIColor(red: 0.12, green: 0.12, blue: 0.12)).cropped(to: extent))
        let sources = scaled(spread.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: lifted]), 1.6)
            .cropped(to: extent)
        // The thin line comes from compact lights only: drawn from a big one it would be as tall as the light.
        let lineSources = compact(sources, height: side * 0.012)
        let lengths = [1 - 0.7 * blue, 1 - 0.4 * blue, 1.0], coat = [1 - blue * 0.9, 1 - blue * 0.62, 1.0]
        func only(_ light: CIImage, _ channel: Int, _ gain: Double) -> CIImage {
            scaled(light, channel == 0 ? gain : 0, channel == 1 ? gain : 0, channel == 2 ? gain : 0)
        }
        var flare = CIImage.empty()
        for channel in 0..<3 {
            let line = streak(lineSources, angle: 0, along: reach * lengths[channel], across: thin)
            flare = add(only(softClip(scaled(line, 4 * amount), limit: 0.6), channel, coat[channel]), to: flare)
            // The band: brightest near the light, fading toward the frame's edges.
            var band = CIImage.empty()
            for (fraction, weight) in [(0.08, 0.8), (0.3, 0.35), (0.9, 0.15)] {
                let along = reach * fraction * lengths[channel]
                let gain = weight * pow(along / (side * 0.08), 0.5) * amount
                band = add(scaled(streak(sources, angle: 0, along: along, across: side * 0.006), gain), to: band)
            }
            flare = add(only(softClip(band, limit: 0.7), channel, coat[channel]), to: flare)
        }
        let core = streak(sources, angle: 0, along: side * 0.015, across: thin * 3)
        let veil = sources.clampedToExtent().applyingGaussianBlur(sigma: side * 0.04).cropped(to: extent)
        flare = add(scaled(core, 1.2 * amount), to: flare)
        return add(scaled(veil, 0.5 * amount * coat[0], 0.5 * amount * coat[1], 0.5 * amount), to: flare)
    }

    /// Thin spikes from each light, as an aperture's blades diffract it: fading quickly from the light, and a little
    /// longer in red than in blue, as diffraction spreads longer waves farther. Each direction's work is shared: the
    /// picture turned once, each length's lights spread once for all three colors, and the spikes summed before
    /// turning back once.
    static func starburst(_ image: CIImage, _ settings: LensEffectSettings, side: CGFloat) -> CIImage {
        let light = sources(image, threshold: settings.threshold / 100, side: side)
        let reach = side * settings.starLength / 100, thin = max(0.5, side * 0.0006)
        let spokes = max(1, settings.starPoints / 2)
        var rays = CIImage.empty()
        for spoke in 0..<spokes {
            let theta = settings.starAngle * .pi / 180 + Double(spoke) * .pi / Double(spokes)
            let turned = light.transformed(by: CGAffineTransform(rotationAngle: -theta))
            var spikes = CIImage.empty()
            for (fraction, weight) in [(0.04, 1.8), (0.12, 0.9), (0.35, 0.35), (1.0, 0.1)] {
                // Each light drawn out along the spike first, so a small light spikes as a big one does.
                let width = max(thin * 2, reach * fraction) * 0.8
                let spread = width >= 3 ? turned.applyingFilter("CIMorphologyRectangleMaximum", parameters: [
                    "inputWidth": LensSize.opening(width), "inputHeight": 1]) : turned
                let gain = weight * settings.starAmount / 50
                for (channel, stretch) in [(0, 1.0), (1, 0.9), (2, 0.8)] {
                    let along = max(thin * 2, reach * fraction * stretch)
                    let blurred = streak(spread, angle: 0, along: along, across: thin)
                    spikes = add(scaled(blurred, channel == 0 ? gain : 0, channel == 1 ? gain : 0, channel == 2 ? gain : 0), to: spikes)
                }
            }
            rays = add(spikes.transformed(by: CGAffineTransform(rotationAngle: theta)), to: rays)
        }
        return rays
    }

    /// A diffusion filter, as a black mist one: a share of every pixel's light scatters into a near halo and a wide
    /// veil rather than being added, so bright areas soften and spill and the shadows lift a little, without the whole
    /// picture brightening. The brightest lights scatter a little extra.
    static func mist(_ image: CIImage, _ settings: LensEffectSettings, side: CGFloat) -> CIImage {
        let extent = image.extent
        let light = linear(image)
        let scale = side * (0.2 + settings.mistSize / 100 * 1.8) / 100
        let near = light.clampedToExtent().applyingGaussianBlur(sigma: scale * 0.6).cropped(to: extent)
        let far = light.clampedToExtent().applyingGaussianBlur(sigma: scale * 4).cropped(to: extent)
        let glow = highlights(image, threshold: 0.75).clampedToExtent().applyingGaussianBlur(sigma: scale * 1.5).cropped(to: extent)
        let scatter = scatter(settings)
        // Together less than white, but from an HDR layer's lights, which keep all of it.
        return sum(scaled(glow, settings.mistStrength / 100 * 0.35), sum(scaled(far, scatter * 0.4), scaled(near, scatter * 0.6)))
    }

    /// The share of every pixel's light Mist scatters.
    static func scatter(_ settings: LensEffectSettings) -> Double { settings.mistStrength / 100 * 0.4 }

    /// The blur of a lens focused elsewhere: every point spreads into a disc of the aperture's shape, not the soft
    /// smear of a Gaussian blur (see `MetalBokeh`). In a real photo a light is far brighter than white, so its disc
    /// stays bright: the lights are boosted, blurred on their own and eased back, so a wide bright area doesn't blow out.
    static func bokeh(_ image: CIImage, _ settings: LensEffectSettings, side: CGFloat) throws -> CIImage {
        let extent = image.extent
        let radius = side * settings.bokehRadius / 100
        guard let gpu = MetalBokeh.shared else { throw ExportError.render }
        func disc(_ light: CIImage) throws -> CIImage {
            try gpu.blur(light, extent: extent, radius: radius, shape: settings.bokehShape, ring: settings.bokehRing / 100)
        }
        // Even at its least, lights open into clear discs: Brightness says how much they glow, not whether.
        let lights = scaled(highlights(image, threshold: 0.8), 12 + settings.bokehBrightness * 0.7)
        return lay(softClip(try disc(lights), limit: 0.8), over: try disc(linear(image)))
    }

    /// Light compressed smoothly toward `limit`: nearly unchanged when dim, never past it.
    static func softClip(_ light: CIImage, limit: Double) -> CIImage {
        let curved = scaled(light.composited(over: CIImage(color: .black)), 1 / (4 * limit)).applyingFilter("CIToneCurve", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0.0625, y: 0.224), "inputPoint2": CIVector(x: 0.125, y: 0.398),
            "inputPoint3": CIVector(x: 0.25, y: 0.638), "inputPoint4": CIVector(x: 1, y: 1)])
        return scaled(curved, limit)
    }

    /// A prism held before the lens: copies of the picture stepped along a line, one way or both, each fainter than the
    /// last, with a color fringe from the glass as wide as Fringe asks. A copy shows where it's brighter than what's behind it, so lit
    /// shapes echo into the shadows and nothing darkens. Blur softens the copies, more the farther they're pushed.
    /// `behind`: what the copies show over, in linear light.
    static func prism(_ image: CIImage, _ settings: LensEffectSettings, side: CGFloat, over behind: CIImage) -> CIImage {
        let extent = image.extent
        let light = linear(image)
        let theta = settings.prismAngle * .pi / 180
        let direction = CGVector(dx: cos(theta), dy: sin(theta))
        let shift = side * settings.prismOffset / 100
        var result = behind
        // Farthest first, so each nearer copy shows over it.
        let sides: [CGFloat] = settings.prismBothWays ? [1, -1] : [1]
        for copy in stride(from: Int(settings.prismCopies), through: 1, by: -1) {
            var ghost = CIImage.empty()
            for way in sides {
                func moved(_ along: CGFloat) -> CIImage {
                    light.transformed(by: CGAffineTransform(translationX: direction.dx * along * way, y: direction.dy * along * way))
                }
                let step = shift * CGFloat(copy)
                guard settings.prismFringe > 0 else {
                    ghost = lighten(moved(step), ghost)
                    continue
                }
                let fringe = side * settings.prismFringe / 10_000
                for (channel, along) in [(0, step + fringe), (1, step), (2, step - fringe)] {
                    ghost = lighten(scaled(moved(along), channel == 0 ? 1 : 0, channel == 1 ? 1 : 0, channel == 2 ? 1 : 0), ghost)
                }
            }
            if settings.prismBlur > 0 {
                ghost = ghost.clampedToExtent().applyingGaussianBlur(sigma: side * settings.prismBlur / 10_000 * Double(copy))
            }
            let fade = pow(0.78, Double(copy - 1)) * settings.prismAmount / 100
            result = lighten(scaled(ghost.cropped(to: extent), fade), result)
        }
        return result
    }

    /// The brighter of the two in each color. Not `CILightenBlendMode`, which cuts light brighter than white off.
    static func lighten(_ image: CIImage, _ background: CIImage) -> CIImage {
        image.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: background])
    }
}
