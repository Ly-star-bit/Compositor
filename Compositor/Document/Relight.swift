import CoreGraphics
import CoreImage
import Foundation
import simd
import Vision

/// One of Lighting Effects' lamps: where it stands in the picture, how far in front, how fast its effect fades, how
/// strong it is, how dark its shadows, and its color.
nonisolated struct RelightLamp: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    /// Where the lamp stands in the picture, in the document's pixels; nil until the panel places it, then above and
    /// to the left of the subject (or of the layer's visible part without one).
    var position: CGPoint? = nil
    /// How far in front of the picture the light stands, 0–100: close, so its rays fan out and it lights a pool, to
    /// far, where they come nearly parallel and it lights evenly.
    var height: Double = 15
    /// How fast the light's effect fades with distance across the picture, 0–100: none, so the whole picture is lit
    /// alike, to strong, so what is far from the lamp brightens and darkens little and keeps nearly the light it has. It
    /// fades from the light's own height, so a lamp held close lights a small pool, and what stands right under it is
    /// lit fully. It never darkens the picture as a whole.
    var falloff: Double = 20
    /// How much brighter what faces the light becomes, 0–100.
    var strength: Double = 65
    /// How much darker what turns away from it becomes, 0–100.
    var shadows: Double = 65
    /// The light's color, each channel 0–1, white as it starts: what the light adds takes its hue, at the brightness
    /// the Strength asks for.
    var color = AdjustmentColor(red: 1, green: 1, blue: 1)

    var isIdentity: Bool { strength == 0 && shadows == 0 }

    var normalized: Self {
        var result = self
        result.height = ImageAdjustmentPixels.clamp(height, 0...100, 15)
        result.falloff = ImageAdjustmentPixels.clamp(falloff, 0...100, 20)
        result.strength = ImageAdjustmentPixels.clamp(strength, 0...100, 65)
        result.shadows = ImageAdjustmentPixels.clamp(shadows, 0...100, 65)
        result.color = color.clamped
        return result
    }
}

/// Filter › Lighting Effects: up to `maximumLamps` lamps placed in the picture — where each stands on the canvas, how far
/// in front of the picture, how fast it falls off, its color — lighting the surface its depth and its subject's outline
/// and faces make. What gets more of a lamp's light than the subject does on average brightens, what turns away darkens, so
/// the lights move rather than the exposure; and the lamps add up, one filling the shade another leaves. Their rays fan out
/// from where they stand, so different parts of the picture see each from different sides.
nonisolated struct RelightSettings: Codable, Equatable, Sendable {
    static let maximumLamps = 3
    /// The lamps, in the order the panel lists them; at least one.
    var lamps = [RelightLamp()]

    /// The lamp with `id`, for the panel's controls: one just removed reads as a default and takes no changes, so a
    /// control still drawn for it can't reach past the list.
    subscript(lamp id: UUID) -> RelightLamp {
        get { lamps.first { $0.id == id } ?? RelightLamp(id: id) }
        set { if let index = lamps.firstIndex(where: { $0.id == id }) { lamps[index] = newValue } }
    }

    /// What the next added lamp starts as: the last lamp's settings, in a cool color so it sets the first off.
    var nextLamp: RelightLamp {
        var lamp = lamps.last ?? RelightLamp()
        lamp.id = UUID()
        lamp.position = nil
        lamp.color = AdjustmentColor(red: 0.72, green: 0.82, blue: 1)
        return lamp
    }

    /// Stands every lamp in `area`, as the panel opens: the first above and to the left, each other one in the corner
    /// farthest from those before it. Where they stood was on the picture lit last.
    mutating func place(in area: CGRect) {
        var places: [CGPoint] = []
        for index in lamps.indices {
            places.append(index == 0 ? CGPoint(x: area.minX + area.width * Relighting.defaultLight.x, y: area.minY + area.height * Relighting.defaultLight.y)
                          : Relighting.corner(of: area, awayFrom: places))
            lamps[index].position = places[index]
        }
    }

    /// How far round the form the light wraps before it gives way to shadow, 0–100.
    var softness: Double = 40
    /// How much the photo's depth shapes the light, 0–100: noses, brows and folds.
    var depth: Double = 60
    /// How round the subject and its faces are taken to be, 0–100: how far they turn from the camera toward their edges.
    var roundness: Double = 60
    /// On, only the subject is lit and the scene behind it stays as it was; off, the scene is lit by its depth too.
    var subjectOnly = true
    /// Grows or shrinks the subject's mask, −100…100: above 0 reaches past the subject's outline, below pulls it in, and
    /// the edge softens as it moves. Only matters while `subjectOnly` is on.
    var edge: Double = 0
    /// How dark the shadows are that what stands out casts on what lies behind it, 0–100: an arm on the body, or the
    /// subject on the wall, which only takes the light with `subjectOnly` off.
    var castShadows: Double = 60
    /// Skin's own answer to the light, 0–100: a sheen where the light glances off it toward the camera, a warm edge
    /// where the light gives way to shadow, as light that has passed through skin comes out redder, and its color kept in deep
    /// shade.
    var skin: Double = 40
    /// A small bright spot in each open eye, on the side toward the lamp, 0–100. Most portraits have their own already, and
    /// a second one beside it looks painted on, so it starts at nothing, in the presets too.
    var catchLights: Double = 0
    /// How much of what the shadows take is given back in the colors round the subject, 0–100: the light the
    /// surroundings throw into the shade.
    var ambient: Double = 30
    /// How much of the photo's own broad light on what is lit is evened out first, 0–100, so the new light isn't laid
    /// over the old one's shadows: on faces their skin's, without one the whole subject's. It evens out color that is
    /// darker on its own too, so it starts at nothing.
    var flatten: Double = 0
    /// The shape the light falls on taken from a model of which way each part faces (`NormalModel`): a nose, brows,
    /// lips and a jaw, more finely than the depth gives them. The model is downloaded the first time this is
    /// turned on; until it's here, the light goes by the depth. The presets leave it as it is.
    var detailedShape = false

    /// Nothing to change: no lamp adds or takes light, and nothing is evened out. Shadows, skin, catch lights and
    /// ambient all act through the light, so they change nothing without it.
    var isIdentity: Bool { lamps.allSatisfy(\.isIdentity) && flatten == 0 }

    var normalized: Self {
        var result = self
        result.lamps = lamps.isEmpty ? [RelightLamp()] : lamps.prefix(Self.maximumLamps).map(\.normalized)
        result.softness = ImageAdjustmentPixels.clamp(softness, 0...100, 40)
        result.depth = ImageAdjustmentPixels.clamp(depth, 0...100, 60)
        result.roundness = ImageAdjustmentPixels.clamp(roundness, 0...100, 60)
        result.edge = ImageAdjustmentPixels.clamp(edge, -100...100, 0)
        result.castShadows = ImageAdjustmentPixels.clamp(castShadows, 0...100, 60)
        result.skin = ImageAdjustmentPixels.clamp(skin, 0...100, 40)
        result.catchLights = ImageAdjustmentPixels.clamp(catchLights, 0...100, 0)
        result.ambient = ImageAdjustmentPixels.clamp(ambient, 0...100, 30)
        result.flatten = ImageAdjustmentPixels.clamp(flatten, 0...100, 0)
        return result
    }
}

/// A lighting layer's settings are read from a project, where one written by hand may give only some: the rest start as
/// the panel's do.
extension RelightLamp {
    nonisolated init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? id
        position = try values.decodeIfPresent(CGPoint.self, forKey: .position)
        height = try values.decodeIfPresent(Double.self, forKey: .height) ?? height
        falloff = try values.decodeIfPresent(Double.self, forKey: .falloff) ?? falloff
        strength = try values.decodeIfPresent(Double.self, forKey: .strength) ?? strength
        shadows = try values.decodeIfPresent(Double.self, forKey: .shadows) ?? shadows
        color = try values.decodeIfPresent(AdjustmentColor.self, forKey: .color) ?? color
    }
}

extension RelightSettings {
    nonisolated init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        lamps = try values.decodeIfPresent([RelightLamp].self, forKey: .lamps) ?? lamps
        softness = try values.decodeIfPresent(Double.self, forKey: .softness) ?? softness
        depth = try values.decodeIfPresent(Double.self, forKey: .depth) ?? depth
        roundness = try values.decodeIfPresent(Double.self, forKey: .roundness) ?? roundness
        subjectOnly = try values.decodeIfPresent(Bool.self, forKey: .subjectOnly) ?? subjectOnly
        edge = try values.decodeIfPresent(Double.self, forKey: .edge) ?? edge
        castShadows = try values.decodeIfPresent(Double.self, forKey: .castShadows) ?? castShadows
        skin = try values.decodeIfPresent(Double.self, forKey: .skin) ?? skin
        catchLights = try values.decodeIfPresent(Double.self, forKey: .catchLights) ?? catchLights
        ambient = try values.decodeIfPresent(Double.self, forKey: .ambient) ?? ambient
        flatten = try values.decodeIfPresent(Double.self, forKey: .flatten) ?? flatten
        detailedShape = try values.decodeIfPresent(Bool.self, forKey: .detailedShape) ?? detailedShape
    }
}

extension RelightSettings {
    /// The first lamp's place and settings, as the canvas and the tests speak of one lamp: the first of `lamps`.
    var position: CGPoint? {
        get { lamps.first?.position }
        set { if lamps.isEmpty { lamps = [RelightLamp()] }; lamps[0].position = newValue }
    }
    var height: Double {
        get { lamps.first?.height ?? RelightLamp().height }
        set { if lamps.isEmpty { lamps = [RelightLamp()] }; lamps[0].height = newValue }
    }
    var falloff: Double {
        get { lamps.first?.falloff ?? RelightLamp().falloff }
        set { if lamps.isEmpty { lamps = [RelightLamp()] }; lamps[0].falloff = newValue }
    }
    var strength: Double {
        get { lamps.first?.strength ?? RelightLamp().strength }
        set { if lamps.isEmpty { lamps = [RelightLamp()] }; lamps[0].strength = newValue }
    }
    var shadows: Double {
        get { lamps.first?.shadows ?? RelightLamp().shadows }
        set { if lamps.isEmpty { lamps = [RelightLamp()] }; lamps[0].shadows = newValue }
    }
    var color: AdjustmentColor {
        get { lamps.first?.color ?? AdjustmentColor(red: 1, green: 1, blue: 1) }
        set { if lamps.isEmpty { lamps = [RelightLamp()] }; lamps[0].color = newValue }
    }
}


extension RelightSettings {
    /// The looks the panel's Preset menu starts from, after Camera Raw's Lighting mask styles: the plain light, a warm
    /// one, a broad one from the front that lifts the whole subject out of its scene, and a low one from the side that
    /// carves a portrait out of light and shade.
    enum Preset: String, CaseIterable, Sendable {
        case natural = "Natural", warm = "Warm Light", subjectOnly = "Subject Only", sculpted = "Sculpted Portrait"
        var title: String { rawValue.localized }
    }

    /// The settings `preset` stands for, on every lamp (each keeps where it stands), with the rest of the panel set
    /// to the preset's own.
    func applying(_ preset: Preset) -> Self {
        var result = self
        let look: (height: Double, falloff: Double, strength: Double, shadows: Double, color: AdjustmentColor)
        switch preset {
        case .natural:
            look = (15, 20, 65, 65, AdjustmentColor(red: 1, green: 1, blue: 1))
            result.softness = 40; result.depth = 60; result.roundness = 60
            result.subjectOnly = true; result.edge = 0
            result.castShadows = 60; result.skin = 40; result.catchLights = 0; result.ambient = 30; result.flatten = 0
        case .warm:
            look = (30, 45, 70, 50, AdjustmentColor(red: 1, green: 0.80, blue: 0.56))
            result.softness = 45; result.depth = 50; result.roundness = 50
            result.subjectOnly = true; result.edge = 0
            result.castShadows = 40; result.skin = 35; result.catchLights = 0; result.ambient = 35; result.flatten = 0
        case .subjectOnly:
            look = (60, 30, 70, 20, AdjustmentColor(red: 1, green: 1, blue: 1))
            result.softness = 60; result.depth = 55; result.roundness = 60
            result.subjectOnly = true; result.edge = 0
            result.castShadows = 40; result.skin = 30; result.catchLights = 0; result.ambient = 30; result.flatten = 0
        case .sculpted:
            // It hardly falls off, or the far side of the face would keep the light it has, and stay as bright as the near one.
            look = (8, 3, 95, 100, AdjustmentColor(red: 1, green: 0.96, blue: 0.90))
            // Softer than the plain light, or its deep shade would end in a line down a cheek.
            result.softness = 55; result.depth = 75; result.roundness = 70
            result.subjectOnly = true; result.edge = 0
            result.castShadows = 35; result.skin = 35; result.catchLights = 0; result.ambient = 15; result.flatten = 0
        }
        for index in result.lamps.indices {
            result.lamps[index].height = look.height
            result.lamps[index].falloff = look.falloff
            result.lamps[index].strength = look.strength
            result.lamps[index].shadows = look.shadows
            result.lamps[index].color = look.color
        }
        return result.normalized
    }

    /// The preset these settings are exactly, if they still match one.
    var preset: Preset? { Preset.allCases.first { applying($0) == self } }
}

/// Lighting Effects worked out as a surface lit from a lamp in front of it. The surface is the photo's depth (`DepthModel`),
/// smoothed within the subject so a strand or a freckle doesn't stand out of it, its faces' features drawn out but for their
/// mouths, and the subject's outline and each face rounded, as the depth alone is too flat to turn a cheek from the light. Its slopes are
/// worked out once for an image, small, and the light from them on the GPU, so the sliders and the light on the canvas
/// relight at once.
nonisolated enum Relighting {
    /// How tall the depth makes the surface at Depth 50, as a share of the image's longer side, over the subject's
    /// spread of depths.
    static let depthRelief: Float = 0.12
    /// How the subject's outline is rounded at Roundness 50: how far in from it each part of the rounding reaches and how
    /// tall that part is, as shares of the longer side. Several reaches together turn a whole head or arm from the camera
    /// little by little, where one alone would run along the outline as a band.
    static let outlineRelief: [(reach: Float, height: Float)] = [(0.02, 0.018), (0.05, 0.035), (0.11, 0.05)]
    /// How tall the dome under a face is for its width: low where the depth shapes the face, whose nose and eye sockets a
    /// tall one would hide, and taller without the depth, when it's all the shape there is.
    static let faceRelief: Float = 0.3
    static let faceReliefAlone: Float = 0.42
    /// How much a face's own features stand out against what the depth model gives them: it sees a nose and eye sockets,
    /// far flatter than they are.
    static let featureGain: Float = 2
    /// How wide the holes and spikes are, against the face's width, that are taken out of a face's depth: narrower than a nose or
    /// an eye socket, they are the depth model's mistakes, and drawn out with the features they'd be smudges on a cheek.
    static let faceHole: Float = 0.1
    /// The steepest slope taken from the depth, in heights per length: more of it over a face's own features than elsewhere,
    /// where what is steeper is mostly one thing ending before another, or the depth model's own mistake.
    static let steepest: Float = 0.5
    static let steepestFeature: Float = 0.8
    /// How much is kept of what turns a face down from its nose to its chin, in the depth and in the dome alike: lips, teeth and a
    /// chin face about where the face does, and would lie in shade under any lamp above.
    static let faceFall: Float = 0.5
    /// How much of its slopes a mouth keeps: teeth and lips stand forward and catch the light the face does, and shaded as deeply
    /// as a cheek is they look gray. Then how far past the lips that goes, and how far round them the depth is looked at to
    /// fill an open mouth, as shares of the mouth's width.
    static let mouthSlope: Float = 0.6
    static let mouthEdge: Float = 0.12
    static let mouthRound: Float = 0.24
    /// How far in from the outline hair may be loose enough to show what lies behind it, as a share of the face's width.
    static let looseHair: Float = 0.12
    /// How much more a face counts than the rest of the subject where the light on it is averaged.
    static let faceWeight: Float = 2
    /// How far a lamp's rays are aimed from the subject's middle (1) rather than from each place under them (0). From each
    /// place alone, the cheek nearest a lamp beside the head would see it almost straight ahead, and turn from it.
    static let aim: Float = 0.7
    /// How much of the light a lamp gives the subject on average is the level its light and shade part at: under 1, a lamp
    /// lights a little more than it shades.
    static let balance: Float = 0.83
    /// How much brighter what faces the light squarely gets, at Strength 100 (2.4: 3.4 times the level, before the
    /// highlights hold it back), and how dark the shadow is where none of it reaches, at Shadows 100.
    static let fullStrength: Double = 2.4
    static let fullShadow: Double = 0.85
    /// How strongly the lamp's color tints what it lights at Strength 100.
    static let fullTint: Float = 1.6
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
    /// How far from the subject's middle a lamp starts, in longer sides: at Height 15 its rays come at the subject a
    /// little over 40 degrees above the picture, so the side toward it lights and the far side shades.
    static let startReach: CGFloat = 0.42

    /// The box the lamps start in, and the panel's Direction turns them round: what shows on a `canvas` of a layer placed
    /// by `transform`, or the whole canvas when none of it does.
    static func area(of transform: LayerTransform, on canvas: CGSize) -> CGRect {
        let canvas = CGRect(origin: .zero, size: canvas)
        let shown = CGRect(origin: transform.origin, size: transform.size).intersection(canvas)
        return shown.isNull || shown.isEmpty ? canvas : shown
    }

    /// Where a lamp joining those at `lamps` starts in `area`: the corner farthest from them all, so no two start on top
    /// of each other; the upper right with none there yet.
    static func corner(of area: CGRect, awayFrom lamps: [CGPoint]) -> CGPoint {
        let corners = [CGPoint(x: 0.85, y: 0.15), CGPoint(x: 0.85, y: 0.85), CGPoint(x: 0.15, y: 0.85), CGPoint(x: 0.15, y: 0.15)]
            .map { CGPoint(x: area.minX + area.width * $0.x, y: area.minY + area.height * $0.y) }
        func room(_ corner: CGPoint) -> CGFloat { lamps.map { hypot($0.x - corner.x, $0.y - corner.y) }.min() ?? 0 }
        return lamps.isEmpty ? corners[0] : corners.max { room($0) < room($1) } ?? corners[0]
    }

    /// Where a lamp starts for a subject spanning `subject`, a unit rect of the picture (rows running down), in an
    /// image `width` × `height`: up and to its left at 45°, `startReach` of the longer side from its middle (further
    /// for a subject larger than that), kept inside the picture. `subject` nil: `defaultLight`.
    static func startingLight(subject: CGRect?, width: Int, height: Int) -> CGPoint {
        guard let subject, subject.width > 0, subject.height > 0, width > 0, height > 0 else { return defaultLight }
        let longer = CGFloat(max(width, height))
        let across = CGFloat(width) / longer, along = CGFloat(height) / longer
        let span = max(subject.width * across, subject.height * along)
        let reach = max(startReach, span * 0.85) / CGFloat(2).squareRoot()
        let light = CGPoint(x: subject.midX - reach / across, y: subject.midY - reach / along)
        return CGPoint(x: min(0.97, max(0.03, light.x)), y: min(0.97, max(0.03, light.y)))
    }

    /// Where a lamp starts beside the subject in `mask`, found in an image `width` × `height` that `mapping` places on the
    /// canvas: above and to the left of it as it is seen there, however the layer is turned or mirrored, a little inside `area`.
    /// Nil when nothing in the mask is lit.
    static func startingPlace(beside mask: CGImage, width: Int, height: Int, mapping: CGAffineTransform, in area: CGRect) -> CGPoint? {
        guard let bounds = subjectBounds(of: mask) else { return nil }
        let picture = CGRect(x: 0, y: 0, width: width, height: height).applying(mapping)
        let subject = bounds.applying(CGAffineTransform(scaleX: CGFloat(width), y: CGFloat(height))).applying(mapping)
        guard picture.width > 0, picture.height > 0 else { return nil }
        let unit = CGRect(x: (subject.minX - picture.minX) / picture.width, y: (subject.minY - picture.minY) / picture.height,
                          width: subject.width / picture.width, height: subject.height / picture.height)
        let light = startingLight(subject: unit, width: Int(picture.width.rounded(.up)), height: Int(picture.height.rounded(.up)))
        let inside = area.insetBy(dx: area.width * 0.03, dy: area.height * 0.03)
        return CGPoint(x: min(inside.maxX, max(inside.minX, picture.minX + light.x * picture.width)),
                       y: min(inside.maxY, max(inside.minY, picture.minY + light.y * picture.height)))
    }

    /// Where the subject in `mask` stands: its bounding box as a unit rect of the picture (across, rows running down);
    /// nil when nothing in the mask is lit.
    static func subjectBounds(of mask: CGImage) -> CGRect? {
        let width = mask.width, height = mask.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height)
        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where bytes[row + x] >= 128 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return CGRect(x: CGFloat(minX) / CGFloat(width), y: CGFloat(minY) / CGFloat(height),
                      width: CGFloat(maxX - minX + 1) / CGFloat(width), height: CGFloat(maxY - minY + 1) / CGFloat(height))
    }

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
        /// turns away already); and how much the broad light there is raised or lowered to even it out (`evening`; 1
        /// leaves it). Then two left empty.
        var fields: [Float] = []
        /// The colors round the subject, carried in under it, linear, at each place of the grid: what its shade is
        /// given back in. Then 1 where the mask's soft edge holds some of them, or 0 with nothing behind it to keep the light off.
        var surroundings: [Float] = []
        /// The subject's own color off its faces, a little in from its outline and carried out to it, linear, at each place of
        /// the grid. Then how loose the hair there may be, 0–1: near the outline and not on skin, what is of the scene's color
        /// and not of this one is that scene, seen between hairs.
        var hair: [Float] = []
        /// How much each place of the grid counts in the light a lamp gives the subject on average, its faces more than
        /// the rest; empty: every place alike.
        var weights: [Float] = []
        /// The middle of the subject, or of the faces without one, a unit point of the picture (rows running down): what
        /// the lamps are aimed at. Nil with neither.
        var middle: CGPoint?
    }

    /// The faces' boxes, skin, eyes and mouths in an image, for the light's sheen on skin, the catch lights and the surface: found once
    /// for an image, and only when one of them is asked for.
    struct Features: @unchecked Sendable {
        struct Eye: Sendable, Codable {
            /// The pupil, a unit point of the image (across, rows running down), and the iris's radius, in longer sides.
            let center: CGPoint
            let radius: CGFloat
            /// Closed, or nearly, it has no catch light.
            let open: Bool
            /// How far the lids stand from the pupil, above and below it, in longer sides.
            var above = CGFloat.infinity, below = CGFloat.infinity
            /// Whether a catch light is missing from it: not in an eye with one of its own already, where a second looks
            /// painted on, and not in one that lies in the dark.
            var wantsLight = true
        }
        /// The faces' skin, white, less the eyes, brows and lips; nil without a face.
        let skin: CGImage?
        /// The irises, white, as far as lids, hair and the turn of the head let them show; nil without a face.
        var irises: CGImage?
        let eyes: [Eye]
        /// The outline of each face's lips, in unit points of the image (across, rows running down).
        var mouths: [[CGPoint]] = []
        /// Each face's box, in unit coordinates with rows running down, those whose features weren't found among them.
        var faces: [CGRect] = []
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
            let depth = DepthModel.depth(for: source).flatMap { $0.width == width && $0.height == height ? $0 : nil }
            let mask = try subject.map { try GuidedMatte.levels(of: $0, width: width, height: height) }
            let normals = detailed ? NormalModel.normals(for: source, width: width, height: height)?.values : nil
            let features = features(of: source), skin = try features.skin.map { try GuidedMatte.levels(of: $0, width: width, height: height) }
            return surface(width: width, height: height, depth: depth?.values, ownDepth: depth?.own, subject: mask, faces: features.faces,
                           mouths: features.mouths, skin: skin, subjectOnly: subjectOnly,
                           colors: try linearColors(of: source, width: width, height: height), normals: normals)
        }
    }

    /// Where the faces in `image` are, in unit coordinates with rows running down: those `found` with their features, whose boxes
    /// were placed close up and so are the same in a preview as in the full image, and any others without. A close-up's face wider
    /// or taller than the picture is left out: its edges, where a face turns away, aren't in it.
    static func faceBoxes(in image: CGImage, found: [FaceLandmarks]) -> [CGRect] {
        let boxes = found.map {
            CGRect(x: $0.bounds.minX / CGFloat(image.width), y: $0.bounds.minY / CGFloat(image.height),
                   width: $0.bounds.width / CGFloat(image.width), height: $0.bounds.height / CGFloat(image.height))
        }.filter { $0.width < 1 && $0.height < 1 }
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil else { return boxes }
        let others = (request.results ?? []).map {
            CGRect(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY, width: $0.boundingBox.width, height: $0.boundingBox.height)
        }
        return boxes + others.filter { other in
            !boxes.contains { box in
                let both = box.intersection(other)
                return !both.isNull && both.width * both.height > 0.3 * min(box.width * box.height, other.width * other.height)
            }
        }
    }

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

    /// Three box passes come close to a gaussian of this `sigma`, in places of the grid.
    private static func softened(_ values: [Float], width: Int, height: Int, sigma: Float) -> [Float] {
        let radius = max(1, Int(sigma.rounded()))
        var result = values
        for _ in 0..<3 { result = GuidedMatte.box(result, width: width, height: height, radius: radius) }
        return result
    }

    /// `depth` over a `width` × `height` grid with the holes and spikes up to about `reach` places wide taken out of it, as much
    /// as `marks` (0–1) says: each place takes the middle one of the depths within `reach` of it, of those where `part` isn't 0,
    /// which leaves wider things as they are. The depth being smooth, that is worked out every few places and spread between
    /// them.
    private static func filled(_ depth: [Float], over part: [Float], where marks: [Float], reach: Float, width: Int, height: Int) -> [Float] {
        let step = max(1, Int((reach / 4).rounded())), radius = max(2, Int((reach / Float(step)).rounded()))
        var round: [(x: Int, y: Int)] = []
        for y in -radius...radius {
            for x in -radius...radius where x * x + y * y <= radius * radius + 1 { round.append((x * step, y * step)) }
        }
        var spread = depth, near: [Float] = []
        for top in stride(from: 0, to: height, by: step) {
            for left in stride(from: 0, to: width, by: step) {
                let x = min(width - 1, left + step / 2), y = min(height - 1, top + step / 2)
                guard marks[y * width + x] > 0 else { continue }
                near.removeAll(keepingCapacity: true)
                for (dx, dy) in round where (0..<width).contains(x + dx) && (0..<height).contains(y + dy) {
                    let i = (y + dy) * width + x + dx
                    if part[i] > 0 { near.append(depth[i]) }
                }
                guard !near.isEmpty else { continue }
                near.sort()
                for row in top..<min(height, top + step) {
                    for column in left..<min(width, left + step) { spread[row * width + column] = near[near.count / 2] }
                }
            }
        }
        spread = softened(spread, width: width, height: height, sigma: Float(step) / 2)
        return depth.indices.map { depth[$0] + (spread[$0] - depth[$0]) * marks[$0] }
    }

    /// The surface over a `width` × `height` grid, from its depth (1 near, 0 far), the subject (0–1), its faces (unit
    /// boxes, rows down), and its colors (`linearColors`), each optional: without colors, nothing is evened out and the
    /// shade is given back in white. The subject's depth is smoothed within it and carried evenly past its edge, so its
    /// outline makes no cliff that would light or shade; with `subjectOnly` off the scene behind it is, on its own side.
    /// Over the faces the depth is `ownDepth` (`DepthMap.own`), where it's given: pulled onto the photo's edges, a beard, the rims
    /// of glasses and white teeth would stand out of a face or sink into it. `mouths`, the outlines of the faces' lips in
    /// unit points, are where the surface goes no deeper than what lies round them. `skin` (0–1), the faces', is where no
    /// loose hair lies.
    /// `normals`, the shape model's (`NormalMap`'s values on the same grid), make the slopes in place of the depth's and
    /// the rounding's: Depth then says how much they turn the light, and Roundness has nothing to round.
    static func surface(width: Int, height: Int, depth: [Float]?, ownDepth: [Float]? = nil, subject: [Float]?, faces: [CGRect],
                        mouths: [[CGPoint]] = [], skin: [Float]? = nil, subjectOnly: Bool, colors: [Float]? = nil,
                        normals: [Float]? = nil) -> Shape {
        let count = width * height, side = Float(max(width, height))
        func soften(_ values: [Float], _ sigma: Float) -> [Float] { softened(values, width: width, height: height, sigma: sigma) }
        /// The slopes of `field` by the neighbors either side, in heights per longer side.
        func slopes(of field: [Float]) -> (x: [Float], y: [Float]) {
            var x = [Float](repeating: 0, count: count), y = x
            for row in 0..<height {
                let up = max(0, row - 1), down = min(height - 1, row + 1)
                for column in 0..<width {
                    let left = max(0, column - 1), right = min(width - 1, column + 1)
                    let i = row * width + column
                    x[i] = right > left ? (field[row * width + right] - field[row * width + left]) / Float(right - left) * side : 0
                    y[i] = down > up ? (field[down * width + column] - field[up * width + column]) / Float(down - up) * side : 0
                }
            }
            return (x, y)
        }
        // Each face as a bell over its box, 1 at its middle: a dome whose slopes end softly, with no rim to show in the light.
        // Two faces side by side add up, so there's no crease where one's meets the other's.
        var domes = [Float](repeating: 0, count: count), faced = domes, featured = domes
        for face in faces {
            let cx = Float(face.midX) * Float(width), cy = Float(face.midY) * Float(height)
            let ax = max(1, Float(face.width) * Float(width) * 0.75), ay = max(1, Float(face.height) * Float(height) * 0.85)
            let top = ax / side * (depth == nil ? faceReliefAlone : faceRelief)
            let rows = max(0, Int(cy - ay))..<max(0, min(height, Int(cy + ay) + 1)), columns = max(0, Int(cx - ax))..<max(0, min(width, Int(cx + ax) + 1))
            for y in rows {
                for x in columns {
                    // From the middle of each place, as the grid is laid over the image.
                    let dx = (Float(x) + 0.5 - cx) / ax, dy = (Float(y) + 0.5 - cy) / ay, r = dx * dx + dy * dy
                    guard r < 1 else { continue }
                    let bell = (1 - r) * (1 - r), i = y * width + x
                    domes[i] += bell * top
                    faced[i] = max(faced[i], min(1, bell * 2.2))
                    // The eyes, nose and mouth, clear of the jaw and the ears, where the depth steps back.
                    featured[i] = max(featured[i], min(1, max(0, (bell - 0.3) / 0.3)))
                }
            }
        }
        // Half as covered as the subject is at its most: smoke or a soft stroke, nowhere half opaque, is lit as what is solid is.
        let half = (subject?.max() ?? 1) * 0.5
        let inside = subject.map { $0.map { $0 > half ? Float(1) : 0 } } ?? [Float](repeating: 1, count: count)
        var relief = (x: [Float](repeating: 0, count: count), y: [Float](repeating: 0, count: count)), casters = relief.x
        // How wide the widest face is, in places.
        let widest = faces.map { Float($0.width) * Float(width) }.max() ?? 0
        // The mouths, 1 over the lips and what they open on, fading out a little past them.
        var mouth = [Float](repeating: 0, count: count), widestMouth: Float = 0
        for outline in mouths {
            let points = outline.map { CGPoint(x: $0.x * CGFloat(width), y: $0.y * CGFloat(height)) }, across = points.map(\.x)
            guard points.count > 2, let left = across.min(), let right = across.max(),
                  let lips = try? MaskPlane.polygon(points, width: width, height: height) else { continue }
            let wide = Float(right - left), soft = soften(lips.data.map { Float($0) / 255 }, wide * mouthEdge)
            for i in 0..<count where soft[i] > 0 { mouth[i] = max(mouth[i], min(1, soft[i] * 2.2)) }
            widestMouth = max(widestMouth, wide)
        }
        if var given = depth {
            if let ownDepth, ownDepth.count == count {
                for i in 0..<count where faced[i] > 0 { given[i] += (ownDepth[i] - given[i]) * faced[i] }
            }
            if widestMouth > 0 {
                // An open mouth goes no deeper than what lies round it, or it would be lit as a hole in the face.
                let round = zip(mouth, inside).map { (1 - $0) * $1 }, held = zip(given, round).map(*)
                let near = soften(held, widestMouth * mouthRound), nearWeight = soften(round, widestMouth * mouthRound)
                let far = soften(held, widestMouth * mouthRound * 2.5), farWeight = soften(round, widestMouth * mouthRound * 2.5)
                for i in 0..<count where mouth[i] > 0 {
                    let level = (near[i] + 0.02 * far[i]) / max(1e-6, nearWeight[i] + 0.02 * farWeight[i])
                    given[i] += max(0, level - given[i]) * mouth[i]
                }
            }
            let depth = widest > 0 ? filled(given, over: inside, where: featured, reach: widest * faceHole, width: width, height: height) : given
            /// The depth softened over `sigma` within what `part` marks. Past its edge, where that reach finds nothing of
            /// it, one much longer carries its depth on.
            func smoothed(_ part: [Float], _ sigma: Float) -> [Float] {
                let held = zip(depth, part).map(*)
                let near = soften(held, sigma), nearWeight = soften(part, sigma)
                let far = soften(held, side * 0.08), farWeight = soften(part, side * 0.08)
                return (0..<count).map { i in
                    let sum: Float = near[i] + 0.02 * far[i], weight: Float = nearWeight[i] + 0.02 * farWeight[i]
                    return sum / max(1e-6, weight)
                }
            }
            let own = smoothed(inside, side * 0.012)
            // What casts shadows is the subject, or the whole scene as it stands.
            let standing = subjectOnly || subject == nil ? own : soften(depth, side * 0.012)
            // The spread of depths over what's lit, its nearest and farthest twentieth left out: a near hand or a far
            // wall would otherwise flatten everything else. A subject the model finds almost flat is taken as no deeper
            // than a quarter of the scene's range, so the little it does see isn't blown up into bumps.
            let counted = (subjectOnly ? (0..<count).filter { inside[$0] > 0 }.map { own[$0] } : standing).sorted()
            if !counted.isEmpty {
                let low = counted[counted.count / 20], high = counted[min(counted.count - 1, counted.count * 19 / 20)]
                let scale = depthRelief / max(0.25, high - low)
                for i in 0..<count { casters[i] = max(0, standing[i] - low) * scale }
                relief = slopes(of: own.map { $0 * scale })
                if !subjectOnly, subject != nil {
                    // The scene behind the subject slopes as it does there, not down from the subject in front of it.
                    let behind = slopes(of: smoothed(inside.map { 1 - $0 }, side * 0.012).map { $0 * scale })
                    for i in 0..<count where inside[i] == 0 { relief.x[i] = behind.x[i]; relief.y[i] = behind.y[i] }
                }
                // Faces keep more of their depth than the rest, whose strands and folds are smoothed away: a nose and the eye
                // sockets, drawn out from the broad shape of the face under them.
                if widest > 0 {
                    let fine = smoothed(inside, min(side * 0.012, max(2.5, widest * 0.03))).map { $0 * scale }
                    let part = zip(faced, inside).map(*), partWeight = soften(part, widest * 0.14)
                    let broad = zip(soften(zip(fine, part).map(*), widest * 0.14), partWeight).map { $0 / max(1e-4, $1) }
                    let whole = slopes(of: fine), features = slopes(of: zip(fine, broad).map(-))
                    for i in 0..<count where featured[i] > 0 && inside[i] > 0 {
                        let share = featured[i] * min(1, max(0, partWeight[i] * 4 - 1))
                        // The broad shape under the features, falling away toward the chin less than the depth says.
                        let down = whole.y[i] - features.y[i], fall = down < 0 ? down * faceFall : down
                        relief.x[i] += (whole.x[i] + (featureGain - 1) * features.x[i] - relief.x[i]) * share
                        relief.y[i] += (fall + featureGain * features.y[i] - relief.y[i]) * share
                    }
                }
                // Where one thing ends in front of another, a chin before a neck, the depth steps rather than slopes: held to what
                // a surface does, or the step would be lit and shaded as a hard line, and a cheek by an ear lobe as a smudge.
                for i in 0..<count {
                    let most = steepest + (steepestFeature - steepest) * featured[i]
                    let hold = 1 / (1 + (relief.x[i] * relief.x[i] + relief.y[i] * relief.y[i]) / (most * most)).squareRoot()
                    relief.x[i] *= hold
                    relief.y[i] *= hold
                }
            }
        }
        var rounding = domes
        if let subject {
            for part in outlineRelief {
                let rounded = soften(subject, side * part.reach)
                for i in 0..<count { rounding[i] += rounded[i] * part.height }
            }
        }
        var rounded = slopes(of: rounding)
        if widest > 0 {
            let turned = slopes(of: domes)
            for i in 0..<count where turned.y[i] < 0 { rounded.y[i] -= turned.y[i] * (1 - faceFall) }
        }
        var grid = [Float](repeating: 0, count: count * 4)
        for i in 0..<count {
            grid[i * 4] = relief.x[i]
            grid[i * 4 + 1] = relief.y[i]
            grid[i * 4 + 2] = rounded.x[i]
            grid[i * 4 + 3] = rounded.y[i]
        }
        if let normals, normals.count == count * 3 {
            // A surface's slope from which way it faces: the model's x runs right, y down and z away from the camera, so
            // a face turned toward it has z below 0; one turned nearly edge-on is kept from sloping without end.
            for i in 0..<count {
                let facing = min(normals[i * 3 + 2], -0.15)
                grid[i * 4] = normals[i * 3] / facing
                grid[i * 4 + 1] = normals[i * 3 + 1] / facing
                grid[i * 4 + 2] = 0
                grid[i * 4 + 3] = 0
            }
        }
        for i in 0..<count where mouth[i] > 0 {
            for c in 0..<4 { grid[i * 4 + c] *= 1 - (1 - mouthSlope) * mouth[i] }
        }
        var shape = Shape(width: width, height: height, slopes: grid, hasDepth: depth != nil)
        shape.hasNormals = normals?.count == count * 3
        shape.weights = zip(inside, faced).map { $0 * (1 + faceWeight * $1) }
        // The middle of the subject, drawn toward its faces, or of the faces alone.
        let held = subject == nil ? faced : shape.weights
        var sum: Float = 0, across: Float = 0, down: Float = 0
        for y in 0..<height {
            for x in 0..<width {
                let weight = held[y * width + x]
                sum += weight
                across += weight * (Float(x) + 0.5)
                down += weight * (Float(y) + 0.5)
            }
        }
        if sum > 0 { shape.middle = CGPoint(x: CGFloat(across / sum) / CGFloat(width), y: CGFloat(down / sum) / CGFloat(height)) }
        var evened = [Float](repeating: 1, count: count)
        var round = [Float](repeating: 1, count: count * 3), behind = [Float](repeating: 0, count: count)
        if let colors, colors.count == count * 3 {
            // Over what is lit: the subject, or the whole picture without one.
            evened = evening(colors, over: subjectOnly ? inside : [Float](repeating: 1, count: count), width: width, height: height)
            // The colors outside the subject (everything, without one), spread in under it: near its outline those close by,
            // farther in those all round it. Round a cut-out there is nothing, which `colors` has as pure black.
            let outside = (0..<count).map { i -> Float in
                guard colors[(i * 3)..<(i * 3 + 3)].contains(where: { $0 > 0 }) else { return 0 }
                return 1 - (subject?[i] ?? 0)
            }
            /// The colors where `part` marks them, spread over `reach`, and past it from far off: the color at each place, and how
            /// much of them it is made of.
            func spread(_ part: [Float], _ reach: Float) -> (colors: [Float], weight: [Float]) {
                let near = soften(part, reach), far = soften(part, side * 0.12), weight = zip(near, far).map { $0 + 0.02 * $1 }
                var result = [Float](repeating: 1, count: count * 3)
                for c in 0..<3 {
                    let held = (0..<count).map { colors[$0 * 3 + c] * part[$0] }
                    let nearby = soften(held, reach), wide = soften(held, side * 0.12)
                    for i in 0..<count where weight[i] > 2e-5 { result[i * 3 + c] = (nearby[i] + 0.02 * wide[i]) / weight[i] }
                }
                return (result, weight)
            }
            let scene = spread(outside, side * 0.04)
            round = scene.colors
            if subject != nil, subjectOnly {
                behind = scene.weight.map { $0 > 2e-5 ? 1 : 0 }
                // Loose hair hangs round a head, reaches in from the outline as far as the head's size lets it, and isn't on skin.
                // Without a face to tell where the head is, it may be anywhere along the outline.
                let reach = widest > 0 ? min(side * 0.04, widest * looseHair) : side * 0.04
                let edge = soften(outside, reach).map { min(1, $0 / 0.45) }
                var hair = [Float](repeating: faces.isEmpty ? 1 : 0, count: count)
                for face in faces {
                    // All of it within 1.2 face widths of the face's middle, none past 1.8.
                    let middle = SIMD2(Float(face.midX) * Float(width), Float(face.midY) * Float(height)), wide = max(1, Float(face.width) * Float(width))
                    for i in 0..<count {
                        let away = simd_distance(SIMD2(Float(i % width) + 0.5, Float(i / width) + 0.5), middle) / wide
                        hair[i] = max(hair[i], min(1, max(0, (1.8 - away) / 0.6)))
                    }
                }
                // Brows, eyes and lips aren't skin, but skin lies all round them; hair that hangs beside a cheek has it on one side.
                let near = skin.map { soften($0, max(1, widest * 0.05)) }
                for i in 0..<count {
                    let face = featured[i] * (near.map { min(1, max($0[i] / 0.3, mouth[i])) } ?? 1)
                    hair[i] *= 1 - max(face, skin?[i] ?? 0)
                }
                let own = spread((0..<count).map { inside[$0] * hair[$0] * (1 - edge[$0]) }, reach * 2)
                shape.hair = (0..<count).flatMap { i -> [Float] in
                    [own.colors[i * 3], own.colors[i * 3 + 1], own.colors[i * 3 + 2], own.weight[i] > 2e-5 ? edge[i] * hair[i] : 0]
                }
            }
        }
        var fields = [Float](repeating: 0, count: count * 4), surroundings = fields
        for i in 0..<count {
            fields[i * 4] = casters[i]
            fields[i * 4 + 1] = evened[i]
            for c in 0..<3 { surroundings[i * 4 + c] = round[i * 3 + c] }
            surroundings[i * 4 + 3] = behind[i]
        }
        shape.fields = fields
        shape.surroundings = surroundings
        return shape
    }

    /// How much the photo's own broad light is raised or lowered at each place of a `width` × `height` grid to even it out,
    /// over what `weight` (0–1) marks and 1 off it, as the light itself raises and lowers (`relight`'s `lifted` and `dimmed`).
    /// The broad light is smoothed up to its edges and not across them, so a hard shadow on a cheek comes up as a whole,
    /// with no glow or bruise along its edge, and it is brought to its level over a much wider reach. `colors` are linear
    /// (`linearColors`).
    static func evening(_ colors: [Float], over weight: [Float], width: Int, height: Int) -> [Float] {
        let count = width * height, side = Float(max(width, height))
        func soften(_ values: [Float], _ sigma: Float) -> [Float] { softened(values, width: width, height: height, sigma: sigma) }
        // Its brightness as it's seen, near enough.
        let seen = (0..<count).map { i -> Float in
            let red: Float = colors[i * 3], green: Float = colors[i * 3 + 1], blue: Float = colors[i * 3 + 2]
            return pow(max(0, 0.2126 * red + 0.7152 * green + 0.0722 * blue), 1 / 2.2)
        }
        let weighted = zip(seen, weight).map(*)
        let wide = soften(weighted, side * 0.35), wideWeight = soften(weight, side * 0.35)
        let near = soften(weighted, side * 0.02), nearWeight = soften(weight, side * 0.02)
        var filled = seen, level = seen
        for i in 0..<count {
            level[i] = wide[i] / max(1e-4, wideWeight[i])
            // Off the skin, its level near there, or dark hair and a black collar beside it would be taken for shade on it.
            let there = min(1, nearWeight[i] * 20), beside = near[i] / max(1e-4, nearWeight[i]) * there + level[i] * (1 - there)
            filled[i] = seen[i] * weight[i] + beside * (1 - weight[i])
        }
        // Softened a little first, so what is kept to its edges is the light's and not a crease's or a mole's.
        let soft = soften(filled, side * 0.005)
        let broad = GuidedMatte.filter(mask: soft, guide: soft, width: width, height: height, radius: max(2, Int(side * 0.05)), epsilon: 0.004)
        return (0..<count).map { i -> Float in
            let here = min(0.97, max(0.01, broad[i])), to = min(0.97, max(0.01, level[i])), room = to > here ? 1 : 1 + MetalRelight.headroom
            let ratio = to / (room - to) * (room - here) / here
            return 1 + (min(2.5, max(0.4, ratio)) - 1) * min(1, weight[i])
        }
    }

    /// `image` (the pixels of `source`) relit by lamps standing at `lights`, unit points of the picture (across, rows
    /// running down), one for each lamp in `settings.lamps`; nil (or missing): `defaultLight`. `light` is the one-lamp
    /// spelling.
    static func apply(to image: CIImage, source: CGImage, settings: RelightSettings, light: CGPoint? = nil,
                      lights: [CGPoint]? = nil) throws -> CIImage {
        let settings = settings.normalized
        guard !settings.isIdentity else { return image }
        // Without a subject there's nothing to light on its own: the whole picture is lit, by its depth and its faces.
        // A cut-out has its outline in its transparency.
        let subject = try? RimLighting.outline(source)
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
        let lampLights = settings.lamps.indices.map { index -> CGPoint in
            if let lights, index < lights.count { return lights[index] }
            return light ?? defaultLight
        }
        // With faces, the skin's own evening; without, the shape's, over the whole subject.
        let evening = settings.flatten > 0 ? features.flatMap { found -> CIImage? in
            guard !found.evening.isEmpty else { return nil }
            let data = found.evening.withUnsafeBufferPointer { Data(buffer: $0) }
            return CIImage(bitmapData: data, bytesPerRow: found.evenWidth * 16, size: CGSize(width: found.evenWidth, height: found.evenHeight),
                           format: .RGBAf, colorSpace: nil)
        } : nil
        let relit = try lit(image, coverage: subjectCoverage, shape: shape, settings: settings, lights: lampLights, skin: skin, evening: evening)
        // Catch lights come from the strongest lamp.
        guard let eyes = features?.eyes, settings.catchLights > 0,
              let index = settings.lamps.indices.max(by: { settings.lamps[$0].strength < settings.lamps[$1].strength }),
              settings.lamps[index].strength > 0 else { return relit }
        return caughtLights(in: relit, eyes: eyes, irises: features?.irises, light: lampLights[index],
                            amount: settings.catchLights / 100 * min(1, settings.lamps[index].strength / 50))
    }

    /// The catch light of each open eye that wants one, over `image`: a small clear spot in the iris, a little way from the
    /// pupil toward the lamp at `light` (a unit point, rows running down) and between the lids, screened over so it is
    /// never brighter than white. It shows only where `irises` do. `amount` 0–1.
    static func caughtLights(in image: CIImage, eyes: [Features.Eye], irises: CGImage? = nil, light: CGPoint, amount: Double,
                             place: CGAffineTransform? = nil) -> CIImage {
        let extent = image.extent, map = place ?? placement(filling: extent)
        // The picture's own size in the image's pixels, to work out each spot in: rows running down, as its places are.
        let picture = CGSize(width: hypot(map.a, map.b), height: hypot(map.c, map.d)), side = max(picture.width, picture.height)
        func pixel(_ unit: CGPoint) -> CGPoint { CGPoint(x: unit.x * picture.width, y: unit.y * picture.height) }
        let lamp = pixel(light)
        var spots: CIImage?
        for eye in eyes where eye.open && eye.wantsLight {
            let at = pixel(eye.center), iris = eye.radius * side
            let toward = CGVector(dx: lamp.x - at.x, dy: at.y - lamp.y)
            let length = max(1, hypot(toward.dx, toward.dy))
            let size = iris * 0.24, up = toward.dy / length * iris * 0.42
            let held = min(max(0, eye.above * side - size), max(-max(0, eye.below * side - size), up))
            let spotted = CGPoint(x: at.x + toward.dx / length * iris * 0.42, y: at.y - held)
            let center = CGPoint(x: spotted.x / picture.width, y: spotted.y / picture.height).applying(map), pupil = eye.center.applying(map)
            // Fainter for a lower amount, but white and with a clear edge at once, or it would be a gray dot.
            let glow = CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(min(1, amount.squareRoot())))
            let spot = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(cgPoint: center), "inputRadius0": size * 0.65, "inputRadius1": size,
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
        guard var spots else { return image }
        if let irises {
            let seen = CIImage(cgImage: irises, options: [.colorSpace: NSNull()])
                .transformed(by: placing(width: irises.width, height: irises.height, map))
            spots = spots.applyingFilter("CIBlendWithMask", parameters: [kCIInputMaskImageKey: seen, kCIInputBackgroundImageKey: CIImage.empty()])
        }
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

    /// The faces' boxes, skin, eyes and mouths in `source`, as the portrait retouch finds them: none when there is no face.
    static func features(of source: CGImage) -> Features {
        featureCache.features(for: source) {
            let faces = (try? FaceDetection.faces(in: source)) ?? [], boxes = faceBoxes(in: source, found: faces)
            guard !faces.isEmpty else { return Features(skin: nil, eyes: [], faces: boxes) }
            let side = CGFloat(max(source.width, source.height))
            var eyes: [Features.Eye] = []
            for face in faces {
                var found: [(center: CGPoint, width: CGFloat, openness: CGFloat, lids: ClosedRange<CGFloat>)] = []
                for (contour, pupil) in [(face.leftEye, face.leftPupil), (face.rightEye, face.rightPupil)] where contour.count > 2 {
                    let xs = contour.map(\.x), ys = contour.map(\.y)
                    let width = (xs.max() ?? 0) - (xs.min() ?? 0), height = (ys.max() ?? 0) - (ys.min() ?? 0)
                    guard width > 2 else { continue }
                    let center = pupil ?? CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
                    let above = min(ys.min() ?? 0, center.y), below = max(ys.max() ?? 0, center.y)
                    found.append((center, width, height / width, above...below))
                }
                // Open shows a lid's height of more than `openEye` of the eye's width. A face's eyes open and close
                // together, and a closed one's outline is often read a little open: the narrower of the two decides.
                let open = (found.map(\.openness).min() ?? 0) > openEye
                // They catch the light together too: one with its own is enough to leave both as they are.
                let wanted = open && found.allSatisfy { wantsLight(source, pupil: $0.center, width: $0.width, lids: $0.lids) }
                for eye in found {
                    eyes.append(Features.Eye(center: CGPoint(x: eye.center.x / CGFloat(source.width), y: eye.center.y / CGFloat(source.height)),
                                             radius: eye.width * 0.21 / side, open: open,
                                             above: (eye.center.y - eye.lids.lowerBound) / side, below: (eye.lids.upperBound - eye.center.y) / side,
                                             wantsLight: wanted))
                }
            }
            let masks = try? FaceMasks.masks(for: faces, in: source, workSide: 1024)
            let skin = masks.flatMap { try? $0.skin.image(width: $0.skin.width, height: $0.skin.height) }
            var features = Features(skin: skin, irises: masks.flatMap { try? $0.irises.image(width: $0.irises.width, height: $0.irises.height) }, eyes: eyes)
            features.faces = boxes
            features.mouths = faces.map { $0.outerLips.map { CGPoint(x: $0.x / CGFloat(source.width), y: $0.y / CGFloat(source.height)) } }
            // The skin's broad light against its level, on the grid the surface is worked out on.
            let scale = Double(DepthModel.refinedSide) / Double(max(source.width, source.height))
            let width = max(8, Int((Double(source.width) * scale).rounded())), height = max(8, Int((Double(source.height) * scale).rounded()))
            if let skin, let weight = try? GuidedMatte.levels(of: skin, width: width, height: height),
               let colors = try? linearColors(of: source, width: width, height: height) {
                // Off the skin, nothing is evened: hair and clothes keep the light they have.
                let raised = evening(colors, over: weight, width: width, height: height)
                features.evening = [Float](repeating: 0, count: width * height * 4)
                for i in raised.indices { features.evening[i * 4 + 1] = raised[i] }
                features.evenWidth = width
                features.evenHeight = height
            }
            return features
        }
    }

    /// Whether the eye in `image` about `pupil`, `width` across and between the `lids` (rows running down), is without a catch
    /// light and lies in light enough to have one: nothing in its iris stands far brighter than the rest of it, and the
    /// brightest of the eye, its white, isn't dark.
    static func wantsLight(_ image: CGImage, pupil: CGPoint, width: CGFloat, lids: ClosedRange<CGFloat>) -> Bool {
        let box = CGRect(x: pupil.x - width / 2, y: lids.lowerBound, width: width, height: lids.upperBound - lids.lowerBound)
        let columns = 64, rows = max(4, Int((64 * box.height / box.width).rounded()))
        guard let context = try? BrushRaster.context(width: columns, height: rows, mask: false) else { return false }
        let scale = CGFloat(columns) / box.width
        BrushRaster.draw(image, in: CGRect(x: -box.minX * scale, y: -box.minY * scale, width: CGFloat(image.width) * scale,
                                           height: CGFloat(image.height) * scale), mask: false, context: context)
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        var eye: [Float] = [], iris: [Float] = []
        for y in 0..<rows {
            for x in 0..<columns {
                let at = bytes + y * context.bytesPerRow + x * 4
                let level = (0.2126 * Float(at[0]) + 0.7152 * Float(at[1]) + 0.0722 * Float(at[2])) / 255
                eye.append(level)
                let across = (CGFloat(x) + 0.5) / scale - width / 2, down = (CGFloat(y) + 0.5) / scale + box.minY - pupil.y
                if hypot(across, down) < width * 0.16 { iris.append(level) }
            }
        }
        guard !iris.isEmpty else { return false }
        eye.sort(); iris.sort()
        return eye[eye.count * 9 / 10] > 0.22 && iris[iris.count * 99 / 100] - iris[iris.count / 2] < 0.36
    }

    /// `subject`'s mask over `extent`, its outline grown or shrunk by `edge` (−100…100) and softened as it moves:
    /// positive reaches past the subject, negative pulls it in, and 0 leaves the mask as the subject mask made it. The
    /// growing, shrinking and feathering are done on the mask's own grid, so they cost the same at any size of picture,
    /// and kept per mask and edge, so the preview redraws a slider without redoing them.
    static func coverage(of subject: CGImage, in extent: CGRect, edge: Double, place: CGAffineTransform? = nil) -> CIImage {
        let mask = CIImage(cgImage: subject, options: [.colorSpace: NSNull()])
        let shaped = edge == 0 ? mask : shapedMask(of: subject, mask: mask, edge: edge)
        return shaped
            .transformed(by: placing(width: subject.width, height: subject.height, place ?? placement(filling: extent)))
            .cropped(to: extent)
    }

    /// Unit places in a picture (across, rows running down) to Core Image's coordinates, for one filling `extent`.
    static func placement(filling extent: CGRect) -> CGAffineTransform {
        CGAffineTransform(a: extent.width, b: 0, c: 0, d: -extent.height, tx: extent.minX, ty: extent.maxY)
    }

    /// Where a `width` × `height` image of the whole picture goes, `place` taking the picture's unit places (rows down)
    /// into the image being lit.
    static func placing(width: Int, height: Int, _ place: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(a: 1 / CGFloat(width), b: 0, c: 0, d: -1 / CGFloat(height), tx: 0, ty: 1).concatenating(place)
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
    /// `place`, for a picture that doesn't fill the image as it stands: its unit places (across, rows down) into the
    /// image's coordinates.
    static func lit(_ image: CIImage, coverage: CIImage?, shape: Shape, settings: RelightSettings,
                    lights: [CGPoint] = [defaultLight], skin: CIImage? = nil, evening: CIImage? = nil,
                    place map: CGAffineTransform? = nil) throws -> CIImage {
        let extent = image.extent, map = map ?? placement(filling: extent)
        let grids = self.grids(of: shape)
        func spread(_ grid: CIImage) -> CIImage {
            grid.clampedToExtent().samplingLinear()
                .transformed(by: placing(width: Int(grid.extent.width), height: Int(grid.extent.height), map))
                .cropped(to: extent)
        }
        let everywhere = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: extent)
        let nowhere = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: extent)
        let lamps = settings.lamps
        let unitLights = lamps.indices.map { $0 < lights.count ? lights[$0] : defaultLight }
        // Which places each lamp reaches, worked out on the grid: nothing is in shadow when nothing casts one.
        let casts = settings.castShadows > 0 && shape.hasDepth && settings.depth > 0
        let visibility = casts ? spread(try MetalRelight.visibility(of: grids.fields, lights: unitLights, settings: settings)) : everywhere
        // The slopes are the picture's own: turned as it lies in the image, whose rows run down from Core Image's top.
        let across = CGVector(dx: map.a, dy: map.b), down = CGVector(dx: map.c, dy: map.d)
        let wide = max(1e-6, hypot(across.dx, across.dy)), tall = max(1e-6, hypot(down.dx, down.dy))
        let turn = SIMD4(Float(across.dx / wide), Float(down.dx / tall), Float(-across.dy / wide), Float(-down.dy / tall))
        return try MetalRelight.lit(image, coverage: coverage ?? everywhere, slopes: spread(grids.slopes), visibility: visibility,
                                    fields: spread(evening ?? grids.fields), surroundings: spread(grids.surroundings), hair: spread(grids.hair),
                                    skin: skin ?? nowhere, settings: settings, lights: unitLights.map { $0.applying(map) },
                                    middle: shape.middle.map { $0.applying(map) },
                                    levels: levels(of: shape, settings: settings, lights: unitLights),
                                    side: max(wide, tall), turn: turn).cropped(to: extent)
    }

    /// How much light each lamp, standing at its place in `lights` (unit points, rows running down), gives what is lit on
    /// average, times `balance`: the level its light and shade part at. Measured against that rather than against a surface
    /// facing the camera, a lamp gives about as much as it takes wherever it stands. Read off every few places of the grid by
    /// the kernel's own sums (all but the cast shadows), so it costs nothing beside the picture as a lamp is dragged, and as the
    /// places stay the same it moves as smoothly as the lamp does.
    static func levels(of shape: Shape, settings: RelightSettings, lights: [CGPoint]) -> [Float] {
        let width = shape.width, height = shape.height, side = Float(max(width, height))
        let depthGain = Float(settings.depth / 50), roundGain = Float(settings.roundness / 50), wrap = Float(settings.softness / 100)
        let weights = shape.weights.count == width * height ? shape.weights : nil
        let step = max(1, Int(side / 128))
        return zip(settings.lamps, lights).map { lamp, light -> Float in
            let z = Float(MetalRelight.lampHeight(lamp)), fade = Float(lamp.falloff / 100) * fullFalloff
            let at = SIMD2(Float(light.x) * Float(width), Float(light.y) * Float(height))
            let aimed = shape.middle.map { at - SIMD2(Float($0.x) * Float(width), Float($0.y) * Float(height)) }
            var sum: Float = 0, total: Float = 0
            for y in stride(from: step / 2, to: height, by: step) {
                for x in stride(from: step / 2, to: width, by: step) {
                    let i = y * width + x, weight = weights?[i] ?? 1
                    guard weight > 0 else { continue }
                    let across: Float = shape.slopes[i * 4] * depthGain + shape.slopes[i * 4 + 2] * roundGain
                    let down: Float = shape.slopes[i * 4 + 1] * depthGain + shape.slopes[i * 4 + 3] * roundGain
                    let normal = simd_normalize(SIMD3(-across, -down, 1))
                    let from = at - SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                    let toward = aimed.map { simd_mix(from, $0, SIMD2(repeating: aim)) } ?? from
                    let ray = simd_normalize(SIMD3(toward.x, toward.y, z * side))
                    let lit = min(1, max(0, (simd_dot(normal, ray) + wrap) / (1 + wrap)))
                    let apart = simd_length(from) / side / max(z, 0.05)
                    let share = weight / (1 + fade * apart * apart)
                    sum += lit * share
                    total += share
                }
            }
            return total > 0 ? sum / total * balance : 1
        }
    }

    /// `image` lit by one lamp at `light`: the one-lamp spelling of `lit(_:coverage:shape:settings:lights:skin:evening:)`.
    static func lit(_ image: CIImage, coverage: CIImage?, shape: Shape, settings: RelightSettings,
                    light: CGPoint, skin: CIImage? = nil, evening: CIImage? = nil) throws -> CIImage {
        try lit(image, coverage: coverage, shape: shape, settings: settings, lights: [light], skin: skin, evening: evening)
    }

    private static let gridCache = GridCache()
    private final class GridCache: @unchecked Sendable {
        private let lock = NSLock()
        private var key: UUID?
        private var value: (slopes: CIImage, fields: CIImage, surroundings: CIImage, hair: CIImage)?
        func images(for shape: Shape, make: () -> (slopes: CIImage, fields: CIImage, surroundings: CIImage, hair: CIImage))
            -> (slopes: CIImage, fields: CIImage, surroundings: CIImage, hair: CIImage) {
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
    private static func grids(of shape: Shape) -> (slopes: CIImage, fields: CIImage, surroundings: CIImage, hair: CIImage) {
        gridCache.images(for: shape) {
            let count = shape.width * shape.height
            func image(_ values: [Float]) -> CIImage {
                let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
                return CIImage(bitmapData: data, bytesPerRow: shape.width * 16, size: CGSize(width: shape.width, height: shape.height),
                               format: .RGBAf, colorSpace: nil)
            }
            let fields = shape.fields.count == count * 4 ? shape.fields : (0..<count).flatMap { _ in [Float(0), 1, 0, 0] }
            let round = shape.surroundings.count == count * 4 ? shape.surroundings : (0..<count).flatMap { _ in [Float(1), 1, 1, 0] }
            let hair = shape.hair.count == count * 4 ? shape.hair : [Float](repeating: 0, count: count * 4)
            return (image(shape.slopes), image(fields), image(round), image(hair))
        }
    }
}
