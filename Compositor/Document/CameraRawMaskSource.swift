import CoreGraphics
import Foundation

/// What a Camera Raw layer's mask was made from, so the panel can take it up again and change it. The mask's pixels are
/// kept with the layer as any mask's are: this only says how they came about, and is left out once they no longer come
/// from one shape alone (combined with another, or painted on).
nonisolated struct CameraRawMaskSource: Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case linear = "Linear Gradient", radial = "Radial Gradient", subject = "Subject", person = "Person", background = "Background"
        case skin = "Skin", hair = "Hair", lips = "Lips", eyes = "Eyes", beard = "Beard", glasses = "Glasses", clothes = "Clothes"
        case luminance = "Luminance Range", color = "Color Range"
        var title: String { rawValue.localized }
        /// Drawn on the canvas, with handles to change it by.
        var isGradient: Bool { self == .linear || self == .radial }
        /// Made from the picture underneath the layer, as it was at that moment.
        var readsPicture: Bool { !isGradient }
        /// Found by looking for something in the picture, which takes a moment, rather than by its tones or colors.
        var findsSubject: Bool { self == .subject || self == .person || self == .background || part != nil }
        /// The part of people it is of.
        var part: PeoplePart? { PeoplePart(rawValue: rawValue) }
        /// Of people, all of them or a part, and so can be kept to one of them.
        var isOfPeople: Bool { self == .person || part != nil }
    }
    static let percent: ClosedRange<Double> = 0...100
    /// How far from the canvas's corner a gradient may reach, in document pixels, as a layer's own place may.
    static let reach = 1_000_000.0
    static let radiusRange: ClosedRange<Double> = 1...reach

    var kind: Kind
    /// Shown where the shape hides, and the other way about.
    var isInverted = false

    /// Linear Gradient, in document pixels: the adjustment shows wholly at the start and before it, and not at all from
    /// the end on.
    var start = CGPoint.zero
    var end = CGPoint.zero

    /// Radial Gradient, in document pixels: an ellipse the adjustment shows inside of, its own axes turned by `rotation`
    /// (degrees counterclockwise). `feather`: how much of the way in from its rim the edge takes, in percent.
    var center = CGPoint.zero
    var radiusX = 100.0
    var radiusY = 100.0
    var rotation = 0.0
    var feather = 50.0

    /// Luminance Range: the brightness the adjustment shows at, black 0 and white 100, and how far past either end it
    /// takes to fade out.
    var low = 0.0
    var high = 100.0
    var lowSmoothness = 0.0
    var highSmoothness = 0.0

    /// Color Range: the color it shows at, how far from it another may be, and how far past that it takes to fade out.
    var color = AdjustmentColor(red: 0.5, green: 0.5, blue: 0.5)
    var tolerance = 20.0
    var smoothness = 25.0

    /// The one person a mask of people or a part of them is kept to, by a place on them in document pixels; nil for everyone.
    var person: CGPoint?

    /// What the picture underneath looked like when the mask was made from it (`CameraRawMaskPicture.sample`), to tell
    /// whether it has changed since; nil when that can't be told, after the canvas was cropped, sized or turned.
    var picture: Data?

    init(kind: Kind) { self.kind = kind }

    /// Every number finite and in its range, for a file that may hold anything.
    var isValid: Bool {
        func holds(_ point: CGPoint) -> Bool {
            point.x.isFinite && point.y.isFinite && abs(point.x) <= Self.reach && abs(point.y) <= Self.reach
        }
        return holds(start) && holds(end) && holds(center) && person.map(holds) ?? true
            && Self.radiusRange.contains(radiusX) && Self.radiusRange.contains(radiusY) && (-360...360).contains(rotation)
            && [feather, low, high, lowSmoothness, highSmoothness, tolerance, smoothness].allSatisfy(Self.percent.contains)
            && low <= high && color.isValid && (picture.map { $0.count == CameraRawMaskPicture.sampleLength } ?? true)
    }

    /// What a new mask of this kind starts from: a gradient over the top of the picture or its middle, to be dragged from
    /// there, or the tones a range begins with.
    static func starting(_ kind: Kind, on canvas: CGSize) -> CameraRawMaskSource {
        var source = CameraRawMaskSource(kind: kind)
        switch kind {
        case .linear:
            source.start = CGPoint(x: canvas.width / 2, y: (canvas.height * 0.1).rounded())
            source.end = CGPoint(x: canvas.width / 2, y: (canvas.height * 0.5).rounded())
        case .radial:
            source.center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            source.radiusX = max(1, (canvas.width * 0.3).rounded())
            source.radiusY = max(1, (canvas.height * 0.3).rounded())
        case .luminance:
            // The brighter half, which shows at once what the sliders do.
            source.low = 50
            source.lowSmoothness = 20
        case .subject, .person, .background, .skin, .hair, .lips, .eyes, .beard, .glasses, .clothes, .color: break
        }
        return source
    }

    /// The same shape after `move` changed the canvas under it, or nil when it can't be kept: a gradient seen in
    /// perspective, or squeezed more one way than the other, is no longer one this could draw. One turned by
    /// any other angle than a quarter's is kept only if it `turns`: a straightened crop draws its mask anew.
    func moved(by move: CanvasMove, turns: Bool = false) -> CameraRawMaskSource? {
        guard move.rectangular != .identity else { return self }
        var result = self
        result.picture = nil
        result.person = person.map(move.point)
        guard kind.isGradient else { return result.isValid ? result : nil }
        guard let map = turns ? move.affine : move.rectangular else { return nil }
        let across = hypot(map.a, map.b), down = hypot(map.c, map.d)
        // Whole pixels stretch a resized picture a hair more one way than the other.
        guard across > 0, down > 0, abs(across / down - 1) < 0.01, abs(map.a * map.c + map.b * map.d) < 0.01 * across * down else { return nil }
        if kind == .linear {
            result.start = move.point(start)
            result.end = move.point(end)
        } else {
            result.center = move.point(center)
            result.radiusX = max(Self.radiusRange.lowerBound, move.length(radiusX, at: center))
            result.radiusY = max(Self.radiusRange.lowerBound, move.length(radiusY, at: center))
            result.rotation = move.angle(rotation, line: true)
        }
        return result.isValid ? result : nil
    }

    /// The mask a gradient makes over a canvas of `size`, wherever on it the gradient lies; nil for a shape that is found in
    /// the picture. `limit`: at most that many pixels across, to be shown meanwhile.
    func gradient(over size: CGSize, limit: CGFloat? = nil) throws -> ImportedImage? {
        guard kind.isGradient else { return nil }
        let factor = limit.map { min(1, $0 / max(size.width, size.height)) } ?? 1
        let drawn = CGSize(width: max(1, (size.width * factor).rounded()), height: max(1, (size.height * factor).rounded()))
        guard let shape = moved(by: CanvasMove(CGAffineTransform(scaleX: drawn.width / size.width, y: drawn.height / size.height))),
              let image = try CameraRawMaskRender.mask(CameraRawMaskRecipe(shape: shape), size: drawn, place: LayerTransform(origin: .zero, size: drawn), picture: nil)
        else { return nil }
        return try LayerMask.asset(from: image)
    }
}

extension CameraRawMaskSource: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, isInverted, start, end, center, radiusX, radiusY, rotation, feather
        case low, high, lowSmoothness, highSmoothness, color, tolerance, smoothness, person, picture
    }

    /// What isn't named keeps its default; only the kind has to be there.
    nonisolated init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(kind: try values.decode(Kind.self, forKey: .kind))
        try values.read(.isInverted, into: &isInverted)
        try values.read(.start, into: &start)
        try values.read(.end, into: &end)
        try values.read(.center, into: &center)
        try values.read(.radiusX, into: &radiusX)
        try values.read(.radiusY, into: &radiusY)
        try values.read(.rotation, into: &rotation)
        try values.read(.feather, into: &feather)
        try values.read(.low, into: &low)
        try values.read(.high, into: &high)
        try values.read(.lowSmoothness, into: &lowSmoothness)
        try values.read(.highSmoothness, into: &highSmoothness)
        try values.read(.color, into: &color)
        try values.read(.tolerance, into: &tolerance)
        try values.read(.smoothness, into: &smoothness)
        if kind.isOfPeople { person = try values.decodeIfPresent(CGPoint.self, forKey: .person) }
        picture = try values.decodeIfPresent(Data.self, forKey: .picture)
    }

    /// Only what its kind uses.
    nonisolated func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(kind, forKey: .kind)
        if isInverted { try values.encode(isInverted, forKey: .isInverted) }
        switch kind {
        case .linear:
            try values.encode(start, forKey: .start)
            try values.encode(end, forKey: .end)
        case .radial:
            try values.encode(center, forKey: .center)
            try values.encode(radiusX, forKey: .radiusX)
            try values.encode(radiusY, forKey: .radiusY)
            try values.encode(rotation, forKey: .rotation)
            try values.encode(feather, forKey: .feather)
        case .luminance:
            try values.encode(low, forKey: .low)
            try values.encode(high, forKey: .high)
            try values.encode(lowSmoothness, forKey: .lowSmoothness)
            try values.encode(highSmoothness, forKey: .highSmoothness)
        case .color:
            try values.encode(color, forKey: .color)
            try values.encode(tolerance, forKey: .tolerance)
            try values.encode(smoothness, forKey: .smoothness)
        case .subject, .person, .background, .skin, .hair, .lips, .eyes, .beard, .glasses, .clothes: break
        }
        if kind.isOfPeople { try values.encodeIfPresent(person, forKey: .person) }
        if kind.readsPicture { try values.encodeIfPresent(picture, forKey: .picture) }
    }
}
