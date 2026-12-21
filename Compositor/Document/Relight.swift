import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Filter › Lighting Effects: a lamp placed in the picture — where it stands on the canvas, how far in front of the
/// picture, and how fast it falls off — lighting the surface its depth and its subject's outline and faces make. What
/// faces the light brightens, what turns away darkens; a surface facing the camera keeps the light it has, so the light
/// moves rather than the exposure. Its rays fan out from where it stands, so different parts of the picture see it
/// from different sides.
nonisolated struct RelightSettings: Equatable, Sendable {
    /// Where the light stands in the picture, in the document's pixels; nil until the panel places it, then above and
    /// to the left of the layer's visible part.
    var position: CGPoint? = nil
    /// How far in front of the picture the light stands, 0–100: close, so its rays fan out and it lights a pool, to
    /// far, where they come nearly parallel and it lights evenly.
    var height: Double = 30
    /// How fast the light's effect fades with distance across the picture, 0–100: none, so the whole picture is lit
    /// alike, to strong, so what is far from the lamp brightens and darkens little and keeps nearly the light it has. It
    /// fades from the light's own height, so a lamp held close lights a small pool, and what stands right under it is
    /// lit fully. It never darkens the picture as a whole.
    var falloff: Double = 40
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
    /// Grows or shrinks the subject's mask, −100…100: above 0 reaches past the subject's outline, below pulls it in, and
    /// the edge softens as it moves. Only matters while `subjectOnly` is on.
    var edge: Double = 0

    var isIdentity: Bool { strength == 0 && shadows == 0 }

    var normalized: Self {
        var result = self
        result.height = ImageAdjustmentPixels.clamp(height, 0...100, 30)
        result.falloff = ImageAdjustmentPixels.clamp(falloff, 0...100, 40)
        result.strength = ImageAdjustmentPixels.clamp(strength, 0...100, 50)
        result.shadows = ImageAdjustmentPixels.clamp(shadows, 0...100, 50)
        result.softness = ImageAdjustmentPixels.clamp(softness, 0...100, 40)
        result.depth = ImageAdjustmentPixels.clamp(depth, 0...100, 50)
        result.roundness = ImageAdjustmentPixels.clamp(roundness, 0...100, 50)
        result.warmth = ImageAdjustmentPixels.clamp(warmth, -100...100, 0)
        result.edge = ImageAdjustmentPixels.clamp(edge, -100...100, 0)
        return result
    }
}

extension RelightSettings {
    /// The looks the panel's Preset menu starts from, after Camera Raw's Lighting mask styles: the plain light, a warm
    /// one, one that lights only the subject, and a portrait light that darkens what turns away for depth.
    enum Preset: String, CaseIterable, Sendable {
        case natural = "Natural", warm = "Warm Light", subjectOnly = "Subject Only", sculpted = "Sculpted Portrait"
        var title: String { rawValue.localized }
    }

    /// The settings `preset` stands for, with the lamp left where it stands.
    func applying(_ preset: Preset) -> Self {
        var result = self
        switch preset {
        case .natural:
            result.height = 30; result.falloff = 40; result.strength = 50; result.shadows = 50
            result.softness = 40; result.depth = 50; result.roundness = 50; result.warmth = 0
            result.subjectOnly = true; result.edge = 0
        case .warm:
            result.height = 30; result.falloff = 45; result.strength = 55; result.shadows = 45
            result.softness = 45; result.depth = 50; result.roundness = 50; result.warmth = 55
            result.subjectOnly = true; result.edge = 0
        case .subjectOnly:
            result.height = 0; result.falloff = 65; result.strength = 55; result.shadows = 60
            result.softness = 35; result.depth = 55; result.roundness = 70; result.warmth = 0
            result.subjectOnly = true; result.edge = 8
        case .sculpted:
            result.height = 15; result.falloff = 45; result.strength = 30; result.shadows = 85
            result.softness = 22; result.depth = 60; result.roundness = 75; result.warmth = 5
            result.subjectOnly = true; result.edge = 0
        }
        return result.normalized
    }

    /// The preset these settings are exactly, if they still match one.
    var preset: Preset? { Preset.allCases.first { applying($0) == self } }
}

/// Lighting Effects worked out as a surface lit from a lamp in front of it. The surface is the photo's depth (`DepthModel`),
/// smoothed within the subject so a strand or a freckle doesn't stand out of it, with the subject's outline and each
/// face found in it rounded, as the depth alone is too flat to turn a cheek from the light. Its slopes are worked out
/// once for an image, small, and the light from them on the GPU, so the sliders and the light on the canvas relight at
/// once.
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
    /// How far in front of the picture the light stands at Height 0 and 100, in longer sides; and how strongly Falloff
    /// 100 fades the light's change, as a multiplier on (distance across the picture / height)².
    static let nearHeight: Float = 0.18
    static let farHeight: Float = 1.5
    static let fullFalloff: Float = 2.5
    /// How far Edge 100 grows (or shrinks) the subject's mask past its outline, as a share of the image's longer side.
    static let edgeReach: Double = 0.015
    /// Where the light stands when nothing has placed it: above and to the left of the picture, in a unit point of the
    /// image (across, rows running down).
    static let defaultLight = CGPoint(x: 0.15, y: 0.15)

    /// Where a lamp standing `degrees` counterclockwise from the right round `center`, at `radius`, stands on the
    /// picture: the place the panel's Direction slider turns it to, as a drag on the canvas puts it wherever it is.
    static func light(degrees: Double, around center: CGPoint, radius: CGFloat) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + cos(radians) * radius, y: center.y - sin(radians) * radius)
    }

    /// `light`'s direction round `center`, in degrees counterclockwise from the right (0 from the right, 90 from
    /// above, 180 from the left); 135 before it has been placed, or at `center` itself.
    static func degrees(of light: CGPoint?, around center: CGPoint) -> Double {
        guard let light else { return 135 }
        let dx = light.x - center.x, dy = center.y - light.y
        return dx * dx + dy * dy > 0.0001 ? atan2(dy, dx) * 180 / .pi : 135
    }

    /// A surface for an image: at each place of a grid no larger than `DepthModel.refinedSide`, its slopes, rows
    /// running down, in heights per longer side: the depth's (x, y), then the rounding's (x, y).
    struct Shape: Sendable {
        /// What tells one shape from the next, for keeping its image while it is used.
        let id = UUID()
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

    /// `image` (the pixels of `source`) relit by a light standing at `light`, a unit point of the picture (across,
    /// rows running down); nil: `defaultLight`.
    static func apply(to image: CIImage, source: CGImage, settings: RelightSettings, light: CGPoint? = nil) throws -> CIImage {
        let settings = settings.normalized
        guard !settings.isIdentity else { return image }
        // Without a subject there's nothing to light on its own: the whole picture is lit, by its depth and its faces.
        let subject = try? RimLighting.subject(source)
        let shape = try shape(for: source, subject: subject, subjectOnly: settings.subjectOnly)
        let extent = image.extent
        let subjectCoverage = settings.subjectOnly ? subject.map { Relighting.coverage(of: $0, in: extent, edge: settings.edge) } : nil
        return try lit(image, coverage: subjectCoverage, shape: shape, settings: settings, light: light ?? defaultLight)
    }

    /// `subject`'s mask over `extent`, its outline grown or shrunk by `edge` (−100…100) and softened as it moves:
    /// positive reaches past the subject, negative pulls it in, and 0 leaves the mask as the subject mask made it. The
    /// growing, shrinking and feathering are done on the mask's own grid, so they cost the same at any size of picture,
    /// and kept per mask and edge, so the preview redraws a slider without redoing them.
    static func coverage(of subject: CGImage, in extent: CGRect, edge: Double) -> CIImage {
        let mask = CIImage(cgImage: subject, options: [.colorSpace: NSNull()])
        let shaped = edge == 0 ? mask : shapedMask(of: subject, mask: mask, edge: edge)
        return shaped
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(subject.width), y: extent.height / CGFloat(subject.height)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
    }

    private static let coverageCache = CoverageCache()
    private final class CoverageCache: @unchecked Sendable {
        private let lock = NSLock()
        private var key: (subject: CGImage, edge: Double)?
        private var value: CIImage?
        func image(for subject: CGImage, edge: Double, make: () -> CIImage) -> CIImage {
            lock.lock()
            let hit = key?.subject === subject && key?.edge == edge ? value : nil
            lock.unlock()
            if let hit { return hit }
            let made = make()
            lock.lock(); key = (subject, edge); value = made; lock.unlock()
            return made
        }
    }

    /// `mask` (a CIImage of `subject`) with a disk of `edge`'s reach taken as the largest (grown) or smallest
    /// (shrunk) value under it, over a padded mask so the outline isn't cut at the frame; then a blur of half that
    /// reach so the new edge is a soft one.
    private static func shapedMask(of subject: CGImage, mask: CIImage, edge: Double) -> CIImage {
        coverageCache.image(for: subject, edge: edge) {
            let side = CGFloat(max(subject.width, subject.height))
            let reach = max(1, CGFloat(abs(edge) / 100) * side * edgeReach)
            let area = mask.extent.insetBy(dx: -reach * 2, dy: -reach * 2)
            var grown = CIFilter(name: edge > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum",
                                 parameters: [kCIInputImageKey: mask.clampedToExtent().cropped(to: area), kCIInputRadiusKey: reach])?.outputImage ?? mask
            if let softened = CIFilter(name: "CIGaussianBlur",
                                       parameters: [kCIInputImageKey: grown.clampedToExtent(), kCIInputRadiusKey: reach * 0.5])?.outputImage {
                grown = softened
            }
            return grown.cropped(to: mask.extent)
        }
    }

    /// `image` lit as `settings` say over `shape`, where `coverage` lets it (everywhere without one), by a light at
    /// `light`, a unit point of the picture (across, rows running down).
    static func lit(_ image: CIImage, coverage: CIImage?, shape: Shape, settings: RelightSettings,
                    light: CGPoint = defaultLight) throws -> CIImage {
        let extent = image.extent
        let slopes = self.slopes(of: shape)
            .clampedToExtent().samplingLinear()
            .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(shape.width), y: extent.height / CGFloat(shape.height)))
            .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
            .cropped(to: extent)
        let everywhere = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        // Where the light stands in the image's own coordinates, rows running up as Core Image's do.
        let at = CGPoint(x: extent.minX + light.x * extent.width, y: extent.maxY - light.y * extent.height)
        return try MetalRelight.lit(image, coverage: coverage ?? everywhere, slopes: slopes, settings: settings, light: at).cropped(to: extent)
    }

    private static let slopeCache = SlopeCache()
    private final class SlopeCache: @unchecked Sendable {
        private let lock = NSLock()
        private var key: UUID?
        private var value: CIImage?
        func image(for shape: Shape, make: () -> CIImage) -> CIImage {
            lock.lock()
            let hit = key == shape.id ? value : nil
            lock.unlock()
            if let hit { return hit }
            let made = make()
            lock.lock(); key = shape.id; value = made; lock.unlock()
            return made
        }
    }

    /// The slopes of `shape` as an image at the grid's own size, kept for the last shape used: every preview redraw
    /// reads it without copying the grid in again.
    private static func slopes(of shape: Shape) -> CIImage {
        slopeCache.image(for: shape) {
            let data = shape.slopes.withUnsafeBufferPointer { Data(buffer: $0) }
            return CIImage(bitmapData: data, bytesPerRow: shape.width * 16, size: CGSize(width: shape.width, height: shape.height),
                           format: .RGBAf, colorSpace: nil)
        }
    }
}
