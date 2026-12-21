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
    /// How dark the shadows are that what stands out casts on what lies behind it, 0–100: an arm on the body, or the
    /// subject on the wall, which only takes the light with `subjectOnly` off.
    var castShadows: Double = 50
    /// Skin's own answer to the light, 0–100: a sheen where the light glances off it toward the camera, and a warm edge
    /// where the light gives way to shadow, as light that has passed through skin comes out redder.
    var skin: Double = 30
    /// A small bright spot in each open eye, on the side toward the lamp, 0–100.
    var catchLights: Double = 40
    /// How much of what the shadows take is given back in the colors round the subject, 0–100: the light the
    /// surroundings throw into the shade.
    var ambient: Double = 30
    /// How much of the photo's own broad light on what is lit is evened out first, 0–100, so the new light isn't laid
    /// over the old one's shadows. It evens out color that is darker on its own too, so it starts at nothing.
    var flatten: Double = 0
    /// The shape the light falls on taken from a model of which way each part faces (`NormalModel`): a nose, brows,
    /// lips and a jaw where the depth and its rounding give only a dome. The model is downloaded the first time this is
    /// turned on; until it's here, the light goes by the depth. The presets leave it as it is.
    var detailedShape = false

    /// Nothing to change: no light added or taken, and nothing evened out. Shadows, skin, catch lights and ambient
    /// all act through the light, so they change nothing without it.
    var isIdentity: Bool { strength == 0 && shadows == 0 && flatten == 0 }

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
        result.castShadows = ImageAdjustmentPixels.clamp(castShadows, 0...100, 50)
        result.skin = ImageAdjustmentPixels.clamp(skin, 0...100, 30)
        result.catchLights = ImageAdjustmentPixels.clamp(catchLights, 0...100, 40)
        result.ambient = ImageAdjustmentPixels.clamp(ambient, 0...100, 30)
        result.flatten = ImageAdjustmentPixels.clamp(flatten, 0...100, 0)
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
            result.castShadows = 50; result.skin = 30; result.catchLights = 40; result.ambient = 30; result.flatten = 0
        case .warm:
            result.height = 30; result.falloff = 45; result.strength = 55; result.shadows = 45
            result.softness = 45; result.depth = 50; result.roundness = 50; result.warmth = 55
            result.subjectOnly = true; result.edge = 0
            result.castShadows = 40; result.skin = 35; result.catchLights = 40; result.ambient = 35; result.flatten = 0
        case .subjectOnly:
            result.height = 0; result.falloff = 65; result.strength = 55; result.shadows = 60
            result.softness = 35; result.depth = 55; result.roundness = 70; result.warmth = 0
            result.subjectOnly = true; result.edge = 8
            result.castShadows = 40; result.skin = 30; result.catchLights = 40; result.ambient = 30; result.flatten = 0
        case .sculpted:
            result.height = 15; result.falloff = 45; result.strength = 30; result.shadows = 85
            result.softness = 22; result.depth = 60; result.roundness = 75; result.warmth = 5
            result.subjectOnly = true; result.edge = 0
            result.castShadows = 45; result.skin = 35; result.catchLights = 40; result.ambient = 20; result.flatten = 0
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
    /// How tall an eye's outline is against its width, at least, to count as open and take a catch light.
    static let openEye: CGFloat = 0.22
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
        /// Whether the shape model's normals made its slopes, in place of the depth's and the rounding's.
        var hasNormals = false
        /// At each place of the grid: how tall what casts shadows stands at Depth 50, in longer sides above the
        /// farthest of what is lit (the depth alone: the rounding only shades, and its domes would only shadow what
        /// turns away already); and how much the broad light there is raised or lowered to even it out (1 leaves
        /// it). Then two left empty.
        var fields: [Float] = []
        /// The colors round the subject, carried in under it, linear, at each place of the grid: what its shade is
        /// given back in.
        var surroundings: [Float] = []
    }

    /// The faces' skin and the eyes in an image, for the light's sheen on skin and the catch lights: found once for an
    /// image, and only when either is asked for.
    struct Features: @unchecked Sendable {
        struct Eye: Sendable {
            /// The pupil, a unit point of the image (across, rows running down), and the iris's radius, in longer sides.
            let center: CGPoint
            let radius: CGFloat
            /// Closed, or nearly, it has no catch light.
            let open: Bool
        }
        /// The faces' skin, white, less the eyes, brows and lips; nil without a face.
        let skin: CGImage?
        let eyes: [Eye]
        /// How much the skin's broad light is raised or lowered to even it out, in the green of a grid `evenWidth` ×
        /// `evenHeight` (1 off the skin): measured over the skin alone, so dark hair or a black collar beside it
        /// isn't taken for shade on it. Empty without skin.
        var evening: [Float] = []
        var evenWidth = 0, evenHeight = 0
    }

    private static let cache = ShapeCache()
    private final class ShapeCache: @unchecked Sendable {
        private let lock = NSLock()
        /// The image the shape is for, held so another can't take its place in memory and be mistaken for it.
        private var key: (image: CGImage, subjectOnly: Bool, detailed: Bool)?
        private var value: Shape?
        func contains(_ image: CGImage) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return key?.image === image && value != nil
        }
        func shape(for image: CGImage, subjectOnly: Bool, detailed: Bool, make: () throws -> Shape) rethrows -> Shape {
            lock.lock()
            // Made before the depth model, or the shape model asked for, was here: made again once it is.
            let current = (value?.hasDepth == true || !DepthModel.isReady) && (value?.hasNormals == true || !detailed || !NormalModel.isReady)
            let hit = key?.image === image && key?.subjectOnly == subjectOnly && key?.detailed == detailed && current ? value : nil
            lock.unlock()
            if let hit { return hit }
            let made = try make()
            lock.lock(); key = (image, subjectOnly, detailed); value = made; lock.unlock()
            return made
        }
    }

    /// Whether the surface for `image` has been worked out already, so lighting it is quick.
    static func hasShape(for image: CGImage) -> Bool { cache.contains(image) }

    /// The surface for `source`: its depth, the subject (nil when there is none), and its faces, rounded.
    static func shape(for source: CGImage, subject: CGImage?, subjectOnly: Bool, detailed: Bool = false) throws -> Shape {
        try cache.shape(for: source, subjectOnly: subjectOnly, detailed: detailed) {
            let scale = Double(DepthModel.refinedSide) / Double(max(source.width, source.height))
            let width = max(8, Int((Double(source.width) * scale).rounded())), height = max(8, Int((Double(source.height) * scale).rounded()))
            let depth = DepthModel.depth(for: source).flatMap { $0.width == width && $0.height == height ? $0.values : nil }
            let mask = try subject.map { try GuidedMatte.levels(of: $0, width: width, height: height) }
            let faces = (try? faceBoxes(in: source)) ?? []
            return surface(width: width, height: height, depth: depth, subject: mask, faces: faces, subjectOnly: subjectOnly,
                           colors: try linearColors(of: source, width: width, height: height),
                           normals: detailed ? NormalModel.normals(for: source, width: width, height: height)?.values : nil)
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
    /// `image` drawn at `width` × `height`, its red, green and blue in linear light, rows top-down.
    static func linearColors(of image: CGImage, width: Int, height: Int) throws -> [Float] {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let data = context.data else { throw ExportError.render }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let table = (0..<256).map { level -> Float in
            let v = Float(level) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        var colors = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let at = y * context.bytesPerRow + x * 4, alpha = Float(bytes[at + 3]) / 255
                for c in 0..<3 {
                    // Premultiplied: back to the color itself where anything covers it.
                    let premultiplied = table[Int(bytes[at + c])]
                    colors[(y * width + x) * 3 + c] = alpha > 0.004 ? min(1, premultiplied / alpha) : 0
                }
            }
        }
        return colors
    }

    /// The surface over a `width` × `height` grid, from its depth (1 near, 0 far), the subject (0–1), its faces (unit
    /// boxes, rows down), and its colors (`linearColors`), each optional: without colors, nothing is evened out and the
    /// shade is given back in white.
    /// `normals`, the shape model's (`NormalMap`'s values on the same grid), make the slopes in place of the depth's and
    /// the rounding's: Depth then says how much they turn the light, and Roundness has nothing to round.
    static func surface(width: Int, height: Int, depth: [Float]?, subject: [Float]?, faces: [CGRect], subjectOnly: Bool,
                        colors: [Float]? = nil, normals: [Float]? = nil) -> Shape {
        let count = width * height, side = Float(max(width, height))
        func soften(_ values: [Float], _ sigma: Float) -> [Float] {
            // Three box passes come close to a gaussian of this sigma.
            let radius = max(1, Int(sigma.rounded()))
            var result = values
            for _ in 0..<3 { result = GuidedMatte.box(result, width: width, height: height, radius: radius) }
            return result
        }
        var relief = [Float](repeating: 0, count: count), casters = [Float](repeating: 0, count: count)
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
                for i in 0..<count {
                    relief[i] = smooth[i] * scale
                    casters[i] = max(0, smooth[i] - low) * scale
                }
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
        if let normals, normals.count == count * 3 {
            // A surface's slope from which way it faces: the model's x runs right, y down and z away from the camera, so
            // a face turned toward it has z below 0; one turned nearly edge-on is kept from sloping without end.
            for i in 0..<count {
                let facing = min(normals[i * 3 + 2], -0.15)
                slopes[i * 4] = normals[i * 3] / facing
                slopes[i * 4 + 1] = normals[i * 3 + 1] / facing
                slopes[i * 4 + 2] = 0
                slopes[i * 4 + 3] = 0
            }
        }
        var shape = Shape(width: width, height: height, slopes: slopes, hasDepth: depth != nil)
        shape.hasNormals = normals?.count == count * 3
        // The broad light over what is lit (the subject, or the whole picture without one), against its level over a
        // much wider reach: what the photo's own light raised or lowered there. Kept within half to twice, so a dark
        // eye or a white collar isn't pushed far.
        var evened = [Float](repeating: 1, count: count)
        var round = [Float](repeating: 1, count: count * 3)
        if let colors, colors.count == count * 3 {
            let weight = subjectOnly ? (subject ?? [Float](repeating: 1, count: count)) : [Float](repeating: 1, count: count)
            var luminance = [Float](repeating: 0, count: count)
            for i in 0..<count {
                let red: Float = colors[i * 3], green: Float = colors[i * 3 + 1], blue: Float = colors[i * 3 + 2]
                luminance[i] = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            }
            let weighted = zip(luminance, weight).map(*)
            let broad = soften(weighted, side * 0.025), broadWeight = soften(weight, side * 0.025)
            let level = soften(weighted, side * 0.2), levelWeight = soften(weight, side * 0.2)
            for i in 0..<count {
                let here = broad[i] / max(1e-4, broadWeight[i]), around = level[i] / max(1e-4, levelWeight[i])
                evened[i] = min(2, max(0.5, around / max(1e-3, here)))
            }
            // The colors outside the subject (everything, without one), spread in under it.
            let outside = subject.map { $0.map { 1 - $0 } } ?? [Float](repeating: 1, count: count)
            let outsideWeight = soften(outside, side * 0.12)
            for c in 0..<3 {
                let spread = soften((0..<count).map { colors[$0 * 3 + c] * outside[$0] }, side * 0.12)
                for i in 0..<count { round[i * 3 + c] = outsideWeight[i] > 1e-3 ? spread[i] / outsideWeight[i] : 1 }
            }
        }
        var fields = [Float](repeating: 0, count: count * 4), surroundings = [Float](repeating: 1, count: count * 4)
        for i in 0..<count {
            fields[i * 4] = casters[i]
            fields[i * 4 + 1] = evened[i]
            for c in 0..<3 { surroundings[i * 4 + c] = round[i * 3 + c] }
        }
        shape.fields = fields
        shape.surroundings = surroundings
        return shape
    }

    /// `image` (the pixels of `source`) relit by a light standing at `light`, a unit point of the picture (across,
    /// rows running down); nil: `defaultLight`.
    static func apply(to image: CIImage, source: CGImage, settings: RelightSettings, light: CGPoint? = nil) throws -> CIImage {
        let settings = settings.normalized
        guard !settings.isIdentity else { return image }
        // Without a subject there's nothing to light on its own: the whole picture is lit, by its depth and its faces.
        let subject = try? RimLighting.subject(source)
        let shape = try shape(for: source, subject: subject, subjectOnly: settings.subjectOnly, detailed: settings.detailedShape)
        let extent = image.extent
        let subjectCoverage = settings.subjectOnly ? subject.map { Relighting.coverage(of: $0, in: extent, edge: settings.edge) } : nil
        // The faces' skin and eyes, only while the light's sheen or the catch lights want them.
        let features = settings.skin > 0 || settings.catchLights > 0 || settings.flatten > 0 ? features(of: source) : nil
        let skin = settings.skin > 0 ? features?.skin.map { mask in
            CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
                .transformed(by: CGAffineTransform(scaleX: extent.width / CGFloat(mask.width), y: extent.height / CGFloat(mask.height)))
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
                .cropped(to: extent)
        } : nil
        let lamp = light ?? defaultLight
        // With faces, the skin's own evening; without, the shape's, over the whole subject.
        let evening = settings.flatten > 0 ? features.flatMap { found -> CIImage? in
            guard !found.evening.isEmpty else { return nil }
            let data = found.evening.withUnsafeBufferPointer { Data(buffer: $0) }
            return CIImage(bitmapData: data, bytesPerRow: found.evenWidth * 16, size: CGSize(width: found.evenWidth, height: found.evenHeight),
                           format: .RGBAf, colorSpace: nil)
        } : nil
        let relit = try lit(image, coverage: subjectCoverage, shape: shape, settings: settings, light: lamp, skin: skin, evening: evening)
        guard let eyes = features?.eyes, settings.catchLights > 0, settings.strength > 0 else { return relit }
        return caughtLights(in: relit, eyes: eyes, light: lamp, amount: settings.catchLights / 100 * min(1, settings.strength / 50))
    }

    /// Each open eye's catch light over `image`: a small soft spot in the iris, a little way from the pupil toward
    /// the lamp at `light` (a unit point, rows running down), screened over so it is never brighter than white.
    /// `amount` 0–1.
    static func caughtLights(in image: CIImage, eyes: [Features.Eye], light: CGPoint, amount: Double) -> CIImage {
        let extent = image.extent, side = max(extent.width, extent.height)
        func place(_ unit: CGPoint) -> CGPoint { CGPoint(x: extent.minX + unit.x * extent.width, y: extent.maxY - unit.y * extent.height) }
        let lamp = place(light)
        var spots: CIImage?
        for eye in eyes where eye.open {
            let pupil = place(eye.center), iris = eye.radius * side
            let toward = CGVector(dx: lamp.x - pupil.x, dy: lamp.y - pupil.y)
            let length = max(1, hypot(toward.dx, toward.dy))
            let center = CGPoint(x: pupil.x + toward.dx / length * iris * 0.42, y: pupil.y + toward.dy / length * iris * 0.42)
            let glow = CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(min(1, amount * 0.9)))
            let spot = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(cgPoint: center), "inputRadius0": iris * 0.06, "inputRadius1": iris * 0.3,
                "inputColor0": glow, "inputColor1": CIColor(red: 1, green: 1, blue: 1, alpha: 0)])?.outputImage
            // Kept within the iris, so it doesn't land on a lid.
            let within = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(cgPoint: pupil), "inputRadius0": iris * 0.8, "inputRadius1": iris * 0.95,
                "inputColor0": CIColor(red: 1, green: 1, blue: 1), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)])?.outputImage
            guard let spot, let within else { continue }
            let kept = spot.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: within])
                .cropped(to: CGRect(x: pupil.x - iris, y: pupil.y - iris, width: iris * 2, height: iris * 2))
            spots = spots.map { kept.composited(over: $0) } ?? kept
        }
        guard let spots else { return image }
        return spots.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: extent)
    }

    private static let featureCache = FeatureCache()
    private final class FeatureCache: @unchecked Sendable {
        private let lock = NSLock()
        /// The image the features are for, held so another can't take its place in memory and be mistaken for it.
        private var key: CGImage?
        private var value: Features?
        func features(for image: CGImage, make: () -> Features) -> Features {
            lock.lock()
            let hit = key === image ? value : nil
            lock.unlock()
            if let hit { return hit }
            let made = make()
            lock.lock(); key = image; value = made; lock.unlock()
            return made
        }
    }

    /// The faces' skin and eyes in `source`, as the portrait retouch finds them: none when there is no face.
    static func features(of source: CGImage) -> Features {
        featureCache.features(for: source) {
            guard let faces = try? FaceDetection.faces(in: source), !faces.isEmpty else { return Features(skin: nil, eyes: []) }
            let side = CGFloat(max(source.width, source.height))
            var eyes: [Features.Eye] = []
            for face in faces {
                var found: [(center: CGPoint, width: CGFloat, openness: CGFloat)] = []
                for (contour, pupil) in [(face.leftEye, face.leftPupil), (face.rightEye, face.rightPupil)] where contour.count > 2 {
                    let xs = contour.map(\.x), ys = contour.map(\.y)
                    let width = (xs.max() ?? 0) - (xs.min() ?? 0), height = (ys.max() ?? 0) - (ys.min() ?? 0)
                    guard width > 2 else { continue }
                    let center = pupil ?? CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
                    found.append((center, width, height / width))
                }
                // Open shows a lid's height of more than `openEye` of the eye's width. A face's eyes open and close
                // together, and a closed one's outline is often read a little open: the narrower of the two decides.
                let open = (found.map(\.openness).min() ?? 0) > openEye
                for eye in found {
                    eyes.append(Features.Eye(center: CGPoint(x: eye.center.x / CGFloat(source.width), y: eye.center.y / CGFloat(source.height)),
                                             radius: eye.width * 0.21 / side, open: open))
                }
            }
            let skin = (try? FaceMasks.masks(for: faces, in: source, workSide: 1024))
                .flatMap { try? $0.skin.image(width: $0.skin.width, height: $0.skin.height) }
            var features = Features(skin: skin, eyes: eyes)
            // The skin's broad light against its level, on the grid the surface is worked out on.
            let scale = Double(DepthModel.refinedSide) / Double(max(source.width, source.height))
            let width = max(8, Int((Double(source.width) * scale).rounded())), height = max(8, Int((Double(source.height) * scale).rounded()))
            if let skin, let weight = try? GuidedMatte.levels(of: skin, width: width, height: height),
               let colors = try? linearColors(of: source, width: width, height: height) {
                let count = width * height, side = Float(max(width, height))
                func soften(_ values: [Float], _ sigma: Float) -> [Float] {
                    let radius = max(1, Int(sigma.rounded()))
                    var result = values
                    for _ in 0..<3 { result = GuidedMatte.box(result, width: width, height: height, radius: radius) }
                    return result
                }
                var weighted = [Float](repeating: 0, count: count)
                for i in 0..<count {
                    let red: Float = colors[i * 3], green: Float = colors[i * 3 + 1], blue: Float = colors[i * 3 + 2]
                    weighted[i] = (0.2126 * red + 0.7152 * green + 0.0722 * blue) * weight[i]
                }
                let broad = soften(weighted, side * 0.025), broadWeight = soften(weight, side * 0.025)
                let level = soften(weighted, side * 0.2), levelWeight = soften(weight, side * 0.2)
                var evening = [Float](repeating: 0, count: count * 4)
                for i in 0..<count {
                    let here = broad[i] / max(1e-4, broadWeight[i]), around = level[i] / max(1e-4, levelWeight[i])
                    let ratio = min(2, max(0.5, around / max(1e-3, here)))
                    // Off the skin, nothing is evened: hair and clothes keep the light they have.
                    evening[i * 4 + 1] = 1 + (ratio - 1) * min(1, weight[i])
                }
                features.evening = evening
                features.evenWidth = width
                features.evenHeight = height
            }
            return features
        }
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
    /// `light`, a unit point of the picture (across, rows running down); `skin`, where the faces' skin is, for its sheen.
    /// `evening`, a grid whose green evens out the broad light in place of the shape's own.
    static func lit(_ image: CIImage, coverage: CIImage?, shape: Shape, settings: RelightSettings,
                    light: CGPoint = defaultLight, skin: CIImage? = nil, evening: CIImage? = nil) throws -> CIImage {
        let extent = image.extent
        let grids = self.grids(of: shape)
        func spread(_ grid: CIImage) -> CIImage {
            grid.clampedToExtent().samplingLinear()
                .transformed(by: CGAffineTransform(scaleX: extent.width / grid.extent.width, y: extent.height / grid.extent.height))
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
                .cropped(to: extent)
        }
        let everywhere = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        let nowhere = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: extent)
        // Which places the lamp reaches, worked out on the grid: nothing is in shadow when nothing casts one.
        let visibility = settings.castShadows > 0 && shape.hasDepth && settings.depth > 0
            ? spread(try MetalRelight.visibility(of: grids.fields, light: light, settings: settings)) : everywhere
        // Where the light stands in the image's own coordinates, rows running up as Core Image's do.
        let at = CGPoint(x: extent.minX + light.x * extent.width, y: extent.maxY - light.y * extent.height)
        return try MetalRelight.lit(image, coverage: coverage ?? everywhere, slopes: spread(grids.slopes), visibility: visibility,
                                    fields: spread(evening ?? grids.fields), surroundings: spread(grids.surroundings), skin: skin ?? nowhere,
                                    settings: settings, light: at).cropped(to: extent)
    }

    private static let gridCache = GridCache()
    private final class GridCache: @unchecked Sendable {
        private let lock = NSLock()
        private var key: UUID?
        private var value: (slopes: CIImage, fields: CIImage, surroundings: CIImage)?
        func images(for shape: Shape, make: () -> (slopes: CIImage, fields: CIImage, surroundings: CIImage))
            -> (slopes: CIImage, fields: CIImage, surroundings: CIImage) {
            lock.lock()
            let hit = key == shape.id ? value : nil
            lock.unlock()
            if let hit { return hit }
            let made = make()
            lock.lock(); key = shape.id; value = made; lock.unlock()
            return made
        }
    }

    /// The grids of `shape` as images at the grid's own size, kept for the last shape used: every preview redraw reads
    /// them without copying them in again. A shape made without fields (by hand, as the tests make one) lights as
    /// though nothing cast a shadow, nothing were evened out, and the shade were given back in white.
    private static func grids(of shape: Shape) -> (slopes: CIImage, fields: CIImage, surroundings: CIImage) {
        gridCache.images(for: shape) {
            let count = shape.width * shape.height
            func image(_ values: [Float]) -> CIImage {
                let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
                return CIImage(bitmapData: data, bytesPerRow: shape.width * 16, size: CGSize(width: shape.width, height: shape.height),
                               format: .RGBAf, colorSpace: nil)
            }
            let fields = shape.fields.count == count * 4 ? shape.fields : (0..<count).flatMap { _ in [Float(0), 1, 0, 0] }
            let round = shape.surroundings.count == count * 4 ? shape.surroundings : [Float](repeating: 1, count: count * 4)
            return (image(shape.slopes), image(fields), image(round))
        }
    }
}
