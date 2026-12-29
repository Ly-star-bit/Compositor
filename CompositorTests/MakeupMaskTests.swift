import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What the finders of people change in the masks a retouch is made from: the hair, and the lips, teeth and eyes of a face the
/// landmarks have wrong. Over the head `PeoplePartsTests` draws, with what Vision would tell of it drawn too: places are the
/// drawing's, at twice the masks' size.
struct MakeupMaskTests {
    typealias Head = PeoplePartsTests
    typealias Label = FaceSegments.Label

    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        var value: Int { lock.withLock { number } }
        func add() { lock.withLock { number += 1 } }
    }

    private static func options(hair: Bool = false, lips: Bool = false, lenses: Bool = false) -> MakeupOptions {
        var options = MakeupOptions()
        options.hair.isOn = hair; options.lipstick.isOn = lips; options.lenses.isOn = lenses
        return options
    }
    /// The makeup's masks when the finders give these.
    private static func masks(_ options: MakeupOptions, _ segments: PeopleSegments?, _ features: FaceSegments? = nil, in image: CGImage? = nil, asked: @escaping @Sendable () -> Void = {}) throws -> FaceMaskSet {
        try #require(try MakeupMasks.find(in: image ?? Head.image(), options, known: [Head.face],
                                          finders: .init(segments: { _ in asked(); return segments }, features: { _, _ in [features] }),
                                          person: { _ in try HairMaskTests.head().person.image(width: Head.width, height: Head.height) }))
    }
    /// The drawing with what `paint` has over it.
    private static func picture(_ paint: (Double, Double) -> [UInt8]?) throws -> CGImage {
        let context = try BrushRaster.copy(Head.image()), data = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<context.height { for x in 0..<context.width { if let color = paint(Double(x * 2), Double(y * 2)) { for c in 0..<3 { data[y * context.bytesPerRow + x * 4 + c] = color[c] } } } }
        return try #require(context.makeImage())
    }
    /// As they are by the landmarks and the colors alone.
    private static func before(hair: Bool = false) throws -> FaceMaskSet {
        try #require(try FaceMasks.masks(for: [Head.face], in: Head.image(), workSide: 2560, includeHair: hair,
                                         person: HairMaskTests.head().person.image(width: Head.width, height: Head.height)))
    }
    private func at(_ plane: MaskPlane?, _ x: Int, _ y: Int) -> Int { plane.map { Int($0.data[y / 2 * Head.width + x / 2]) } ?? -1 }
    private func farthest(_ a: MaskPlane, _ b: MaskPlane) -> Int { zip(a.data, b.data).map { abs(Int($0) - Int($1)) }.max() ?? 0 }

    // MARK: Hair

    @Test func hairIsTheFindersWithItsStrands() throws {
        // A strand across the forehead, half there, and someone else's head turned away in the corner.
        let count = Count(), isStrand = { (x: Double, y: Double) in abs(x - 560) < 3 && y > 200 && y < 400 }
        let others = Head.segments([.hair: { Head.isIn($0, $1, 850, 1500, 100, 120) || !Head.isFace($0, $1) && Head.isIn($0, $1, 500, 480, 300, 400) ? 0.98 : isStrand($0, $1) ? 0.5 : 0.03 }])
        let hair = try Self.masks(Self.options(hair: true, lips: true), others, Head.features()) { count.add() }.hair
        #expect(at(hair, 500, 130) == 255 && at(hair, 250, 420) == 255 && at(hair, 500, 600) == 0 && at(hair, 60, 500) == 0)
        #expect(abs(at(hair, 560, 300) - 127) < 5, "a strand is as soft as it was found")
        #expect(at(hair, 850, 1500) == 0 && at(hair, 850, 1390) == 0, "nobody's face is found there")
        #expect(count.value == 1)
    }

    @Test func hairThatFallsFromAHeadGoesWithItAcrossAStrap() throws {
        let long = Head.segments([.hair: { x, y in !Head.isFace(x, y) && Head.isIn(x, y, 500, 480, 300, 400) || abs(x - 740) < 40 && y > 480 && y < 1500 && abs(y - 1000) > 8 ? 0.98 : 0.03 }])
        let hair = try Self.masks(Self.options(hair: true), long).hair
        #expect(at(hair, 740, 900) == 255 && at(hair, 740, 1400) == 255 && at(hair, 740, 1000) == 0)
    }

    /// The hair of faces drawn round (250, 250) and `others` to the right of it, on 1000 × 850 with 100 between the eyes, where `isHair` has some.
    private static func hair(others: [CGFloat] = [], _ isHair: (Double, Double) -> Bool) throws -> MaskPlane {
        var plane = MaskPlane(width: 1000, height: 850)
        for y in 0..<850 { for x in 0..<1000 where isHair(Double(x), Double(y)) { plane.data[y * 1000 + x] = 250 } }
        let faces = [Head.face] + others.map { aside in Head.face.mapped { CGPoint(x: $0.x + aside, y: $0.y) } }
        return try PeopleSegments(planes: [.hair: plane]).hair(of: faces, width: 1000, height: 850)
    }
    private static func isHead(_ x: Double, _ y: Double, _ cx: Double) -> Bool { Head.isIn(x, y, cx, 240, 150, 200) && !Head.isIn(x, y, cx, 255, 95, 165) }

    @Test func hairBeyondATieGoesWithItsHead() throws {
        // A long pigtail on one side, a bun on the other, and the end of a braid before the chest.
        let hair = try Self.hair { x, y in Self.isHead(x, y, 250) || abs(x - 465) < 30 && y > 280 && y < 700 || Head.isIn(x, y, 42, 180, 38, 38) || abs(x - 330) < 25 && y > 590 && y < 670 }
        for (x, y) in [(120, 200), (465, 300), (465, 680), (42, 180), (330, 630)] { #expect(hair.data[y * 1000 + x] == 255, "\(x), \(y)") }
        #expect(hair.data[500 * 1000 + 250] == 0)
    }

    @Test func aHeadWithoutAFaceStaysAsItIs() throws {
        // Turned away beside the one whose face is found, a child's before the chest, and one small and far behind.
        let hair = try Self.hair { x, y in Self.isHead(x, y, 250) || Head.isIn(x, y, 580, 240, 135, 160) || Head.isIn(x, y, 250, 680, 95, 105) || Head.isIn(x, y, 850, 150, 30, 36) }
        #expect(hair.data[200 * 1000 + 120] == 255)
        for (x, y) in [(580, 240), (460, 240), (250, 680), (250, 590), (850, 150)] { #expect(hair.data[y * 1000 + x] == 0, "\(x), \(y)") }
    }

    @Test func eachOfTwoKeepsTheirOwnPigtail() throws {
        // Side by side, a pigtail of each between them.
        func isHair(_ x: Double, _ y: Double) -> Bool { Self.isHead(x, y, 250) || Self.isHead(x, y, 780) || (abs(x - 460) < 24 || abs(x - 570) < 24) && y > 280 && y < 650 }
        let one = try Self.hair(isHair), two = try Self.hair(others: [530], isHair)
        for (x, isFirsts) in [(120, true), (460, true), (570, false), (650, false)] {
            let i = (x == 120 || x == 650 ? 240 : 500) * 1000 + x
            #expect(two.data[i] == 255 && one.data[i] == (isFirsts ? 255 : 0), "\(x)")
        }
    }

    @Test func hairTheFinderIsHardlySureOfIsToldByItsColor() throws {
        let faint = Head.segments([.hair: { x, y in !Head.isFace(x, y) && Head.isIn(x, y, 500, 480, 300, 400) ? 0.3 : 0.03 }])
        #expect(try farthest(Self.masks(Self.options(hair: true), faint).hair, Self.before(hair: true).hair) == 0)
    }

    @Test func aHeadTurnedAsideIsAsLargeAsItsFace() throws {
        // The eyes of a face seen from the side lie close together; its hair hangs far back.
        var face = Head.face.scaled(by: 2)
        for eye in [\FaceLandmarks.leftEye, \.rightEye] { face[keyPath: eye] = face[keyPath: eye].map { CGPoint(x: 600 + ($0.x - 500) * 0.12, y: $0.y) } }
        face.leftPupil = nil; face.rightPupil = nil
        var plane = MaskPlane(width: 1000, height: 1000)
        for y in 0..<1000 { for x in 0..<1000 where Head.isIn(Double(x), Double(y), 420, 330, 200, 130) { plane.data[y * 1000 + x] = 250 } }
        let hair = try PeopleSegments(planes: [.hair: plane]).hair(of: [face], width: 1000, height: 1000)
        #expect(hair.data[330 * 1000 + 300] == 255)
    }

    @Test func withoutTheFinderHairIsToldByItsColor() throws {
        let before = try Self.before(hair: true).hair
        #expect(at(before, 500, 130) > 220)
        #expect(try farthest(Self.masks(Self.options(hair: true), nil).hair, before) == 0)
        // And where it sees nothing of the one whose face was found.
        let blind = PeopleSegments(planes: [.skin: Head.plane { _, _ in 0 }, .hair: Head.plane { _, _ in 0 }])
        #expect(try farthest(Self.masks(Self.options(hair: true), blind).hair, before) == 0)
    }

    // MARK: Lips, teeth and eyes

    @Test func masksOfAFaceTheLandmarksHaveRightStay() throws {
        let before = try Self.before(), after = try Self.masks(Self.options(lips: true, lenses: true), Head.segments(), Head.features())
        for (x, y) in [(500, 690), (500, 730), (434, 710), (566, 710)] { #expect(at(after.lips, x, y) > 230, "lips at \(x), \(y)") }
        for x in [400, 600] { #expect(at(after.irises, x, 500) > 230 && at(after.eyeWhites, x, 500) < 10) }
        for plane in [\FaceMaskSet.irises, \.eyeWhites] {
            var all = 0, changed = 0
            for (was, now) in zip(before[keyPath: plane].data, after[keyPath: plane].data) { all += Int(was); changed += abs(Int(was) - Int(now)) }
            #expect(changed * 8 < all, "\(changed) of \(all)")
        }
        // What only follows an eye's outline isn't touched at all, nor is anything without the finder.
        for plane in [\FaceMaskSet.lids, \.liner, \.aegyo, \.cheeks, \.brows, \.skin] { #expect(farthest(after[keyPath: plane], before[keyPath: plane]) == 0) }
        let without = try Self.masks(Self.options(lips: true, lenses: true), nil, Head.features { _, _ in .face })
        #expect(farthest(without.lips, before.lips) == 0 && farthest(without.irises, before.irises) == 0)
    }

    @Test func lipsAndGlossAreNotPaintedOnAHandBeforeTheMouth() throws {
        // The right half of the mouth is covered.
        let covered = Head.features { x, y in x > 500 && y > 600 ? .face : nil }
        let after = try Self.masks(Self.options(lips: true), Head.segments(), covered, in: Self.picture { x, y in x > 500 && y > 600 && Head.isFace(x, y) ? [205, 160, 138] : nil })
        #expect(at(after.lips, 450, 728) > 200 && at(after.lips, 550, 728) < 20 && at(after.lipGloss, 520, 722) < 60)
        #expect(try at(Self.before().lips, 550, 728) > 200)
        // Nor on a nail much redder than the lips.
        let nail = try Self.masks(Self.options(lips: true), Head.segments(), covered, in: Self.picture { x, y in x > 500 && y > 600 && Head.isFace(x, y) ? [180, 20, 45] : nil })
        #expect(at(nail.lips, 550, 728) < 20)
        // With no hand there it is the parts that miss half of the mouth, and its color tells.
        let missed = try Self.masks(Self.options(lips: true), Head.segments(), covered)
        #expect(at(missed.lips, 450, 728) > 200 && at(missed.lips, 550, 728) > 200 && at(missed.lips, 550, 800) == 0)
    }

    @Test func aBiteOutOfTheLipsIsFilledByItsColor() throws {
        // The landmarks' lower lip ends short of the drawn one, and the parts leave a notch out of it.
        var face = Head.face
        face.outerLips = face.outerLips.map { CGPoint(x: $0.x, y: min($0.y, 725)) }
        let notched = Head.features { x, y in abs(x - 500) < 24 && y > 712 && y < 800 ? .face : nil }
        let lips = try #require(try MakeupMasks.find(in: Head.image(), Self.options(lips: true), known: [face], finders: .init(segments: { _ in Head.segments() }, features: { _, _ in [notched] }), person: { _ in nil })).lips
        #expect(at(lips, 500, 730) > 200 && at(lips, 440, 720) > 200 && at(lips, 500, 780) == 0)
    }

    @Test func anIrisGoesWhereItIsSeen() throws {
        // Both eyes 34 lower than the landmarks have them.
        let lower = Head.features { x, y in
            for side in [-1.0, 1] {
                if Head.isEye(x, y - 34, side) { return abs(x - 500 - 100 * side) < 14 ? side < 0 ? .leftIris : .rightIris : side < 0 ? .leftEyeWhite : .rightEyeWhite }
                if Head.isEye(x, y, side) { return .face }
            }
            return nil
        }
        let before = try Self.before(), after = try Self.masks(Self.options(lenses: true), Head.segments(), lower)
        #expect(at(before.irises, 400, 498) > 200 && at(before.irises, 400, 534) < 20)
        for x in [400, 600] { #expect(at(after.irises, x, 534) > 200 && at(after.irises, x, 496) < 40 && at(after.irises, x - 28, 534) < 60, "\(x)") }
    }

    /// The irises of `AutoPortraitTests`' face, 200 between its eyes, as the masks have them and as parts of 128 × 128 put them right that see each eye `lower`.
    private static func irises(of face: FaceLandmarks, tall: Double, lower: Double = 0) throws -> (before: MaskPlane, after: MaskPlane) {
        var pixels = try AutoPortraitTests.image()
        let box = face.bounds, seen = { (x: Double, y: Double) in Head.isIn(abs(x - 300), y, 100, 300 + lower, 40, tall) }
        // Lids over what doesn't show of the drawn eyes.
        for y in 280..<320 { for x in 150..<450 where !seen(Double(x), Double(y) + lower) { for (c, v) in [224, 172, 150].enumerated() { pixels[(y * 600 + x) * 4 + c] = UInt8(v) } } }
        let labels = (0..<128 * 128).map { i -> UInt8 in
            let x = Double(box.minX) + (Double(i % 128) + 0.5) / 128 * Double(box.width), y = Double(box.minY) + (Double(i / 128) + 0.5) / 128 * Double(box.height)
            guard seen(x, y) else { return Label.face.rawValue }
            return (abs(abs(x - 300) - 100) < 14 ? x < 300 ? Label.leftIris : .rightIris : x < 300 ? .leftEyeWhite : .rightEyeWhite).rawValue
        }
        let known = PeopleParts.KnownFace(face: face, frame: try #require(FaceFrame(face)), features: FaceFeatures(FaceSegments(box: box, width: 128, height: 128, labels: labels), factor: 1), hasSkin: true)
        let before = try #require(try FaceMasks.masks(for: face, pixels: pixels, width: 600, height: 720))
        var after = before
        try after.correct(by: PeopleSegments(planes: [:]), faces: [known], pixels: pixels)
        return (before.irises, after.irises)
    }

    @Test func anIrisThatMovesHasASmoothEdge() throws {
        let after = try Self.irises(of: AutoPortraitTests.face(), tall: 14, lower: 30).after
        // Along its middle row: from nothing to all of it, never more than a part of the way at once.
        let row = (160..<240).map { Int(after.data[330 * 600 + $0]) }, steps = zip(row, row.dropFirst()).map { abs($0 - $1) }
        #expect(row.max()! > 230 && row[0] < 20 && steps.max()! < 45, "\(row)")
    }

    @Test func anEyeHalfShutKeepsItsIris() throws {
        var face = AutoPortraitTests.face()
        func narrow(_ eye: [CGPoint]) -> [CGPoint] { eye.map { CGPoint(x: $0.x, y: 300 + ($0.y - 300) * 0.41) } }
        face.leftEye = narrow(face.leftEye); face.rightEye = narrow(face.rightEye)
        let (before, after) = try Self.irises(of: face, tall: 14 * 0.41)
        // As wide as it was, not the narrower one the parts have, at whatever strength they find the eye open.
        let row = (160..<240).map { (was: Int(before.data[300 * 600 + $0]), now: Int(after.data[300 * 600 + $0])) }, most = (was: row.map(\.was).max()!, now: row.map(\.now).max()!)
        #expect(most.was > 60 && most.was < 127 && most.now >= most.was)
        for (x, at) in row.enumerated() {
            #expect(at.was * 10 < most.was * 9 || at.now * 10 > most.now * 6, "\(x + 160)")
            #expect(at.was > 0 || at.now < 10, "\(x + 160)")
        }
    }

    @Test func nothingIsPaintedOnTheEyesBehindDarkGlasses() throws {
        let dark = Head.segments([.glasses: { x, y in abs(abs(x - 500) - 100) < 78 && abs(y - 505) < 58 ? 0.98 : 0.02 }])
        let before = try Self.before(), after = try Self.masks(Self.options(lips: true, lenses: true), dark, Head.features())
        #expect(!before.irises.isEmpty && !before.eyeWhites.isEmpty)
        #expect(after.irises.isEmpty && after.eyeWhites.isEmpty && after.catchlights.isEmpty && at(after.lips, 500, 728) > 230)
        // Clear ones are only their frames.
        let clear = Head.segments([.glasses: { x, y in Head.isFrame(x, y) ? 0.98 : 0.02 }])
        #expect(try !Self.masks(Self.options(lenses: true), clear, Head.features()).irises.isEmpty)
    }

    @Test func teethAreGivenUpWithTheMouth() throws {
        // `AutoPortraitTests`' face smiles; its features are asked for as a hand over its mouth's right half would have them.
        let pixels = try AutoPortraitTests.image(), face = AutoPortraitTests.face(), hand = (410 * 600 + 300) * 4
        let before = try #require(try FaceMasks.masks(for: face, pixels: pixels, width: 600, height: 720))
        func corrected(_ isCovered: Bool) throws -> FaceMaskSet {
            let box = face.bounds, labels = (0..<200 * 200).map { i -> UInt8 in
                let x = Double(box.minX) + (Double(i % 200) + 0.5) / 200 * Double(box.width), y = Double(box.minY) + (Double(i / 200) + 0.5) / 200 * Double(box.height)
                let isMouth = Head.isIn(x, y, 300, 510, 80, 28) && !(isCovered && x > 300)
                return (isMouth ? Label.lips : .face).rawValue
            }
            let near = PeopleParts.KnownFace(face: face, frame: try #require(FaceFrame(face)), features: FaceFeatures(FaceSegments(box: box, width: 200, height: 200, labels: labels), factor: 1), hasSkin: true)
            var masks = before
            var seen = pixels
            if isCovered { for y in 470..<560 { for x in 301..<400 { for c in 0..<3 { seen[(y * 600 + x) * 4 + c] = pixels[hand + c] } } } }
            try masks.correct(by: PeopleSegments(planes: [:]), faces: [near], pixels: seen)
            return masks
        }
        func sum(_ plane: MaskPlane?, _ columns: Range<Int>) -> Int { (480..<540).reduce(0) { sum, y in sum + columns.reduce(0) { $0 + Int(plane?.data[y * 600 + $1] ?? 0) } } }
        let whole = try corrected(false), half = try corrected(true)
        #expect(sum(before.teeth, 310..<360) > 10_000)
        #expect(sum(whole.teeth, 240..<360) * 100 > sum(before.teeth, 240..<360) * 97)
        #expect(sum(half.teeth, 312..<360) * 20 < sum(before.teeth, 312..<360) && sum(half.teeth, 240..<290) * 100 > sum(before.teeth, 240..<290) * 95)
        // No lipstick on what is left of them.
        for i in whole.lips.data.indices { if let teeth = whole.teeth, Int(whole.lips.data[i]) + Int(teeth.data[i]) > 256 { Issue.record("\(i % 600), \(i / 600)"); break } }
    }

    @Test func theOneClickRetouchLooksOnceAndHidesTheSameEyes() throws {
        var options = AutoPortraitOptions()
        for group in AutoPortraitPart.groups { options[keyPath: group] = false }
        let count = Count(), dark = Head.segments([.glasses: { x, y in abs(abs(x - 500) - 100) < 78 && abs(y - 505) < 58 ? 0.98 : 0.02 }])
        func build(_ options: AutoPortraitOptions) throws -> FaceMaskSet {
            try #require(try AutoPortraitBuild.make(image: Head.image(), deep: nil, options: options, known: [Head.face],
                                                    finders: .init(segments: { _ in count.add(); return dark }, features: { _, _ in [Head.features()] }))).masks
        }
        // Nothing the finder is needed for: not asked.
        #expect(try !build(options).irises.isEmpty && count.value == 0)
        options.eyes = true; options.lips = true
        let masks = try build(options)
        #expect(count.value == 1 && masks.irises.isEmpty && masks.eyeWhites.isEmpty && at(masks.lips, 500, 728) > 230)
    }
}

/// How much makeup each face wears, in the mask of the makeup's folder.
@MainActor struct MakeupFaceTests {
    private static let faces = [CGRect(x: 60, y: 60, width: 100, height: 100), CGRect(x: 320, y: 60, width: 100, height: 100)]

    @Test func eachFacesShareIsTheMakeupsOwnAndUndone() throws {
        let session = try RetouchPlacementTests.session()
        #expect(session.makeupFaces.isEmpty)
        try RetouchPlacementTests.retouch(session, share: false)
        let photo = try #require(session.retouchPhotoLayer), image = try #require(photo.asset?.image)
        // As in a project just opened: the faces aren't known until they are looked for.
        #expect(session.makeupFaces.isEmpty)
        AutoPortraitReport.shared.remember(faces: Self.faces, in: image, layer: photo.id)
        #expect(session.makeupFaces == Self.faces && session.makeupFaceShares == [1, 1])
        let steps = session.history.undoCount, parts = session.document?.layers.filter { $0.parentID == session.makeupFolder?.id }
        session.setMakeupFaceShares([0, 1])
        #expect(session.history.undoCount == steps + 1 && session.makeupFaceShares[0] < 0.01 && session.makeupFaceShares[1] > 0.99)
        // The items' own masks, which a recipe's versions and the brush are in, and the Auto Portrait stay as they were.
        #expect(session.document?.layers.filter { $0.parentID == session.makeupFolder?.id } == parts && session.autoPortraitFolder?.mask == nil && session.autoPortraitFaceShares == [1, 1])
        // Nor does a change of the makeup itself touch it.
        let mask = session.makeupFolder?.mask?.asset.image
        var options = try #require(session.makeupSettings); options.lipstick.amount = 20
        session.setMakeup(options)
        #expect(mask != nil && session.makeupFolder?.mask?.asset.image === mask)
        session.undo(); session.undo()
        #expect(session.makeupFolder?.mask == nil && session.makeupFaceShares == [1, 1])
    }

    @Test func aFaceAtNothingIsAsItWasUnderTheMakeup() async throws {
        let session = try RetouchPlacementTests.session(), before = try await RetouchPlacementTests.exported(session)
        try RetouchPlacementTests.retouch(session, share: false)
        let auto = try #require(session.autoPortraitFolder).id
        session.document?.layers.removeAll { $0.id == auto || $0.parentID == auto }
        let photo = try #require(session.retouchPhotoLayer)
        AutoPortraitReport.shared.remember(faces: Self.faces, in: try #require(photo.asset?.image), layer: photo.id)
        // Of the drawing, the lips are the second person's and the cheeks, below the first face, the first one's.
        let made = try await RetouchPlacementTests.exported(session), lips = (384, 96), cheek = (144, 176)
        func away(_ image: CGImage, from other: CGImage, at place: (Int, Int)) throws -> Int {
            let a = try RetouchPlacementTests.bytes(image), b = try RetouchPlacementTests.bytes(other), i = (place.1 * RetouchPlacementTests.width + place.0) * 4
            return (0..<3).map { abs(Int(a[i + $0]) - Int(b[i + $0])) }.max() ?? 0
        }
        #expect(try away(made, from: before, at: lips) > 10 && away(made, from: before, at: cheek) > 3)
        session.setMakeupFaceShares([1, 0])
        let first = try await RetouchPlacementTests.exported(session)
        #expect(try away(first, from: before, at: lips) <= 1 && away(first, from: made, at: cheek) <= 1)
        session.setMakeupFaceShares([0, 0])
        #expect(try RetouchPlacementTests.difference(before, try await RetouchPlacementTests.exported(session)).most <= 1)
    }
}
