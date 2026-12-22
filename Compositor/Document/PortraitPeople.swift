import CoreGraphics
import Foundation

/// Who a face is, for a recipe that treats women, men and children apart. Always said by the person using the app: nothing
/// here looks at a picture to guess it.
nonisolated enum PersonKind: String, CaseIterable, Sendable {
    /// As a recipe file spells them.
    case woman = "women", man = "men", child = "children"

    var title: String {
        switch self {
        case .woman: String(localized: "Woman")
        case .man: String(localized: "Man")
        case .child: String(localized: "Child")
        }
    }
    /// Of several.
    var plural: String {
        switch self {
        case .woman: String(localized: "Women")
        case .man: String(localized: "Men")
        case .child: String(localized: "Children")
        }
    }
}

/// A recipe's version for women, men or children: how much of the look's own amounts it takes.
nonisolated struct VariantRecipe: Codable, Equatable, Sendable {
    /// Percent of the look's amount for a part, by the part's name (`AutoPortraitPart`, as it is spelled in code); a part it
    /// doesn't name is as the look has it.
    var amounts: [String: Double]?
    /// Percent of the look's makeup. Not said, a woman wears all of it, a man or a child none.
    var makeup: Double?
    /// Percent of the look's face shape and of its body.
    var faceShape: Double?
    var body: Double?

    private static func share(_ percent: Double?) -> Double? { percent.flatMap { $0.isFinite ? min(100, max(0, $0)) / 100 : nil } }

    func share(of part: AutoPortraitPart) -> Double { Self.share(amounts?["\(part.amountPart)"]) ?? 1 }
    func makeupShare(for kind: PersonKind) -> Double { Self.share(makeup) ?? (kind == .woman ? 1 : 0) }
    var faceShapeShare: Double { Self.share(faceShape) ?? 1 }
    var bodyShare: Double { Self.share(body) ?? 1 }

    /// What a version starts from. A man keeps more of his skin's texture and of the lines and shade that shape a face, and
    /// has nothing painted on; a child's skin needs next to nothing, and its face and body are left as they are.
    static func starting(_ kind: PersonKind) -> VariantRecipe {
        func amounts(_ parts: [AutoPortraitPart: Double]) -> [String: Double] { Dictionary(uniqueKeysWithValues: parts.map { ("\($0.key)", $0.value) }) }
        switch kind {
        case .woman: return VariantRecipe(makeup: 100, faceShape: 100, body: 100)
        case .man:
            return VariantRecipe(amounts: amounts([.smoothing: 60, .pores: 50, .tone: 70, .glow: 50, .wrinkles: 50, .bodySmoothing: 50, .bodyTone: 70,
                                                   .eyeWhites: 70, .irises: 80, .underEyes: 70, .brows: 50, .teeth: 80, .lips: 30, .highlights: 60]),
                                 makeup: 0, faceShape: 50, body: 50)
        case .child:
            return VariantRecipe(amounts: amounts([.smoothing: 30, .pores: 0, .tone: 50, .glow: 60, .wrinkles: 0, .blemishes: 60, .bodySmoothing: 20, .bodyTone: 50,
                                                   .eyeWhites: 50, .irises: 70, .underEyes: 50, .brows: 0, .teeth: 40, .lips: 20, .highlights: 30, .contour: 0]),
                                 makeup: 0, faceShape: 0, body: 0)
        }
    }
    static var starting: [String: VariantRecipe] { Dictionary(uniqueKeysWithValues: PersonKind.allCases.map { ($0.rawValue, starting($0)) }) }
}

/// Who the people in a photo are, as far as anyone has said.
nonisolated struct PortraitPeople: Equatable, Sendable {
    struct Person: Equatable, Sendable {
        /// The face's box, in the photo's pixels.
        var box: CGRect
        /// Nil: as the recipe has it for everyone.
        var kind: PersonKind?
    }
    /// The faces chosen one by one, and what any other face is.
    var faces: [Person] = []
    var everyone: PersonKind?

    /// Who each face in `boxes` is, which may have moved since they were chosen.
    func kinds(of boxes: [CGRect]) -> [PersonKind?] {
        Self.pairs(faces.map(\.box), found: boxes).map { $0.map { faces[$0].kind } ?? everyone }
    }

    /// Whose body it is that has `joints`: the face its nose is in, or that its neck is under; `everyone`'s when none is.
    func kind(ofBody joints: [BodyJoint: CGPoint]) -> PersonKind? {
        Self.face(ofBody: joints, in: faces.map(\.box)).map { faces[$0].kind } ?? everyone
    }

    static func face(ofBody joints: [BodyJoint: CGPoint], in boxes: [CGRect]) -> Int? {
        guard let head = joints[.nose] ?? joints[.neck] else { return nil }
        let reach: CGFloat = joints[.nose] == nil ? 1.6 : 1
        func distance(_ box: CGRect) -> CGFloat { hypot(box.midX - head.x, box.midY - head.y) / max(1, box.width) }
        guard let nearest = boxes.indices.min(by: { distance(boxes[$0]) < distance(boxes[$1]) }), distance(boxes[nearest]) < reach else { return nil }
        return nearest
    }

    /// Which of `known` each face in `found` is, nil for one that wasn't there. The nearest go together first, counted in their
    /// widths; where as many are left on both sides (longer legs move a small face by more than its own width) those pair up
    /// from left to right.
    static func pairs(_ known: [CGRect], found: [CGRect]) -> [Int?] {
        var result = [Int?](repeating: nil, count: found.count), left = Set(known.indices)
        var near: [(distance: CGFloat, known: Int, found: Int)] = []
        for (f, box) in found.enumerated() { for (k, other) in known.enumerated() {
            let width = max(1, max(box.width, other.width)), distance = hypot(box.midX - other.midX, box.midY - other.midY) / width
            if distance < 0.75, min(box.width, other.width) > width * 0.5 { near.append((distance, k, f)) }
        } }
        for pair in near.sorted(by: { $0.distance < $1.distance }) where result[pair.found] == nil && left.contains(pair.known) {
            result[pair.found] = pair.known
            left.remove(pair.known)
        }
        let open = result.indices.filter { result[$0] == nil }
        if known.count == found.count {
            for (f, k) in zip(open.sorted { found[$0].midX < found[$1].midX }, left.sorted { known[$0].midX < known[$1].midX }) { result[f] = k }
        }
        return result
    }
}

/// A recipe's versions and who takes which.
nonisolated struct PortraitVersions: Equatable, Sendable {
    var variants: [PersonKind: VariantRecipe] = [:]
    var people = PortraitPeople()

    /// Everyone alike.
    static let none = PortraitVersions()

    /// `value` for each of `faces`; 1 for one whose kind isn't said, or with no versions.
    func shares(_ faces: [CGRect], _ value: (VariantRecipe, PersonKind) -> Double) -> [Double] {
        people.kinds(of: faces).map { share($0, value) }
    }

    /// A kind the recipe has no version for, where it has some, takes what a version starts from.
    func share(_ kind: PersonKind?, _ value: (VariantRecipe, PersonKind) -> Double) -> Double {
        guard let kind, !variants.isEmpty else { return 1 }
        return value(variants[kind] ?? .starting(kind), kind)
    }

    /// What everyone said to be someone takes of a reshape, in the people's order, and then what anyone else does: one share
    /// where all take the same.
    func reshapeShares(_ value: (VariantRecipe) -> Double) -> [Double] {
        let all = people.faces.map { share($0.kind) { variant, _ in value(variant) } } + [share(people.everyone) { variant, _ in value(variant) }]
        return all.allSatisfy { $0 == all[0] } ? [all[0]] : all
    }
}

/// How much of a retouch each person takes, part by part, where that isn't the same for all of them: kept in the parts' own
/// masks, person by person, so it can be painted over like the rest of them.
nonisolated struct PersonShares: Equatable, Sendable {
    /// The faces, in the photo's pixels, and each one's share of a part, 0…1, for the parts that differ.
    var faces: [CGRect]
    var parts: [AutoPortraitPart: [Double]] = [:]
    var makeup: [Double]?
    /// What the options were taken down by, as the most anyone takes, and the parts switched off as nobody takes any.
    var most: [AutoPortraitPart: Double] = [:]
    var off: Set<AutoPortraitPart> = []
    /// The amounts, in the look, of the parts nobody takes.
    var untaken: [AutoPortraitPart: Double] = [:]

    /// The options for the faces with `versions`, and what is left to tell them apart by. Where all take the same share that is
    /// simply the part's amount; where they don't, its amount is the one who takes the most of it's.
    static func split(_ options: AutoPortraitOptions, versions: PortraitVersions, faces: [CGRect]) -> (options: AutoPortraitOptions, shares: PersonShares?) {
        var result = options, shares = PersonShares(faces: faces), none = Set<AutoPortraitPart>()
        guard !faces.isEmpty else { return (options, nil) }
        for part in AutoPortraitPart.allCases where part.amountPart == part {
            let values = versions.shares(faces) { variant, _ in variant.share(of: part) }, most = values.max() ?? 1
            if most < 1 { shares.most[part] = most; result.amounts[part] = options.amount(part) * most }
            if most <= 0 { none.insert(part); shares.untaken[part] = options.amount(part); continue }
            if values.contains(where: { $0 < most }) { shares.parts[part] = values.map { $0 / most } }
        }
        // A part nobody takes isn't made at all.
        for group in AutoPortraitPart.groups where result[keyPath: group] && AutoPortraitPart.allCases.allSatisfy({ $0.group != group || none.contains($0.amountPart) }) {
            result[keyPath: group] = false
            shares.off.formUnion(AutoPortraitPart.allCases.filter { $0.group == group })
        }
        return (result, shares.parts.isEmpty && shares.most.isEmpty ? nil : shares)
    }

    /// The look's own amounts again, from `options` as they are now for these people: what a recipe with versions keeps.
    func whole(_ options: AutoPortraitOptions) -> AutoPortraitOptions {
        var result = options
        for (part, most) in most { result.amounts[part] = most > 0 ? min(100, options.amount(part) / most) : untaken[part] }
        for part in off { result[keyPath: part.group] = true }
        return result
    }
    func whole(_ options: MakeupOptions) -> MakeupOptions {
        guard let most = makeup?.max(), most > 0, most < 1 else { return options }
        var result = options
        for item in Self.makeupItems { result[keyPath: item].amount = min(100, options[keyPath: item].amount / most) }
        return result
    }
    private static let makeupItems: [WritableKeyPath<MakeupOptions, MakeupItem>] = [\.lipstick, \.blush, \.shadow, \.liner, \.brows, \.lenses, \.hair, \.aegyo]

    /// The same for the makeup; nil options when nobody wears any.
    static func split(_ options: MakeupOptions, versions: PortraitVersions, faces: [CGRect]) -> (options: MakeupOptions?, shares: PersonShares?) {
        let values = versions.shares(faces) { $0.makeupShare(for: $1) }, most = values.max() ?? 1
        guard most > 0 else { return (nil, nil) }
        var result = options
        for item in makeupItems { result[keyPath: item].amount *= most }
        // The gloss goes by the finish and not by an amount: the masks have it, so they hold the whole share.
        return (result, values.contains { $0 < 1 } ? PersonShares(faces: faces, makeup: values) : nil)
    }

    /// The same shares for `boxes`, the faces found again. A face that wasn't there takes all.
    func matched(to boxes: [CGRect]) -> PersonShares {
        let places = PortraitPeople.pairs(faces, found: boxes)
        func values(_ old: [Double]) -> [Double] { places.map { $0.map { old[$0] } ?? 1 } }
        var result = self
        result.faces = boxes; result.parts = parts.mapValues(values); result.makeup = makeup.map(values)
        return result
    }

    /// `values`, one to a face, over a photo of `size` at a mask's `width` × `height`: each person at theirs, going over into the
    /// next one's softly. Nil when all are whole. An arm or a leg in `bodies` (joints 0…1 across the photo and down it) is its
    /// own person's, wherever it lies.
    func map(_ values: [Double], over size: CGSize, width: Int, height: Int, bodies: [BodyPose] = []) throws -> MaskPlane? {
        guard values.count == faces.count, values.contains(where: { $0 < 0.999 }), size.width >= 1, size.height >= 1 else { return nil }
        guard faces.count > 1 else {
            var plane = MaskPlane(width: width, height: height)
            plane.data = [UInt8](repeating: UInt8((min(1, max(0, values[0])) * 255).rounded()), count: width * height)
            return plane
        }
        let least = max(1, faces.map(\.width).min() ?? 1)
        // Small, as it is all soft: ten cells to the smallest face at the least.
        let cell = max(1, min(max(size.width, size.height) / 480, least / 10))
        let columns = max(1, Int((size.width / cell).rounded(.up))), rows = max(1, Int((size.height / cell).rounded(.up)))
        let places = faces.map { FacePlace(box: $0) }, levels = values.map { UInt8((min(1, max(0, $0)) * 255).rounded()) }
        let limbs = limbOwners(of: bodies, size: size, cell: cell, columns: columns, rows: rows)
        var plane = MaskPlane(width: columns, height: rows)
        for y in 0..<rows { for x in 0..<columns {
            let at = (x: (Float(x) + 0.5) * Float(cell), y: (Float(y) + 0.5) * Float(cell)), limb = limbs.map { Int($0[y * columns + x]) } ?? -1
            plane.data[y * columns + x] = levels[limb >= 0 ? limb : FacePlace.owner(at.x, at.y, of: places)]
        } }
        return try FaceMasks.plane(of: plane.blurred(sigma: Double(least / cell) * 0.06).image(width: columns, height: rows), width: width, height: height)
    }

    /// Whose arm or leg each cell is on, as the face's place in `faces`; -1 where there is none, or a face. Nil without a body
    /// that is one of the faces'.
    private func limbOwners(of bodies: [BodyPose], size: CGSize, cell: CGFloat, columns: Int, rows: Int) -> [Int16]? {
        var owners = [Int16](repeating: -1, count: columns * rows), nearest = [Float](repeating: .infinity, count: columns * rows), found = false
        for body in bodies {
            let joints = body.joints.mapValues { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
            guard let face = PortraitPeople.face(ofBody: joints, in: faces) else { continue }
            // Half a limb's thickness and a little over, for a person with this face.
            let reach = faces[face].width * 0.7
            func lay(_ a: CGPoint, _ b: CGPoint) {
                found = true
                let along = CGVector(dx: b.x - a.x, dy: b.y - a.y), length = max(1, along.dx * along.dx + along.dy * along.dy)
                let x0 = max(0, Int((min(a.x, b.x) - reach) / cell)), x1 = min(columns - 1, Int((max(a.x, b.x) + reach) / cell))
                let y0 = max(0, Int((min(a.y, b.y) - reach) / cell)), y1 = min(rows - 1, Int((max(a.y, b.y) + reach) / cell))
                guard x0 <= x1, y0 <= y1 else { return }
                for y in y0...y1 { for x in x0...x1 {
                    let p = CGPoint(x: (CGFloat(x) + 0.5) * cell, y: (CGFloat(y) + 0.5) * cell)
                    let t = min(1, max(0, ((p.x - a.x) * along.dx + (p.y - a.y) * along.dy) / length))
                    let distance = Float(hypot(p.x - a.x - along.dx * t, p.y - a.y - along.dy * t) / reach), i = y * columns + x
                    if distance < 1, distance < nearest[i] { nearest[i] = distance; owners[i] = Int16(face) }
                } }
            }
            for (from, to) in [(BodyJoint.leftShoulder, BodyJoint.leftElbow), (.rightShoulder, .rightElbow), (.leftElbow, .leftWrist), (.rightElbow, .rightWrist),
                               (.leftHip, .leftKnee), (.rightHip, .rightKnee), (.leftKnee, .leftAnkle), (.rightKnee, .rightAnkle)] {
                guard let a = joints[from], var b = joints[to] else { continue }
                // A hand goes on past its wrist.
                if to == .leftWrist || to == .rightWrist { b = CGPoint(x: b.x + (b.x - a.x) * 0.5, y: b.y + (b.y - a.y) * 0.5) }
                lay(a, b)
            }
        }
        guard found else { return nil }
        // A face is its own, whoever's arm is round it.
        for face in faces {
            let on = face.insetBy(dx: -face.width * 0.1, dy: -face.height * 0.25)
            for y in max(0, Int(on.minY / cell))..<max(0, min(rows, Int(on.maxY / cell) + 1)) {
                for x in max(0, Int(on.minX / cell))..<max(0, min(columns, Int(on.maxX / cell) + 1)) { owners[y * columns + x] = -1 }
            }
        }
        return owners
    }
}

/// The faces found in each photo, and who the person at the panel has said they are: kept by the photo's layer for this run
/// of the app. The faces go with the photo's pixels; what was chosen for them carries over to the same faces found again.
@MainActor final class PortraitFaceBook {
    static let shared = PortraitFaceBook()
    private struct Entry { weak var image: CGImage?; var people: [PortraitPeople.Person] }
    private var entries: [UUID: Entry] = [:]

    func remember(faces: [CGRect], in image: CGImage, layer: UUID) {
        let boxes = faces.sorted { $0.midX < $1.midX }, kinds = PortraitPeople(faces: entries[layer]?.people ?? []).kinds(of: boxes)
        entries[layer] = Entry(image: image, people: zip(boxes, kinds).map { .init(box: $0, kind: $1) })
    }

    /// The people in the photo on `layer`, from left to right; nil until its faces have been looked for.
    func people(in image: CGImage?, layer: UUID) -> [PortraitPeople.Person]? {
        guard let image, let entry = entries[layer], entry.image === image else { return nil }
        return entry.people
    }

    func choose(_ kind: PersonKind?, for face: Int, layer: UUID) {
        guard entries[layer]?.people.indices.contains(face) == true else { return }
        entries[layer]?.people[face].kind = kind
    }
}
