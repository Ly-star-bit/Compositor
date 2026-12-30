import CoreGraphics
import Testing
@testable import Compositor

/// What has skin's color and is none, taken out of a face's skin: hair and cloth a finder knows by their look, and a flower by
/// its color. And freckles, which keep theirs when the skin's color is evened.
@MainActor struct FaceSkinCorrectionTests {
    nonisolated private static let width = 600, height = 720, face = AutoPortraitTests.face()
    private static let cheek = (x: 170, y: 420), lock = CGRect(x: 380, y: 340, width: 60, height: 150)

    /// `AutoPortraitTests`' face with `color` over `rect`.
    private static func pixels(_ rect: CGRect = .null, _ color: (UInt8, UInt8, UInt8) = (0, 0, 0)) throws -> [UInt8] {
        var pixels = try AutoPortraitTests.image()
        guard !rect.isNull else { return pixels }
        for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) {
            let i = (y * width + x) * 4
            pixels[i] = color.0; pixels[i + 1] = color.1; pixels[i + 2] = color.2
        } }
        return pixels
    }

    /// What a finder says of it: skin all over but in `rect`, which is `part`, or nothing it knows.
    nonisolated private static func segments(_ rect: CGRect, _ part: PeopleSegments.Part? = nil, skin: UInt8 = 255) -> PeopleSegments {
        var planes: [PeopleSegments.Part: MaskPlane] = [:]
        for kind in [PeopleSegments.Part.skin, .hair, .beard] {
            var plane = MaskPlane(width: width, height: height)
            for y in 0..<height { for x in 0..<width {
                let isIn = rect.contains(CGPoint(x: x, y: y))
                plane.data[y * width + x] = kind == .skin ? (isIn ? 0 : skin) : isIn && kind == part ? 255 : 0
            } }
            planes[kind] = plane
        }
        return PeopleSegments(planes: planes)
    }

    private static func corrected(_ pixels: [UInt8], _ found: PeopleSegments?) throws -> (before: FaceMaskSet, after: FaceMaskSet, strange: MaskPlane?) {
        let before = try #require(try FaceMasks.masks(for: [face], over: pixels, width: width, height: height))
        var after = before
        let strange = try after.keepToSkin(by: found, places: [FacePlace(box: face.bounds, frame: FaceFrame(face))], pixels: pixels)
        return (before, after, strange)
    }

    private func value(_ plane: MaskPlane, _ x: Int, _ y: Int) -> Int { Int(plane.data[y * plane.width + x]) }

    @Test func hairOfTheSkinsColorOverACheekIsNoSkin() throws {
        let pixels = try Self.pixels(Self.lock, (216, 168, 140))
        let (before, after, _) = try Self.corrected(pixels, Self.segments(Self.lock, .hair))
        #expect(value(before.skin, 410, 420) > 200, "by its color it is")
        #expect(value(after.skin, 410, 420) < 10)
        #expect(value(after.skin, Self.cheek.x, Self.cheek.y) == value(before.skin, Self.cheek.x, Self.cheek.y))
    }

    @Test func aPaleClothIsNoSkinButWhatTheFinderMissesInTheDarkIs() throws {
        let cloth = try Self.corrected(Self.pixels(Self.lock, (222, 180, 165)), Self.segments(Self.lock))
        #expect(value(cloth.before.skin, 410, 420) > 200 && value(cloth.after.skin, 410, 420) < 10)
        // Half in the dark, the color's word stands.
        var pixels = try Self.pixels()
        for i in 0..<Self.width * Self.height where i % Self.width > 300 { for c in 0..<3 { pixels[i * 4 + c] = UInt8(Double(pixels[i * 4 + c]) * 0.36) } }
        let dark = try Self.corrected(pixels, Self.segments(Self.lock))
        #expect(value(dark.before.skin, 410, 420) > 150 && value(dark.after.skin, 410, 420) == value(dark.before.skin, 410, 420))
    }

    @Test func aBeardIsLeftToItsOwnRule() throws {
        let (before, after, _) = try Self.corrected(Self.pixels(), Self.segments(Self.lock, .beard))
        #expect(value(after.skin, 410, 440) == value(before.skin, 410, 440) && value(before.skin, 410, 440) > 200)
    }

    @Test func aFinderThatDoesntSeeTheFaceIsNotBelieved() throws {
        let (before, after, strange) = try Self.corrected(Self.pixels(), Self.segments(Self.lock, .hair, skin: 0))
        #expect(after.skin.data == before.skin.data && strange == nil)
    }

    /// What is kept clear about lips goes by the face they are in, not by a larger one beside it.
    @Test func aClothAtASmallFacesMouthIsNoSkinBesideALargeFace() throws {
        let cloth = CGRect(x: 470, y: 359, width: 20, height: 10)
        var masks = FaceMaskSet(width: Self.width, height: Self.height)
        masks.boxes = [CGRect(x: 40, y: 60, width: 300, height: 360), CGRect(x: 450, y: 300, width: 60, height: 72)]
        for box in masks.boxes { for y in Int(box.minY)..<Int(box.maxY) { for x in Int(box.minX)..<Int(box.maxX) { masks.skin.data[y * Self.width + x] = 255 } } }
        for y in 350..<356 { for x in 470..<490 { masks.lips.data[y * Self.width + x] = 255 } }
        let pixels = [UInt8](repeating: 0, count: Self.width * Self.height * 4).indices.map { [216, 168, 140, 255][$0 % 4] as UInt8 }
        _ = try masks.keepToSkin(by: Self.segments(cloth), places: masks.boxes.map { FacePlace(box: $0) }, pixels: pixels)
        #expect(value(masks.skin, 480, 364) < 10)
        #expect(value(masks.skin, 480, 340) == 255 && value(masks.skin, 200, 200) == 255)
    }

    /// Petals pass for skin with the finder too.
    @Test func aFlowerHasFarMoreColorThanTheSkin() throws {
        for found in [Self.segments(.null), nil] {
            let (_, after, strange) = try Self.corrected(Self.pixels(Self.lock, (203, 100, 70)), found)
            #expect(value(try #require(strange), 410, 420) > 240)
            #expect(value(after.skin, 410, 420) < 10 && value(after.skin, Self.cheek.x, Self.cheek.y) > 240)
        }
        // Flushed skin is skin, and so is a red spot, for the blemishes to be healed.
        #expect(try Self.corrected(Self.pixels(Self.lock, (222, 150, 128)), Self.segments(.null)).strange == nil)
        #expect(try Self.corrected(Self.pixels(CGRect(x: 400, y: 400, width: 20, height: 20), (203, 100, 70)), Self.segments(.null)).strange == nil)
    }

    /// The lit edge of a face that lies in the dark has far more color than most of it, and is skin.
    @Test func theLitEdgeOfADarkFaceIsNoFlower() throws {
        var pixels = try Self.pixels()
        for i in 0..<Self.width * Self.height where i % Self.width < 370 { for c in 0..<3 { pixels[i * 4 + c] = UInt8(Double(pixels[i * 4 + c]) * 0.2) } }
        var masks = FaceMaskSet(width: Self.width, height: Self.height)
        masks.boxes = [Self.face.bounds]
        for y in 280..<470 { for x in 130..<470 { masks.skin.data[y * Self.width + x] = 255 } }
        #expect(try masks.keepToSkin(by: nil, places: [FacePlace(box: Self.face.bounds, frame: FaceFrame(Self.face))], pixels: pixels) == nil)
    }

    /// The retouch as a whole: no part on the skin shows on the flower, the body's neither.
    @Test func theRetouchLeavesAFlowerAlone() throws {
        let image = try CGImage.of(Self.pixels(Self.lock, (203, 100, 70)), width: Self.width, height: Self.height)
        var options = AutoPortraitOptions()
        options.eyes = false; options.teeth = false; options.lips = false
        let made = try #require(try AutoPortraitBuild.make(image: image, deep: nil, options: options, known: [Self.face],
                                                           finders: .init(segments: { _ in Self.segments(.null) }, features: { _, _ in [nil] })))
        #expect(value(made.masks.skin, 410, 420) < 10 && value(made.masks.skin, Self.cheek.x, Self.cheek.y) > 240)
        #expect(made.body.map { value($0.skin, 410, 420) } ?? 0 < 10)
    }

    @Test func aFreckleKeepsItsColorWhereRednessIsEvened() throws {
        var pixels = try Self.pixels()
        /// A spot in the light and one in the shade of a cheek, each `color` times the skin.
        func spots(_ color: (Double, Double, Double)) throws -> (own: [Double], skin: [Double]) {
            pixels = try Self.pixels()
            for y in 0..<Self.height { for x in 0..<Self.width {
                let i = (y * Self.width + x) * 4, shade = 1 - 0.35 * Double(FaceMasks.smooth(Float(y), 380, 420))
                let isIn = hypot(Double(x) - 180, Double(y) - 350) < 6 || hypot(Double(x) - 180, Double(y) - 450) < 6
                for (c, factor) in [color.0, color.1, color.2].enumerated() { pixels[i + c] = UInt8(min(255, Double(pixels[i + c]) * shade * (isIn ? factor : 1))) }
            } }
            var skin = MaskPlane(width: Self.width, height: Self.height)
            for y in 280..<560 { for x in 120..<220 { skin.data[y * Self.width + x] = 255 } }
            let field = try #require(try FaceMasks.skinColorField(pixels: pixels, skin: skin, sigma: 27, faceWidth: 380, width: Self.width, height: Self.height))
            let copy = try BrushRaster.copy(field), data = try #require(copy.data).assumingMemoryBound(to: UInt8.self)
            /// Blue to green, which the light leaves as it is.
            func ratio(_ x: Int, _ y: Int) -> Double { let p = data + y * copy.bytesPerRow + x * 4; return Double(p[2]) / Double(p[1]) }
            return withExtendedLifetime(copy) { ([ratio(180, 350), ratio(180, 450)], [ratio(150, 350), ratio(150, 450)]) }
        }
        let freckle = try spots((0.93, 0.82, 0.68))
        for (own, skin) in zip(freckle.own, freckle.skin) { #expect(own < skin * 0.88, "\(own) \(skin)") }
        // Blood takes green and blue alike, a pore all three.
        for color in [(0.98, 0.7, 0.72), (0.75, 0.75, 0.75)] {
            let spot = try spots(color)
            for (own, skin) in zip(spot.own, spot.skin) { #expect(abs(own - skin) < 0.02, "\(own) \(skin)") }
        }
    }
}

private extension CGImage {
    /// RGBA bytes as a picture.
    nonisolated static func of(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width * 4 { data[y * context.bytesPerRow + x] = pixels[y * width * 4 + x] } }
        return try #require(context.makeImage())
    }
}
