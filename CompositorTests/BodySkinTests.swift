import AppKit
import Testing
@testable import Compositor

/// The body's own skin — found by its color where it belongs to a body, not in clothes and hair of the same color — and
/// the parts Auto Portrait makes of it.
@MainActor struct BodySkinTests {
    nonisolated static let width = 600, height = 1400
    /// Where the hand is, as Vision's joints would be, 0…1.
    nonisolated static let hand = (0..<12).map { CGPoint(x: (60 + Double($0 % 3) * 25) / 600, y: (1130 + Double($0 / 3) * 25) / 1400) }

    /// A face over a bare neck and chest with a necklace across them, long hair and a coat both of the skin's own color
    /// beside the neck, a bare arm, a blue shirt, and a wall of the skin's color behind.
    nonisolated static func picture(bare: Bool = true) throws -> [UInt8] {
        let face = try AutoPortraitTests.image()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        func paint(_ x: Range<Int>, _ y: Range<Int>, _ color: (Int, Int) -> (Double, Double, Double)) {
            for row in y { for column in x {
                let i = (row * width + column) * 4, c = color(column, row)
                pixels[i] = UInt8(c.0); pixels[i + 1] = UInt8(c.1); pixels[i + 2] = UInt8(c.2)
            } }
        }
        func skin(_ k: Double = 1) -> (Double, Double, Double) { (224 * k, 172 * k, 150 * k) }
        paint(0..<600, 0..<1400) { _, _ in (40, 60, 90) }
        paint(0..<600, 700..<1400) { _, _ in (50, 80, 190) }                                    // a blue shirt
        paint(540..<600, 0..<700) { _, _ in skin() }                                              // a wall of the skin's color
        let covered = (50.0, 80.0, 190.0)
        paint(200..<400, 560..<1000) { _, _ in bare ? skin(0.96) : covered }                      // neck and chest
        paint(200..<400, 860..<866) { _, _ in (120, 100, 60) }                                    // a necklace
        paint(410..<540, 700..<1400) { _, _ in skin(0.6) }                                        // a coat
        paint(400..<410, 700..<1400) { _, _ in bare ? skin(0.45) : covered }                      // and its edge's shade
        paint(110..<200, 560..<900) { x, _ in skin(x / 3 % 2 == 0 ? 1.08 : 0.72) }               // hair
        paint(30..<130, 950..<1250) { _, _ in bare ? skin(0.98) : covered }                       // an arm and its hand
        for y in 0..<720 { for x in 0..<600 {
            // The face, over the neck: where it isn't the backdrop.
            let i = (y * 600 + x) * 4
            let inside = pow((Double(x) - 300) / 190, 2) + pow((Double(y) - 380) / 260, 2) <= 1
            if inside { for c in 0..<3 { pixels[i + c] = face[i + c] } }
        } }
        return pixels
    }

    nonisolated static func people(hands: Bool = true) throws -> BodySkin.People {
        var person = MaskPlane(width: 300, height: 700)
        for y in 0..<700 { for x in 0..<270 { person.data[y * 300 + x] = 255 } }
        return BodySkin.People(person: try person.image(width: 300, height: 700), hands: hands ? [hand] : [])
    }

    nonisolated static func found(bare: Bool = true, hands: Bool = true) throws -> (masks: FaceMaskSet, body: BodySkin.Found?) {
        let pixels = try picture(bare: bare), face = AutoPortraitTests.face()
        var masks = try #require(try FaceMasks.masks(for: face, pixels: pixels, width: width, height: height))
        masks.boxes = [face.bounds]
        return (masks, try BodySkin.find(pixels: pixels, masks: masks, frames: [try #require(FaceFrame(face))], people: try people(hands: hands)))
    }

    private func value(_ plane: MaskPlane, _ x: Int, _ y: Int) -> Int { Int(plane.data[y * plane.width + x]) }

    @Test func theNeckChestAndHandAreSkinTheCoatTheHairAndTheWallAreNot() throws {
        let body = try #require(try Self.found().body)
        #expect(value(body.skin, 300, 780) > 220, "the neck")
        #expect(value(body.skin, 300, 940) > 220, "the chest, past the necklace")
        #expect(value(body.skin, 80, 1150) > 220, "the hand")
        #expect(value(body.skin, 300, 1200) == 0, "the shirt")
        #expect(value(body.skin, 470, 1000) == 0, "a coat of the skin's color")
        #expect(value(body.skin, 155, 740) < 40, "hair of the skin's color")
        #expect(value(body.skin, 570, 300) == 0, "the wall")
        #expect(value(body.skin, 300, 400) == 0, "the face has its own mask")
        // An arm with no joint found on it might be a sleeve: it is left alone.
        #expect(value(try #require(try Self.found(hands: false).body).skin, 80, 1150) == 0)
    }

    @Test func theFacesSkinAndTheBodysAddUpAtTheJaw() throws {
        let (masks, found) = try Self.found(), body = try #require(found)
        let both = masks.skin.adding(body.skin), eased = masks.skin.adding(body.eased)
        for y in 600..<760 { #expect(value(both, 300, y) > 235 && value(eased, 300, y) > 225, "\(y)") }
        // Gentler away from the face, by degrees.
        #expect(value(body.eased, 300, 780) > 220 && (160...200).contains(value(body.eased, 80, 1150)))
        for y in 720..<840 { #expect(abs(value(body.eased, 300, y) - value(body.eased, 300, y + 1)) <= 3, "\(y)") }
    }

    @Test func aCoveredBodyHasNone() throws {
        #expect(try Self.found(bare: false).body == nil)
    }

    /// A photo with a bare body gets the two layers behind its mask; one without gets neither, nor an empty one.
    @Test func theBodysLayersComeWithItsSkinOnly() throws {
        let session = try RetouchPlacementTests.session(), photo = try #require(session.document?.layers.first)
        let image = try #require(photo.asset?.image), marks = [PortraitRetouchNames.bodySmoothingMark, PortraitRetouchNames.bodyToneMark]
        var build = AutoPortraitBuild(masks: try RetouchPlacementTests.masks(), smooth: image, tone: image, faceWidth: 120, bodySmooth: image, bodyTone: image)
        let options = AutoPortraitOptions()
        func made(_ options: AutoPortraitOptions) throws -> [ImageLayer] {
            try build.layers(photo: photo, options: options).filter { layer in marks.contains { layer.name.hasPrefix($0) } }
        }
        #expect(try made(options).isEmpty)
        let plane = build.masks.lips
        build.body = BodySkin.Found(skin: plane, eased: plane.scaled(by: 0.7))
        let layers = try made(options)
        #expect(layers.map { layer in marks.first { layer.name.hasPrefix($0) } } == marks)
        #expect(layers.map(\.blendMode) == [.normal, .color])
        for layer in layers {
            let mask = try #require(layer.mask)
            #expect(mask.placement == nil && mask.isLinked)
            #expect(try FaceMasks.plane(of: mask.asset.image, width: plane.width, height: plane.height).data == build.body?.eased.data)
        }
        var off = options; off.bodySmoothing = false; off.bodyTone = false
        #expect(try made(off).isEmpty)
        var half = options; half.amounts[.bodySmoothing] = 50
        #expect(try made(half)[0].opacity == layers[0].opacity / 2)
    }

    @Test func theFacesLayersAreTheSameWithTheBodyOnOrOff() throws {
        let options = AutoPortraitOptions()
        for part in AutoPortraitPart.allCases where part != .bodySmoothing && part != .bodyTone {
            var off = options; off.bodySmoothing = false; off.bodyTone = false
            #expect(part.opacity(options) == part.opacity(off))
        }
        // One pair of blurs for both copies gives what a pair each did.
        let photo = try RetouchPlacementTests.photo()
        var face = SkinSmoothingSettings(), body = face
        face.texture = 40; body.texture = 90; body.threshold = 12
        let both = try PortraitPixels.smoothed(photo, deep: nil, radius: 9, settings: [face, body])
        #expect(try RetouchPlacementTests.difference(both[0], try PortraitPixels.smoothed(photo, deep: nil, radius: 9, settings: face)).most == 0)
        #expect(try RetouchPlacementTests.difference(both[1], try PortraitPixels.smoothed(photo, deep: nil, radius: 9, settings: body)).most == 0)
    }

    @Test func anOlderRecipeLeavesTheBodyAsItWas() throws {
        let old = try JSONDecoder().decode(PortraitRecipe.self, from: Data(#"{"name":"x","auto":{"strength":70,"parts":{"tone":true}}}"#.utf8))
        let options = try #require(old.auto).options()
        #expect(!options.bodySmoothing && !options.bodyTone && options.smoothing && options.tone)
        #expect(try #require(old.auto).wholePerson.options().bodySmoothing)
        // One that says so either way is taken at its word, and the app's own treat the whole person.
        #expect(!AutoRecipe(parts: ["bodyTone": false]).wholePerson.options().bodyTone)
        #expect(BuiltInRecipes.all.allSatisfy { $0.auto?.options().bodySmoothing == true && $0.auto?.options().bodyTone == true })
        #expect(AutoRecipe(AutoPortraitOptions()).options() == AutoPortraitOptions())
    }

    /// An Update of a retouch made before there were body parts adds them, and leaves the rest as it was tuned.
    @Test func updateAddsTheBodysParts() throws {
        let session = try RetouchPlacementTests.session()
        try RetouchPlacementTests.retouch(session, share: false)
        let folder = try #require(session.autoPortraitFolder), photo = try #require(session.document?.layers.first)
        let index = try #require(session.document?.layers.firstIndex { $0.name.hasPrefix(PortraitRetouchNames.glowMark) })
        session.document?.layers[index].opacity = 0.11
        let before = try #require(session.document?.layers)
        let image = try #require(photo.asset?.image)
        var build = AutoPortraitBuild(masks: try RetouchPlacementTests.masks(), smooth: image, faceWidth: 120, bodySmooth: image, bodyTone: image)
        build.body = BodySkin.Found(skin: build.masks.lips, eased: build.masks.lips)
        let after = EditorSession.refreshedRetouch(before, folder: folder.id, parts: try build.layers(photo: photo, options: AutoPortraitOptions()),
                                                   marks: AutoPortraitPart.allCases.map(\.mark), freshPixels: false)
        let body = after.filter { $0.parentID == folder.id && ($0.name.hasPrefix(PortraitRetouchNames.bodySmoothingMark) || $0.name.hasPrefix(PortraitRetouchNames.bodyToneMark)) }
        #expect(body.count == 2)
        for layer in before { #expect(after.first { $0.id == layer.id } == layer) }
        // Just above the face's smoothing.
        #expect(after.firstIndex { $0.id == body[0].id } == after.firstIndex { $0.name.hasPrefix(PortraitRetouchNames.smoothingMark) }.map { $0 + 1 })
    }
}
