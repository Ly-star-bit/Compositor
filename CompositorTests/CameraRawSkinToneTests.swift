import AppKit
import Testing
@testable import Compositor

/// Camera Raw's Skin Tone: the color found in a face, what one click does, and that the color goes along with the sliders. The
/// people are put in by hand, on pictures of flat colors.
@MainActor struct CameraRawSkinToneTests {
    typealias Color = SIMD3<Double>
    nonisolated private static let fair = Color(222, 172, 150) / 255, brown = Color(142, 92, 68) / 255

    // MARK: Pictures

    /// 240 × 160: someone fair at the left and someone brown at the right, each a face over a yellower body, on gray. Every face has a
    /// red nose, a shiny forehead and a shaded jaw.
    nonisolated static func picture(_ colors: [Color] = [fair, brown]) throws -> CGImage {
        let context = try BrushRaster.context(width: 240, height: 160, mask: false), data = try #require(context.data)
        for y in 0..<160 { for x in 0..<240 {
            let person = x < 120 ? 0 : 1, at = x - (person == 0 ? 60 : 180)
            var c = Color(repeating: 0.45)
            if isSkin(x, y) {
                c = colors[person]
                if y > 70 { c += Color(0, 0.02, -0.07) }
                else if abs(at) < 6, abs(y - 45) < 8 { c += Color(0.06, -0.08, -0.03) }
                else if y < 26 { c += (Color(repeating: 1) - c) * 0.6 }
                else if y > 60 { c *= 0.6 }
                c += Color(repeating: Double((x * 7 + y * 13) % 5 - 2) / 255)
            }
            let levels = (pointwiseMax(pointwiseMin(c, Color(repeating: 1)), .zero) * 255).rounded(.toNearestOrAwayFromZero)
            data.storeBytes(of: SIMD4<UInt8>(SIMD4(levels, 255)), toByteOffset: y * context.bytesPerRow + x * 4, as: SIMD4<UInt8>.self)
        } }
        return try #require(context.makeImage())
    }
    /// The face from 20 to 70 down, the body under it.
    nonisolated private static func isSkin(_ x: Int, _ y: Int) -> Bool {
        let at = abs(x - (x < 120 ? 60 : 180))
        return y >= 20 && y < 70 && at < 22 || y >= 70 && y < 150 && at < 40
    }
    nonisolated static let people: PeopleInPicture = {
        let owners = (0..<160).flatMap { _ in (0..<240).map { UInt8($0 < 120 ? 0 : 1) } }
        return PeopleInPicture(people: [60, 180].map { .init(head: CGRect(x: $0 - 37, y: 8, width: 74, height: 74), point: CGPoint(x: $0, y: 45)) },
                               owners: owners, width: 240, height: 160, size: CGSize(width: 240, height: 160))
    }()
    nonisolated static let one = PeopleInPicture(people: [people.people[0]], owners: [UInt8](repeating: 0, count: 240 * 160), width: 240, height: 160, size: people.size)
    /// Skin where it is, but for `without`.
    nonisolated static func parts(without: Int? = nil) -> PeopleParts {
        var skin = MaskPlane(width: 240, height: 160)
        for y in 0..<160 { for x in 0..<240 where isSkin(x, y) && (x < 120 ? 0 : 1) != without { skin.data[y * 240 + x] = 255 } }
        let none = MaskPlane(width: 240, height: 160)
        return PeopleParts(skin: skin, hair: none, lips: none, eyes: none)
    }
    nonisolated private static func give(_ people: PeopleInPicture, without: Int? = nil, to picture: CameraRawMaskPicture) {
        picture.findParts = { _ in parts(without: without) }
        picture.findPeople = { _ in people }
    }
    private static func found(in image: CGImage? = nil, _ people: PeopleInPicture = people, without: Int? = nil) throws -> CameraRawMaskPicture {
        let picture = CameraRawMaskPicture(try image ?? Self.picture())
        give(people, without: without, to: picture)
        return picture
    }

    /// The panel open on a new Camera Raw layer over the picture, or, as the filter, on the photo.
    private func panel(_ people: PeopleInPicture = people, filter: Bool = false, _ change: (inout CameraRawSettings) -> Void = { _ in }) async throws -> EditorSession {
        let session = EditorSession(), image = try Self.picture()
        session.createDocument(width: image.width, height: image.height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        if filter {
            session.beginFilter(.cameraRaw)
            Self.give(people, to: try #require(session.filterEdit).photo)
        } else {
            session.addAdjustment(.cameraRaw, opensEditor: false)
            try await CameraRawMaskPanelTests.open(session)
            Self.give(people, to: try #require(session.cameraRawMaskEdit).picture)
        }
        var settings = try #require(session.filterEdit).settings
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: true)
        return session
    }
    /// What the Layers panel does when a layer is to be opened. What was found below is handed on; where it isn't, it's put in here.
    private func open(_ session: EditorSession, _ people: PeopleInPicture = people) async throws {
        let id = try #require(session.adjustmentEditingID)
        await session.beginAdjustmentEditing(id)
        Self.give(people, to: try #require(session.cameraRawMaskEdit).picture)
        await session.startSkinTone()
        await session.settleCameraRawMask()
    }
    private func layers(_ session: EditorSession) -> [ImageLayer] { session.document?.layers.filter { $0.adjustment?.kind == .cameraRaw } ?? [] }
    private func tone(_ session: EditorSession) throws -> CameraRawSkinTone { try #require(session.filterEdit?.settings.cameraRaw.skinTone) }
    private static func color(_ c: AdjustmentColor) -> Color { Color(c.red, c.green, c.blue) }
    private static func apart(_ a: Color, _ b: Color) -> Double { let d = a - b; return max(d.max(), -d.min()) * 255 }
    /// The mask on the left face, the right face, the left body and the ground.
    private func grays(_ layer: ImageLayer?) throws -> [Int] {
        let image = try #require(layer?.mask?.asset.image), plane = try FaceMasks.plane(of: image, width: 240, height: 160)
        return [(60, 40), (180, 40), (40, 110), (120, 30)].map { Int(plane.data[$0.1 * 240 + $0.0]) }
    }
    private static let left = [255, 0, 255, 0], right = [0, 255, 0, 0], both = [255, 255, 255, 0]

    // MARK: The color

    /// Not the shine, the shade, the red nose nor the body's yellow, but what most of the face has.
    @Test func theColorIsTheFacesOwn() throws {
        let picture = try Self.found()
        let first = try CameraRawSkinTone.find(in: picture, at: CGPoint(x: 60, y: 100))
        #expect(first.person == 0 && first.point == CGPoint(x: 60, y: 45) && first.bare == [0, 1] && first.group == nil)
        #expect(Self.apart(Self.color(first.color), Self.fair) < 3, "\(first.color)")
        let second = try CameraRawSkinTone.find(in: picture, at: CGPoint(x: 180, y: 100))
        #expect(second.person == 1 && Self.apart(Self.color(second.color), Self.brown) < 3, "\(second.color)")
        // With nobody named, everyone's, each their own; the color of all of them is that of whoever shows the most skin.
        let all = try CameraRawSkinTone.find(in: picture), group = try #require(all.group)
        #expect(all.person == nil && all.point == nil && all.color == first.color && group.people.map(\.color) == [first.color, second.color])
        #expect(group.people.allSatisfy { $0.isAutomatic && !$0.isLeftOut && $0.uniformity == nil } && [0, 1].map(group.point) == Self.people.people.map(\.point))
        // Those who have theirs are passed over, while there's anyone else: where the mask can't be kept to who is left, they are left out.
        let rest = try CameraRawSkinTone.find(in: picture, after: { _ in [0] })
        #expect(rest.person == 1 && rest.group == nil && rest.color == second.color)
        #expect(try CameraRawSkinTone.find(in: picture, keepsMask: true, after: { _ in [0] }).group?.people.map(\.isLeftOut) == [true, false])
        #expect(try CameraRawSkinTone.find(in: picture, after: { Set($0.people.indices) }).group == group)
        // With only one who shows skin it is that one's alone.
        #expect(try CameraRawSkinTone.find(in: Self.found(without: 1), keepsMask: true).group == nil)
        // Whoever shows more of it where the mask is.
        let context = try BrushRaster.context(width: 240, height: 160, mask: true)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 100, y: 0, width: 140, height: 160))
        let half = try #require(context.makeImage())
        #expect(try CameraRawSkinTone.find(in: picture, within: half).person == 1)
        // The only one there is needs no place to be remembered by.
        #expect(try CameraRawSkinTone.find(in: Self.found(Self.one, without: 1)).point == nil)
        // With nobody told apart, all the skin there is.
        #expect(try CameraRawSkinTone.find(in: Self.found(.nobody, without: 1)).person == nil)
    }

    @Test func whereThereIsNoneItSaysSo() throws {
        func failure(_ body: () throws -> Void) -> String? { do { try body(); return nil } catch { return error.localizedDescription } }
        let gray = try Self.picture([Color(repeating: 0.6), Color(repeating: 0.3)])
        let plain = CameraRawMaskPicture(gray)
        plain.findPeople = { _ in Self.one }
        plain.findParts = { _ in
            var parts = Self.parts(without: 1)
            // The body in the picture is yellower: only the face.
            for i in 70 * 240..<160 * 240 { parts.skin.data[i] = 0 }
            return parts
        }
        // The nose is red still, the rest of the face gray.
        #expect(failure { _ = try CameraRawSkinTone.find(in: plain) } == CameraRawSkinTone.Failure.noColor.localizedDescription)
        #expect(failure { _ = try CameraRawSkinTone.find(in: Self.found(without: 1), at: CGPoint(x: 180, y: 45)) }
            == CameraRawMaskPicture.Failure.noneOnPerson(.skin).localizedDescription)
        let nobody = CameraRawMaskPicture(gray)
        nobody.findPeople = { _ in .nobody }
        nobody.findParts = { _ in nil }
        #expect(failure { _ = try CameraRawSkinTone.find(in: nobody) } == PeopleParts.Failure.nobody.localizedDescription)
    }

    /// The sliders carry the color along: a picture of nothing but that color comes out as it does without Skin Tone, whatever
    /// they are, at any size and depth.
    @Test func theColorGoesWithTheSliders() throws {
        let changes: [(String, (inout CameraRawSettings) -> Void)] = [
            ("nothing", { _ in }), ("warmer", { $0.temperature = 40; $0.tint = -15 }), ("darker", { $0.exposure = -0.8; $0.contrast = 30; $0.highlights = -40 }),
            ("shadows", { $0.shadows = 60; $0.blacks = 10 }), ("curve", { $0.curve.shadows = 30; $0.curve.red = [CurvePoint(x: 0, y: 0.1), CurvePoint(x: 1, y: 0.9)] }),
            ("mixer", { $0.mixer.hue[1] = 40; $0.mixer.luminance[1] = -30 }), ("calibration", { $0.calibration.redHue = 50; $0.vibrance = 30 }),
            ("grading", { $0.grading.midtones.hue = 200; $0.grading.midtones.saturation = 40 }),
        ]
        for skin in [Self.fair, Self.brown] { for (name, change) in changes { for (side, scale) in [(64, 1.0), (40, 0.1)] {
            let context = try DeepLayer.context(width: side, height: side), data = try #require(context.data)
            for i in 0..<side * side { data.storeBytes(of: SIMD4<UInt16>((SIMD4(skin, 1) * 65535).rounded(.toNearestOrAwayFromZero)), toByteOffset: i / side * context.bytesPerRow + i % side * 8, as: SIMD4<UInt16>.self) }
            let image = try #require(context.makeImage())
            var raw = CameraRawSettings()
            change(&raw)
            let plain = try CameraRawChainTests.levels(raw.apply(image, scale: scale, sixteenBit: true))
            raw.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: skin.x, green: skin.y, blue: skin.z), uniformity: 100)
            let made = try CameraRawChainTests.levels(raw.apply(image, scale: scale, sixteenBit: true))
            let most = zip(plain, made).map { abs(Double($0) - Double($1)) }.max() ?? 99
            #expect(most < 0.6, "\(name), \(skin), \(side): \(most) levels")
        } } }
    }

    /// Shadows lifts a dark face in a bright picture far more than a picture as dark all over, and the color along with it: skin
    /// that is the color already stays as it is.
    @Test func shadowsGoesByThePicture() throws {
        let skin = SIMD3<UInt8>(107, 79, 66), context = try BrushRaster.context(width: 320, height: 200, mask: false), data = try #require(context.data)
        for y in 0..<200 { for x in 0..<320 {
            let isSkin = (100..<220).contains(x) && (40..<200).contains(y), ground = UInt8(200 + (x * 7 + y * 13) % 9)
            data.storeBytes(of: isSkin ? SIMD4(skin, 255) : SIMD4(ground, ground, ground, 255), toByteOffset: y * context.bytesPerRow + x * 4, as: SIMD4<UInt8>.self)
        } }
        let image = try #require(context.makeImage())
        for shadows in [60.0, 100, -50] {
            var raw = CameraRawSettings()
            raw.exposure = 0.2
            raw.shadows = shadows
            let plain = try CameraRawChainTests.levels(raw.apply(image))
            raw.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 107.0 / 255, green: 79.0 / 255, blue: 66.0 / 255), uniformity: 100)
            let made = try CameraRawChainTests.levels(raw.apply(image)), at = (120 * 320 + 160) * (plain.count / (320 * 200))
            let most = (0..<3).map { abs(Double(plain[at + $0]) - Double(made[at + $0])) }.max() ?? 99
            #expect(most <= 3, "\(shadows): \(most) levels")
        }
    }

    /// Skin of other colors comes to the target as far as a point color with that much Uniformity would draw it.
    @Test func itDrawsAsAPointColorDoes() throws {
        let image = try Self.picture()
        var tone = CameraRawSettings(), point = tone
        let color = AdjustmentColor(red: Self.fair.x, green: Self.fair.y, blue: Self.fair.z)
        tone.skinTone = CameraRawSkinTone(color: color, uniformity: 50)
        point.mixer.points = [CameraRawPointColor(uniformity: 40)]
        point.mixer.points[0].pick(red: color.red, green: color.green, blue: color.blue)
        let made = try CameraRawChainTests.levels(tone.apply(image)), plain = try CameraRawChainTests.levels(image)
        #expect(try made == CameraRawChainTests.levels(point.apply(image)) && made != plain)
        #expect(!tone.isIdentity && tone.adjustsColor && !tone.adjustsMixer)
        // Turned all the way down it changes nothing.
        tone.skinTone?.uniformity = 0
        #expect(try tone.isIdentity && CameraRawChainTests.levels(tone.apply(image)) == plain)
        // It comes before the colors picked by hand, all eight of which are still drawn.
        tone.skinTone?.uniformity = 50
        tone.mixer.points = (0..<8).map { CameraRawPointColor(hue: 160 - Double($0) * 20, saturation: 0.3, luminance: 0.6, uniformity: 20, reachesPick: true) }
        point.mixer.points += tone.mixer.points
        let nine = try CameraRawChainTests.levels(tone.apply(image))
        tone.mixer.points.removeLast()
        #expect(try nine != CameraRawChainTests.levels(tone.apply(image)))
        #expect(tone.ahead(ofPoint: 0).skinTone != nil && tone.ahead(of: .red).skinTone == nil)
    }

    // MARK: One click

    @Test func oneClickMasksTheSkinAndEvensIt() async throws {
        let session = try await panel(Self.one), before = try #require(layers(session).first), steps = try #require(session.filterEdit).settingsPast.count
        await session.evenSkinTone()
        let edit = try #require(session.filterEdit), masks = try #require(session.cameraRawMaskEdit)
        #expect(try tone(session).isAutomatic && tone(session).uniformity == 50 && Self.apart(Self.color(tone(session).color), Self.fair) < 3)
        #expect(edit.settingsPast.count == steps + 1 && !edit.findsSkinTone && edit.skinToneMessage == nil && masks.finding == nil && masks.search == nil && !masks.showsMask)
        #expect(layers(session).count == 1 && masks.recipe.shape?.kind == .skin && masks.recipe.shape?.person == nil && !session.goesByOneOfSeveral)
        #expect(layers(session)[0].adjustment?.cameraRaw.skinTone == edit.settings.cameraRaw.skinTone)
        let made = layers(session)[0].mask
        // Both of it one step, back and forth.
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(edit.settings.cameraRaw.skinTone == nil && layers(session)[0].mask == nil && masks.recipe == CameraRawMaskRecipe())
        session.redoFilterChange()
        await session.settleCameraRawMask()
        #expect(edit.settings.cameraRaw.skinTone != nil && layers(session)[0].mask == made)
        // The nose comes closer to the cheeks, the ground stays.
        let shown = try BrushRaster.copy(SnapshotCompositor.composite(try #require(session.projectSnapshot()))), was = try BrushRaster.copy(Self.picture())
        func at(_ context: CGContext, _ x: Int, _ y: Int) -> Color {
            let p = context.data!.assumingMemoryBound(to: UInt8.self) + y * context.bytesPerRow + x * 4
            return Color(Double(p[0]), Double(p[1]), Double(p[2])) / 255
        }
        func far(_ context: CGContext) -> Double { let nose = at(context, 60, 45), cheek = at(context, 74, 45); return abs((nose.x - nose.y) - (cheek.x - cheek.y)) }
        #expect(far(shown) < far(was) * 0.75, "\(far(shown)) \(far(was))")
        #expect(at(shown, 120, 30) == at(was, 120, 30))
        session.cancelFilter()
        #expect(layers(session) == [before])
    }

    @Test func inAGroupEveryoneGoesInOneLayer() async throws {
        let session = try await panel(), edit = try #require(session.filterEdit), steps = edit.settingsPast.count
        await session.evenSkinTone()
        #expect(try grays(layers(session)[0]) == Self.both && layers(session).count == 1 && !session.goesByOneOfSeveral && edit.settingsPast.count == steps + 1)
        func people() throws -> [SkinToneGroup.Person] { try #require(tone(session).group).people }
        #expect(try Self.apart(Self.color(#require(people()[0].color)), Self.fair) < 3 && Self.apart(Self.color(#require(people()[1].color)), Self.brown) < 4)
        // The slider is everyone's, but for whoever is given an amount of their own.
        session.setSkinToneUniformity(70)
        session.chooseInSkinTone(1)
        #expect(edit.chosenInSkinTone?.index == 1)
        session.setSkinToneUniformity(20)
        session.chooseInSkinTone(nil)
        session.setSkinToneUniformity(80)
        #expect(try people().map { try tone(session).uniformity(of: $0) } == [80, 20])
        session.chooseInSkinTone(1)
        session.setSkinToneUniformity(nil)
        #expect(try people().map { try tone(session).uniformity(of: $0) } == [80, 80])
        // Left out, their skin stays as it is, and the others' goes on being evened.
        func shown() throws -> CGContext { try BrushRaster.copy(SnapshotCompositor.composite(try #require(session.projectSnapshot()))) }
        func nose(_ context: CGContext, _ x: Int) -> SIMD3<Int> {
            let p = context.data!.assumingMemoryBound(to: UInt8.self) + 45 * context.bytesPerRow + x * 4
            return SIMD3(Int(p[0]), Int(p[1]), Int(p[2]))
        }
        let was = try BrushRaster.copy(Self.picture()), all = try shown()
        #expect([60, 180].allSatisfy { nose(all, $0) != nose(was, $0) })
        session.leaveOutOfSkinTone(true)
        let one = try shown()
        #expect(nose(one, 60) == nose(all, 60) && nose(one, 180) == nose(was, 180))
        #expect(try people().map { try tone(session).uniformity(of: $0) } == [80, 0] && tone(session).adjusts)
        session.leaveOutOfSkinTone(false)
        #expect(try nose(shown(), 180) == nose(all, 180))
        // It's all kept, and there with the panel open again.
        session.chooseInSkinTone(0)
        session.setSkinToneUniformity(35)
        let made = try tone(session)
        await session.commitFilter()
        #expect(layers(session)[0].adjustment?.cameraRaw.skinTone == made)
        try await CameraRawMaskPanelTests.open(session)
        #expect(try tone(session) == made && session.filterEdit?.chosenInSkinTone == nil && session.cameraRawMaskEdit?.peopleSearch != nil)
        session.removeSkinTone()
        #expect(session.filterEdit?.settings.cameraRaw.skinTone == nil && session.filterEdit?.skinTonePerson == nil)
        session.cancelFilter()
        #expect(layers(session)[0].adjustment?.cameraRaw.skinTone == made)
    }

    /// The eyedropper picks for whoever is chosen, or for whoever it is on; Auto takes it back, for one or for all.
    @Test func eachCanGoByAnotherColor() async throws {
        let session = try await panel()
        await session.evenSkinTone()
        let edit = try #require(session.filterEdit), found = try #require(tone(session).group)
        func people() throws -> [SkinToneGroup.Person] { try #require(tone(session).group).people }
        let body = Self.brown + Color(0, 0.02, -0.07)
        edit.samplesSkinTone = true
        session.sampleSkinTone(at: CGPoint(x: 180, y: 110))
        #expect(try edit.chosenInSkinTone == nil && !people()[1].isAutomatic && Self.apart(Self.color(#require(people()[1].color)), body) < 4)
        #expect(try people()[0] == found.people[0])
        // For whoever is chosen, wherever it is.
        session.chooseInSkinTone(1)
        edit.samplesSkinTone = true
        session.sampleSkinTone(at: CGPoint(x: 60, y: 45))
        #expect(try people()[0] == found.people[0] && !people()[1].isAutomatic && Self.apart(Self.color(#require(people()[1].color)), body) > 20)
        // Someone else's is theirs; who is left out is in again with a color.
        session.chooseInSkinTone(0)
        #expect(!edit.samplesSkinTone)
        session.leaveOutOfSkinTone(true)
        edit.samplesSkinTone = true
        session.sampleSkinTone(at: CGPoint(x: 40, y: 110))
        #expect(try !people()[0].isAutomatic && !people()[0].isLeftOut && !people()[1].isAutomatic)
        session.setSkinToneUniformity(30)
        await session.findSkinToneAgain()
        #expect(try people()[0].isAutomatic && people()[0].color == found.people[0].color && people()[0].uniformity == 30 && !people()[1].isAutomatic)
        #expect(edit.chosenInSkinTone?.index == 0 && !edit.samplesSkinTone && !edit.findsSkinTone)
        session.chooseInSkinTone(nil)
        await session.findSkinToneAgain()
        #expect(try people()[1] == found.people[1] && people()[0].uniformity == 30 && layers(session).count == 1)
        session.cancelFilter()
    }

    /// The mask kept to one of them makes it that one's, and to all of them everyone's again.
    @Test func itFollowsWhoseTheMaskIs() async throws {
        let session = try await panel()
        await session.evenSkinTone()
        session.setSkinToneUniformity(70)
        session.chooseInSkinTone(1)
        session.setSkinToneUniformity(25)
        let edit = try #require(session.filterEdit), before = try tone(session), steps = edit.settingsPast.count
        await session.keepCameraRawMask(to: 1)
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == Self.right && tone(session).group == nil && tone(session).uniformity == 25 && edit.chosenInSkinTone == nil)
        #expect(try Self.apart(Self.color(tone(session).color), Self.brown) < 4 && session.goesByOneOfSeveral)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == Self.both && tone(session) == before && edit.settingsPast.count == steps)
        session.redoFilterChange()
        await session.settleCameraRawMask()
        await session.keepCameraRawMask(to: nil)
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == Self.both && tone(session).group?.people.count == 2 && !session.goesByOneOfSeveral)
        // A color picked for one stays with the one it was picked for.
        session.chooseInSkinTone(0)
        edit.samplesSkinTone = true
        session.sampleSkinTone(at: CGPoint(x: 40, y: 110))
        let picked = try #require(tone(session).group?.people[0].color)
        await session.keepCameraRawMask(to: 1)
        await session.settleCameraRawMask()
        #expect(try tone(session).isAutomatic && Self.apart(Self.color(tone(session).color), Self.brown) < 4)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        await session.keepCameraRawMask(to: 0)
        await session.settleCameraRawMask()
        #expect(try !tone(session).isAutomatic && tone(session).color == picked)
        // One picked for a single person stays also when the mask goes to another.
        await session.keepCameraRawMask(to: 1)
        await session.settleCameraRawMask()
        #expect(try tone(session).color == picked)
        session.cancelFilter()
    }

    /// A layer that evens one person's skin, as they were made before, takes in the others on request, with what was set for that one.
    @Test func oneLayerTakesInEveryone() async throws {
        let session = try await panel()
        await session.makeCameraRawMask(.skin)
        await session.settleCameraRawMask()
        await session.cameraRawMaskEdit?.peopleSearch?.value
        await session.keepCameraRawMask(to: 1)
        await session.settleCameraRawMask()
        await session.evenSkinTone()
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == Self.right && tone(session).group == nil && session.goesByOneOfSeveral)
        let edit = try #require(session.filterEdit)
        session.setSkinToneUniformity(65)
        edit.samplesSkinTone = true
        session.sampleSkinTone(at: CGPoint(x: 180, y: 110))
        let one = try tone(session), steps = edit.settingsPast.count
        await session.evenEveryone()
        await session.settleCameraRawMask()
        let group = try #require(tone(session).group)
        #expect(try grays(layers(session)[0]) == Self.both && layers(session).count == 1 && !session.goesByOneOfSeveral && edit.settingsPast.count == steps + 1)
        #expect(try tone(session).uniformity == 65 && group.people[1].color == one.color && !group.people[1].isAutomatic && group.people[0].isAutomatic)
        #expect(try Self.apart(Self.color(#require(group.people[0].color)), Self.fair) < 3)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == Self.right && tone(session) == one)
        await session.commitFilter()

        // With a layer for each, neither asks for the others.
        session.addAdjustment(.cameraRaw, opensEditor: false)
        try await CameraRawMaskPanelTests.open(session)
        Self.give(Self.people, to: try #require(session.cameraRawMaskEdit).picture)
        await session.evenSkinTone()
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[1]) == Self.left && tone(session).group == nil && !session.goesByOneOfSeveral)
        session.cancelFilter()
    }

    /// A layer that does something already, to all of the picture, is left alone: the skin gets one of its own right above it.
    @Test func aLayerInUseKeepsToItself() async throws {
        let session = try await panel(Self.one) { $0.exposure = 0.3 }
        let below = try #require(layers(session).first?.id)
        session.addSkinFolder(around: below)
        await session.evenSkinTone()
        #expect(session.filterEdit == nil && layers(session).count == 2)
        try await open(session, Self.one)
        let made = layers(session)
        #expect(made[0].id == below && made[0].adjustment?.cameraRaw.exposure == 0.3 && made[0].mask == nil && made[0].adjustment?.cameraRaw.skinTone == nil)
        #expect(made[1].parentID == made[0].parentID && made[1].adjustment?.cameraRaw.exposure == 0 && made[1].adjustment?.cameraRaw.skinTone != nil && made[1].mask != nil)
        #expect(session.document?.layers.firstIndex { $0.id == made[1].id } == (session.document?.layers.firstIndex { $0.id == below } ?? -9) + 1)
        // On skin alone, it goes in there with the rest.
        session.removeSkinTone()
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw.exposure = -0.2
        session.updateFilter(settings, preview: true)
        await session.evenSkinTone()
        #expect(layers(session).count == 2 && session.filterEdit?.settings.cameraRaw.exposure == -0.2 && session.filterEdit?.settings.cameraRaw.skinTone != nil)
        await session.commitFilter()
        #expect(layers(session)[1].adjustment?.cameraRaw.skinTone != nil)
    }

    /// A mask that was there on a layer with nothing set keeps what it leaves out.
    @Test func aMaskThereIsLeavesOnlyItsSkin() async throws {
        let session = try await panel()
        await session.makeCameraRawMask(.linear)
        session.changeCameraRawMask { $0.start = CGPoint(x: 150, y: 0); $0.end = CGPoint(x: 140, y: 0) }
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == [0, 255, 0, 0])
        await session.evenSkinTone()
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == Self.right && layers(session).count == 1)
        #expect(try Self.apart(Self.color(tone(session).color), Self.brown) < 4)
        session.cancelFilter()
    }

    /// Nor does one that is of something else than skin come to nothing: it says there is none, and stays.
    @Test func aMaskWithoutSkinStays() async throws {
        let session = try await panel()
        func refuses(_ what: String) async throws {
            let masks = try #require(session.cameraRawMaskEdit), was = masks.recipe
            await session.evenSkinTone()
            #expect(masks.recipe == was && layers(session).count == 1 && session.filterEdit?.settings.cameraRaw.skinTone == nil, "\(what)")
            #expect(session.filterEdit?.skinToneMessage == CameraRawSkinTone.Failure.outside.localizedDescription, "\(what)")
        }
        await session.makeCameraRawMask(.skin)
        session.invertCameraRawMask()
        await session.settleCameraRawMask()
        try await refuses("the rest")
        await session.makeCameraRawMask(.linear)
        session.changeCameraRawMask { $0.start = CGPoint(x: 0, y: 14); $0.end = CGPoint(x: 0, y: 18); $0.isInverted = false }
        await session.settleCameraRawMask()
        if try grays(layers(session)[0]) != [0, 0, 0, 0] { session.changeCameraRawMask { $0.isInverted.toggle() }; await session.settleCameraRawMask() }
        try await refuses("above them")
        // In use, the layer is left alone with its mask, and the skin gets one of its own.
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw.exposure = 0.4
        session.updateFilter(settings, preview: true)
        await session.evenSkinTone()
        try await open(session)
        #expect(try layers(session).count == 2 && layers(session)[0].adjustment?.cameraRaw.skinTone == nil && grays(layers(session)[1]) == Self.both)
        #expect(try tone(session).group != nil)
        session.cancelFilter()
        // A little of the skin is enough, where it is all the mask is of.
        let picture = try Self.found(), context = try BrushRaster.context(width: 240, height: 160, mask: true)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 175, y: 40, width: 10, height: 10))
        #expect(try CameraRawSkinTone.find(in: picture, within: try #require(context.makeImage())).person == 1)
    }

    /// The mask turned off, the layer would even everything of that color.
    @Test func aMaskTurnedOffIsOnAgain() async throws {
        let session = try await panel()
        await session.makeCameraRawMask(.skin)
        await session.settleCameraRawMask()
        await session.cameraRawMaskEdit?.peopleSearch?.value
        await session.keepCameraRawMask(to: 1)
        await session.commitFilter()
        #expect(try grays(layers(session)[0]) == Self.right)
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
        session.document?.layers[index].mask?.isEnabled = false
        try await CameraRawMaskPanelTests.open(session)
        Self.give(Self.people, to: try #require(session.cameraRawMaskEdit).picture)
        await session.evenSkinTone()
        await session.settleCameraRawMask()
        #expect(layers(session)[0].mask?.isEnabled == true)
        #expect(try grays(layers(session)[0]) == Self.right && Self.apart(Self.color(tone(session).color), Self.brown) < 4)
        session.cancelFilter()
    }

    /// A mask put together says no more whose it is once the panel has closed: it shows.
    @Test func aMaskPutTogetherIsOfWhoItShows() async throws {
        let session = try await panel()
        await session.makeCameraRawMask(.linear)
        session.changeCameraRawMask { $0.start = CGPoint(x: 150, y: 0); $0.end = CGPoint(x: 140, y: 0) }
        await session.settleCameraRawMask()
        await session.evenSkinTone()
        await session.commitFilter()
        #expect(layers(session)[0].adjustment?.cameraRawMask == nil && layers(session)[0].adjustment?.cameraRaw.skinTone != nil)

        // Auto, and OK while it is on.
        try await CameraRawMaskPanelTests.open(session)
        Self.give(Self.people, to: try #require(session.cameraRawMaskEdit).picture)
        #expect(try Self.apart(Self.color(tone(session).color), Self.brown) < 4)
        try #require(session.filterEdit).samplesSkinTone = true
        session.sampleSkinTone(at: CGPoint(x: 180, y: 110))
        #expect(try !tone(session).isAutomatic)
        let click = Task { await session.findSkinToneAgain() }
        while session.filterEdit?.findsSkinTone != true { await Task.yield() }
        await session.commitFilter()
        await click.value
        let kept = try #require(layers(session)[0].adjustment?.cameraRaw.skinTone)
        #expect(kept.isAutomatic && Self.apart(Self.color(kept.color), Self.brown) < 4, "\(kept.color)")

        // So does a mask of everyone's skin put over it.
        try await CameraRawMaskPanelTests.open(session)
        Self.give(Self.people, to: try #require(session.cameraRawMaskEdit).picture)
        await session.makeCameraRawMask(.skin, .intersect)
        await session.settleCameraRawMask()
        #expect(try grays(layers(session)[0]) == Self.right && Self.apart(Self.color(tone(session).color), Self.brown) < 4)
        await session.commitFilter()

        // And whoever is evened by one isn't the next.
        session.addAdjustment(.cameraRaw, opensEditor: false)
        try await CameraRawMaskPanelTests.open(session)
        Self.give(Self.people, to: try #require(session.cameraRawMaskEdit).picture)
        await session.evenSkinTone()
        #expect(try grays(layers(session)[1]) == Self.left && !session.goesByOneOfSeveral)
        session.cancelFilter()
    }

    @Test func theFilterLeavesItInALayer() async throws {
        let session = try await panel(Self.one, filter: true)
        #expect(session.skinToneProblem == nil)
        await session.evenSkinTone()
        #expect(session.filterEdit == nil && layers(session).count == 1)
        let name = layers(session)[0].name
        session.undo(); session.redo()
        #expect(layers(session).map(\.name) == [name] && name != AdjustmentKind.cameraRaw.title)
        session.adjustmentEditingID = layers(session)[0].id
        try await open(session, Self.one)
        #expect(layers(session).count == 1 && session.filterEdit?.settings.cameraRaw.skinTone != nil && layers(session)[0].mask != nil)
        await session.commitFilter()

        // With something set, that goes in one layer and the skin in the next.
        let busy = try await panel(Self.one, filter: true) { $0.temperature = 20 }
        await busy.evenSkinTone()
        #expect(layers(busy).count == 2)
        try await open(busy, Self.one)
        #expect(layers(busy)[0].adjustment?.cameraRaw.temperature == 20 && layers(busy)[0].mask == nil && layers(busy)[1].adjustment?.cameraRaw.skinTone != nil)
        busy.cancelFilter()

        // Of several people, all in that one layer.
        let group = try await panel(filter: true)
        await group.evenSkinTone()
        try await open(group)
        #expect(try layers(group).count == 1 && grays(layers(group)[0]) == Self.both && tone(group).group?.people.count == 2)
        group.cancelFilter()

        // Nobody there: it says so, and nothing is made.
        let empty = try await panel(Self.one, filter: true)
        let photo = try #require(empty.filterEdit).photo
        photo.findParts = { _ in nil }
        await empty.evenSkinTone()
        #expect(layers(empty).isEmpty && empty.filterEdit?.skinToneMessage != nil && empty.filterEdit?.findsSkinTone == false)
        empty.cancelFilter()
        // Not where nothing can be left in a layer.
        let turned = try await panel(Self.one, filter: true) { $0.geometry.rotate = 3 }
        #expect(turned.skinToneProblem != nil)
        await turned.evenSkinTone()
        #expect(layers(turned).isEmpty && turned.filterEdit != nil)
        turned.cancelFilter()
    }

    @Test func okWaitsForItAndUndoTakesItAllBack() async throws {
        let session = try await panel(Self.one), before = try #require(session.document?.layers)
        let click = Task { await session.evenSkinTone() }
        while session.filterEdit?.findsSkinTone != true { await Task.yield() }
        await session.commitFilter()
        await click.value
        #expect(session.filterEdit == nil && layers(session).count == 1 && layers(session)[0].adjustment?.cameraRaw.skinTone != nil)
        #expect(try grays(layers(session)[0])[0] == 255)
        session.undo()
        #expect(session.document?.layers == before)
    }

    @Test func theEyedropperWantsAColor() async throws {
        let session = try await panel(Self.one)
        let edit = try #require(session.filterEdit)
        edit.samplesSkinTone = true
        #expect(!edit.picksSkinTone, "nothing to pick for yet")
        session.sampleSkinTone(at: CGPoint(x: 60, y: 45))
        #expect(edit.settings.cameraRaw.skinTone == nil)
        await session.evenSkinTone()
        edit.samplesPointColor = true
        edit.samplesSkinTone = false
        edit.samplesSkinTone = true
        #expect(edit.picksSkinTone && !edit.samplesPointColor)
        let was = try tone(session)
        session.sampleSkinTone(at: CGPoint(x: 120, y: 30))
        #expect(try tone(session) == was && edit.skinToneMessage != nil)
        session.sampleSkinTone(at: CGPoint(x: 300, y: 30))
        #expect(try tone(session) == was)
        session.sampleSkinTone(at: CGPoint(x: 40, y: 110))
        #expect(try tone(session) != was && edit.skinToneMessage == nil)
        session.removeSkinTone()
        #expect(edit.settings.cameraRaw.skinTone == nil && !edit.samplesSkinTone && layers(session)[0].mask != nil)
        session.undoFilterChange()
        #expect(edit.settings.cameraRaw.skinTone != nil)
        // It goes with any other tool that takes clicks, and with Skin Tone.
        for arm in [{ $0.targetsCameraRawCurve = true }, { $0.targetsCameraRawMixer = true }, { $0.samplesPointColor = true },
                    { $0.samplesWhiteBalance = true }, { $0.samplesDefringe = true }] as [(FilterEdit) -> Void] {
            edit.samplesSkinTone = true
            #expect(!edit.targetsCameraRawCurve && !edit.targetsCameraRawMixer && !edit.samplesPointColor && !edit.samplesWhiteBalance && !edit.samplesDefringe)
            arm(edit)
            #expect(!edit.samplesSkinTone)
        }
        edit.samplesSkinTone = true
        session.resetCameraRaw(.color)
        #expect(edit.settings.cameraRaw.skinTone == nil && !edit.picksSkinTone)
        await session.evenSkinTone()
        #expect(edit.settings.cameraRaw.skinTone != nil && !edit.samplesSkinTone)
        session.cancelFilter()
    }

    // MARK: Kept, and not given away

    /// It's one person's: no preset, grade or recipe takes it along, and none put on here takes it away.
    @Test func itStaysWithItsLayer() async throws {
        let session = try await panel(Self.one)
        await session.evenSkinTone()
        let mine = try tone(session)
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw.vibrance = 12
        session.updateFilter(settings, preview: true)
        let raw = try #require(session.filterEdit).settings.cameraRaw
        #expect(CameraRawPreset(name: "Color", sections: [.color], settings: raw).settings.skinTone == nil && session.cameraRawForPreset?.skinTone == nil)
        #expect(GradeRecipe(settings: raw).settings.skinTone == nil && raw.onAnotherPhoto(keeping: CameraRawGeometrySettings()).skinTone == nil)
        var other = CameraRawSettings()
        other.vibrance = -30
        session.applyCameraRawPreset(CameraRawPreset(name: "Quiet", sections: [.color], settings: other))
        #expect(session.filterEdit?.settings.cameraRaw.vibrance == -30 && session.cameraRawPresetInUse != nil)
        #expect(try tone(session) == mine)
        await session.commitFilter()
        #expect(session.lastCameraRaw?.vibrance == -30 && session.lastCameraRaw?.skinTone == nil)
        try await CameraRawMaskPanelTests.open(session)
        session.applyLastCameraRaw()
        #expect(try tone(session) == mine)
        session.cancelFilter()
        // With nothing else set there's no grade to remember.
        let plain = try await panel(Self.one)
        await plain.evenSkinTone()
        await plain.commitFilter()
        #expect(plain.lastCameraRaw == nil)
    }

    @Test func onlyItTakesTheVersion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SkinTone-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try await panel(Self.one) { $0.exposure = 0.2 }
        await session.commitFilter()
        func saved() async throws -> [String: Any] {
            _ = try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
            return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url.appendingPathComponent("manifest.json"))) as? [String: Any])
        }
        let plain = try await saved()
        #expect(plain["version"] as? Int == 28 && !"\(plain)".contains("skinTone"))
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
        let tone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.6, blue: 0.5), uniformity: 65, isAutomatic: false)
        session.document?.layers[index].adjustment?.cameraRaw.skinTone = tone
        var manifest = try await saved()
        #expect(manifest["version"] as? Int == 33)
        #expect(try await ProjectStore.shared.load(from: url).manifest.layers[index].adjustment?.cameraRaw.skinTone == tone)
        manifest["version"] = 32
        try JSONSerialization.data(withJSONObject: manifest).write(to: url.appendingPathComponent("manifest.json"))
        await #expect(throws: (any Error).self) { _ = try await ProjectStore.shared.load(from: url) }
        // Out of range it's refused with the project, without a color as well; the rest may be left out.
        for (given, opens) in [(#"{"color":{"red":0.8,"green":0.6,"blue":0.5}}"#, true), (#"{"color":{"red":0.8,"green":0.6,"blue":0.5},"uniformity":130}"#, false),
                               (#"{"color":{"red":1.8,"green":0.6,"blue":0.5}}"#, false), (#"{"uniformity":30}"#, false)] {
            var layers = try #require(manifest["layers"] as? [[String: Any]]), adjustment = try #require(layers[index]["adjustment"] as? [String: Any])
            var raw = try #require(adjustment["cameraRawSettings"] as? [String: Any])
            raw["skinTone"] = try JSONSerialization.jsonObject(with: Data(given.utf8))
            adjustment["cameraRawSettings"] = raw
            layers[index]["adjustment"] = adjustment
            manifest["layers"] = layers
            manifest["version"] = 33
            try JSONSerialization.data(withJSONObject: manifest).write(to: url.appendingPathComponent("manifest.json"))
            let read = try? await ProjectStore.shared.load(from: url).manifest.layers[index].adjustment?.cameraRaw.skinTone
            #expect((read != nil) == opens, "\(given)")
            if opens { #expect(read?.uniformity == 50 && read?.isAutomatic == true) }
        }
        // What is drawn with is there only while a picture is made.
        var raw = CameraRawSettings()
        raw.skinTone = tone
        let drawn = raw.withSkinTone(brightness: CameraRawTables.Brightness(), longSide: 1000, place: .identity)
        #expect(drawn.mixer.skin?.uniformity == 52 && drawn.skinTone == nil && drawn.normalized.mixer.skin == drawn.mixer.skin)
        #expect(!String(decoding: try JSONEncoder().encode(drawn), as: UTF8.self).contains("\"skin"))
    }
}

private extension EditorSession {
    /// The layer `id` put in a folder.
    func addSkinFolder(around id: UUID) {
        guard let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        var folder = ImageLayer(name: "Folder", blankSize: document?.size ?? .zero)
        folder.isGroup = true
        document?.layers.append(folder)
        document?.layers[index].parentID = folder.id
    }
}
