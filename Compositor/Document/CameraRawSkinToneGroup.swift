import Compression
import CoreGraphics
import Foundation
import Synchronization

/// Whose each place in a picture is, by the number of a person, on a grid a good deal smaller than the picture. Never changed once
/// made, so that layers, undo steps and what is drawn from them share one.
nonisolated final class PeopleMap: Codable, Equatable, Sendable {
    /// The longest side of one. The border between two people is as soft as a cell or two is wide.
    static let side = 1280
    /// The most bytes one may take compressed: far more than any picture of people comes to.
    static let most = 512 * 1024

    let width: Int, height: Int
    /// The highest number there is.
    let highest: Int
    /// The numbers, row by row from the top, a byte each, compressed.
    private let packed: Data
    private let unpacked: Mutex<[UInt8]?>

    init(width: Int, height: Int, owners: [UInt8]) throws {
        guard (1...Self.side).contains(width), (1...Self.side).contains(height), owners.count == width * height else { throw ProjectError.invalid }
        self.width = width
        self.height = height
        highest = Int(owners.max() ?? 0)
        packed = try (Data(owners) as NSData).compressed(using: .zlib) as Data
        unpacked = Mutex(owners)
        guard packed.count <= Self.most else { throw ProjectError.tooLarge }
    }

    /// Everyone's places in `people`, also those that are only the nearest person's.
    convenience init(_ people: PeopleInPicture) throws {
        let factor = min(1, Double(Self.side) / Double(max(1, people.width, people.height)))
        let width = max(1, Int((Double(people.width) * factor).rounded())), height = max(1, Int((Double(people.height) * factor).rounded()))
        guard people.owners.count == people.width * people.height, !people.owners.isEmpty else { throw ProjectError.invalid }
        let columns = (0..<width).map { min(people.width - 1, (2 * $0 + 1) * people.width / (2 * width)) }
        var owners: [UInt8] = []
        owners.reserveCapacity(width * height)
        for y in 0..<height {
            let row = min(people.height - 1, (2 * y + 1) * people.height / (2 * height)) * people.width
            for x in columns { owners.append(people.owners[row + x] & ~PeopleInPicture.unclaimed) }
        }
        try self.init(width: width, height: height, owners: owners)
    }

    /// The numbers, row by row from the top.
    var owners: [UInt8] {
        unpacked.withLock { kept in
            if let kept { return kept }
            // It has been unpacked once, when it was read.
            let made = (try? Self.unpack(packed, count: width * height)) ?? [UInt8](repeating: 0, count: width * height)
            kept = made
            return made
        }
    }
    /// Whose the cell at `place` is, or the one nearest to it where that is past the edges.
    func owner(at place: CGPoint) -> Int {
        guard place.x.isFinite, place.y.isFinite else { return 0 }
        let x = Int(min(CGFloat(width - 1), max(0, place.x))), y = Int(min(CGFloat(height - 1), max(0, place.y)))
        return Int(owners[y * width + x])
    }

    static func == (a: PeopleMap, b: PeopleMap) -> Bool { a === b || a.width == b.width && a.height == b.height && a.packed == b.packed }

    private enum CodingKeys: String, CodingKey { case width, height, owners }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        width = try values.decode(Int.self, forKey: .width)
        height = try values.decode(Int.self, forKey: .height)
        packed = try values.decode(Data.self, forKey: .owners)
        // Unpacked again once it's drawn: a file may hold any number of them.
        unpacked = Mutex(nil)
        guard (1...Self.side).contains(width), (1...Self.side).contains(height), (1...Self.most).contains(packed.count),
              let highest = try? Self.unpack(packed, count: width * height).max() else {
            throw DecodingError.dataCorruptedError(forKey: .owners, in: values, debugDescription: "Not a map of \(width) × \(height) people")
        }
        self.highest = Int(highest)
    }
    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(width, forKey: .width)
        try values.encode(height, forKey: .height)
        try values.encode(packed, forKey: .owners)
    }

    /// Unpacked into room for one byte more than there should be, so however much a stream holds, it stops there.
    private static func unpack(_ packed: Data, count: Int) throws -> [UInt8] {
        try [UInt8](unsafeUninitializedCapacity: count + 1) { owners, filled in
            let unpacked = packed.withUnsafeBytes { bytes in
                compression_decode_buffer(owners.baseAddress!, count + 1, bytes.bindMemory(to: UInt8.self).baseAddress!, bytes.count, nil, COMPRESSION_ZLIB)
            }
            guard unpacked == count else { throw ProjectError.invalid }
            filled = count
        }
    }
}

/// Skin Tone for several people in one layer, each of whom goes toward a color of their own.
nonisolated struct SkinToneGroup: Codable, Equatable, Sendable {
    /// The most people one may hold, the shader's room for them. Of a picture fewer are told apart (`PeopleInPicture`).
    static let limit = 48

    struct Person: Codable, Equatable, Sendable {
        /// A place well on them, in the map's cells: what they're known by when who there is is looked for again.
        var point: CGPoint
        /// What their skin goes toward, as in the picture under the layer. Nil for someone without skin, or whose skin has hardly
        /// any color: it stays as it is.
        var color: AdjustmentColor?
        /// Found in their face. Otherwise picked on the picture.
        var isAutomatic = true
        /// 0…100; nil: as much as everyone's.
        var uniformity: Double?
        /// Their skin stays as it is.
        var isLeftOut = false
    }

    /// By the numbers the map has.
    var people: [Person]
    /// Whose each place is.
    private(set) var map: PeopleMap
    /// What takes the map's cells to where they lie in the document.
    private(set) var place: CGAffineTransform

    init?(people: [Person], map: PeopleMap, place: CGAffineTransform) {
        self.people = people
        self.map = map
        self.place = place
        guard isValid else { return nil }
    }

    /// Everyone told apart in a picture the size of the document, with the `colors` found, by number, but for those `leftOut`.
    init(_ found: PeopleInPicture, colors: [AdjustmentColor?], leftOut: Set<Int>) throws {
        let map = try PeopleMap(found)
        let place = CGAffineTransform(scaleX: found.size.width / CGFloat(map.width), y: found.size.height / CGFloat(map.height)), cells = place.inverted()
        let people = found.people.indices.map { index in
            Person(point: found.people[index].point.applying(cells), color: colors.indices.contains(index) ? colors[index] : nil, isLeftOut: leftOut.contains(index))
        }
        guard let made = Self(people: people, map: map, place: place) else { throw ProjectError.invalid }
        self = made
    }

    private var isValid: Bool {
        func holds(_ value: CGFloat) -> Bool { value.isFinite && abs(value) < 1e9 }
        let across = place.a * place.d - place.b * place.c
        return (1...Self.limit).contains(people.count) && map.highest < people.count && people.allSatisfy { holds($0.point.x) && holds($0.point.y) }
            && [place.a, place.b, place.c, place.d, place.tx, place.ty].allSatisfy(holds) && across.isFinite && abs(across) > 1e-9
    }

    var normalized: Self {
        var result = self
        for index in people.indices {
            result.people[index].color = people[index].color?.clamped
            result.people[index].uniformity = people[index].uniformity.map { ImageAdjustmentPixels.clamp($0, 0...100, CameraRawSkinTone.usual) }
        }
        return result
    }

    /// Whose `point` in the document is, or whose it's nearest to.
    func person(at point: CGPoint) -> Int? {
        let owner = map.owner(at: point.applying(place.inverted()))
        return people.indices.contains(owner) ? owner : nil
    }
    /// The place person `index` is known by, in the document.
    func point(of index: Int) -> CGPoint { people[index].point.applying(place) }

    /// The same people after what they lie on was moved, sized, turned or flipped in the document by `move`.
    func moved(by move: CGAffineTransform) -> Self {
        var result = self
        result.place = place.concatenating(move)
        return result.isValid ? result : self
    }
    /// The same over a canvas of `size` that its picture was drawn on in another shape, as Perspective Crop does. `back` takes a
    /// place there to where it was before, `forward` the other way.
    func redrawn(over size: CGSize, back: (CGPoint) -> CGPoint, forward: (CGPoint) -> CGPoint) -> Self {
        let factor = min(1, CGFloat(PeopleMap.side) / max(1, size.width, size.height))
        let width = max(1, Int((size.width * factor).rounded())), height = max(1, Int((size.height * factor).rounded()))
        let place = CGAffineTransform(scaleX: size.width / CGFloat(width), y: size.height / CGFloat(height)), cells = self.place.inverted(), owners = map.owners
        var made: [UInt8] = []
        made.reserveCapacity(width * height)
        for y in 0..<height { for x in 0..<width {
            let was = back(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5).applying(place)).applying(cells)
            guard was.x.isFinite, was.y.isFinite else { made.append(0); continue }
            made.append(owners[Int(min(CGFloat(map.height - 1), max(0, was.y))) * map.width + Int(min(CGFloat(map.width - 1), max(0, was.x)))])
        } }
        var people = people
        for index in people.indices { people[index].point = forward(point(of: index)).applying(place.inverted()) }
        guard let map = try? PeopleMap(width: width, height: height, owners: made) else { return self }
        return Self(people: people, map: map, place: place) ?? self
    }
}

nonisolated extension SkinToneGroup {
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        people = try values.decode([Person].self, forKey: .people)
        map = try values.decode(PeopleMap.self, forKey: .map)
        place = try values.decode(CGAffineTransform.self, forKey: .place)
        guard map.highest < people.count, people.count <= Self.limit else {
            throw DecodingError.dataCorruptedError(forKey: .people, in: values, debugDescription: "Not the people the map is of")
        }
        guard isValid else { throw DecodingError.dataCorruptedError(forKey: .place, in: values, debugDescription: "Not a place for a map of people") }
    }
}

nonisolated extension SkinToneGroup.Person {
    /// What isn't named keeps its default.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(point: try values.decode(CGPoint.self, forKey: .point), color: try values.decodeIfPresent(AdjustmentColor.self, forKey: .color),
                  uniformity: try values.decodeIfPresent(Double.self, forKey: .uniformity))
        try values.read(.isAutomatic, into: &isAutomatic)
        try values.read(.isLeftOut, into: &isLeftOut)
    }
}

/// Skin Tone for several people as it is drawn (`CameraRawSettings.withSkinTone`): a point color for each, and where in a picture whose
/// place is. `point_gather` toward the one whose place a pixel is, and between two people's places toward either by how near.
nonisolated struct DrawnSkinTones: Equatable, Sendable {
    /// By the map's numbers. One without Uniformity leaves that person as they are.
    let points: [CameraRawPointColor]
    let map: PeopleMap
    /// The picture's pixels to the map's cells.
    let toCells: CGAffineTransform
}
