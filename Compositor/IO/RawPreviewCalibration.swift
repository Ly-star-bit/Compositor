import CoreGraphics
import CoreImage
import ImageIO

/// Fits the RAW decoder's starting look to the camera's own embedded preview. Some cameras' files come out of the
/// system decoder dark or off-color; the camera's preview shows what they should look like as shot, so the default
/// exposure and white balance can be moved to it while the sliders stay at zero.
nonisolated enum RawPreviewCalibration {
    /// What the preview shows that the decoder's starting point does not, added when the file is developed.
    struct Correction: Equatable, Sendable {
        var exposure: Float
        var temperatureOffset: Float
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

        func render(_ values: [Float]) -> [Double] {
            filter.exposure = values[0]
            filter.neutralTemperature = values[1]
            filter.neutralTint = values[2]
            guard let output = filter.outputImage else { return [] }
            return pixels(of: output, context: context)
        }
        func residual(_ values: [Float]) -> [Double]? {
            let shown = render(values)
            guard shown.count == count else { return nil }
            return zip(shown, target).map { $0 - $1 }
        }
        func cost(_ values: [Double]) -> Double { values.reduce(0) { $0 + $1 * $1 } }
        func solve(_ matrix: [[Double]], _ vector: [Double]) -> [Double]? {
            var m = matrix, v = vector
            for column in 0..<3 {
                var pivot = column
                for row in (column + 1)..<3 where abs(m[row][column]) > abs(m[pivot][column]) { pivot = row }
                guard abs(m[pivot][column]) > 1e-12 else { return nil }
                if pivot != column { m.swapAt(pivot, column); v.swapAt(pivot, column) }
                let divisor = m[column][column]
                for j in column..<3 { m[column][j] /= divisor }
                v[column] /= divisor
                for row in 0..<3 where row != column {
                    let factor = m[row][column]
                    for j in column..<3 { m[row][j] -= factor * m[column][j] }
                    v[row] -= factor * v[column]
                }
            }
            return v
        }

        var parameters: [Float] = [settings.exposure, settings.temperature, settings.tint]
        guard let base = residual(parameters) else { return nil }
        let baseCost = cost(base)
        let baseRMS = sqrt(baseCost / Double(count))
        // A normal file already looks like its camera's preview; only correct one that doesn't.
        guard baseRMS > 0.06 else { return nil }
        // A photo taken in black and white or sepia keeps its colors in the RAW: moved to that preview, the white
        // balance would tint them. Color previews hold at least three quarters of the RAW's own; a gray scene has too
        // few to tell by.
        let variety = colorVariety(zip(base, target).map { $0 + $1 })
        guard variety < 0.01 || colorVariety(target) > variety * 0.5 else { return nil }
        var current = base
        var currentCost = baseCost
        let steps: [Float] = [0.35, 180, 12]
        let caps: [Float] = [1.2, 1200, 40]
        for _ in 0..<6 {
            var columns: [[Double]] = []
            columns.reserveCapacity(3)
            for dimension in 0..<3 {
                var perturbed = parameters
                perturbed[dimension] += steps[dimension]
                guard let changed = residual(perturbed), changed.count == count else { return nil }
                columns.append((0..<count).map { (changed[$0] - current[$0]) / Double(steps[dimension]) })
            }
            var normal = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
            var gradient = [Double](repeating: 0, count: 3)
            for i in 0..<count {
                for a in 0..<3 {
                    let value = columns[a][i]
                    gradient[a] += value * current[i]
                    for b in 0..<3 { normal[a][b] += value * columns[b][i] }
                }
            }
            // In proportion to each: a kelvin changes the picture thousands of times less than a stop, so one amount for
            // all three held the temperature where it was and left the tint to make up for it.
            for a in 0..<3 { normal[a][a] = normal[a][a] * 1.001 + 1e-9 }
            guard let delta = solve(normal, gradient.map { -$0 }) else { break }
            var scale = 1.0
            for dimension in 0..<3 where abs(delta[dimension]) > Double(caps[dimension]) {
                scale = min(scale, Double(caps[dimension]) / abs(delta[dimension]))
            }
            let candidate: [Float] = [
                min(4, max(-3, parameters[0] + Float(delta[0] * scale))),
                // A photo in deep shade may start past 12,000 K.
                min(max(12000, settings.temperature), max(min(2000, settings.temperature), parameters[1] + Float(delta[1] * scale))),
                min(150, max(-150, parameters[2] + Float(delta[2] * scale))),
            ]
            guard let next = residual(candidate), cost(next) < currentCost else { break }
            parameters = candidate
            current = next
            currentCost = cost(next)
            if sqrt(currentCost / Double(count)) < 0.008 { break }
        }
        var bestRMS = sqrt(currentCost / Double(count))
        // A preview in a camera style or LUT the decoder knows nothing of matches neither exposure nor color
        // exactly: moving the temperature to make up for its tone curve turns the photo red. When the best match
        // still leaves that much of the preview unexplained, keep the decoder's temperature and fit only exposure
        // and tint.
        if bestRMS > 0.04 {
            func solve2(_ matrix: [[Double]], _ vector: [Double]) -> [Double]? {
                let determinant = matrix[0][0] * matrix[1][1] - matrix[0][1] * matrix[1][0]
                guard abs(determinant) > 1e-12 else { return nil }
                return [(vector[0] * matrix[1][1] - vector[1] * matrix[0][1]) / determinant,
                        (matrix[0][0] * vector[1] - matrix[1][0] * vector[0]) / determinant]
            }
            var pair: [Float] = [settings.exposure, settings.tint]
            guard var pairResidual = residual([pair[0], settings.temperature, pair[1]]) else { return nil }
            var pairCost = cost(pairResidual)
            let pairSteps: [Float] = [0.35, 12]
            let pairCaps: [Float] = [1.2, 40]
            for _ in 0..<6 {
                var columns: [[Double]] = []
                columns.reserveCapacity(2)
                for dimension in 0..<2 {
                    var perturbed = pair
                    perturbed[dimension] += pairSteps[dimension]
                    let changed = [perturbed[0], settings.temperature, perturbed[1]]
                    guard let values = residual(changed), values.count == count else { return nil }
                    columns.append((0..<count).map { (values[$0] - pairResidual[$0]) / Double(pairSteps[dimension]) })
                }
                var normal = [[Double]](repeating: [Double](repeating: 0, count: 2), count: 2)
                var gradient = [Double](repeating: 0, count: 2)
                for i in 0..<count {
                    for a in 0..<2 {
                        let value = columns[a][i]
                        gradient[a] += value * pairResidual[i]
                        for b in 0..<2 { normal[a][b] += value * columns[b][i] }
                    }
                }
                for a in 0..<2 { normal[a][a] = normal[a][a] * 1.001 + 1e-9 }
                guard let delta = solve2(normal, gradient.map { -$0 }) else { break }
                var scale = 1.0
                for dimension in 0..<2 where abs(delta[dimension]) > Double(pairCaps[dimension]) {
                    scale = min(scale, Double(pairCaps[dimension]) / abs(delta[dimension]))
                }
                let candidate: [Float] = [
                    min(4, max(-3, pair[0] + Float(delta[0] * scale))),
                    min(150, max(-150, pair[1] + Float(delta[1] * scale))),
                ]
                let changed = [candidate[0], settings.temperature, candidate[1]]
                guard let next = residual(changed), cost(next) < pairCost else { break }
                pair = candidate
                pairResidual = next
                pairCost = cost(next)
                if sqrt(pairCost / Double(count)) < 0.008 { break }
            }
            parameters = [pair[0], settings.temperature, pair[1]]
            currentCost = pairCost
            bestRMS = sqrt(currentCost / Double(count))
        }
        guard bestRMS < baseRMS * 0.7, bestRMS < 0.16 else { return nil }
        let correction = Correction(exposure: parameters[0] - settings.exposure,
                                    temperatureOffset: parameters[1] - settings.temperature,
                                    tintOffset: parameters[2] - settings.tint)
        guard abs(correction.exposure) > 0.05 || abs(correction.temperatureOffset) > 20
                || abs(correction.tintOffset) > 3 else { return nil }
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
