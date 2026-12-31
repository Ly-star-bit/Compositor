import CoreGraphics
import CoreImage
import ImageIO

/// The camera's own rendering, as a change to the decoder's: a tone curve and a color matrix, both on sRGB values. It
/// holds what exposure and white balance can't, a camera's contrast and the way its style (Classic Chrome, a Photo
/// Style) mutes or turns colors. Black, white and every neutral gray stay neutral, so it can't bring in a cast.
nonisolated struct RawCameraLook: Equatable, Sendable {
    /// The curve is x + x(1 − x)(lift + slope·x), which leaves black and white where they are.
    var lift = 0.0, slope = 0.0
    /// How much of each other channel goes into red (of green, blue), green (of red, blue) and blue (of red, green).
    /// Each row of the matrix sums to one.
    var red = SIMD2<Double>.zero, green = SIMD2<Double>.zero, blue = SIMD2<Double>.zero

    var rows: [SIMD3<Double>] {
        [SIMD3(1 - red.sum(), red.x, red.y), SIMD3(green.x, 1 - green.sum(), green.y), SIMD3(blue.x, blue.y, 1 - blue.sum())]
    }
    func curve(_ x: SIMD3<Double>) -> SIMD3<Double> { x + x * (1 - x) * (lift + slope * x) }
    func callAsFunction(_ color: SIMD3<Double>) -> SIMD3<Double> {
        let toned = curve(color), rows = rows
        return SIMD3((rows[0] * toned).sum(), (rows[1] * toned).sum(), (rows[2] * toned).sum()).clamped(lowerBound: .zero, upperBound: .one)
    }

    /// Whether it's one a camera could have: brighter stays brighter, and no channel is mostly made of the others.
    var isPlausible: Bool {
        let steepness = stride(from: 0.0, through: 1, by: 0.05).map { 1 + lift * (1 - 2 * $0) + slope * $0 * (2 - 3 * $0) }
        return steepness.allSatisfy { $0 > 0.15 && $0 < 4 }
            && [red, green, blue].allSatisfy { abs($0.x) < 0.6 && abs($0.y) < 0.6 && abs($0.sum()) < 0.7 }
    }

    /// `image`, in the linear working space, with `amount` of the look on it.
    func applied(to image: CIImage, amount: Double) -> CIImage {
        guard amount > 0 else { return image }
        var part = self
        part.lift *= amount
        part.slope *= amount
        part.red *= amount
        part.green *= amount
        part.blue *= amount
        let curve = CIVector(x: 0, y: 1 + part.lift, z: part.slope - part.lift, w: -part.slope)
        let rows = part.rows.map { CIVector(x: $0.x, y: $0.y, z: $0.z, w: 0) }
        // Held to what sRGB shows first, as the layer's pixels are anyway: the curve means nothing past white.
        return image.applyingFilter("CILinearToSRGBToneCurve").applyingFilter("CIColorClamp")
            .applyingFilter("CIColorPolynomial", parameters: ["inputRedCoefficients": curve, "inputGreenCoefficients": curve,
                                                              "inputBlueCoefficients": curve])
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": rows[0], "inputGVector": rows[1], "inputBVector": rows[2]])
            .applyingFilter("CISRGBToneCurveToLinear")
    }

    /// The look that takes the colors `shown` to `target`, both three values a pixel. Nil when they're alike already or
    /// it wouldn't bring them clearly closer.
    static func fit(_ shown: [Double], to target: [Double]) -> RawCameraLook? {
        func colors(_ values: [Double]) -> [SIMD3<Double>] {
            stride(from: 0, to: values.count - 2, by: 3).map { SIMD3(values[$0], values[$0 + 1], values[$0 + 2]) }
        }
        let from = colors(shown), to = colors(target)
        guard !from.isEmpty, from.count == to.count else { return nil }
        func rms(_ look: RawCameraLook) -> Double {
            var total = 0.0
            for i in from.indices {
                let off = look(from[i]) - to[i]
                total += (off * off).sum()
            }
            return sqrt(total / Double(from.count * 3))
        }
        let before = rms(RawCameraLook())
        guard before > 0.008 else { return nil }

        /// Two unknowns by least squares, held toward zero by `hold`, so colors the photo hasn't got are left alone.
        struct Pair {
            var aa: Double, ab = 0.0, bb: Double, a = 0.0, b = 0.0
            init(hold: Double) { (aa, bb) = (hold, hold) }
            mutating func add(_ x: Double, _ y: Double, is value: Double, weight: Double) {
                aa += weight * x * x
                ab += weight * x * y
                bb += weight * y * y
                a += weight * x * value
                b += weight * y * value
            }
            var solution: SIMD2<Double> {
                let determinant = aa * bb - ab * ab
                return determinant > 0 ? SIMD2(a * bb - b * ab, b * aa - a * ab) / determinant : .zero
            }
        }
        var look = RawCameraLook()
        let hold = Double(from.count) * 0.001
        // The curve and the matrix in turn, each with the other as it stands.
        for _ in 0..<24 {
            // Less say for pixels far off: the preview's framing or lens correction can differ from the RAW's.
            let weights = from.indices.map { i in
                let off = look(from[i]) - to[i]
                return 1 / (1 + (off * off).sum() / 0.0036)
            }
            let rows = look.rows
            var tone = Pair(hold: hold * 0.1)
            for i in from.indices {
                let bend = from[i] * (1 - from[i])
                for channel in 0..<3 {
                    let row = rows[channel]
                    tone.add((row * bend).sum(), (row * bend * from[i]).sum(), is: to[i][channel] - (row * from[i]).sum(), weight: weights[i])
                }
            }
            (look.lift, look.slope) = (tone.solution.x, tone.solution.y)
            var mixes = [Pair](repeating: Pair(hold: hold), count: 3)
            for i in from.indices {
                let toned = look.curve(from[i])
                for (channel, others) in [(1, 2), (0, 2), (0, 1)].enumerated() {
                    mixes[channel].add(toned[others.0] - toned[channel], toned[others.1] - toned[channel],
                                       is: to[i][channel] - toned[channel], weight: weights[i])
                }
            }
            (look.red, look.green, look.blue) = (mixes[0].solution, mixes[1].solution, mixes[2].solution)
        }
        guard look.isPlausible, rms(look) < before * 0.85 else { return nil }
        return look
    }
}

/// Fits the RAW decoder's starting look to the camera's own embedded preview. Some cameras' files come out of the
/// system decoder dark or green; the camera's preview shows what they should look like as shot, so the default
/// exposure and tint can be moved to it while the sliders stay at zero. The temperature stays the camera's own, from the
/// file: a preview in a camera style or LUT the decoder knows nothing of would pull it far off to make up for the
/// style's colors, turning the photo red or blue. What's left, the camera's tones and colors, is a look of its own.
nonisolated enum RawPreviewCalibration {
    /// What the preview shows that the decoder's starting point does not, added when the file is developed.
    struct Correction: Equatable, Sendable {
        var exposure: Float
        var tintOffset: Float
        var look: RawCameraLook?
    }

    private static let width = 32, height = 48

    /// The correction for a RAW file whose embedded `preview`, turned as the file holds it, is at least 320 pixels
    /// across and agrees with the detected image proportions. Nil when the preview is unhelpful, in black and white or
    /// toned by a style of the camera's, or when the decoder already matches it.
    static func fit(_ filter: CIRAWFilter, to preview: CIImage, settings: RawDevelopSettings, context: CIContext) -> Correction? {
        let extent = preview.extent
        guard max(extent.width, extent.height) >= 320 else { return nil }
        let native = filter.nativeSize
        let turned = filter.orientation.rawValue >= 5
        let previewExtent = preview.oriented(filter.orientation).extent
        let previewAspect = previewExtent.width / max(1, previewExtent.height)
        let rawAspect = turned ? native.height / max(1, native.width) : native.width / max(1, native.height)
        guard abs(previewAspect - rawAspect) <= rawAspect * 0.05 else { return nil }

        let target = pixels(of: preview.oriented(filter.orientation), context: context)
        let count = target.count
        guard count == width * height * 3 else { return nil }

        filter.boostAmount = settings.boost
        if settings.supportsNoiseReduction { filter.luminanceNoiseReductionAmount = settings.noiseReduction }
        if settings.supportsLensCorrection { filter.isLensCorrectionEnabled = settings.lensCorrection }
        if settings.supportsHighlightRecovery { filter.isHighlightRecoveryEnabled = settings.highlightRecovery }
        filter.neutralTemperature = settings.temperature

        func residual(_ exposure: Float, _ tint: Float) -> [Double]? {
            filter.exposure = exposure
            filter.neutralTint = tint
            guard let output = filter.outputImage else { return nil }
            let shown = pixels(of: output, context: context)
            guard shown.count == count else { return nil }
            return zip(shown, target).map { $0 - $1 }
        }
        func cost(_ values: [Double]) -> Double { values.reduce(0) { $0 + $1 * $1 } }

        var exposure = settings.exposure, tint = settings.tint
        guard let base = residual(exposure, tint) else { return nil }
        let baseCost = cost(base)
        let baseRMS = sqrt(baseCost / Double(count))
        // A photo taken in black and white or sepia keeps its colors in the RAW: moved to that preview, the tint
        // would color them. Color previews hold at least three quarters of the RAW's own; a gray scene has too
        // few to tell by.
        let variety = colorVariety(zip(base, target).map { $0 + $1 })
        guard variety < 0.01 || colorVariety(target) > variety * 0.5 else { return nil }
        /// With the look for what the exposure and tint leave of the difference.
        func correction(exposure: Float, tint: Float, leaving residual: [Double]) -> Correction? {
            let look = RawCameraLook.fit(zip(residual, target).map { $0 + $1 }, to: target)
            guard look != nil || exposure != 0 || tint != 0 else { return nil }
            return Correction(exposure: exposure, tintOffset: tint, look: look)
        }
        // A normal file is exposed about as its camera's preview; only move one that isn't.
        guard baseRMS > 0.06 else { return correction(exposure: 0, tint: 0, leaving: base) }
        var current = base
        var currentCost = baseCost
        let exposureStep: Float = 0.35, tintStep: Float = 12
        for _ in 0..<6 {
            guard let brighter = residual(exposure + exposureStep, tint), let pinker = residual(exposure, tint + tintStep) else { return nil }
            // Least squares for the two: how far each has to go for what's left of the difference to disappear.
            var ee = 0.0, et = 0.0, tt = 0.0, e = 0.0, t = 0.0
            for i in 0..<count {
                let byExposure = (brighter[i] - current[i]) / Double(exposureStep), byTint = (pinker[i] - current[i]) / Double(tintStep)
                ee += byExposure * byExposure
                et += byExposure * byTint
                tt += byTint * byTint
                e -= byExposure * current[i]
                t -= byTint * current[i]
            }
            // Held back a little, each in proportion: a unit of tint changes the picture far less than a stop does.
            ee = ee * 1.001 + 1e-9
            tt = tt * 1.001 + 1e-9
            let determinant = ee * tt - et * et
            guard abs(determinant) > 1e-12 else { break }
            let moreExposure = (e * tt - t * et) / determinant, moreTint = (ee * t - et * e) / determinant
            let scale = min(1, 1.2 / max(abs(moreExposure), 1e-9), 40 / max(abs(moreTint), 1e-9))
            let nextExposure = min(4, max(-3, exposure + Float(moreExposure * scale)))
            let nextTint = min(150, max(-150, tint + Float(moreTint * scale)))
            guard let next = residual(nextExposure, nextTint), cost(next) < currentCost else { break }
            exposure = nextExposure
            tint = nextTint
            current = next
            currentCost = cost(next)
            if sqrt(currentCost / Double(count)) < 0.008 { break }
        }
        let bestRMS = sqrt(currentCost / Double(count))
        let moreExposure = exposure - settings.exposure, moreTint = tint - settings.tint
        guard bestRMS < baseRMS * 0.7, bestRMS < 0.16, abs(moreExposure) > 0.05 || abs(moreTint) > 3 else {
            return correction(exposure: 0, tint: 0, leaving: base)
        }
        return correction(exposure: moreExposure, tint: moreTint, leaving: current)
    }

    /// How much red and blue vary among pixels of about the same green: nothing in black and white, next to nothing in a
    /// picture toned in one color, whatever that is.
    static func colorVariety(_ values: [Double]) -> Double {
        let levels = 24
        var count = [Double](repeating: 0, count: levels)
        var sums = [SIMD2<Double>](repeating: .zero, count: levels), squares = sums
        for i in stride(from: 0, to: values.count, by: 3) {
            let green = values[i + 1], level = min(levels - 1, max(0, Int(green * Double(levels))))
            let color = SIMD2(values[i] - green, values[i + 2] - green)
            count[level] += 1
            sums[level] += color
            squares[level] += color * color
        }
        var left = 0.0
        for level in 0..<levels where count[level] > 0 { left += (squares[level] - sums[level] * sums[level] / count[level]).sum() }
        return sqrt(max(0, left) / Double(max(1, values.count / 3)))
    }

    /// The image reduced to a small grid of sRGB values, three channels a pixel.
    private static func pixels(of image: CIImage, context: CIContext) -> [Double] {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return [] }
        // Each value from all the pixels it stands for: fine detail picked out by the odd pixel differs between the two.
        let scale = CGFloat(height) / extent.height
        let scaled = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)).clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale,
                                                                   kCIInputAspectRatioKey: CGFloat(width) / extent.width / scale])
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        context.render(scaled, toBitmap: &bytes, rowBytes: width * 4, bounds: bounds, format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        var values = [Double]()
        values.reserveCapacity(width * height * 3)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            values.append(Double(bytes[i]) / 255)
            values.append(Double(bytes[i + 1]) / 255)
            values.append(Double(bytes[i + 2]) / 255)
        }
        return values
    }
}
