import CoreGraphics
import Testing
@testable import Compositor

/// The closer look at whoever is small in a picture. The finder is drawn: what it says of the whole picture and of a part of it
/// is put in by hand, as Vision tells nothing of a drawing.
struct PeopleNearbyTests {
    static let width = 1200, height = 600
    static let picture: CGImage = {
        let context = try! BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }()
    static func face(_ x: Double, _ y: Double = 160, _ width: Double = 40) -> CGRect { CGRect(x: x - width / 2, y: y - width / 2, width: width, height: width) }
    /// A mask of the whole picture, `level` at each place.
    static func plane(_ level: (Int, Int) -> Int) -> MaskPlane {
        var plane = MaskPlane(width: width, height: height)
        for y in 0..<height { for x in 0..<width { plane.data[y * width + x] = UInt8(level(x, y)) } }
        return plane
    }
    /// What the finder says of a part: `level` all over it.
    static func all(_ part: CGImage, _ skin: UInt8, hair: UInt8 = 0) -> PeopleSegments {
        func plane(_ level: UInt8) -> MaskPlane {
            var plane = MaskPlane(width: part.width, height: part.height)
            plane.data = [UInt8](repeating: level, count: plane.data.count)
            return plane
        }
        return PeopleSegments(planes: [.skin: plane(skin), .hair: plane(hair)])
    }
    private func at(_ plane: MaskPlane?, _ x: Int, _ y: Int) -> Int { plane.map { Int($0.data[y * $0.width + x]) } ?? -1 }

    // MARK: Where to look

    @Test func neighborsShareALookAndNoLookIsTheWholeAgain() {
        let nearby = PeopleNearby(Self.picture)
        // Two side by side; one by themselves, cut off by the picture's edge.
        let parts = nearby.parts(round: [Self.face(1190), Self.face(300), Self.face(400)])
        #expect(parts.map(\.area) == [CGRect(x: 180, y: 104, width: 340, height: 280), CGRect(x: 1070, y: 104, width: 130, height: 280)])
        // A row of a dozen isn't one part, or they would be as small in it as they were; and every one of them is in some part whole.
        let row = (0..<12).map { Self.face(60 + Double($0) * 95) }, many = nearby.parts(round: row)
        #expect(many.count > 3 && many.allSatisfy { max($0.area.width, $0.area.height) <= 400 })
        #expect(row.allSatisfy { face in many.contains { $0.area.contains(face.insetBy(dx: -20, dy: -20)) } })
        #expect(nearby.body(under: Self.face(300), legs: true).area == CGRect(x: 180, y: 104, width: 240, height: 480), "down to the feet")
        #expect(nearby.parts(round: [Self.face(600, 300, 300)]).isEmpty)
    }

    // MARK: Whoever was missed

    /// What is found close up goes in without the border of the part it was found in, and what is there already stays.
    @Test func whoeverIsSeenOnlyCloseUpIsLaidOverWithoutABorder() throws {
        let seen = PeopleSegments(planes: [.skin: Self.plane { x, y in x > 900 && x < 960 && y > 130 && y < 190 ? 240 : 0 }, .hair: Self.plane { _, _ in 0 }])
        let faces = [Self.face(300), Self.face(930), Self.face(20)]
        #expect(faces.map { seen.sees($0, in: Self.picture) } == [false, true, false])
        let found = try seen.nearer(to: faces, in: Self.picture) { part in
            #expect(part.width < 400, "nobody asks about those who were seen")
            return Self.all(part, 250, hair: 200)
        }
        for face in faces { #expect(found.sees(face, in: Self.picture) && found.isFace(face, in: Self.picture)) }
        let skin = try #require(found.planes[.skin]), hair = try #require(found.planes[.hair])
        #expect(at(skin, 300, 160) == 250 && at(hair, 300, 160) == 200 && at(skin, 930, 160) == 240 && at(hair, 930, 160) == 0)
        #expect(at(skin, 0, 160) == 250, "no softer at the picture's own edge")
        #expect(at(skin, 600, 160) == 0 && at(skin, 300, 500) == 0)
        // The finder took all of the part for skin: that runs out by degrees, and nowhere in a step.
        for x in 1..<850 { #expect(abs(at(skin, x, 160) - at(skin, x - 1, 160)) < 25, "across at \(x)") }
        for y in 1..<Self.height { #expect(abs(at(skin, 300, y) - at(skin, 300, y - 1)) < 25, "down at \(y)") }
    }

    @Test func whatPassesForAFaceGetsNothingByACloserLook() throws {
        let nobody = PeopleSegments(planes: [.skin: Self.plane { _, _ in 6 }, .hair: Self.plane { _, _ in 0 }]), leaves = Self.face(300)
        let found = try nobody.nearer(to: [leaves], in: Self.picture) { Self.all($0, 6) }
        #expect(found.planes[.skin]?.data == nobody.planes[.skin]?.data && !found.isFace(leaves, in: Self.picture))
        // A finder that has nothing to say close up changes nothing either.
        #expect(try nobody.nearer(to: [leaves], in: Self.picture) { _ in nil }.planes[.skin]?.data == nobody.planes[.skin]?.data)
    }

    // MARK: Whoever was half seen

    /// Of two people one's hand is a haze: close up it is skin. Nothing else is, and the faces stay as they were seen.
    @Test func aHandInDoubtIsLookedAtAgain() throws {
        func isHand(_ x: Int, _ y: Int) -> Bool { (290..<330).contains(x) && (280..<310).contains(y) }
        func isFace(_ x: Int, _ y: Int) -> Bool { (140..<180).contains(y) && ((280..<320).contains(x) || (780..<820).contains(x)) }
        func seen(_ hand: Int) -> PeopleSegments {
            PeopleSegments(planes: [.skin: Self.plane { x, y in isHand(x, y) ? hand : isFace(x, y) ? 200 : 0 }, .hair: Self.plane { _, y in y < 140 ? 200 : 0 }])
        }
        let faces = [Self.face(300), Self.face(800)]
        let found = try #require(try seen(90).nearer(to: faces, in: Self.picture) { Self.all($0, 250, hair: 250) }.planes)
        #expect(at(found[.skin], 310, 295) == 250 && at(found[.skin], 310, 240) == 0 && at(found[.skin], 250, 295) == 0)
        #expect(at(found[.skin], 300, 160) == 200 && at(found[.skin], 800, 160) == 200)
        #expect(at(found[.hair], 310, 240) == 0, "their hair was seen")
        // Sure of the hand, or of there being none, it isn't asked; nor of someone by themselves, whom it saw as large as can be.
        for hand in [0, 240] { _ = try seen(hand).nearer(to: faces, in: Self.picture) { _ in Issue.record("asked again at \(hand)"); return nil } }
        _ = try seen(90).nearer(to: [faces[0]], in: Self.picture) { _ in Issue.record("asked again of one"); return nil }
    }

    @Test func aHeadSeenWithoutHairIsLookedAtAgain() throws {
        let seen = PeopleSegments(planes: [.skin: Self.plane { _, y in (140..<180).contains(y) ? 250 : 0 }, .hair: Self.plane { x, y in x > 600 && y < 150 ? 250 : 0 }])
        let hair = try #require(try seen.nearer(to: [Self.face(300), Self.face(800)], in: Self.picture) { Self.all($0, 0, hair: 240) }.planes[.hair])
        // All of the part passes for hair, and only what is near the head is that head's.
        for (x, y) in [(300, 135), (270, 160), (330, 210)] { #expect(at(hair, x, y) == 240, "hair at \(x), \(y)") }
        for (x, y) in [(300, 270), (200, 160), (410, 200)] { #expect(at(hair, x, y) == 0, "none at \(x), \(y)") }
        #expect(at(hair, 800, 135) == 250 && at(hair, 800, 200) == 0)
    }

    /// A piece that didn't stand up to the test for what only passes for skin is skin all the same when it's seen close up.
    @Test func aStrayPieceSeenCloseUpIsNotStray() throws {
        func isArm(_ x: Int, _ y: Int) -> Bool { (200..<300).contains(x) && (300..<400).contains(y) }
        func isCup(_ x: Int, _ y: Int) -> Bool { (700..<800).contains(x) && (300..<400).contains(y) }
        let first = PeopleSegments(planes: [.skin: Self.plane { x, y in isArm(x, y) || isCup(x, y) ? 150 : 0 }])
        // Close up the arm is plain; of the cup no more than its rim is.
        let now = PeopleSegments(planes: [.skin: Self.plane { x, y in isArm(x, y) || isCup(x, y) && x < 720 ? 250 : isCup(x, y) ? 150 : 0 }])
        let grid = try #require(try first.cells(.skin)?.plane)
        var stray = MaskPlane(width: grid.width, height: grid.height)
        for i in stray.data.indices where grid.data[i] > 100 { stray.data[i] = 255 }
        let left = try #require(try now.confirmed(stray, since: first))
        func at(_ x: Int, _ y: Int) -> UInt8 { left.data[y * left.height / Self.height * left.width + x * left.width / Self.width] }
        #expect(at(250, 350) == 0 && at(750, 350) == 255 && at(710, 350) == 255)
        #expect(try first.confirmed(stray, since: first)?.data == stray.data)
        #expect(try now.confirmed(nil, since: first) == nil)
    }
}
