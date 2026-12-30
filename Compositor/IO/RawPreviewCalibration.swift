import CoreGraphics
import CoreImage
import ImageIO

/// Fits the RAW decoder's starting look to the camera's own embedded preview. Some cameras' files come out of the
/// system decoder dark or green; the camera's preview shows what they should look like as shot, so the default
/// exposure and tint can be moved to it while the sliders stay at zero. The temperature stays the camera's own, from the
/// file: a preview in a camera style or LUT the decoder knows nothing of would pull it far off to make up for the
/// style's colors, turning the photo red or blue.
nonisolated enum RawPreviewCalibration {
    /// What the preview shows that the decoder's starting point does not, added when the file is developed.
    struct Correction: Equatable, Sendable {
        var exposure: Float
        var tintOffset: Float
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
        // A normal file already looks like its camera's preview; only correct one that doesn't.
        guard baseRMS > 0.06 else { return nil }
        // A photo taken in black and white or sepia keeps its colors in the RAW: moved to that preview, the tint
        // would color them. Color previews hold at least three quarters of the RAW's own; a gray scene has too
        // few to tell by.
        let variety = colorVariety(zip(base, target).map { $0 + $1 })
        guard variety < 0.01 || colorVariety(target) > variety * 0.5 else { return nil }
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
        guard bestRMS < baseRMS * 0.7, bestRMS < 0.16 else { return nil }
        let correction = Correction(exposure: exposure - settings.exposure, tintOffset: tint - settings.tint)
        guard abs(correction.exposure) > 0.05 || abs(correction.tintOffset) > 3 else { return nil }
        return correction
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
        let scaled = image.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width,
                                                              y: CGFloat(height) / extent.height))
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
