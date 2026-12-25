import AppKit
import Testing
@testable import Compositor

/// Skin Tone in a group of three, as clicked: whom a layer takes in, and what was set by hand for each of them stays theirs.
@MainActor struct CameraRawSkinToneThreePeopleTests {
    typealias Color = SIMD3<Double>
    nonisolated private static let skins = [Color(222, 172, 150) / 255, Color(190, 135, 105) / 255, Color(142, 92, 68) / 255]

    // MARK: Pictures

    /// Three people side by side on gray, 80 wide each: a face with a red nose over a yellower body.
    nonisolated private static func isSkin(_ x: Int, _ y: Int) -> Bool {
        let at = abs(x % 80 - 40)
        return y >= 20 && y < 70 && at < 22 || y >= 70 && y < 150 && at < 34
    }
    private static func picture() throws -> CGImage {
        let context = try BrushRaster.context(width: 240, height: 160, mask: false), data = try #require(context.data)
        for y in 0..<160 { for x in 0..<240 {
            var c = Color(repeating: 0.45)
            if isSkin(x, y) {
                c = skins[x / 80]
                if y > 70 { c += Color(0, 0.02, -0.07) } else if abs(x % 80 - 40) < 6, abs(y - 45) < 8 { c += Color(0.06, -0.08, -0.03) }
                c += Color(repeating: Double((x * 7 + y * 13) % 5 - 2) / 255)
            }
            let levels = (pointwiseMax(pointwiseMin(c, Color(repeating: 1)), .zero) * 255).rounded(.toNearestOrAwayFromZero)
            data.storeBytes(of: SIMD4<UInt8>(SIMD4(levels, 255)), toByteOffset: y * context.bytesPerRow + x * 4, as: SIMD4<UInt8>.self)
        } }
        return try #require(context.makeImage())
    }
    nonisolated private static let people = PeopleInPicture(
        people: [40, 120, 200].map { .init(head: CGRect(x: $0 - 37, y: 8, width: 74, height: 74), point: CGPoint(x: $0, y: 45)) },
        owners: (0..<160).flatMap { _ in (0..<240).map { UInt8($0 / 80) } }, width: 240, height: 160, size: CGSize(width: 240, height: 160))
    /// The first is gone, and nobody's own place is where they were.
    nonisolated private static let fewer = PeopleInPicture(
        people: Array(people.people.dropFirst()), owners: (0..<160).flatMap { _ in (0..<240).map { $0 < 80 ? PeopleInPicture.unclaimed : UInt8($0 / 80 - 1) } },
        width: 240, height: 160, size: CGSize(width: 240, height: 160))
    nonisolated private static func give(_ people: PeopleInPicture = people, without: Set<Int> = [], to picture: CameraRawMaskPicture) {
        picture.findParts = { _ in
            var skin = MaskPlane(width: 240, height: 160)
            for y in 0..<160 { for x in 0..<240 where isSkin(x, y) && !without.contains(x / 80) { skin.data[y * 240 + x] = 255 } }
            let none = MaskPlane(width: 240, height: 160)
            return PeopleParts(skin: skin, hair: none, lips: none, eyes: none)
        }
        picture.findPeople = { _ in people }
    }

    // MARK: The panel

    /// The panel open on a new Camera Raw layer over the picture, where those of `without` show no skin.
    private func panel(without: Set<Int> = [], exposure: Double = 0) async throws -> EditorSession {
        let session = EditorSession(), image = try Self.picture()
        session.createDocument(width: image.width, height: image.height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.addAdjustment(.cameraRaw, opensEditor: false)
        try await open(session, without: without)
        if exposure != 0 {
            var settings = try #require(session.filterEdit).settings
            settings.cameraRaw.exposure = exposure
            session.updateFilter(settings, preview: true)
        }
        return session
    }
    private func open(_ session: EditorSession, _ people: PeopleInPicture = people, without: Set<Int> = []) async throws {
        try await CameraRawMaskPanelTests.open(session)
        Self.give(people, without: without, to: try #require(session.cameraRawMaskEdit).picture)
    }
    private func even(_ session: EditorSession) async {
        await session.evenSkinTone()
        await session.settleCameraRawMask()
        await session.cameraRawMaskEdit?.peopleSearch?.value
    }
    private func keep(_ session: EditorSession, to person: Int?) async {
        await session.keepCameraRawMask(to: person)
        await session.settleCameraRawMask()
    }
    /// A gradient over whoever is at the right of `x`.
    private func cover(_ session: EditorSession, from x: CGFloat) async {
        await session.makeCameraRawMask(.linear)
        session.changeCameraRawMask { $0.start = CGPoint(x: x + 5, y: 0); $0.end = CGPoint(x: x - 5, y: 0) }
        await session.settleCameraRawMask()
    }
    /// The eyedropper on the body of the person at `x`.
    private func pick(_ session: EditorSession, at x: CGFloat) throws {
        try #require(session.filterEdit).samplesSkinTone = true
        session.sampleSkinTone(at: CGPoint(x: x, y: 110))
        try #require(session.filterEdit).samplesSkinTone = false
    }
    private func tone(_ session: EditorSession) throws -> CameraRawSkinTone { try #require(session.filterEdit?.settings.cameraRaw.skinTone) }
    private func group(_ session: EditorSession) throws -> [SkinToneGroup.Person] { try #require(tone(session).group).people }
    private static func isNear(_ a: AdjustmentColor?, _ b: Color, within: Double = 4) -> Bool {
        guard let a else { return false }
        let d = Color(a.red, a.green, a.blue) - b
        return max(d.max(), -d.min()) * 255 < within
    }
    private static let body = Color(0, 0.02, -0.07)
    /// The three noses as they show.
    private func noses(_ session: EditorSession) throws -> [SIMD3<Int>] {
        let made = try BrushRaster.copy(SnapshotCompositor.composite(try #require(session.projectSnapshot()))), p = made.data!.assumingMemoryBound(to: UInt8.self)
        return [40, 120, 200].map { let at = 45 * made.bytesPerRow + $0 * 4; return SIMD3(Int(p[at]), Int(p[at + 1]), Int(p[at + 2])) }
    }

    // MARK: Who is in

    @Test func someoneWithoutSkinIsOneOfThemAndStaysAsTheyAre() async throws {
        let session = try await panel(without: [1]), was = try noses(session)
        await even(session)
        #expect(try group(session).map { $0.color == nil } == [false, true, false] && Self.isNear(group(session)[2].color, Self.skins[2]))
        #expect(try tone(session).group?.point(of: 2) == CGPoint(x: 200, y: 45) && session.cameraRawMaskEdit?.withoutSkin == [1])
        // Also with the mask on everyone, and where the eyedropper then finds them a color.
        session.removeCameraRawMask()
        await session.settleCameraRawMask()
        let made = try noses(session)
        #expect(made[0] != was[0] && made[1] == was[1] && made[2] != was[2])
        try pick(session, at: 120)
        #expect(try Self.isNear(group(session)[1].color, Self.skins[1] + Self.body) && noses(session)[1] != was[1] && noses(session)[0] == made[0])
        session.cancelFilter()
    }

    /// A layer already in use, with a mask over two of them: the one above it evens those two, and the third can be put in.
    @Test func theLayerAboveEvensThoseTheMaskIsOf() async throws {
        let session = try await panel(exposure: 0.3)
        await cover(session, from: 80)
        await session.evenSkinTone()
        let id = try #require(session.adjustmentEditingID)
        await session.beginAdjustmentEditing(id)
        Self.give(to: try #require(session.cameraRawMaskEdit).picture)
        await session.startSkinTone()
        await session.settleCameraRawMask()
        #expect(try group(session).map(\.isLeftOut) == [true, false, false] && Self.isNear(group(session)[0].color, Self.skins[0]))
        #expect(session.cameraRawMaskEdit?.recipe.shape?.person == nil)
        session.cancelFilter()
        // Where it has none of them, everyone's.
        let above = try await panel(exposure: 0.3)
        await above.makeCameraRawMask(.linear)
        above.changeCameraRawMask { $0.start = CGPoint(x: 0, y: 8); $0.end = CGPoint(x: 0, y: 14) }
        await above.settleCameraRawMask()
        await above.evenSkinTone()
        await above.beginAdjustmentEditing(try #require(above.adjustmentEditingID))
        Self.give(to: try #require(above.cameraRawMaskEdit).picture)
        await above.startSkinTone()
        #expect(try group(above).map(\.isLeftOut) == [false, false, false])
        above.cancelFilter()
    }

    // MARK: The Everyone button

    /// Where only one is under a gradient there's nobody to add, and where nobody else shows skin it says so and leaves all as it is.
    @Test func everyoneIsForWhereThereIsSomeoneElse() async throws {
        let covered = try await panel()
        await cover(covered, from: 160)
        await even(covered)
        #expect(try tone(covered).group == nil && covered.cameraRawMaskEdit?.recipe.shape?.person != nil && !covered.goesByOneOfSeveral)
        covered.cancelFilter()

        let session = try await panel(without: [0, 1])
        await even(session)
        try pick(session, at: 200)
        let picked = try tone(session)
        #expect(!picked.isAutomatic && picked.group == nil && !session.goesByOneOfSeveral)
        await session.commitFilter()
        // Open again, it isn't known yet who shows any.
        try await open(session, without: [0, 1])
        await session.cameraRawMaskEdit?.peopleSearch?.value
        #expect(session.goesByOneOfSeveral)
        await session.evenEveryone()
        await session.settleCameraRawMask()
        let edit = try #require(session.filterEdit)
        #expect(try tone(session) == picked && edit.settingsPast.isEmpty && !session.goesByOneOfSeveral && !edit.findsSkinTone)
        #expect(edit.skinToneMessage == String(localized: "No one else in the picture shows any skin."))
        session.cancelFilter()
    }

    /// Made twice for more, a layer for one person still takes in the others, and not that one's place for another's color.
    @Test func everyoneKeepsWhoIsInAlready() async throws {
        let session = try await panel()
        await session.makeCameraRawMask(.skin)
        await session.settleCameraRawMask()
        await session.cameraRawMaskEdit?.peopleSearch?.value
        await keep(session, to: 0)
        await even(session)
        await session.commitFilter()
        let made = try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw })
        session.duplicateLayers([made.id])
        #expect(session.document?.layers.filter { $0.adjustment?.kind == .cameraRaw }.count == 2)
        try await open(session)
        await session.cameraRawMaskEdit?.peopleSearch?.value
        #expect(session.goesByOneOfSeveral)
        await session.evenEveryone()
        await session.settleCameraRawMask()
        #expect(try group(session).map(\.isLeftOut) == [false, false, false] && session.cameraRawMaskEdit?.recipe.shape?.person == nil && !session.goesByOneOfSeveral)
        #expect(try (0..<3).allSatisfy { try Self.isNear(group(session)[$0].color, Self.skins[$0]) })
        session.cancelFilter()
        // On another layer they are those left.
        session.addAdjustment(.cameraRaw, opensEditor: false)
        try await open(session)
        await even(session)
        #expect(try group(session).map(\.isLeftOut) == [true, false, false])
        session.cancelFilter()
    }

    /// One color over everyone's skin, as an older project may have it: it can be made everyone's own, and isn't without being asked to.
    @Test func oneColorForAllCanBecomeEveryonesOwn() async throws {
        let session = try await panel()
        await even(session)
        await session.commitFilter()
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
        session.document?.layers[index].adjustment?.cameraRaw.skinTone?.group = nil
        session.document?.layers[index].adjustment?.cameraRaw.skinTone?.uniformity = 60
        try await open(session)
        await session.cameraRawMaskEdit?.peopleSearch?.value
        let old = try tone(session), edit = try #require(session.filterEdit)
        // The mask is everyone's already.
        await keep(session, to: nil)
        #expect(try tone(session) == old && edit.settingsPast.isEmpty && session.goesByOneOfSeveral)
        await session.evenEveryone()
        await session.settleCameraRawMask()
        #expect(try group(session).count == 3 && tone(session).uniformity == 60 && edit.settingsPast.count == 1 && !session.goesByOneOfSeveral)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(try tone(session) == old)
        session.cancelFilter()
    }

    // MARK: The mask, to one and back

    @Test func whatWasSetForEachComesBackWithThem() async throws {
        let session = try await panel()
        await even(session)
        session.setSkinToneUniformity(70)
        session.chooseInSkinTone(1); session.setSkinToneUniformity(25)
        session.chooseInSkinTone(2); session.leaveOutOfSkinTone(true)
        session.chooseInSkinTone(nil)
        try pick(session, at: 40)
        let before = try tone(session)
        await keep(session, to: 1)
        #expect(try tone(session).group == nil && tone(session).uniformity == 25)
        await keep(session, to: nil)
        #expect(try tone(session) == before)
        // To one after another: what is set meanwhile for one is theirs, and only theirs.
        await keep(session, to: 1)
        session.setSkinToneUniformity(40)
        await keep(session, to: 2)
        try pick(session, at: 200)
        await keep(session, to: nil)
        let after = try group(session), was = try #require(before.group).people
        #expect(try tone(session).uniformity == 70 && after[0] == was[0] && after[1].uniformity == 40 && after[1].color == was[1].color && after[1].isAutomatic)
        #expect(after[2].isLeftOut && after[2].uniformity == nil && !after[2].isAutomatic && Self.isNear(after[2].color, Self.skins[2] + Self.body))
        // Undone all the way, it is as it was.
        for _ in 0..<5 { session.undoFilterChange(); await session.settleCameraRawMask() }
        #expect(try tone(session) == before && session.cameraRawMaskEdit?.recipe.shape?.person == nil)
        session.cancelFilter()
    }

    /// With the panel opened on one person's layer there is nothing to go back to: the color picked is that one's among the others' own.
    @Test func aPickedColorStaysWithWhoItWasPickedFor() async throws {
        let session = try await panel()
        await even(session)
        await keep(session, to: 0)
        try pick(session, at: 40)
        await session.commitFilter()
        try await open(session)
        await session.cameraRawMaskEdit?.peopleSearch?.value
        let picked = try tone(session)
        #expect(!picked.isAutomatic && picked.group == nil)
        await keep(session, to: nil)
        #expect(try group(session)[0].color == picked.color && !group(session)[0].isAutomatic)
        #expect(try Self.isNear(group(session)[1].color, Self.skins[1]) && Self.isNear(group(session)[2].color, Self.skins[2]))
        session.cancelFilter()
    }

    // MARK: The row

    @Test func whoIsChosenGoesWithTheStep() async throws {
        let session = try await panel(without: [2])
        await even(session)
        let edit = try #require(session.filterEdit)
        // Someone without a color comes in by a pick, for whom no head is chosen.
        session.removeCameraRawMask()
        try pick(session, at: 200)
        #expect(try edit.chosenInSkinTone == nil && group(session)[2].color != nil)
        session.chooseInSkinTone(2)
        session.undoFilterChange()
        #expect(try edit.skinTonePerson == nil && group(session)[2].color == nil)
        session.chooseInSkinTone(1)
        session.setSkinToneUniformity(30)
        session.undoFilterChange()
        #expect(edit.chosenInSkinTone?.index == 1)
        session.cancelFilter()
    }

    /// From left to right as they are now, by the numbers they have among all there are.
    @Test func headsRunFromLeftToRight() async throws {
        let session = try await panel(without: [1])
        await even(session)
        func heads(_ found: PeopleInPicture?) throws -> [PeopleChoice.Head] { CameraRawSkinToneRow.heads(of: try #require(tone(session).group), in: found) }
        #expect(try heads(Self.people).map(\.id) == [0, 2] && heads(Self.people).map(\.number) == [0, 2] && heads(nil).map(\.number) == [0, 2])
        await session.commitFilter()
        session.flipCanvas(horizontally: true)
        try await open(session)
        #expect(try heads(nil).map(\.id) == [2, 0] && heads(nil).map(\.number) == [0, 2])
        session.cancelFilter()
    }

    @Test func autoSaysWhenSomeoneIsGone() async throws {
        let session = try await panel()
        await even(session)
        try pick(session, at: 40)
        await session.commitFilter()
        try await open(session, Self.fewer)
        session.chooseInSkinTone(0)
        let before = try tone(session)
        await session.findSkinToneAgain()
        #expect(try tone(session) == before && session.filterEdit?.skinToneMessage == String(localized: "This person is no longer in the picture."))
        session.cancelFilter()
    }
}
