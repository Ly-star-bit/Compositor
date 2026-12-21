import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Filter › Lighting Effects: a light turned on the photo from a new direction, as Photoshop's infinite light is set by
/// its angle and height. What faces it brightens, what turns away from
/// it darkens, and what faces the camera stays as it was, so the light moves rather than the exposure.
nonisolated struct RelightSettings: Equatable, Sendable {
    /// Where the light comes from, in degrees counterclockwise from the right: 150 is from the left, a little above.
    var angle: Double = 150
    /// How high the light stands, 0–100: from the side, grazing, to in front, from where the camera is.
    var height: Double = 30
    /// How much brighter what faces the light becomes, 0–100.
    var strength: Double = 50
    /// How much darker what turns away from it becomes, 0–100.
    var shadows: Double = 50
    /// How far round the form the light wraps before it gives way to shadow, 0–100.
    var softness: Double = 40
    /// How much the photo's depth shapes the light, 0–100: noses, brows and folds.
    var depth: Double = 50
    /// How round the subject and its faces are taken to be, 0–100: what turns away from the camera at their edges.
    var roundness: Double = 50
    /// The light's color, −100 (cool) to 100 (warm).
    var warmth: Double = 0
    /// On, only the subject is lit and the scene behind it stays as it was; off, the scene is lit by its depth too.
    var subjectOnly = true

    var isIdentity: Bool { strength == 0 && shadows == 0 }

    var normalized: Self {
        var result = self
        result.angle = ImageAdjustmentPixels.clamp(angle, -180...180, 150)
        result.height = ImageAdjustmentPixels.clamp(height, 0...100, 30)
        result.strength = ImageAdjustmentPixels.clamp(strength, 0...100, 50)
        result.shadows = ImageAdjustmentPixels.clamp(shadows, 0...100, 50)
        result.softness = ImageAdjustmentPixels.clamp(softness, 0...100, 40)
        result.depth = ImageAdjustmentPixels.clamp(depth, 0...100, 50)
        result.roundness = ImageAdjustmentPixels.clamp(roundness, 0...100, 50)
        result.warmth = ImageAdjustmentPixels.clamp(warmth, -100...100, 0)
        return result
    }
}

/// Lighting Effects worked out as a surface lit from a direction. The surface is the photo's depth (`DepthModel`), smoothed
/// within the subject so a strand or a freckle doesn't stand out of it, with the subject's outline and each face found
/// in it rounded, as the depth alone is too flat to turn a cheek from the light. Its slopes are worked out once for an
/// image, small, and the light from them on the GPU, so the sliders relight at once.
nonisolated enum Relighting {
    /// How tall the depth makes the surface at Depth 50, as a share of the image's longer side, over the subject's
    /// spread of depths.
    static let depthRelief: Float = 0.12
    /// How tall the rounding of the subject's outline is at Roundness 50, as a share of the longer side, and how
    /// tall a face is for its width.
    static let outlineRelief: Float = 0.06
    static let faceRelief: Float = 0.6
    /// How bright the light is on what faces it squarely, at Strength 100, and how dark the shadow is where none of it
    /// reaches, at Shadows 100.
    static let fullStrength: Double = 4
    static let fullShadow: Double = 0.85

    /// A surface for an image: at each place of a grid no larger than `DepthModel.refinedSide`, its slopes, rows
    /// running down, in heights per longer side: the depth's (x, y), then the rounding's (x, y).
    struct Shape: Sendable {
        let width: Int
        let height: Int
        let slopes: [Float]
        /// Whether the depth was in it; without the model, only the rounding shapes the light.
        let hasDepth: Bool
    }

    private static let cache = ShapeCache()
    private final class ShapeCache: @unchecked Sendable {
        private let lock = NSLock()
        /// The image the shape is for, held so another can't take its place in memory and be mistaken for it.
        private var key: (image: CGImage, subjectOnly: Bool)?
        private var value: Shape?
        func contains(_ image: CGImage) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return key?.image === image && value != nil
        }
        func shape(for image: CGImage, subjectOnly: Bool, make: () throws -> Shape) rethrows -> Shape {
            lock.lock()
            // Made before the depth model was here: made again once it is.
            let hit = key?.image === image && key?.subjectOnly == subjectOnly && (value?.hasDepth == true || !DepthModel.isReady) ? value : nil
            lock.unlock()
            if let hit { return hit }
            let made = try make()
            lock.lock(); key = (image, subjectOnly); value = made; lock.unlock()
            return made
        }
    }

    /// Whether the surface for `image` has been worked out already, so lighting it is quick.
    static func hasShape(for image: CGImage) -> Bool { cache.contains(image) }

    /// The surface for `source`: its depth, the subject (nil when there is none), and its faces, rounded.
    static func shape(for source: CGImage, subject: CGImage?, subjectOnly: Bool) throws -> Shape {
        try cache.shape(for: source, subjectOnly: subjectOnly) {
            let scale = Double(DepthModel.refinedSide) / Double(max(source.width, source.height))
            let width = max(8, Int((Double(source.width) * scale).rounded())), height = max(8, Int((Double(source.height) * scale).rounded()))
            let depth = DepthModel.depth(for: source).flatMap { $0.width == width && $0.height == height ? $0.values : nil }
            let mask = try subject.map { try GuidedMatte.levels(of: $0, width: width, height: height) }
            let faces = (try? faceBoxes(in: source)) ?? []
            return surface(width: width, height: height, depth: depth, subject: mask, faces: faces, subjectOnly: subjectOnly)
        }
    }

    /// Where the faces in `image` are, in unit coordinates with rows running down.
    private static func faceBoxes(in image: CGImage) throws -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        return (request.results ?? []).map {
            CGRect(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY, width: $0.boundingBox.width, height: $0.boundingBox.height)
        }
    }

    /// The surface's slopes over a `width` × `height` grid, from its depth (1 near, 0 far), the subject (0–1), and its
    /// faces (unit boxes, rows down), each optional. `subjectOnly`: the depth is the subject's own, smoothed within
    /// it and carried evenly past its edge, so its outline makes no cliff; otherwise the whole scene's.
    static func surface(width: Int, height: Int, depth: [Float]?, subject: [Float]?, faces: [CGRect], subjectOnly: Bool) -> Shape {
        let count = width * height, side = Float(max(width, height))
        func soften(_ values: [Float], _ sigma: Float) -> [Float] {
            // Three box passes come close to a gaussian of this sigma.
            let radius = max(1, Int(sigma.rounded()))
            var result = values
            for _ in 0..<3 { result = GuidedMatte.box(result, width: width, height: height, radius: radius) }
            return result
        }
        var relief = [Float](repeating: 0, count: count)
        if let depth {
            let inside = subjectOnly ? subject?.map { $0 > 0.5 ? Float(1) : 0 } : nil
            var smooth: [Float]
            if let inside {
                // Within the subject at a short reach, and past its edge at a long one: where the short one finds
                // nothing of the subject, the long one carries its depth on.
                let near = soften(zip(depth, inside).map(*), side * 0.012), nearWeight = soften(inside, side * 0.012)
                let far = soften(zip(depth, inside).map(*), side * 0.08), farWeight = soften(inside, side * 0.08)
                smooth = [Float](repeating: 0, count: count)
                for i in 0..<count {
                    let sum: Float = near[i] + 0.02 * far[i], weight: Float = nearWeight[i] + 0.02 * farWeight[i]
                    smooth[i] = sum / max(1e-6, weight)
                }
            } else {
                smooth = soften(depth, side * 0.012)
            }
            // The spread of depths over what's lit, its nearest and farthest twentieth left out: a near hand or a far
            // wall would otherwise flatten everything else. A subject the model finds almost flat is taken as no deeper
            // than a quarter of the scene's range, so the little it does see isn't blown up into bumps.
            let counted = (inside.map { inside in (0..<count).filter { inside[$0] > 0 }.map { smooth[$0] } } ?? smooth).sorted()
            if !counted.isEmpty {
                let low = counted[counted.count / 20], high = counted[min(counted.count - 1, counted.count * 19 / 20)]
                let scale = depthRelief / max(0.25, high - low)
                for i in 0..<count { relief[i] = smooth[i] * scale }
            }
        }
        var rounding = [Float](repeating: 0, count: count)
        if let subject {
            let rounded = soften(subject, side * 0.035)
            for i in 0..<count { rounding[i] = rounded[i] * outlineRelief }
        }
        if !faces.isEmpty {
            // Each face a dome over its box, highest in the middle, its rim softened into what's round it.
            var domes = [Float](repeating: 0, count: count)
            for face in faces {
                let cx = Float(face.midX) * Float(width), cy = Float(face.midY) * Float(height)
                let ax = max(1, Float(face.width) * Float(width) * 0.6), ay = max(1, Float(face.height) * Float(height) * 0.75)
                let top = ax / side * faceRelief
                let rows = max(0, Int(cy - ay))..<min(height, Int(cy + ay) + 1), columns = max(0, Int(cx - ax))..<min(width, Int(cx + ax) + 1)
                for y in rows {
                    for x in columns {
                        // From the middle of each place, as the grid is laid over the image.
                        let dx = (Float(x) + 0.5 - cx) / ax, dy = (Float(y) + 0.5 - cy) / ay, r = dx * dx + dy * dy
                        if r < 1 { domes[y * width + x] = max(domes[y * width + x], (1 - r) * top) }
                    }
                }
            }
            let softened = soften(domes, side * 0.03)
            for i in 0..<count { rounding[i] += softened[i] }
        }
        // Slopes by the neighbors either side, in heights per longer side.
        var slopes = [Float](repeating: 0, count: count * 4)
        for y in 0..<height {
            let up = max(0, y - 1), down = min(height - 1, y + 1)
            for x in 0..<width {
                let left = max(0, x - 1), right = min(width - 1, x + 1)
                let across = Float(right - left), along = Float(down - up)
                let i = y * width + x
                for (offset, field) in [(0, relief), (2, rounding)] {
                    slopes[i * 4 + offset] = across > 0 ? (field[y * width + right] - field[y * width + left]) / across * side : 0
                    slopes[i * 4 + offset + 1] = along > 0 ? (field[down * width + x] - field[up * width + x]) / along * side : 0
                }
            }
        }
        return Shape(width: width, height: height, slopes: slopes, hasDepth: depth != nil)
    }

    /// `image` (the pixels of `source`) relit.
    static func apply(to image: CIImage, source: CGImage, settings: RelightSettings) throws -> CIImage {
        let settings = settings.normalized
        guard !settings.isIdentity else { return image }
        // Without a subject there's nothing to light on its own: the whole picture is lit, by its depth and its faces.
        let subject = try? RimLighting.subject(source)
        let shape = try shape(for: source, subject: subject, subjectOnly: settings.subjectOnly)
        let extent = image.extent
        let coverage = settings.subjectOnly ? subject.map {
            CIImage(cgImage: $0, options: [.colorSpace: NSNull()])
                .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat($0.width), y: extent.height / CGFloat($0.height)))
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
                .cropped(to: extent)
        } : nil
        return try lit(image, coverage: coverage, shape: shape, settings: settings)
    }

    /// `image` lit as `settings` say over `shape`, where `coverage` lets it (everywhere without one).
    static func lit(_ image: CIImage, coverage: CIImage?, shape: Shape, settings: RelightSettings) throws -> CIImage {
        let extent = image.extent
        let data = shape.slopes.withUnsafeBufferPointer { Data(buffer: $0) }
        let slopes = CIImage(bitmapData: data, bytesPerRow: shape.width * 16, size: CGSize(width: shape.width, height: shape.height),
                             format: .RGBAf, colorSpace: nil)
            .clampedToExtent().samplingLinear()
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(shape.width), y: extent.height / CGFloat(shape.height)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
        let everywhere = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        return try MetalRelight.lit(image, coverage: coverage ?? everywhere, slopes: slopes, settings: settings).cropped(to: extent)
    }
}
