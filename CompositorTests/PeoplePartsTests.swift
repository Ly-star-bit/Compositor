import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// How skin, hair, beards, glasses, lips and eyes are put together from what Vision tells of a picture. It tells nothing of a
/// drawing, so its masks are drawn here too, over the head `HairMaskTests` draws: 1000 × 1700, the eyes at (400, 500) and
/// (600, 500), the lips at (500, 710), and everything at half that size.
struct PeoplePartsTests {
    typealias Part = PeopleSegments.Part
    typealias Label = FaceSegments.Label
    static let width = HairMaskTests.width, height = HairMaskTests.height
    static let face: FaceLandmarks = {
        var face = AutoPortraitTests.face(center: CGPoint(x: 500, y: 500))
        face.bounds = CGRect(x: 310, y: 300, width: 380, height: 560)
        return face.scaled(by: 0.5)
    }()

    static func isIn(_ x: Double, _ y: Double, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Bool {
        (x - cx) * (x - cx) / (rx * rx) + (y - cy) * (y - cy) / (ry * ry) < 1
    }
    static func isFace(_ x: Double, _ y: Double) -> Bool { isIn(x, y, 500, 510, 190, 330) }
    /// The part of an eye the landmarks go round, on the picture's `side`, -1 or 1.
    static func isEye(_ x: Double, _ y: Double, _ side: Double) -> Bool { isIn(x, y, 500 + 100 * side, 500, 40, 14) }
    static func isLips(_ x: Double, _ y: Double) -> Bool { isIn(x, y, 500, 710, 80, 28) }
    static func isBrow(_ x: Double, _ y: Double) -> Bool { abs(y - 455) < 14 && abs(abs(x - 500) - 100) < 50 }
    /// Round each eye, 10 wide.
    static func isFrame(_ x: Double, _ y: Double) -> Bool {
        let dx = abs(abs(x - 500) - 100), dy = abs(y - 505)
        return dx < 78 && dy < 58 && (dx > 68 || dy > 48)
    }

    /// A mask of the drawing, `level` of each place 0…1.
    static func plane(_ level: (Double, Double) -> Double) -> MaskPlane {
        var plane = MaskPlane(width: width, height: height)
        for y in 0..<height { for x in 0..<width { plane.data[y * width + x] = UInt8(level(Double(x * 2), Double(y * 2)) * 255) } }
        return plane
    }
    /// What Vision would give for the head: nearly the whole where it is sure, and a haze where it isn't.
    static func segments(_ others: [Part: (Double, Double) -> Double] = [:]) -> PeopleSegments {
        var planes: [Part: MaskPlane] = [
            .skin: plane { isFace($0, $1) || abs($0 - 500) < 80 && $1 > 700 && $1 < 1010 ? 0.98 : 0.03 },
            .hair: plane { !isFace($0, $1) && isIn($0, $1, 500, 480, 300, 400) ? 0.98 : 0.03 }]
        for (part, level) in others { planes[part] = plane(level) }
        return PeopleSegments(planes: planes)
    }
    /// The parts of its face as Vision labels them: brows, lips and both eyes, but where `others` has another.
    static func features(_ others: (Double, Double) -> Label? = { _, _ in nil }) -> FaceSegments {
        let box = face.bounds.insetBy(dx: -face.bounds.width * 0.1, dy: -face.bounds.height * 0.1)
        let labels = (0..<256 * 256).map { i -> UInt8 in
            let x = Double(box.minX + (CGFloat(i % 256) + 0.5) / 256 * box.width) * 2, y = Double(box.minY + (CGFloat(i / 256) + 0.5) / 256 * box.height) * 2
            if let other = others(x, y) { return other.rawValue }
            if isBrow(x, y) { return (x < 500 ? Label.leftBrow : .rightBrow).rawValue }
            if isLips(x, y) { return Label.lips.rawValue }
            for side in [-1.0, 1] where isEye(x, y, side) { return (abs(x - 500 - 100 * side) < 14 ? side < 0 ? Label.leftIris : .rightIris : side < 0 ? .leftEyeWhite : .rightEyeWhite).rawValue }
            return (isFace(x, y) ? Label.face : .background).rawValue
        }
        return FaceSegments(box: box, width: 256, height: 256, labels: labels)
    }
    /// The drawn head with its eyes open and its lips shut.
    static func image() throws -> CGImage {
        var pixels = HairMaskTests.head().pixels
        for y in 0..<height { for x in 0..<width {
            let (px, py) = (Double(x * 2), Double(y * 2)), aside = abs(px - 500)
            var color: [UInt8]?
            if isLips(px, py) { color = [176, 84, 88] }
            if isIn(aside, py, 100, 500, 40, 14) { color = aside > 86 && aside < 114 ? [90, 60, 40] : [240, 240, 240] }
            if let color { for c in 0..<3 { pixels[(y * width + x) * 4 + c] = color[c] } }
        } }
        return try image(pixels, width: width, height: height)
    }
    static func image(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width * 4 { data[y * context.bytesPerRow + x] = pixels[y * width * 4 + x] } }
        return try #require(context.makeImage())
    }
    /// The parts found in the drawing when Vision gives these.
    private func found(_ segments: PeopleSegments, _ features: FaceSegments? = PeoplePartsTests.features(), face: FaceLandmarks = PeoplePartsTests.face) throws -> PeopleParts {
        try #require(try PeopleParts.find(in: Self.image(), finders: .init(segments: { _ in segments }, faces: { _ in ([face], Later { [] }) }, features: { _, _ in [features] }, showsPeople: { _ in false })))
    }
    /// A mask at a place of the drawing.
    private func at(_ plane: MaskPlane?, _ x: Int, _ y: Int) -> Int {
        guard let plane, plane.width == Self.width else { return -1 }
        return Int(plane.data[y / 2 * Self.width + x / 2])
    }

    // MARK: Skin and hair

    @Test func noTwoPartsShareAPlace() throws {
        let isStrand = { (x: Double, y: Double) in abs(x - 560) < 3 && y > 200 && y < 400 }
        let parts = try found(Self.segments([.hair: { !Self.isFace($0, $1) && Self.isIn($0, $1, 500, 480, 300, 400) ? 0.98 : isStrand($0, $1) ? 0.5 : 0.03 },
                                             .beard: { Self.isBrow($0, $1) || Self.isFace($0, $1) && $1 > 750 ? 0.97 : 0.02 }]))
        for (x, y) in [(500, 330), (500, 600), (380, 640), (500, 940)] { #expect(at(parts.skin, x, y) == 255 && at(parts.hair, x, y) == 0, "skin at \(x), \(y)") }
        for (x, y) in [(500, 130), (250, 420), (750, 420)] { #expect(at(parts.hair, x, y) == 255 && at(parts.skin, x, y) == 0, "hair at \(x), \(y)") }
        // Neither the eyes, the brows, the lips, the beard nor the haze over the backdrop; and close to the brows and the lips it is skin again.
        for (x, y) in [(400, 500), (600, 500), (400, 455), (600, 455), (500, 690), (500, 730), (500, 790), (60, 500)] { #expect(at(parts.skin, x, y) < 12, "no skin at \(x), \(y)") }
        for (x, y) in [(400, 426), (600, 480), (500, 668), (400, 526)] { #expect(at(parts.skin, x, y) > 240, "skin at \(x), \(y)") }
        #expect(at(parts.hair, 60, 500) == 0)
        // A strand over the forehead is half of each.
        #expect(abs(at(parts.hair, 560, 300) - 127) < 5 && abs(at(parts.skin, 560, 300) - 128) < 5)
    }

    @Test func aBeardsEdgeIsAsSoftInTheSkinAsInTheBeard() throws {
        // On the cheeks, and thinning out from the chin up to the lips, as stubble does.
        let parts = try found(Self.segments([.beard: { x, y in
            guard !Self.isBrow(x, y) else { return 0.97 }
            return Self.isFace(x, y) && y > 620 ? abs(x - 500) > 90 ? 0.97 : min(0.97, max(0.02, (y - 740) / 80)) : 0.02
        }]))
        let column = stride(from: 740, through: 816, by: 2).map { (skin: at(parts.skin, 440, $0), beard: at(parts.beard, 440, $0)) }
        #expect(column.first!.skin == 255 && column.last!.beard > 235 && column.contains { (90...160).contains($0.beard) })
        #expect(column.allSatisfy { abs($0.skin + $0.beard - 255) < 4 } && zip(column, column.dropFirst()).allSatisfy { abs($0.skin - $1.skin) < 12 }, "\(column)")
    }

    @Test func aLargePhotosFinestStrandsAreKept() throws {
        // Larger than the copy faces are worked on: a line of hair a pixel wide.
        let width = 2700, height = 80, image = try Self.image([UInt8](repeating: 128, count: width * height * 4), width: width, height: height)
        var skin = MaskPlane(width: width, height: height), hair = skin
        for y in 0..<height { for x in 0..<width { skin.data[y * width + x] = 250; if x == 1301 { hair.data[y * width + x] = 250; skin.data[y * width + x] = 0 } } }
        let segments = PeopleSegments(planes: [.skin: skin, .hair: hair])
        let parts = try #require(try PeopleParts.find(in: image, finders: .init(segments: { _ in segments }, faces: { _ in ([], Later { [] }) }, features: { _, _ in [] }, showsPeople: { _ in true })))
        #expect(parts.hair.width == width && Array(parts.hair.data[1300...1302]) == [0, 255, 0] && Array(parts.skin.data[1300...1302]) == [255, 0, 255])
    }

    // MARK: Beards

    @Test(arguments: [true, false]) func aBeardHasNoBrowsAndKeepsItsWhiskers(isParted: Bool) throws {
        // Whiskers before the ears, up to the height of the brows; the brows in the beard's own mask.
        let isWhisker = { (x: Double, y: Double) in abs(abs(x - 500) - 200) < 14 && y > 430 && y < 760 }
        let isBeard = { (x: Double, y: Double) in Self.isFace(x, y) && y > 750 || isWhisker(x, y) }
        let parts = try found(Self.segments([.beard: { Self.isBrow($0, $1) || isBeard($0, $1) ? 0.97 : 0.02 }]), isParted ? Self.features() : nil)
        for (x, y) in [(500, 790), (440, 780), (300, 700), (700, 600), (300, 460)] { #expect(at(parts.beard, x, y) == 255 && at(parts.skin, x, y) < 5, "beard at \(x), \(y)") }
        for (x, y) in [(400, 455), (600, 455), (440, 450), (500, 600), (60, 500)] { #expect(at(parts.beard, x, y) == 0, "no beard at \(x), \(y)") }
    }

    @Test func aShavenChinHasNoBeardAndIsSkin() throws {
        // A shadow the finder takes for a little of a beard.
        let parts = try found(Self.segments([.beard: { Self.isBrow($0, $1) ? 0.97 : Self.isIn($0, $1, 500, 800, 26, 12) ? 0.6 : 0.02 }]))
        #expect(at(parts.skin, 500, 800) == 255 && at(parts.skin, 400, 455) < 12)
        #expect(throws: PeopleParts.Failure.self) { try parts.mask(.beard, width: 10, height: 10) }
    }

    @Test func aShadowOverAllOfTheChinIsNoBeardAndShortStubbleIs() throws {
        // As much of the face with each; of the shadow the finder is never sure.
        func chin(_ level: Double) throws -> PeopleParts { try found(Self.segments([.beard: { Self.isBrow($0, $1) ? 0.97 : Self.isFace($0, $1) && $1 > 750 ? level : 0.02 }])) }
        let shadow = try chin(0.65), stubble = try chin(0.8)
        #expect(at(shadow.skin, 500, 790) == 255 && at(shadow.skin, 400, 760) == 255 && shadow.beard?.isEmpty == true && at(shadow.skin, 400, 455) < 12)
        #expect(at(stubble.skin, 500, 790) < 60 && at(stubble.beard, 500, 790) > 195)
        // Between the two, with fewer places it is sure of, some of it stays in both.
        let between = try found(Self.segments([.beard: { Self.isBrow($0, $1) ? 0.97 : Self.isFace($0, $1) && $1 > 750 ? abs($0 - 500) < 60 ? 0.9 : 0.6 : 0.02 }]))
        #expect((40...215).contains(at(between.skin, 500, 790)) && abs(at(between.skin, 500, 790) + at(between.beard, 500, 790) - 255) < 4)
    }

    // MARK: Glasses

    @Test func clearLensesBelongToTheGlassesAndTheSkinIsSeenThroughThem() throws {
        // With a gap in one of the frames, and a bridge.
        let level = { (x: Double, y: Double) in Self.isFrame(x, y) && !(abs(x - 332) < 14 && abs(y - 505) < 8) || abs(x - 500) < 24 && abs(y - 490) < 5 ? 0.95 : 0.02 }
        let parts = try found(Self.segments([.glasses: level]))
        for (x, y) in [(400, 540), (350, 505), (600, 540), (600, 500), (526, 505), (500, 490)] { #expect(at(parts.glasses, x, y) > 240, "glasses at \(x), \(y)") }
        for (x, y) in [(500, 540), (500, 600), (300, 505), (400, 430)] { #expect(at(parts.glasses, x, y) == 0, "none at \(x), \(y)") }
        #expect(at(parts.skin, 400, 540) > 240 && at(parts.skin, 350, 545) > 240 && at(parts.skin, 526, 505) < 12)
        #expect(at(parts.eyes, 400, 500) > 200 && at(parts.eyes, 600, 500) > 200)
        // Lying on a table, with no face to go by.
        let alone = try PeopleParts(Self.segments([.glasses: { Self.isFrame($0, $1) ? 0.95 : 0.02 }]), stray: nil, faces: [], lips: MaskPlane(width: 1, height: 1), eyes: MaskPlane(width: 1, height: 1))
        #expect(at(alone.glasses, 400, 540) == 255 && at(alone.glasses, 500, 600) == 0)
    }

    @Test func aLensThatStaysOpenIsFilledAsTheOtherIs() throws {
        // The lower right of the right one's frame is lost, too wide a gap to close.
        let isLost = { (x: Double, y: Double) in x > 600 && y > 505 }
        func glasses(_ level: @escaping (Double, Double) -> Double, _ face: FaceLandmarks = Self.face) throws -> PeopleParts { try found(Self.segments([.glasses: level]), face: face) }
        let parts = try glasses { Self.isFrame($0, $1) && !isLost($0, $1) ? 0.95 : 0.02 }
        for (x, y) in [(400, 540), (600, 540), (560, 505), (640, 500), (650, 535)] { #expect(at(parts.glasses, x, y) > 240, "glasses at \(x), \(y)") }
        for (x, y) in [(500, 540), (600, 600), (700, 540), (600, 430)] { #expect(at(parts.glasses, x, y) == 0, "none at \(x), \(y)") }
        // Not where next to nothing of it is seen, nor on a turned face.
        let single = try glasses { Self.isFrame($0, $1) && $0 < 535 ? 0.95 : 0.02 }
        #expect(at(single.glasses, 400, 540) > 240 && at(single.glasses, 600, 540) == 0)
        var turned = Self.face
        turned.yaw = 0.9
        let aside = try glasses({ Self.isFrame($0, $1) && !isLost($0, $1) ? 0.95 : 0.02 }, turned)
        #expect(at(aside.glasses, 600, 540) == 0)
    }

    @Test func darkGlassesHideTheEyesAndMisleadNobodyAboutTheLips() throws {
        // The parts of the face are as wild behind them as Vision's can be: eyes on the cheek, lips on the nose.
        let dark = Self.segments([.glasses: { abs(abs($0 - 500) - 100) < 78 && abs($1 - 505) < 58 ? 0.95 : 0.02 }])
        let parts = try found(dark, Self.features { x, y in Self.isIn(x, y, 400, 580, 40, 20) ? .leftIris : Self.isIn(x, y, 500, 620, 60, 26) ? .lips : Self.isLips(x, y) || Self.isEye(x, y, -1) ? .face : nil })
        #expect(parts.eyes.isEmpty && at(parts.skin, 400, 500) < 5)
        #expect(at(parts.lips, 500, 726) > 200 && at(parts.lips, 500, 620) < 5)
        #expect(throws: PeopleParts.Failure.self) { try parts.mask(.eyes, width: 10, height: 10) }
    }

    // MARK: Lips and eyes

    @Test func whatHidesLipsOrAnEyeIsLeftOut() throws {
        // A beard over the lips' sides, and a lock of hair over one eye.
        let parts = try found(Self.segments(), Self.features { x, y in Self.isLips(x, y) && abs(x - 500) > 34 ? .beard : Self.isEye(x, y, 1) ? .hair : nil })
        #expect(at(parts.lips, 500, 726) > 200 && at(parts.lips, 432, 710) < 20 && at(parts.lips, 568, 710) < 20)
        #expect(at(parts.eyes, 400, 500) > 200 && at(parts.eyes, 600, 500) == 0)
    }

    @Test(arguments: [0.04, 0.9]) func lipsInABeardsShadowStay(beard: Double) throws {
        // The parts take most of them for a beard, and the finder that sees single hairs has none there, or has it too.
        let parts = try found(Self.segments([.beard: { Self.isLips($0, $1) ? beard : Self.isFace($0, $1) && $1 > 650 ? 0.95 : 0.02 }]),
                              Self.features { x, y in Self.isLips(x, y) && x < 530 ? .beard : !Self.isLips(x, y) && Self.isFace(x, y) && y > 650 ? .beard : nil })
        #expect(at(parts.lips, 550, 724) > 200)
        #expect(beard < 0.5 ? at(parts.lips, 470, 728) > 200 && at(parts.lips, 440, 712) > 200 : at(parts.lips, 470, 728) < 20)
        #expect(at(parts.lips, 380, 710) == 0)
    }

    @Test func lipsAndEyesTheOutlinesMissAreAdded() throws {
        // The landmarks lie to one side, as on a turned face.
        var face = Self.face
        face.outerLips = face.outerLips.map { CGPoint(x: $0.x - 16, y: $0.y) }
        face.innerLips = []
        face.rightEye = face.rightEye.map { CGPoint(x: $0.x + 12, y: $0.y) }
        let parts = try found(Self.segments(), face: face)
        #expect(at(parts.lips, 560, 712) > 200 && at(parts.lips, 392, 710) < 40)
        #expect(at(parts.eyes, 576, 500) > 200 && at(parts.eyes, 600, 500) > 200)
    }

    @Test func partsThatLieElsewhereChangeNothing() throws {
        // The only lips the parts have are on an ear.
        let plain = try found(Self.segments(), nil), wild = try found(Self.segments(), Self.features { x, y in Self.isIn(x, y, 320, 560, 30, 30) ? .lips : Self.isLips(x, y) ? .face : nil })
        #expect(at(plain.lips, 500, 728) > 200 && wild.lips.data == plain.lips.data)
        // Nearly all without a label, as of a face out of focus: no judge either.
        let blurred = try found(Self.segments(), Self.features { _, _ in .background })
        #expect(blurred.lips.data == plain.lips.data && blurred.eyes.data == plain.eyes.data)
    }

    @Test func aShutEyeHasNothingInTheMask() throws {
        var face = Self.face
        face.leftEye = face.leftEye.map { CGPoint(x: $0.x, y: 250 + ($0.y - 250) * 0.1) }
        let parts = try found(Self.segments(), Self.features { x, y in Self.isEye(x, y, -1) ? abs(y - 505) < 4 ? .leftEyeWhite : .face : nil }, face: face)
        #expect((380...420).allSatisfy { at(parts.eyes, $0, 504) == 0 } && at(parts.eyes, 600, 500) > 200)
    }

    /// Of several faces Vision gives the parts in any order.
    @Test func eachFaceGetsItsOwnParts() {
        let boxes = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 200, y: 20, width: 80, height: 80), CGRect(x: 400, y: 0, width: 50, height: 50)]
        func parts(_ box: CGRect) -> FaceSegments { FaceSegments(box: box.insetBy(dx: -box.width * 0.1, dy: -box.height * 0.1), width: 1, height: 1, labels: [0]) }
        let matched = FaceSegments.matched([parts(boxes[1]), parts(boxes[0])], to: boxes)
        #expect(matched.map { $0?.box.midX } == [50, 240, nil])
    }

    @Test func smallFacesAreAskedAboutEnlarged() throws {
        // A large face, and two small ones, blue and red, the red one over the picture's edge.
        var pixels = [UInt8](repeating: 255, count: 900 * 500 * 4)
        let boxes = [CGRect(x: 840, y: 40, width: 80, height: 100), CGRect(x: 100, y: 50, width: 300, height: 300), CGRect(x: 500, y: 300, width: 60, height: 60)]
        for (box, color) in zip(boxes, [[200, 30, 30], [30, 160, 30], [30, 30, 200]] as [[UInt8]]) {
            for y in Int(box.minY)..<Int(box.maxY) { for x in Int(box.minX)..<min(900, Int(box.maxX)) { for c in 0..<3 { pixels[(y * 900 + x) * 4 + c] = color[c] } } }
        }
        let image = try Self.image(pixels, width: 900, height: 500)
        var asked: [(image: CGImage, boxes: [CGRect])] = []
        // Each face's parts lie a tenth of its width to the right of it and below; the first of the small ones has none.
        let found = FaceSegments.find(in: image, faces: boxes) { shown, faces in
            asked.append((shown, faces))
            return faces.enumerated().map { $0 == 0 && faces.count == 2 ? nil : FaceSegments(box: $1.offsetBy(dx: $1.width * 0.1, dy: $1.width * 0.1), width: 1, height: 1, labels: [UInt8(faces.count)]) }
        }
        try #require(asked.count == 2)
        #expect(asked[0].image === image && asked[0].boxes == [boxes[1]])
        #expect(found[0] == nil && found[1]?.box == boxes[1].offsetBy(dx: 30, dy: 30) && found[1]?.labels == [1])
        let last = try #require(found[2])
        #expect(abs(last.box.minX - 506) < 0.01 && abs(last.box.minY - 306) < 0.01 && abs(last.box.width - 60) < 0.01 && last.labels == [2])
        // On the sheet they are large, whole, and where they are said to be.
        let sheet = asked[1]
        #expect(sheet.boxes.map(\.width) == [320, 320] && sheet.boxes[0].height == 400 && !sheet.boxes[0].intersects(sheet.boxes[1]))
        let shown = try FaceMasks.workingPixels(sheet.image, width: sheet.image.width, height: sheet.image.height)
        func color(_ x: CGFloat, _ y: CGFloat) -> [UInt8] { let i = (Int(y) * sheet.image.width + Int(x)) * 4; return Array(shown[i..<i + 3]) }
        for (box, isIn) in [(sheet.boxes[0], { (c: [UInt8]) in c[0] > 150 && c[1] < 80 }), (sheet.boxes[1], { c in c[2] > 150 && c[1] < 80 })] {
            #expect(isIn(color(box.minX + 12, box.minY + 12)) && isIn(color(box.midX - 100, box.maxY - 12)))
            #expect(color(box.minX - 12, box.midY)[1] > 200 && color(box.midX - 100, box.minY - 12)[1] > 200)
        }
        // Of large faces alone the picture is asked about as it is, and a great many still fit on a sheet.
        asked = []
        _ = FaceSegments.find(in: image, faces: [boxes[1]]) { asked.append(($0, $1)); return $1.map { _ in nil } }
        _ = FaceSegments.find(in: image, faces: (0..<150).map { CGRect(x: $0 * 5, y: 10, width: 40, height: 40) }) { asked.append(($0, $1)); return $1.map { _ in nil } }
        try #require(asked.count == 2)
        #expect(asked[0].image === image && asked[1].boxes.count == 150 && max(asked[1].image.width, asked[1].image.height) <= 4096)
    }

    // MARK: Who is there

    /// A finder that takes for skin what is red, and for hair what is black; blue only where the picture is as it was, with
    /// its green corner on the left, and yellow only where that is so and it has its color and its size.
    static let byColor: PeopleEvidence.Finder = { image in
        let width = image.width, height = image.height
        guard let pixels = try? FaceMasks.workingPixels(image, width: width, height: height) else { return nil }
        var skin = MaskPlane(width: width, height: height), hair = skin
        let isFirst = pixels[1] > 200 && pixels[0] < 60
        for i in 0..<width * height {
            let (r, g, b) = (pixels[i * 4], pixels[i * 4 + 1], pixels[i * 4 + 2])
            if r > 60 && g < 60 && b < 60 || isFirst && b > 200 && g < 60 || isFirst && r > 200 && g > 200 && b < 60 { skin.data[i] = 250 }
            if r < 20, g < 20, b < 20 { hair.data[i] = 250 }
            // Without color red is a dark gray.
            if abs(Int(r) - Int(g)) < 3, abs(Int(g) - Int(b)) < 3, (40...100).contains(r) { skin.data[i] = 250 }
        }
        return PeopleSegments(planes: [.skin: skin, .hair: hair])
    }
    /// 300 × 200 with a green corner, and rectangles of a color each.
    static func scene(_ colors: [([UInt8], CGRect)]) throws -> CGImage {
        var pixels = [UInt8](repeating: 255, count: 300 * 200 * 4)
        for y in 0..<200 { for x in 0..<300 {
            var color: [UInt8] = x < 10 && y < 10 ? [0, 255, 0] : [150, 170, 200]
            for (its, box) in colors where box.contains(CGPoint(x: x, y: y)) { color = its }
            for c in 0..<3 { pixels[(y * 300 + x) * 4 + c] = color[c] }
        } }
        return try image(pixels, width: 300, height: 200)
    }
    private func finders(showsPeople: Bool = false, face: FaceLandmarks? = nil, features: FaceSegments? = nil) -> PeopleParts.Finders {
        .init(segments: Self.byColor, faces: { _ in (face.map { [$0] } ?? [], Later { [] }) }, features: { _, boxes in boxes.map { _ in features } }, showsPeople: { _ in showsPeople })
    }

    @Test func handsAloneGiveSkinAndNoLips() throws {
        let hands = try Self.scene([([200, 40, 40], CGRect(x: 100, y: 60, width: 80, height: 60))])
        for showsPeople in [true, false] {
            // Told by the hands' form, or, close up, by the finder that stands by what it said.
            let parts = try #require(try PeopleParts.find(in: hands, finders: finders(showsPeople: showsPeople)))
            #expect(parts.skin.data[90 * 300 + 140] == 255 && parts.skin.data[20 * 300 + 40] == 0)
            for part in [PeoplePart.lips, .eyes] {
                do { _ = try parts.mask(part, width: 30, height: 20); Issue.record("\(part) without a face") } catch {
                    #expect(error.localizedDescription == "No face was found in the picture. Lips and eyes are found by the face.")
                }
            }
            do { _ = try parts.mask(.hair, width: 30, height: 20); Issue.record("hair on a hand") } catch { #expect(error.localizedDescription == "No hair was found in the picture.") }
        }
    }

    @Test func whatOnlyPassesForSkinIsNobodys() throws {
        // Found in the picture as it is, and not when it is shown in another way.
        let cookie = try Self.scene([([240, 230, 20], CGRect(x: 100, y: 60, width: 80, height: 60))])
        #expect(try PeopleParts.find(in: cookie, finders: finders()) == nil)
        #expect(try PeopleParts.find(in: Self.scene([]), finders: finders(showsPeople: true)) == nil, "nothing to mask, whoever is there")
        // Nor does a face in the leaves make it someone's: one with neither skin nor a mouth of its own.
        let leaves = Self.face.scaled(by: 0.2)
        #expect(try PeopleParts.find(in: Self.scene([]), finders: finders(face: leaves)) == nil)
        #expect(PeopleParts.Failure.nobody.localizedDescription == "No one was found in the picture.")
    }

    @Test func aStatueHasLipsAndNoSkin() throws {
        let none = PeopleSegments(planes: [.skin: Self.plane { _, _ in 0 }, .hair: Self.plane { _, _ in 0 }]), parts = try found(none)
        #expect(at(parts.lips, 500, 728) > 200)
        #expect(parts.skin.isEmpty && parts.hair.isEmpty)
    }

    /// Before it is said that nobody is there, whoever has a face is looked for close up.
    @Test func someoneSmallIsSomeone() throws {
        let picture = try Self.image([UInt8](repeating: 128, count: 800 * 400 * 4), width: 800, height: 400), face = Self.face.scaled(by: 0.2)
        func parts(_ closeUp: UInt8) throws -> PeopleParts? {
            try PeopleParts.find(in: picture, finders: .init(segments: { shown in
                var plane = MaskPlane(width: shown.width, height: shown.height)
                if shown.width < 300 { plane.data = [UInt8](repeating: closeUp, count: plane.data.count) }
                return PeopleSegments(planes: [.skin: plane, .hair: MaskPlane(width: shown.width, height: shown.height)])
            }, faces: { _ in ([face], Later { [] }) }, features: { _, _ in [nil] }, showsPeople: { _ in false }))
        }
        let skin = try #require(try parts(250)).skin
        #expect(skin.data[Int(face.bounds.midY) * 800 + Int(face.bounds.midX)] == 255 && skin.data[Int(face.bounds.midY) * 800 + 600] == 0)
        #expect(try parts(0) == nil)
    }

    /// Someone in the picture whose face the finder misses however it's shown gets their skin and hair by the face; a statue doesn't.
    @Test func aFaceTheFinderMissesIsFoundByItsLook() throws {
        let none = PeopleSegments(planes: [.skin: Self.plane { _, _ in 0 }, .hair: Self.plane { _, _ in 0 }])
        func parts(_ image: CGImage, showsPeople: Bool) throws -> PeopleParts {
            try #require(try PeopleParts.find(in: image, finders: .init(segments: { _ in none }, faces: { _ in ([Self.face], Later { [] }) }, features: { _, _ in [Self.features()] }, showsPeople: { _ in showsPeople })))
        }
        let someone = try parts(Self.image(), showsPeople: true)
        #expect(at(someone.skin, 500, 600) > 200 && at(someone.hair, 500, 130) > 200 && at(someone.skin, 60, 500) < 12)
        #expect(try parts(Self.image(), showsPeople: false).skin.isEmpty, "nobody else says that anyone is there")
        // Of stone, among people in color.
        var pixels = try FaceMasks.workingPixels(Self.image(), width: Self.width, height: Self.height)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let i = (y * Self.width + x) * 4, isWall = !Self.isIn(Double(x * 2), Double(y * 2), 500, 480, 320, 420)
            let gray = UInt8((Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2])) / 3)
            for c in 0..<3 { pixels[i + c] = isWall ? [60, 120, 190][c] : gray }
        } }
        #expect(try parts(Self.image(pixels, width: Self.width, height: Self.height), showsPeople: true).skin.isEmpty)
    }

    @Test func aFinderThatSeesNoBeardIsNotOneThatKnowsNone() throws {
        let haze: (Double, Double) -> Double = { _, _ in 0.03 }, statue = PeopleSegments(planes: Dictionary(uniqueKeysWithValues: Part.allCases.map { ($0, Self.plane { _, _ in 0 }) }))
        for (segments, failure) in [(Self.segments([.beard: haze, .glasses: haze]), PeopleParts.Failure.none), (statue, PeopleParts.Failure.none), (Self.segments(), PeopleParts.Failure.noFinder)] {
            let parts = try found(segments)
            for part in [PeoplePart.beard, .glasses] { #expect(throws: failure(part)) { try parts.mask(part, width: 30, height: 20) } }
        }
    }

    @Test func aPieceNotFoundInTheMirrorIsLeftOut() throws {
        // A cup between two hands, one of them beside it.
        let red: [UInt8] = [200, 40, 40], blue: [UInt8] = [40, 40, 240]
        let table = try Self.scene([(red, CGRect(x: 30, y: 60, width: 60, height: 60)), (blue, CGRect(x: 120, y: 60, width: 40, height: 60)), (red, CGRect(x: 180, y: 60, width: 60, height: 60))])
        #expect(try #require(Self.byColor(table)).planes[.skin]?.data[90 * 300 + 140] == 250)
        let skin = try #require(try PeopleParts.find(in: table, finders: finders(showsPeople: true))).skin
        #expect([(60, 90), (32, 90), (88, 90), (210, 90), (182, 90)].allSatisfy { skin.data[$0.1 * 300 + $0.0] == 255 })
        #expect([(140, 90), (122, 62), (158, 118)].allSatisfy { skin.data[$0.1 * 300 + $0.0] == 0 })
    }

    @Test func aSmallFacesGlassesAreLookedForAgain() throws {
        // The face is a tenth of the picture: seen whole its glasses are a haze, seen by itself they are there.
        let picture = try Self.image([UInt8](repeating: 128, count: 800 * 400 * 4), width: 800, height: 400), box = CGRect(x: 300, y: 100, width: 80, height: 80)
        /// All over at `level`, and glasses between 330 and 350 across of the picture, whose left edge lies at `x0`.
        func segments(_ width: Int, _ height: Int, x0: Int, _ level: UInt8, _ glasses: UInt8) -> PeopleSegments {
            var plane = MaskPlane(width: width, height: height), all = plane
            for i in plane.data.indices { plane.data[i] = (330..<350).contains(x0 + i % width) ? glasses : 0; all.data[i] = level }
            return PeopleSegments(planes: [.skin: all, .hair: all, .glasses: plane])
        }
        let whole = segments(800, 400, x0: 0, 100, 60)
        let closer = try whole.closer(on: [box], in: picture) { part in
            #expect(part.width == 160 && part.height == 160)
            return segments(part.width, part.height, x0: 260, 250, 240)
        }
        let glasses = try #require(closer.planes[.glasses])
        #expect(glasses.data[140 * 800 + 340] == 240 && glasses.data[140 * 800 + 320] == 0 && glasses.data[20 * 800 + 340] == 60, "the haze is left where nobody looked again")
        #expect((60...240).contains(glasses.data[70 * 800 + 340]) && closer.planes[.skin]?.data == whole.planes[.skin]?.data)
        // So it is for everyone in a picture.
        let face = Self.face.scaled(by: 0.5), middle = CGPoint(x: face.bounds.midX, y: face.bounds.midY)
        let parts = try #require(try PeopleParts.find(in: picture, finders: .init(segments: { shown in
            segments(shown.width, shown.height, x0: shown.width == 800 ? 0 : 240, 250, shown.width == 800 ? 0 : 240)
        }, faces: { _ in ([face], Later { [] }) }, features: { _, _ in [nil] }, showsPeople: { _ in false })))
        let row = Int(middle.y) * 800
        let found = try #require(parts.glasses).data
        #expect(found[row + Int(middle.x)] == 255 && found[row + 340] == 0)
        // A large face is seen well enough.
        _ = try whole.closer(on: [CGRect(x: 100, y: 100, width: 200, height: 200)], in: picture) { _ in Issue.record("asked again"); return nil }
    }

    // MARK: Without Vision's own

    @Test func withoutTheFinderAllIsFoundByTheFace() throws {
        let image = try Self.image()
        let parts = try #require(try PeopleParts.find(in: image, finders: .init(segments: { _ in nil }, faces: { _ in ([Self.face], Later { [] }) }, features: { _, _ in Issue.record("asked for"); return [] })))
        #expect(at(parts.skin, 500, 600) > 200 && at(parts.hair, 500, 130) > 200 && at(parts.lips, 500, 728) > 200)
        #expect(parts.beard == nil && parts.glasses == nil)
        do { _ = try PeopleParts.find(in: image, finders: .init(segments: { _ in nil }, faces: { _ in ([], Later { [] }) })); Issue.record("found without a face") } catch {
            #expect(error.localizedDescription == "No face was found in the picture. Skin, hair, lips and eyes are found by the face.")
        }
    }
}
