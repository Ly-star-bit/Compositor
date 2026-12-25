import CoreGraphics
import CoreImage
import Vision

/// The people in a picture told apart: who there is, from left to right, and whose each place in it is, so a mask of all of
/// them can be kept to one.
///
/// Vision masks at most four people at once, and in a larger group joins some and leaves others out. So who there is goes by
/// the faces and the bodies, which are found for any number, a back turned to the camera among them, and whoever has no mask
/// of their own is looked at again close up.
nonisolated struct PeopleInPicture: Sendable {
    struct Person: Sendable {
        /// A square round the head, in the picture's pixels. It may go on past the picture's edges.
        var head: CGRect
        /// A place well on them, in the picture's pixels: what a mask kept to them remembers them by.
        var point: CGPoint
        /// Their head, small, to choose them by.
        var portrait: CGImage?
    }
    let people: [Person]
    /// Whose each place is, as their number in `people`, rows top-down; with `unclaimed` added where no one's own mask is and
    /// it's only the nearest's.
    let owners: [UInt8]
    let width: Int, height: Int
    /// The picture's size, which the people's places are in.
    let size: CGSize

    static let unclaimed: UInt8 = 0x80
    static let nobody = PeopleInPicture(people: [], owners: [], width: 0, height: 0, size: .zero)

    /// Who is at `point`, in the picture's pixels; nil where nobody is.
    func person(at point: CGPoint) -> Int? {
        guard width > 0, point.x >= 0, point.y >= 0, point.x < size.width, point.y < size.height else { return nil }
        let x = min(width - 1, Int(point.x / size.width * CGFloat(width))), y = min(height - 1, Int(point.y / size.height * CGFloat(height)))
        let owner = Int(owners[y * width + x])
        return people.indices.contains(owner) ? owner : nil
    }
    /// Whose `point` counts as, also where it's only the nearest's; nil past the picture.
    func nearest(to point: CGPoint) -> Int? {
        guard width > 0, point.x >= 0, point.y >= 0, point.x < size.width, point.y < size.height else { return nil }
        let x = min(width - 1, Int(point.x / size.width * CGFloat(width))), y = min(height - 1, Int(point.y / size.height * CGFloat(height)))
        let owner = Int(owners[y * width + x] & ~Self.unclaimed)
        return people.indices.contains(owner) ? owner : nil
    }

    /// White wherever a place is `person`'s, softened by a pixel at its edges, where it and the others' add up to white.
    func share(of person: Int) -> MaskPlane {
        var plane = MaskPlane(width: width, height: height)
        let owner = UInt8(person)
        owners.withUnsafeBufferPointer { owners in
            plane.data.withUnsafeMutableBufferPointer { into in
                for i in 0..<into.count where owners[i] & ~Self.unclaimed == owner { into[i] = 255 }
            }
        }
        return plane.blurred(sigma: 0.8)
    }

    /// `everyone`, an outline of all the people in `image`, with `person`'s own mask where it passes them over or nearly, as it
    /// does someone small whom only the closer looks here have found.
    func outline(of person: Int, in everyone: CGImage, _ image: CGImage) throws -> CGImage {
        let there = try FaceMasks.plane(of: everyone, width: width, height: height), owner = UInt8(person)
        var own = MaskPlane(width: width, height: height), count = 0, known = 0, left = width, right = 0, top = height, bottom = 0
        for y in 0..<height { for x in 0..<width where owners[y * width + x] == owner {
            own.data[y * width + x] = 255
            count += 1
            if there.data[y * width + x] > 127 { known += 1 }
            left = min(left, x); right = max(right, x + 1); top = min(top, y); bottom = y + 1
        } }
        guard known * 2 < count else { return everyone }
        // Its edge is as coarse as the grid it was found on, and is worked out from the picture's colors as everyone's is.
        let room = CGFloat(max(width, height)) / CGFloat(Self.gridSide) * 6, scale = CGFloat(image.width) / CGFloat(width)
        let area = CGRect(x: left, y: top, width: right - left, height: bottom - top).insetBy(dx: -room, dy: -room)
            .applying(CGAffineTransform(scaleX: scale, y: CGFloat(image.height) / CGFloat(height))).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let smooth = try own.blurred(sigma: Double(room) / 6).image(width: image.width, height: image.height)
        guard let piece = image.cropping(to: area), let mask = smooth.cropping(to: area) else { throw ExportError.render }
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: true)
        BrushRaster.draw(everyone, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: true, context: context)
        context.setBlendMode(.lighten)
        BrushRaster.draw(try CameraRawMaskCutout.refined(mask, in: piece), in: area, mask: true, context: context)
        guard let made = context.makeImage() else { throw ExportError.render }
        return made
    }
}

// MARK: Who there is

nonisolated extension PeopleInPicture {
    /// The people in `image`. Their borders are found on a copy no larger than the one their parts are made from.
    static func find(in image: CGImage) throws -> PeopleInPicture {
        let (first, more) = try FaceDetection.everyone(in: image)
        let size = FaceMasks.workingSize(image, side: gridSide), scale = CGAffineTransform(scaleX: size.factor, y: size.factor)
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height), copy = try part(whole, of: image)
        let grid = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        var bodies = Self.bodies(in: copy, at: grid)
        var heads = Self.heads(faces: (first + (try more.value())).map { $0.bounds.applying(scale) },
                               bodies: upperBodies(in: copy, grid: grid.size), posed: bodies.map(\.face))
        var claims = Self.claims(of: try masks(in: copy, width: size.width, height: size.height), heads: &heads)
        try lookCloser(&claims, &bodies, at: heads, in: image, factor: size.factor, grid: grid)
        return try apart(heads, claims: claims, bodies: bodies, in: image)
    }

    /// The longest side of the grid that who there is and whose each place is are worked out on, before the borders.
    static let gridSide = 640
    /// Of a crowd only these many are told apart, the largest; the rest count as whoever is nearest.
    static let limit = 24

    /// `part` of `image`, no larger than Vision has any use for.
    private static func part(_ part: CGRect, of image: CGImage) throws -> CGImage {
        guard let piece = image.cropping(to: part) else { throw ExportError.render }
        let size = FaceMasks.workingSize(piece, side: gridSide * 2)
        guard size.factor < 1 else { return piece }
        let context = try BrushRaster.context(width: size.width, height: size.height, mask: false)
        context.interpolationQuality = .high
        BrushRaster.draw(piece, in: CGRect(x: 0, y: 0, width: size.width, height: size.height), mask: false, context: context)
        guard let made = context.makeImage() else { throw ExportError.render }
        return made
    }

    /// A head, by the face's box from the brows to the chin, on the grid, or where that would be on one turned away.
    struct Head: Sendable {
        var face: CGRect
        var place: FacePlace { FacePlace(box: face) }
        /// Hair and all.
        var square: CGRect {
            let side = face.width * 1.7
            return CGRect(x: face.midX - side / 2, y: face.midY - face.height * 0.12 - side / 2, width: side, height: side)
        }
        /// Whether it takes in `place`, from above the hair to the chin; and whether that is in the middle of the face.
        func contains(_ place: CGPoint) -> Bool {
            let aside = (place.x - face.midX) / face.width, down = (place.y - face.midY) / face.height
            return hypot(aside / 0.8, down < 0 ? down / 1.25 : down / 0.55) < 1
        }
        func isMiddle(_ place: CGPoint) -> Bool { face.insetBy(dx: face.width * 0.3, dy: face.height * 0.3).contains(place) }
        /// Whether `other`, found another way, is the same one.
        func isAlso(_ other: Head) -> Bool {
            hypot(face.midX - other.face.midX, face.midY - other.face.midY) < max(face.width, other.face.width) * 0.8
        }
    }
    /// Someone's joints, on the grid.
    struct Body: Sendable {
        /// The face's box by the eyes, ears and nose.
        var face: CGRect
        /// Upper arms and forearms, these on past the wrist over the hand; `seen` where it's sure they are in plain view.
        var arms: [(from: CGPoint, to: CGPoint, seen: Bool)] = []
    }

    /// Every face; a head on each of the `uppers`, the upper bodies, that has none of them, at the `posed` one there if any; and
    /// those posed that are on no upper body, of people half hidden.
    static func heads(faces: [CGRect], bodies uppers: [CGRect], posed: [CGRect]) -> [Head] {
        /// Whether `face` sits in the middle of a body's upper half and is of a size to go with it.
        func fits(_ face: CGRect, _ body: CGRect) -> Bool {
            abs(face.midX - body.midX) < body.width * 0.45 && face.midY > body.minY && face.midY < body.minY + body.height * 0.65
                && (1...6).contains(body.width / max(1, face.width))
        }
        var pairs: [(off: CGFloat, face: Int, body: Int)] = []
        for (b, body) in uppers.enumerated() {
            for (f, face) in faces.enumerated() where fits(face, body) { pairs.append((abs(face.midX - body.midX) / body.width, f, b)) }
        }
        var known = Set<Int>(), taken = Set<Int>()
        for pair in pairs.sorted(by: { $0.off < $1.off }) where !known.contains(pair.body) && !taken.contains(pair.face) {
            known.insert(pair.body)
            taken.insert(pair.face)
        }
        var heads = faces.map { Head(face: $0) }
        func add(_ head: Head) { if !heads.contains(where: { $0.isAlso(head) }) { heads.append(head) } }
        for (index, body) in uppers.enumerated() where !known.contains(index) {
            let there = posed.filter { fits($0, body) }.min { abs($0.midX - body.midX) < abs($1.midX - body.midX) }
            add(there.map { Head(face: $0) } ?? head(on: body))
        }
        for face in posed where !uppers.contains(where: { $0.contains(CGPoint(x: face.midX, y: face.midY)) }) { add(Head(face: face)) }
        return Array(heads.sorted { $0.face.width > $1.face.width }.prefix(limit))
    }

    /// Where the head is on an upper body seen from any side; `middle`: over which column, if not its own.
    private static func head(on body: CGRect, middle: CGFloat? = nil) -> Head {
        let width = min(body.width * 0.65, body.height * 0.48)
        return Head(face: CGRect(x: (middle ?? body.midX) - width * 0.32, y: body.minY + width * 0.25, width: width * 0.64, height: width * 0.64))
    }

    /// The upper bodies in `image`, on a grid of that size.
    private static func upperBodies(in image: CGImage, grid: CGSize) -> [CGRect] {
        let request = VNDetectHumanRectanglesRequest()
        request.upperBodyOnly = true
        guard (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil else { return [] }
        return (request.results ?? []).map {
            let box = $0.boundingBox
            return CGRect(x: box.minX * grid.width, y: (1 - box.maxY) * grid.height, width: box.width * grid.width, height: box.height * grid.height)
        }
    }

    /// The bodies in `image`, which lies at `place` on the grid, whose head can be told.
    private static func bodies(in image: CGImage, at place: CGRect) -> [Body] {
        typealias Joint = VNHumanBodyPoseObservation.JointName
        let request = VNDetectHumanBodyPoseRequest()
        guard (try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { body in
            guard let points = try? body.recognizedPoints(.all) else { return nil }
            func find(_ joint: Joint, _ confidence: Float = 0.3) -> CGPoint? {
                guard let point = points[joint], point.confidence >= confidence else { return nil }
                return CGPoint(x: place.minX + point.location.x * place.width, y: place.minY + (1 - point.location.y) * place.height)
            }
            let head = [.nose, .leftEye, .rightEye, .leftEar, .rightEar].compactMap { find($0) }
            guard head.count >= 2, let neck = find(.neck) ?? find(.leftShoulder) ?? find(.rightShoulder) else { return nil }
            let xs = head.map(\.x), x = xs.reduce(0, +) / CGFloat(head.count), y = head.map(\.y).reduce(0, +) / CGFloat(head.count)
            // From the front as wide as from ear to ear, from the side three quarters of the way to the neck.
            let width = max(2, xs.max()! - xs.min()!, hypot(neck.x - x, neck.y - y) * 0.75)
            var found = Body(face: CGRect(x: x - width / 2, y: y - width * 0.35, width: width, height: width))
            for (shoulder, elbow, wrist) in [(Joint.leftShoulder, Joint.leftElbow, Joint.leftWrist), (.rightShoulder, .rightElbow, .rightWrist)] {
                /// On past the wrist over the hand.
                func add(from start: CGPoint, toHand hand: CGPoint, by more: CGFloat, seen: Bool) {
                    found.arms.append((start, CGPoint(x: hand.x + (hand.x - start.x) * more, y: hand.y + (hand.y - start.y) * more), seen))
                }
                if let bend = find(elbow) {
                    if let top = find(shoulder) { found.arms.append((top, bend, find(shoulder, 0.5) != nil && find(elbow, 0.5) != nil)) }
                    if let hand = find(wrist) { add(from: bend, toHand: hand, by: 0.4, seen: find(elbow, 0.5) != nil && find(wrist, 0.5) != nil) }
                } else if find(elbow, 0.2) == nil, let top = find(shoulder, 0.4), let hand = find(wrist, 0.4),
                          hypot(hand.x - top.x, hand.y - top.y) > width * 2 {
                    // Stretched out, with no bend to be seen.
                    add(from: top, toHand: hand, by: 0.2, seen: true)
                }
            }
            return found
        }
    }
}

// MARK: Whose each place is

nonisolated extension PeopleInPicture {
    /// A mask that is one person's, or of several Vision took for one, by their numbers among the heads.
    struct Claim: Sendable {
        var members: [Int]
        var mask: MaskPlane
        /// Where on the grid it lies.
        var x0 = 0, y0 = 0
        /// Only what of it is below `row` on the grid.
        func below(_ row: Int) -> Claim {
            let top = min(mask.height, max(0, row - y0))
            var rest = MaskPlane(width: mask.width, height: mask.height - top)
            rest.data = Array(mask.data[(top * mask.width)...])
            return Claim(members: members, mask: rest, x0: x0, y0: y0 + top)
        }
    }

    /// Up to four people in `image`, each in a mask of `width` × `height`; none where Vision can't tell.
    private static func masks(in image: CGImage, width: Int, height: Int) throws -> [MaskPlane] {
        let request = VNGeneratePersonInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        guard (try? handler.perform([request])) != nil, let found = request.results?.first else { return [] }
        return try found.allInstances.map { person in
            let mask = CIImage(cvPixelBuffer: try found.generateScaledMaskForImage(forInstances: [person], from: handler))
            let scale = CGAffineTransform(scaleX: CGFloat(width) / mask.extent.width, y: CGFloat(height) / mask.extent.height)
            return try FaceMasks.plane(of: PixelAdjust.render(mask.clampedToExtent().transformed(by: scale), width: width, height: height, isMask: true),
                                       width: width, height: height)
        }
    }

    /// `masks` of the whole picture with the heads each one has. One without any is that of the head without a mask it has a
    /// little of, or else of someone whose head no one saw, and gives `heads` one more; unless nobody has a head at all, when it's the
    /// hands of people outside the picture.
    static func claims(of masks: [MaskPlane], heads: inout [Head]) -> [Claim] {
        var claims = belonging(masks, to: heads)
        guard !heads.isEmpty else { return [] }
        let areas = masks.map { $0.data.reduce(0) { $0 + ($1 >= 128 ? 1 : 0) } }
        for index in masks.indices where claims[index].members.isEmpty {
            let mask = masks[index]
            // A hundredth of the picture and a tenth of the largest, or it's a stray patch.
            guard areas[index] * 100 > mask.data.count, areas[index] * 10 > areas.max() ?? 0, let top = head(atTopOf: mask) else { continue }
            let bare = heads.indices.filter { person in !claims.contains { $0.members == [person] } }
            /// How far the mask's top is under a head, in its widths, where it can be that one's.
            func below(_ person: Int) -> CGFloat? {
                let face = heads[person].face, down = (top.face.minY - face.midY) / face.width, aside = abs(top.face.midX - face.midX) / face.width
                return aside < 1.2 && down > 0 && down < 2.5 ? down + aside : nil
            }
            if let person = bare.max(by: { cover(of: heads[$0], by: mask) < cover(of: heads[$1], by: mask) }), cover(of: heads[person], by: mask) > 0.15 {
                claims[index].members = [person]
            } else if let person = bare.filter({ below($0) != nil }).min(by: { below($0)! < below($1)! }) {
                claims[index].members = [person]
            } else if !heads.contains(where: { $0.isAlso(top) }) {
                claims[index].members = [heads.count]
                heads.append(top)
            }
        }
        return claims.filter { !$0.members.isEmpty }
    }

    /// `masks` with their top left at `x0`, `y0`, each with the heads it covers more of than any other does.
    private static func belonging(_ masks: [MaskPlane], to heads: [Head], x0: Int = 0, y0: Int = 0) -> [Claim] {
        var claims = masks.map { Claim(members: [], mask: $0, x0: x0, y0: y0) }
        for (index, head) in heads.enumerated() {
            let covers = masks.map { cover(of: head, by: $0, x0: x0, y0: y0) }
            if let most = covers.indices.max(by: { covers[$0] < covers[$1] }), covers[most] > 0.5 { claims[most].members.append(index) }
        }
        return claims
    }

    /// How much of the middle of `head` is under `mask`, 0…1.
    private static func cover(of head: Head, by mask: MaskPlane, x0: Int = 0, y0: Int = 0) -> Double {
        let spot = head.face.insetBy(dx: head.face.width * 0.25, dy: head.face.height * 0.25).offsetBy(dx: -CGFloat(x0), dy: -CGFloat(y0)).integral
            .intersection(CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        guard !spot.isNull, spot.width >= 1, spot.height >= 1 else { return 0 }
        var sum = 0
        for y in Int(spot.minY)..<Int(spot.maxY) { for x in Int(spot.minX)..<Int(spot.maxX) { sum += Int(mask.data[y * mask.width + x]) } }
        return Double(sum) / 255 / Double(spot.width * spot.height)
    }

    /// The head of someone seen only by their mask: at the top of it.
    private static func head(atTopOf mask: MaskPlane) -> Head? {
        var left = mask.width, right = 0, top = mask.height, bottom = 0
        for y in 0..<mask.height { for x in 0..<mask.width where mask.data[y * mask.width + x] >= 128 {
            left = min(left, x); right = max(right, x + 1); top = min(top, y); bottom = y + 1
        } }
        guard right > left else { return nil }
        let box = CGRect(x: left, y: top, width: right - left, height: bottom - top), reach = Int(head(on: box).face.maxY)
        var sum = 0, count = 0
        for y in top..<min(bottom, max(top + 1, reach)) { for x in left..<right where mask.data[y * mask.width + x] >= 128 { sum += x; count += 1 } }
        return head(on: box, middle: CGFloat(sum) / CGFloat(max(1, count)))
    }

    /// Looks again, close up in `image`, at everyone in turn: a mask of a part has finer borders than one of the whole, and whoever
    /// had none of their own may get one there, if need be closer still. Their arms are found better there too.
    private static func lookCloser(_ claims: inout [Claim], _ bodies: inout [Body], at heads: [Head], in image: CGImage,
                                   factor: CGFloat, grid: CGRect) throws {
        guard heads.count > 1 else { return }
        for (index, head) in heads.enumerated() {
            let face = head.face, width = face.width
            /// So many widths of the face to either side of it and down from above it; of what is found, what is below `row` counts.
            func look(aside: CGFloat, down: CGFloat, below row: CGFloat = 0) throws -> (claims: [Claim], bodies: [Body], end: CGFloat) {
                let part = CGRect(x: face.midX - width * aside, y: face.midY - width * 2, width: width * aside * 2, height: width * down)
                    .integral.intersection(grid)
                let there = part.applying(CGAffineTransform(scaleX: 1 / factor, y: 1 / factor)).integral
                guard part.width >= 8, part.height >= 8, there.width >= 32, there.height >= 32, part.maxY > row else { return ([], [], part.maxY) }
                return try autoreleasepool {
                    let piece = try Self.part(there, of: image)
                    let found = belonging(try masks(in: piece, width: Int(part.width), height: Int(part.height)), to: heads,
                                          x0: Int(part.minX), y0: Int(part.minY))
                    let own = Self.bodies(in: piece, at: part).filter { head.isAlso(Head(face: $0.face)) }
                    return (found.filter { !$0.members.isEmpty }.map { $0.below(Int(row)) }, own, part.maxY)
                }
            }
            let near = try look(aside: 3.2, down: 7.7)
            claims += near.claims
            bodies += near.bodies
            // The legs, which the first look leaves off so as to be close enough for the head and the hands.
            if near.end < grid.maxY - width { claims += try look(aside: 3.2, down: 12, below: near.end).claims }
            if !claims.contains(where: { $0.members == [index] }) { claims += try look(aside: 1.6, down: 6).claims }
        }
    }

    /// In a grid while it's worked out: still to be found out, and too far from anyone's mask for that.
    private static let open: UInt8 = 0xff, far: UInt8 = 0xfe

    /// The `heads` and all that is theirs apart in `image`. A place one mask alone is sure of is that person's. The rest goes to
    /// whom it goes on from with the least change of color, as a sleeve does across someone else's chest; and what is far from
    /// everyone's mask, to whoever is nearest by where they stand.
    static func apart(_ heads: [Head], claims: [Claim], bodies: [Body] = [], in image: CGImage) throws -> PeopleInPicture {
        // From left to right, as they are listed.
        let size = FaceMasks.workingSize(image, side: gridSide), width = size.width, height = size.height
        let page = CGRect(x: 0, y: 0, width: width, height: height)
        let order = heads.indices.filter { page.intersects(heads[$0].face) }.sorted { heads[$0].face.midX < heads[$1].face.midX }
        let numbers = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let heads = order.map { heads[$0] }, places = heads.map(\.place)
        guard !heads.isEmpty else { return nobody }

        // How sure each one's own masks are of a place, all that reach there taken together.
        var sums = [[UInt16]](repeating: [UInt16](repeating: 0, count: width * height), count: heads.count)
        var looks = [[UInt8]](repeating: [UInt8](repeating: 0, count: width * height), count: heads.count)
        // And of those that have several people in one: whose a place near one of their heads is, and all of the mask.
        var joint = [UInt8](repeating: open, count: width * height), together = [Bool](repeating: false, count: width * height)
        for claim in claims {
            let members = claim.members.compactMap { numbers[$0] }, standing = members.map { places[$0] }
            guard !members.isEmpty else { continue }
            for y in 0..<claim.mask.height { for x in 0..<claim.mask.width {
                let share = claim.mask.data[y * claim.mask.width + x], i = (claim.y0 + y) * width + claim.x0 + x
                if members.count == 1 { sums[members[0]][i] += UInt16(share); looks[members[0]][i] += 1 }
                else if share >= 128 {
                    together[i] = true
                    let who = members[FacePlace.owner(Float(claim.x0 + x), Float(claim.y0 + y), of: standing)], face = heads[who].face
                    let aside = (CGFloat(claim.x0 + x) - face.midX) / face.width, down = (CGFloat(claim.y0 + y) - face.midY) / face.height
                    if hypot(aside, down) < 2.2 { joint[i] = UInt8(who) }
                }
            } }
        }
        let shares = zip(sums, looks).map { zip($0, $1).map { UInt8($0 / UInt16(max(1, $1))) } }
        var owners = [UInt8](repeating: open, count: width * height), masked = [Bool](repeating: false, count: width * height), placed = masked
        var surest = [UInt8](repeating: 0, count: width * height)
        for i in owners.indices {
            var most = 0, next = 0, who = 0
            for person in shares.indices {
                let share = Int(shares[person][i])
                if share > most { next = most; most = share; who = person } else if share > next { next = share }
            }
            masked[i] = most >= 128 || together[i]
            surest[i] = UInt8(most)
            // Two masks about as sure of it leave it open, and so does one that is half sure of what another has for two people's.
            if most >= (together[i] ? 192 : 128) {
                if most - next >= 24 { owners[i] = UInt8(who) }
            } else if joint[i] != open {
                owners[i] = joint[i]
                placed[i] = true
            }
        }
        dropPatches(of: heads, &owners, width: width, height: height)
        loosen(&owners, where: placed, width: width, height: height, by: Int((heads.map(\.face.width).min() ?? 0) * 0.4))
        for body in bodies { hold(body, of: heads, shares: shares, &owners, &masked, width: width, height: height) }
        // The middle of a face is its own, whoever's mask is on it. So is all of a head that is over no other one, where its mask is
        // about as sure of it as any; and what else someone's mask has of it is open: a bald crown, or their coat behind it.
        for (index, head) in heads.enumerated() {
            let spot = head.face.insetBy(dx: -head.face.width * 0.3, dy: -head.face.height * 0.8).integral.intersection(page)
            guard !spot.isNull else { continue }
            for y in Int(spot.minY)..<Int(spot.maxY) { for x in Int(spot.minX)..<Int(spot.maxX) {
                let i = y * width + x, place = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                if !head.isMiddle(place) {
                    guard head.contains(place), !heads.indices.contains(where: { $0 != index && heads[$0].contains(place) }) else { continue }
                    guard shares[index][i] >= 128, Int(shares[index][i]) + 64 > Int(surest[i]) else {
                        if owners[i] < far { owners[i] = open }
                        continue
                    }
                }
                owners[i] = UInt8(index)
                masked[i] = true
            } }
        }
        keepNear(&owners, masked: masked, width: width, height: height, reach: heads.map(\.face.width).max() ?? 0)
        let small = try FaceMasks.workingPixels(image, width: width, height: height)
        small.withUnsafeBufferPointer { grow(&owners, over: $0.baseAddress!, width: width, height: height) }
        for i in owners.indices where owners[i] >= far { owners[i] = UInt8(FacePlace.owner(Float(i % width), Float(i / width), of: places)) }
        return try sharpened(heads, owners: owners, masked: masked, width: width, height: height, factor: size.factor, in: image)
    }

    /// Opens up every patch of someone's that lies apart from the rest of them and is too small for a hand: a mask had spilled there.
    private static func dropPatches(of heads: [Head], _ owners: inout [UInt8], width: Int, height: Int) {
        var seen = [Bool](repeating: false, count: width * height), patch: [Int] = []
        for start in owners.indices where owners[start] < far && !seen[start] {
            let owner = owners[start]
            patch = [start]
            seen[start] = true
            var next = 0
            while next < patch.count {
                let i = patch[next], x = i % width
                next += 1
                for near in [x > 0 ? i - 1 : i, x < width - 1 ? i + 1 : i, i - width, i + width]
                where owners.indices.contains(near) && !seen[near] && owners[near] == owner {
                    seen[near] = true
                    patch.append(near)
                }
            }
            let face = heads[Int(owner)].face
            if CGFloat(patch.count) < face.width * face.height * 0.25 { for i in patch { owners[i] = open } }
        }
    }

    /// Opens up the places told by where people stand alone (`there`) within `reach` of another's: their true border is near.
    private static func loosen(_ owners: inout [UInt8], where there: [Bool], width: Int, height: Int, by reach: Int) {
        var borders = MaskPlane(width: width, height: height)
        for y in 0..<height { for x in 0..<width {
            let i = y * width + x
            for next in [x < width - 1 ? i + 1 : i, y < height - 1 ? i + width : i]
            where owners[i] != owners[next] && max(owners[i], owners[next]) < far { borders.data[i] = 255 }
        } }
        let wide = borders.grown(by: reach)
        for i in owners.indices where there[i] && wide.data[i] > 0 { owners[i] = open }
    }

    /// Where `body`'s arms lie across someone else, or where their masks are as sure as each other: open along the arm for its own
    /// sleeve and hand to be found, and held by it down the middle where it's in plain view or its own mask is there too.
    private static func hold(_ body: Body, of heads: [Head], shares: [[UInt8]], _ owners: inout [UInt8], _ masked: inout [Bool],
                             width: Int, height: Int) {
        func off(_ head: Head) -> CGFloat { hypot(head.face.midX - body.face.midX, head.face.midY - body.face.midY) }
        guard let person = heads.indices.filter({ heads[$0].isAlso(Head(face: body.face)) }).min(by: { off(heads[$0]) < off(heads[$1]) }) else { return }
        let unit = heads[person].face.width
        for arm in body.arms {
            let reach = unit * 0.5, along = CGVector(dx: arm.to.x - arm.from.x, dy: arm.to.y - arm.from.y)
            let length = max(1, along.dx * along.dx + along.dy * along.dy)
            let x0 = max(0, Int(min(arm.from.x, arm.to.x) - reach)), x1 = min(width - 1, Int(max(arm.from.x, arm.to.x) + reach))
            let y0 = max(0, Int(min(arm.from.y, arm.to.y) - reach)), y1 = min(height - 1, Int(max(arm.from.y, arm.to.y) + reach))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 { for x in x0...x1 {
                let p = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5), i = y * width + x
                let t = min(1, max(0, ((p.x - arm.from.x) * along.dx + (p.y - arm.from.y) * along.dy) / length))
                let off = hypot(p.x - arm.from.x - along.dx * t, p.y - arm.from.y - along.dy * t)
                guard off < reach, owners[i] != UInt8(person), !heads.contains(where: { $0.face.contains(p) }) else { continue }
                if off < unit * 0.12, arm.seen || shares[person][i] >= 96 {
                    owners[i] = UInt8(person)
                    masked[i] = true
                } else if owners[i] < far {
                    owners[i] = open
                }
            } }
        }
    }

    /// Leaves open only what lies within half a face (`reach`) of a mask: a strand of hair, the end of a sleeve.
    private static func keepNear(_ owners: inout [UInt8], masked: [Bool], width: Int, height: Int, reach: CGFloat) {
        var there = MaskPlane(width: width, height: height)
        for i in masked.indices where masked[i] { there.data[i] = 255 }
        let near = there.grown(by: max(1, Int(reach / 2)))
        for i in owners.indices where owners[i] == open && near.data[i] == 0 { owners[i] = far }
    }

    /// Gives every open place to whom it is reached from with the least change of color along the way, over `pixels`, four bytes each.
    private static func grow(_ owners: inout [UInt8], over pixels: UnsafePointer<UInt8>, width: Int, height: Int) {
        // What a way costs is a whole number, its steps no more than 255 each, so the places wait in as many lists.
        var costs = [Int32](repeating: .max, count: width * height), waiting = [[Int32]](repeating: [], count: 256), left = 0
        owners.withUnsafeMutableBufferPointer { owners in costs.withUnsafeMutableBufferPointer { costs in
            func spread(_ i: Int, _ cost: Int32) {
                let x = i % width, y = i / width, from = pixels + i * 4, owner = owners[i]
                func step(_ next: Int) {
                    // Reached at a lower cost already, or not open at all, at none.
                    guard cost + 1 < costs[next] else { return }
                    let to = pixels + next * 4
                    let off = max(abs(Int32(from[0]) - Int32(to[0])), abs(Int32(from[1]) - Int32(to[1])), abs(Int32(from[2]) - Int32(to[2])))
                    let now = cost + min(255, 1 + max(0, off - 2) * 4)
                    guard now < costs[next] else { return }
                    costs[next] = now
                    owners[next] = owner
                    waiting[Int(now) & 255].append(Int32(next))
                    left += 1
                }
                if x > 0 { step(i - 1) }
                if x < width - 1 { step(i + 1) }
                if y > 0 { step(i - width) }
                if y < height - 1 { step(i + width) }
            }
            for i in 0..<owners.count where owners[i] != open { costs[i] = 0 }
            for i in 0..<owners.count where owners[i] < far && costs[i] == 0 { spread(i, 0) }
            var cost: Int32 = 1
            while left > 0 {
                let list = waiting[Int(cost) & 255]
                waiting[Int(cost) & 255] = []
                left -= list.count
                for i in list where costs[Int(i)] == cost { spread(Int(i), cost) }
                cost += 1
            }
        } }
    }

    /// Everyone on the copy their parts are made from, `owners` of the grid brought to its size, with the borders between them on
    /// the picture's own edges.
    private static func sharpened(_ heads: [Head], owners grid: [UInt8], masked: [Bool], width: Int, height: Int, factor: CGFloat,
                                  in image: CGImage) throws -> PeopleInPicture {
        let size = FaceMasks.workingSize(image, side: PeopleParts.workSide), wide = size.width, high = size.height
        let columns = (0..<wide).map { min(width - 1, $0 * width / wide) }, cell = max(1, (wide + width - 1) / width)
        var owners = [UInt8](repeating: 0, count: wide * high), borders = MaskPlane(width: wide, height: high)
        for y in 0..<high {
            let row = min(height - 1, y * height / high) * width
            for x in 0..<wide { owners[y * wide + x] = grid[row + columns[x]] }
        }
        for y in 0..<high { for x in 0..<wide {
            let i = y * wide + x
            if x < wide - 1 && owners[i] != owners[i + 1] || y < high - 1 && owners[i] != owners[i + wide] { borders.data[i] = 255 }
        } }
        if cell > 1 {
            let around = borders.grown(by: cell + 1)
            for i in owners.indices where around.data[i] > 0 { owners[i] = open }
            let pixels = try FaceMasks.workingPixels(image, width: wide, height: high)
            pixels.withUnsafeBufferPointer { grow(&owners, over: $0.baseAddress!, width: wide, height: high) }
        }
        // The place of each that is nearest to their face's middle.
        let up = CGFloat(wide) / CGFloat(width), middles = heads.map { CGPoint(x: $0.face.midX * up, y: $0.face.midY * up) }
        var nearest = [(x: Int, y: Int, distance: CGFloat)](repeating: (0, 0, .infinity), count: heads.count)
        for y in 0..<high {
            let row = min(height - 1, y * height / high) * width
            for x in 0..<wide {
                let i = y * wide + x, owner = Int(min(owners[i], UInt8(heads.count - 1)))
                guard masked[row + columns[x]] else { owners[i] = UInt8(owner) | unclaimed; continue }
                let distance = hypot(CGFloat(x) - middles[owner].x, CGFloat(y) - middles[owner].y)
                if distance < nearest[owner].distance { nearest[owner] = (x, y, distance) }
            }
        }
        // Someone wholly behind another has no place at all, and isn't there to choose.
        let seen = heads.indices.filter { nearest[$0].distance < .infinity }
        if seen.count < heads.count {
            let places = seen.map { heads[$0].place.scaled(by: up) }
            for i in owners.indices {
                let owner = seen.firstIndex(of: Int(owners[i] & ~unclaimed)) ?? FacePlace.owner(Float(i % wide), Float(i / wide), of: places)
                owners[i] = UInt8(owner) | owners[i] & unclaimed
            }
        }
        let page = CGRect(x: 0, y: 0, width: image.width, height: image.height), out = CGFloat(image.width) / CGFloat(wide)
        let people = seen.map { person in
            let square = heads[person].square.applying(CGAffineTransform(scaleX: 1 / factor, y: 1 / factor)), part = square.integral.intersection(page)
            let point = CGPoint(x: (CGFloat(nearest[person].x) + 0.5) * out, y: (CGFloat(nearest[person].y) + 0.5) * out)
            return Person(head: square, point: point, portrait: part.isEmpty ? nil : image.cropping(to: part).flatMap { try? PixelAdjust.thumbnail(of: $0) })
        }
        return PeopleInPicture(people: people, owners: owners, width: wide, height: high, size: page.size)
    }
}
