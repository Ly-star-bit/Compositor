import AppKit
import Testing
@testable import Compositor

/// The body's own skin — as a finder that knows skin by its look gives it, or by its color where it belongs to a body, not in
/// clothes and hair of the same color — and the parts Auto Portrait makes of it.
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

    // MARK: By what a finder sees

    /// A picture with a small face in it and what a finder of skin and hair says of it, put in by hand.
    private struct Scene {
        static let width = 1400, height = 450
        static let tone = (224.0, 172.0, 150.0), empty = MaskPlane(width: width, height: height)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        var skin = empty, hair = empty
        var faces = empty, boxes: [CGRect] = [], frames: [FaceFrame] = []

        /// The wall is of the skin's color too, and the finder knows that it is none.
        init() throws {
            paint(0..<Self.width, 0..<Self.height, 1, skin: 0)
            try addFace(at: 200, 1)
        }
        mutating func paint(_ x: Range<Int>, _ y: Range<Int>, _ light: Double, _ color: (Double, Double, Double) = tone, skin level: UInt8 = 255) {
            for row in y { for column in x {
                let i = row * Self.width + column
                pixels[i * 4] = UInt8(color.0 * light); pixels[i * 4 + 1] = UInt8(color.1 * light); pixels[i * 4 + 2] = UInt8(color.2 * light)
                skin.data[i] = level
            } }
        }
        /// A face 95 pixels wide, its eyes 80 from the top, and the neck under it.
        mutating func addFace(at x: Int, _ light: Double) throws {
            paint(x - 47..<x + 48, 30..<150, light)
            paint(x - 30..<x + 30, 150..<260, light)
            faces = faces.union(try MaskPlane.ellipse(center: CGPoint(x: x, y: 100), radiusX: 46, radiusY: 68, angle: 0, width: Self.width, height: Self.height).blurred(sigma: 2))
            boxes.append(CGRect(x: Double(x) - 47.5, y: 30, width: 95, height: 140))
            frames.append(try #require(FaceFrame(AutoPortraitTests.face(center: CGPoint(x: x * 4, y: 320)).scaled(by: 0.25))))
        }
        var masks: FaceMaskSet {
            let none = Self.empty
            return FaceMaskSet(skin: faces, eyeWhites: none, irises: none, lips: none, teeth: nil, underEyes: none, brows: none, cheeks: none, face: faces,
                               highlights: none, rim: none, blemishes: nil, lids: none, liner: none, lipGloss: none, hair: none, catchlights: none,
                               shine: none, wrinkles: none, aegyo: none, aegyoShade: none, boxes: boxes)
        }
        var segments: PeopleSegments { PeopleSegments(planes: [.skin: skin, .hair: hair]) }
        func found(_ bodies: [BodyPose] = []) throws -> BodySkin.Found? {
            try BodySkin.find(segments: segments, pixels: pixels, masks: masks, frames: frames, bodies: bodies)
        }
    }

    @Test func theFindersSkinIsTakenUpWhereTheFaceLeavesOff() throws {
        var scene = try Scene()
        scene.paint(100..<300, 260..<450, 0.6, skin: 30)              // a jacket of the skin's color, which the finder knows
        scene.paint(230..<260, 160..<250, 1.05, skin: 80)             // a pale collar it isn't sure of
        for y in 200..<260 { for x in 190..<198 { scene.hair.data[y * Scene.width + x] = 255 } }     // a lock of hair over the neck
        let masks = scene.masks, body = try #require(try scene.found())
        #expect(value(body.skin, 215, 230) == 255, "the neck")
        #expect(value(body.skin, 200, 100) == 0, "the face has its own mask")
        #expect(value(body.skin, 194, 230) == 0, "the hair over it")
        #expect(value(body.skin, 200, 330) == 0 && value(body.skin, 233, 200) < 20, "the jacket and the collar")
        #expect(value(body.skin, 700, 200) == 0, "the wall")
        // The two add up to the whole down the jaw, and end where the collar begins.
        let both = masks.skin.adding(body.skin)
        for y in 100..<250 { #expect(value(both, 215, y) > 250, "\(y)") }
        #expect(value(both, 215, 263) < 20)
        // Without skin there is nothing, and without a finder's word on it either.
        scene.skin.data = [UInt8](repeating: 0, count: scene.skin.data.count)
        #expect(try scene.found() == nil)
        #expect(try BodySkin.find(segments: PeopleSegments(planes: [:]), pixels: scene.pixels, masks: masks, frames: scene.frames, bodies: []) == nil)
    }

    /// A hand by itself may be a found face's, by where it is and by its color. A head no face was found for isn't.
    @Test func aLooseHandCountsAHeadWithoutAFaceDoesNot() throws {
        var scene = try Scene()
        scene.paint(420..<480, 300..<360, 1)                                         // a hand
        scene.paint(520..<580, 300..<360, 1, (150, 190, 205))                        // a gray mug taken for one
        scene.paint(1330..<1390, 300..<360, 1)                                       // a hand farther off than arms reach
        scene.paint(700..<790, 60..<170, 1); scene.paint(725..<765, 170..<260, 1)    // a head, turned away, and its neck
        let bare = scene
        for y in 40..<120 { for x in 690..<800 where y < 62 || x > 788 { scene.hair.data[y * Scene.width + x] = 255 } }
        let body = try #require(try scene.found())
        #expect(value(body.skin, 450, 330) == 255 && value(body.skin, 550, 330) == 0 && value(body.skin, 1360, 330) == 0)
        #expect(value(body.skin, 745, 110) == 0 && value(body.skin, 745, 230) == 0)
        // Gentler away from the face, as the forearm of the same person is.
        #expect((175...182).contains(value(body.eased, 450, 330)) && value(body.eased, 200, 175) > 240)
        // Its hair out of sight, the nose Vision gives a body tells it.
        let nose = BodyPose(joints: [.nose: CGPoint(x: 745.0 / 1400, y: 110.0 / 450)]), told = try #require(try bare.found([nose]))
        #expect(value(told.skin, 745, 110) == 0 && value(told.skin, 450, 330) == 255)
        #expect(told.bodies.count == 1)
    }

    @Test func paintedNailsAndDeepShadeAreLeftOut() throws {
        var scene = try Scene()
        scene.paint(420..<520, 280..<400, 1)
        scene.paint(440..<452, 300..<314, 1, (200, 25, 45), skin: 255)     // a painted nail
        scene.paint(490..<520, 280..<400, 0.2)                             // the hand's side in the dark
        let hand = try #require(try scene.found()).skin
        #expect(value(hand, 446, 307) == 0 && value(hand, 432, 307) == 255 && value(hand, 446, 340) == 255)
        #expect(value(hand, 508, 340) == 0)
        // The hand of someone darker isn't in the dark, whoever stands nearest to it.
        var pair = try Scene()
        pair.paint(330..<390, 300..<360, 0.35)
        #expect(value(try #require(try pair.found()).skin, 360, 330) < 128)
        try pair.addFace(at: 900, 0.35)
        #expect(value(try #require(try pair.found()).skin, 360, 330) == 255)
    }

    /// A finder that misses the face's own skin isn't asked about the body's.
    @Test func aFinderThatMissesTheFaceIsNotBelieved() throws {
        var scene = try Scene()
        #expect(try BodySkin.seen(scene.masks, by: scene.segments) == [true])
        scene.paint(150..<250, 30..<140, 1, skin: 60)
        #expect(try BodySkin.seen(scene.masks, by: scene.segments) == [false])
        #expect(try BodySkin.seen(scene.masks, by: PeopleSegments(planes: [.hair: scene.hair])) == [false])
    }

    /// Of two people the finder misses one: they get what goes by the color, and the other keeps what it says of them.
    @Test func whoeverTheFinderMissesIsFoundByTheColor() throws {
        var scene = try Scene()
        try scene.addFace(at: 900, 1)
        let whole = try #require(try scene.found())
        // Nothing of the second is known, and the wall between them is taken for skin by its color.
        for y in 0..<Scene.height { for x in 600..<Scene.width { scene.skin.data[y * Scene.width + x] = 0 } }
        let person = try MaskPlane.ellipse(center: CGPoint(x: 900, y: 150), radiusX: 120, radiusY: 140, angle: 0, width: Scene.width, height: Scene.height)
            .union(.ellipse(center: CGPoint(x: 200, y: 150), radiusX: 120, radiusY: 140, angle: 0, width: Scene.width, height: Scene.height))
        let people = BodySkin.People(person: try person.image(width: Scene.width, height: Scene.height))
        func found(isFace: Bool) throws -> BodySkin.Found? {
            try BodySkin.find(segments: scene.segments, pixels: scene.pixels, masks: scene.masks, frames: scene.frames, bodies: { [] }, people: { people }) { index in
                #expect(index == 1)
                return isFace
            }
        }
        #expect(try BodySkin.seen(scene.masks, by: scene.segments) == [true, false])
        let both = try #require(try found(isFace: true)), one = try #require(try found(isFace: false))
        #expect(value(both.skin, 900, 200) > 200 && value(both.eased, 900, 200) > 150, "the neck of the one it misses")
        #expect(value(one.skin, 900, 200) == 0, "what isn't a face has no neck")
        for (x, y) in [(200, 200), (215, 230), (200, 100), (260, 200), (420, 330)] {
            #expect(value(both.skin, x, y) == value(whole.skin, x, y) && value(one.skin, x, y) == value(whole.skin, x, y), "\(x), \(y)")
        }
    }

    // MARK: Its layers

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
