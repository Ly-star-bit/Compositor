import AppKit
import Testing
@testable import Compositor

/// Masks of people kept to one of them. Who is in a picture is put in by hand, as is what their parts are; what tells people
/// apart is given heads and masks drawn by hand, with the faults Vision's have.
@MainActor struct OnePersonMaskTests {
    /// Two people on the 120 × 90 canvas, one on either side of its middle; the bottom rows are no one's own.
    nonisolated static let two: PeopleInPicture = {
        var owners = [UInt8](repeating: 0, count: 120 * 90)
        for y in 0..<90 { for x in 0..<120 { owners[y * 120 + x] = (x < 60 ? 0 : 1) | (y < 80 ? 0 : PeopleInPicture.unclaimed) } }
        return PeopleInPicture(people: [.init(head: CGRect(x: 20, y: 10, width: 20, height: 20), point: CGPoint(x: 30, y: 20)),
                                        .init(head: CGRect(x: 80, y: 10, width: 20, height: 20), point: CGPoint(x: 90, y: 20))],
                               owners: owners, width: 120, height: 90, size: CGSize(width: 120, height: 90))
    }()
    /// 40 × 30: skin on the middle rows, right across both; hair on the one at the right alone.
    nonisolated static func parts() -> PeopleParts {
        var skin = MaskPlane(width: 40, height: 30), hair = skin
        for y in 0..<30 { for x in 0..<40 {
            if (10..<29).contains(y) { skin.data[y * 40 + x] = 255 } else if y < 8, x > 24 { hair.data[y * 40 + x] = 255 }
        } }
        return PeopleParts(skin: skin, hair: hair, lips: MaskPlane(width: 40, height: 30), eyes: MaskPlane(width: 40, height: 30))
    }
    private nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func add() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }
    private func layer(_ session: EditorSession) throws -> ImageLayer {
        try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw })
    }
    private func plane(_ session: EditorSession) throws -> MaskPlane {
        let image = try #require(try layer(session).mask?.asset.image)
        return try FaceMasks.plane(of: image, width: image.width, height: image.height)
    }
    /// The mask on the skin of the one at the left, of the one at the right, on what is no one's own under each, and beside the skin.
    private func grays(_ session: EditorSession) throws -> [Int] {
        let plane = try plane(session)
        #expect(plane.width == 120 && plane.height == 90)
        return [(20, 60), (100, 60), (20, 84), (100, 84), (60, 25)].map { Int(plane.data[$0.1 * 120 + $0.0]) }
    }
    private static let left = [255, 0, 255, 0, 0], right = [0, 255, 0, 255, 0], both = [255, 255, 255, 255, 0]

    /// The panel's picture with the people given, and how often they were looked for.
    @discardableResult private func give(_ people: PeopleInPicture = OnePersonMaskTests.two, to session: EditorSession) throws -> Counter {
        let picture = try #require(session.cameraRawMaskEdit?.picture), asked = Counter()
        picture.findParts = { _ in Self.parts() }
        picture.findPeople = { _ in asked.add(); return people }
        return asked
    }
    private func panel() async throws -> (session: EditorSession, masks: CameraRawMaskEdit, asked: Counter) {
        let session = try await CameraRawMaskPanelTests.panel(), asked = try give(to: session)
        return (session, try #require(session.cameraRawMaskEdit), asked)
    }
    /// The mask on the layer, and after it who there is to choose among.
    private func find(_ session: EditorSession) async {
        await session.settleCameraRawMask()
        await session.cameraRawMaskEdit?.peopleSearch?.value
    }
    private func keep(_ session: EditorSession, to person: Int?) async {
        await find(session)
        await session.keepCameraRawMask(to: person)
        await session.settleCameraRawMask()
    }

    // MARK: The panel

    @Test func choosingSomeoneIsOneStepAndEveryoneBringsTheOthersBack() async throws {
        let (session, masks, asked) = try await panel()
        await session.makeCameraRawMask(.skin)
        await session.settleCameraRawMask()
        #expect(try grays(session) == Self.both && layer(session).adjustment?.cameraRawMask?.person == nil)
        let all = try layer(session).mask, steps = try #require(session.filterEdit).settingsPast.count
        await keep(session, to: 0)
        #expect(try grays(session) == Self.left)
        #expect(masks.chosenPerson == 0 && session.filterEdit?.settingsPast.count == steps + 1 && masks.finding == nil && masks.message == nil)
        #expect(try layer(session).adjustment?.cameraRawMask?.person == CGPoint(x: 30, y: 20))
        #expect(try layer(session).adjustment?.cameraRawMask?.picture?.count == CameraRawMaskPicture.sampleLength)
        await keep(session, to: 1)
        #expect(try grays(session) == Self.right && masks.chosenPerson == 1)
        // The very one again is no step.
        await keep(session, to: 1)
        #expect(session.filterEdit?.settingsPast.count == steps + 2)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(try grays(session) == Self.left && masks.chosenPerson == 0)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(try layer(session).mask == all && masks.chosenPerson == nil && masks.recipe.shape?.person == nil)
        session.redoFilterChange(); session.redoFilterChange()
        await session.settleCameraRawMask()
        #expect(try grays(session) == Self.right)
        await keep(session, to: nil)
        #expect(try grays(session) == Self.both && layer(session).adjustment?.cameraRawMask?.person == nil)
        // Another kind starts with everyone again. All that time they were looked for once.
        await session.makeCameraRawMask(.person)
        #expect(masks.recipe.shape?.person == nil && asked.value == 1)
        session.cancelFilter()
        #expect(try layer(session).mask == nil)
    }

    @Test func whatIsLeftOfOneIsTheOthers() async throws {
        let (session, _, _) = try await panel()
        await session.makeCameraRawMask(.skin)
        await session.settleCameraRawMask()
        let all = try plane(session)
        await keep(session, to: 0)
        let first = try plane(session)
        await keep(session, to: 1)
        let second = try plane(session)
        #expect(zip(all.data, zip(first.data, second.data)).allSatisfy { abs(Int($0) - Int($1.0) - Int($1.1)) <= 2 })
        // Where they touch, one goes over into the other within a few pixels.
        #expect(first.data[60 * 120 + 56] == 255 && first.data[60 * 120 + 63] == 0, "\((54..<66).map { first.data[60 * 120 + $0] })")
        session.cancelFilter()
    }

    @Test func itsInversionAndWhatItWasPutTogetherWithStay() async throws {
        let (session, masks, _) = try await panel()
        await session.makeCameraRawMask(.skin)
        session.invertCameraRawMask()
        await keep(session, to: 1)
        #expect(try grays(session) == Self.right.map { 255 - $0 } && layer(session).adjustment?.cameraRawMask?.isInverted == true)
        session.invertCameraRawMask()
        await session.settleCameraRawMask()
        #expect(try grays(session) == Self.right && masks.chosenPerson == 1)
        // Taken out of the whole picture: only theirs is. The layer remembers no one shape then, the panel does.
        await session.makeCameraRawMask(.linear)
        session.changeCameraRawMask { $0.start = CGPoint(x: 60, y: 200); $0.end = CGPoint(x: 60, y: 300) }
        await session.makeCameraRawMask(.skin, .subtract)
        #expect(masks.recipe.base != nil && masks.recipe.shape?.person == nil)
        await keep(session, to: 0)
        #expect(try grays(session) == Self.left.map { 255 - $0 } && masks.recipe.combination == .subtract && masks.recipe.base != nil)
        #expect(try layer(session).adjustment?.cameraRawMask == nil)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(try grays(session) == Self.both.map { 255 - $0 })
        session.cancelFilter()
    }

    @Test func thereIsNothingToChooseWithoutTwoPeopleOrAMaskOfThem() async throws {
        let (session, masks, asked) = try await panel()
        #expect(masks.people == nil && masks.peopleToChoose.isEmpty)
        for kind in [CameraRawMaskSource.Kind.linear, .luminance] {
            await session.makeCameraRawMask(kind)
            await session.settleCameraRawMask()
            #expect(masks.peopleSearch == nil)
        }
        // Nor is a mask of anything else kept to anyone.
        await session.keepCameraRawMask(to: 0)
        #expect(masks.recipe.shape?.person == nil && asked.value == 0)
        await session.makeCameraRawMask(.skin)
        await find(session)
        #expect(masks.peopleToChoose.count == 2 && asked.value == 1)
        await session.makeCameraRawMask(.linear)
        #expect(masks.peopleToChoose.isEmpty)
        session.cancelFilter()
        // One person, and none that could be told apart.
        let one = PeopleInPicture(people: [Self.two.people[0]], owners: [UInt8](repeating: 0, count: 120 * 90), width: 120, height: 90, size: Self.two.size)
        for people in [one, .nobody] {
            try await CameraRawMaskPanelTests.open(session)
            try give(people, to: session)
            await session.makeCameraRawMask(.skin)
            await find(session)
            #expect(session.cameraRawMaskEdit?.people?.people.count == people.people.count && session.cameraRawMaskEdit?.peopleToChoose.isEmpty == true)
            session.cancelFilter()
        }
    }

    @Test func whoeverHasNoneOfItIsSaidToAndTheMaskStays() async throws {
        let (session, masks, _) = try await panel()
        await session.makeCameraRawMask(.hair)
        await session.settleCameraRawMask()
        let before = try layer(session), steps = try #require(session.filterEdit).settingsPast.count
        await keep(session, to: 0)
        #expect(masks.message == CameraRawMaskPicture.Failure.noneOnPerson(.hair).localizedDescription && masks.message?.contains("Hair") == true)
        #expect(try layer(session) == before && masks.chosenPerson == nil && session.filterEdit?.settingsPast.count == steps)
        await keep(session, to: 1)
        #expect(masks.message == nil && masks.chosenPerson == 1)
        session.cancelFilter()
    }

    @Test func theLastOneClickedStandsAndOKWaitsForIt() async throws {
        let (session, masks, _) = try await panel()
        await session.makeCameraRawMask(.skin)
        await find(session)
        for person in [1, 0, 1, 0] { Task { await session.keepCameraRawMask(to: person) } }
        for _ in 0..<200 where masks.search == nil { await Task.yield() }
        await session.commitFilter()
        #expect(try session.filterEdit == nil && grays(session) == Self.left)
        #expect(try layer(session).adjustment?.cameraRawMask?.person == Self.two.people[0].point)
    }

    // MARK: Opened again

    @Test func openedAgainItIsStillTheirsAndGoesOnFromThere() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OnePerson-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        let (made, _, _) = try await panel()
        await made.makeCameraRawMask(.skin)
        await keep(made, to: 1)
        await made.commitFilter()
        _ = try await ProjectStore.shared.save(try #require(made.projectSnapshot()), to: url)
        let loaded = try await ProjectStore.shared.load(from: url), session = EditorSession()
        session.installProject(loaded, from: url)
        let before = try layer(session)
        #expect(loaded.manifest.version == 32 && before.adjustment?.cameraRawMask?.person == Self.two.people[1].point)
        // Told of only once the panel is open, as the finder is put in by hand here.
        try await CameraRawMaskPanelTests.open(session)
        let asked = try give(to: session), masks = try #require(session.cameraRawMaskEdit)
        await masks.peopleSearch?.value
        #expect(asked.value == 1 && masks.peopleToChoose.count == 2 && masks.chosenPerson == 1)
        #expect(try layer(session) == before && masks.past.isEmpty && !masks.isOutdated)
        await keep(session, to: 0)
        #expect(try grays(session) == Self.left)
        await keep(session, to: 1)
        #expect(try grays(session) == Self.right)
        session.cancelFilter()
        #expect(try layer(session) == before)
    }

    @Test func updateFindsThemWhereTheyWereOrSaysTheyAreGone() async throws {
        // Everyone a little farther right, so another border; then the picture without the one at the left.
        var moved = Self.two.owners, gone = moved
        for y in 0..<90 { for x in 0..<120 { moved[y * 120 + x] = x < 75 ? 0 : 1; gone[y * 120 + x] = x < 60 ? 0 | PeopleInPicture.unclaimed : 0 } }
        let shifted = PeopleInPicture(people: Self.two.people, owners: moved, width: 120, height: 90, size: Self.two.size)
        let alone = PeopleInPicture(people: [Self.two.people[1]], owners: gone, width: 120, height: 90, size: Self.two.size)
        let (session, _, _) = try await panel()
        await session.makeCameraRawMask(.skin)
        await keep(session, to: 0)
        #expect(try grays(session) == Self.left)
        await session.commitFilter()
        let photo = try #require(session.document?.layers.first { $0.name == "Photo" }?.id)
        session.selectLayer(photo)
        await session.invertPixels()
        for people in [alone, shifted] {
            try await CameraRawMaskPanelTests.open(session)
            try give(people, to: session)
            let masks = try #require(session.cameraRawMaskEdit), before = try layer(session)
            for _ in 0..<200 where masks.sample == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(masks.isOutdated)
            await session.updateCameraRawMask()
            await session.settleCameraRawMask()
            #expect(try grays(session) == Self.left)
            if people.people.count == 1 {
                #expect(try masks.message == CameraRawMaskPicture.Failure.personGone.localizedDescription && layer(session) == before && masks.isOutdated)
            } else {
                #expect(try plane(session).data[60 * 120 + 68] == 255 && masks.message == nil && !masks.isOutdated && masks.chosenPerson == 0)
            }
            session.cancelFilter()
        }
    }

    @Test func updateOfAMaskPutTogetherLooksForThemFirst() async throws {
        let (session, masks, _) = try await panel()
        await session.makeCameraRawMask(.linear)
        await session.makeCameraRawMask(.skin, .add)
        await keep(session, to: 1)
        let before = try layer(session), recipe = masks.recipe, steps = try #require(session.filterEdit).settingsPast.count
        // As if it had been made on another picture, which had someone where nobody is now.
        masks.recipe.shape?.picture = nil
        masks.recipe.shape?.person = CGPoint(x: 30, y: 85)
        await session.updateCameraRawMask()
        await session.settleCameraRawMask()
        #expect(try masks.message == CameraRawMaskPicture.Failure.personGone.localizedDescription && layer(session).mask == before.mask)
        #expect(session.filterEdit?.settingsPast.count == steps)
        masks.recipe.shape?.person = Self.two.people[1].point
        await session.updateCameraRawMask()
        await session.settleCameraRawMask()
        #expect(masks.message == nil && masks.recipe == recipe && session.filterEdit?.settingsPast.count == steps + 1)
        session.cancelFilter()
    }

    @Test func clothesKeptToOneWaitForTheirModelAndStayAsTheyAre() async throws {
        let (made, masks, _) = try await panel(), arrives = Counter()
        masks.picture.findClothes = { _ in Self.parts().skin }
        await made.makeCameraRawMask(.clothes)
        made.invertCameraRawMask()
        await made.commitFilter()
        // Opened where the model isn't: the panel says so, and what is there stays.
        try await CameraRawMaskPanelTests.open(made)
        try give(to: made)
        let again = try #require(made.cameraRawMaskEdit), before = try layer(made)
        again.picture.findClothes = { _ in
            guard arrives.value > 0 else { throw PeopleParts.Failure.noFinder(.clothes) }
            return Self.parts().skin
        }
        await keep(made, to: 0)
        #expect(try layer(made) == before && again.past.isEmpty && again.chosenPerson == nil)
        #expect(again.message == PeopleParts.Failure.noFinder(.clothes).localizedDescription && again.waiting?.shape.person == Self.two.people[0].point)
        // Once it is, the mask is theirs, and inverted still.
        arrives.add()
        await made.makeWaitingCameraRawMask()
        await made.settleCameraRawMask()
        #expect(try grays(made) == Self.left.map { 255 - $0 } && again.chosenPerson == 0 && again.past.count == 1)
        #expect(again.message == nil && again.waiting == nil)
        made.cancelFilter()
        #expect(try layer(made) == before)
    }

    // MARK: Files and the canvas

    @Test func onlyAMaskKeptToOneTakesTheVersion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OnePerson-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try CameraRawMaskPanelTests.document()
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
        for (kind, everyones) in [(CameraRawMaskSource.Kind.person, 28), (.skin, 31), (.hair, 31), (.beard, 32)] {
            for person in [nil, CGPoint(x: 30.5, y: 20)] {
                var source = CameraRawMaskSource(kind: kind)
                source.person = person
                session.document?.layers[index].adjustment?.cameraRawMask = source
                let snapshot = try #require(session.projectSnapshot())
                _ = try await ProjectStore.shared.save(snapshot, to: url)
                let loaded = try await ProjectStore.shared.load(from: url).manifest
                #expect(loaded.version == (person == nil ? everyones : 32) && loaded.layers[index].adjustment?.cameraRawMask == source, "\(kind)")
                guard person != nil else { continue }
                let file = url.appendingPathComponent("manifest.json")
                var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
                saved["version"] = 31
                try JSONSerialization.data(withJSONObject: saved).write(to: file)
                await #expect(throws: (any Error).self, "\(kind)") { _ = try await ProjectStore.shared.load(from: url) }
            }
        }
    }

    @Test func thePlaceGoesWithTheCanvas() async throws {
        let changes: [(String, CGPoint, (EditorSession) async throws -> Void)] = [
            ("clockwise", CGPoint(x: 70, y: 30), { $0.rotateCanvas(clockwise: true) }),
            ("mirrored", CGPoint(x: 90, y: 20), { $0.flipCanvas(horizontally: true) }),
            ("crop", CGPoint(x: 20, y: 15), { $0.selectTool(.crop); $0.cropRect = CGRect(x: 10, y: 5, width: 80, height: 70); await $0.commitCrop() }),
            ("image", CGPoint(x: 60, y: 40), { session in
                session.applyImageSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()), to: ImageSizeOptions(width: 240, height: 180, resolution: 72)))
            }),
        ]
        for (name, expected, change) in changes {
            let (session, _, _) = try await panel()
            await session.makeCameraRawMask(.skin)
            await keep(session, to: 0)
            await session.commitFilter()
            let before = try layer(session)
            try await change(session)
            let person = try #require(try layer(session).adjustment?.cameraRawMask?.person, "\(name)")
            #expect(hypot(person.x - expected.x, person.y - expected.y) < 0.01, "\(name): \(person)")
            session.undo()
            #expect(try layer(session) == before, "\(name)")
        }
        // Cropped to beside them, the place lies off the canvas, where nobody is.
        var source = CameraRawMaskSource(kind: .skin)
        source.person = CGPoint(x: 30, y: 20)
        let beside = try #require(source.moved(by: CanvasMove(CGAffineTransform(translationX: -60, y: 0))))
        #expect(beside.person == CGPoint(x: -30, y: 20) && beside.isValid && Self.two.person(at: beside.person!) == nil)
        // One thrown out past where any place may be would make the file one no build opens.
        #expect(source.moved(by: CanvasMove(CGAffineTransform(scaleX: 100_000, y: 100_000))) == nil)
    }

    /// The marks around the head the pointer is on, where the canvas shows it, and none once the mask is no one's to choose.
    @Test func theOnePointedAtIsMarkedOnTheCanvas() async throws {
        let (session, masks, _) = try await panel()
        await session.makeCameraRawMask(.skin)
        await find(session)
        session.viewport.resize(to: CGSize(width: 500, height: 420), backingScale: 1, documentSize: masks.size)
        session.zoom(to: 2.5)
        func ink() throws -> [CGPoint] {
            let context = try BrushRaster.context(width: 500, height: 420, mask: false)
            session.drawPointedPerson(in: context)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return (0..<500 * 420).filter { bytes[$0 / 500 * context.bytesPerRow + $0 % 500 * 4 + 3] > 128 }.map { CGPoint(x: $0 % 500, y: $0 / 500) }
        }
        #expect(try ink().isEmpty)
        masks.pointedPerson = 1
        let head = Self.two.people[1].head.applying(session.documentToView), marks = try ink()
        #expect(marks.allSatisfy { head.insetBy(dx: -3, dy: -3).contains($0) && !head.insetBy(dx: 4, dy: 4).contains($0) })
        for corner in [CGPoint(x: head.minX, y: head.minY), CGPoint(x: head.maxX, y: head.maxY)] {
            #expect(marks.contains { hypot($0.x - corner.x, $0.y - corner.y) < 3 })
        }
        await session.makeCameraRawMask(.linear)
        #expect(try ink().isEmpty)
        session.cancelFilter()
    }

    // MARK: Telling them apart

    private typealias Head = PeopleInPicture.Head
    /// A picture of `width` × `height`, each of its pixels by `color`.
    private func drawn(_ width: Int, _ height: Int, _ color: (Int, Int) -> (Int, Int, Int)) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false), bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let (red, green, blue) = color(x, y), at = y * context.bytesPerRow + x * 4
            bytes[at] = UInt8(red); bytes[at + 1] = UInt8(green); bytes[at + 2] = UInt8(blue); bytes[at + 3] = 255
        } }
        return try #require(context.makeImage())
    }
    private func mask(_ width: Int, _ height: Int, _ value: (Int, Int) -> Int) -> MaskPlane {
        var plane = MaskPlane(width: width, height: height)
        for y in 0..<height { for x in 0..<width { plane.data[y * width + x] = UInt8(value(x, y)) } }
        return plane
    }

    /// Two people side by side, their coats touching at x 200, and an arm of the left one across the right one. Their masks
    /// overlap by ten pixels, and both have the arm: the border comes out on the picture's own edge, and the arm with its sleeve.
    @Test func aBorderLiesOnThePicturesOwnEdgeAndASleeveGoesWithItsCoat() throws {
        func arm(_ x: Int, _ y: Int) -> Bool { (200..<300).contains(x) && (180..<200).contains(y) }
        let image = try drawn(400, 300) { x, y in x < 200 || arm(x, y) ? (150, 60, 50) : (60, 80, 150) }
        let heads = [Head(face: CGRect(x: 80, y: 40, width: 40, height: 40)), Head(face: CGRect(x: 280, y: 40, width: 40, height: 40))]
        let claims = [PeopleInPicture.Claim(members: [0], mask: mask(400, 300) { x, y in x < 205 || arm(x, y) ? 255 : 0 }),
                      PeopleInPicture.Claim(members: [1], mask: mask(400, 300) { x, _ in x >= 195 ? 255 : 0 })]
        let found = try PeopleInPicture.apart(heads, claims: claims, in: image)
        #expect(found.people.count == 2 && found.size == CGSize(width: 400, height: 300) && found.width == 400)
        var wrong = 0
        for y in 0..<300 { for x in 0..<400 where Int(found.owners[y * 400 + x]) != (x < 200 || arm(x, y) ? 0 : 1) { wrong += 1 } }
        #expect(wrong == 0, "\(wrong) places are the other's")
        #expect(found.people.enumerated().allSatisfy { found.person(at: $1.point) == $0 && $1.portrait != nil })
        #expect(abs(found.people[0].point.x - 100) < 2 && abs(found.people[1].point.x - 300) < 2)
        // Together their shares leave nothing out and take nothing twice, at the border too.
        let shares = found.people.indices.map { found.share(of: $0) }
        #expect((0..<400 * 300).allSatisfy { abs(Int(shares[0].data[$0]) + Int(shares[1].data[$0]) - 255) <= 2 })
    }

    /// What no mask has goes to whoever is nearest, and nobody is said to be there; what a mask has for two is split
    /// between them by their heads.
    @Test func whatIsNoOnesOwnGoesToTheNearest() throws {
        let image = try drawn(400, 300) { x, y in y < 150 ? (180, 140, 120) : (90, 90, 90) }
        let heads = [Head(face: CGRect(x: 280, y: 40, width: 40, height: 40)), Head(face: CGRect(x: 80, y: 40, width: 40, height: 40))]
        let found = try PeopleInPicture.apart(heads, claims: [.init(members: [0, 1], mask: mask(400, 300) { _, y in y < 150 ? 255 : 0 })], in: image)
        // Listed from left to right, however they were found.
        #expect(found.people.count == 2 && found.people[0].head.midX < found.people[1].head.midX)
        #expect(found.person(at: CGPoint(x: 100, y: 120)) == 0 && found.person(at: CGPoint(x: 300, y: 120)) == 1)
        let split = found.owners[(100 * 400)..<(101 * 400)].filter { $0 == 0 }.count
        #expect(abs(split - 200) < 12, "split at \(split)")
        #expect(found.person(at: CGPoint(x: 100, y: 280)) == nil && found.owners[280 * 400 + 100] == PeopleInPicture.unclaimed)
        #expect(found.owners[280 * 400 + 300] == PeopleInPicture.unclaimed | 1)
        #expect(found.person(at: CGPoint(x: -1, y: 20)) == nil && found.person(at: CGPoint(x: 400, y: 20)) == nil)
        #expect(PeopleInPicture.nobody.person(at: .zero) == nil)
        #expect(try PeopleInPicture.apart([], claims: [], in: image).people.isEmpty)
    }

    /// Where someone's mask has spilled in a small patch on another's coat, the coat stays whole; their hand on it stays theirs.
    @Test func aStrayPatchGoesBackToTheCoatItLiesOn() throws {
        func patch(_ x: Int, _ y: Int) -> Bool { (40..<54).contains(x) && (160..<174).contains(y) }
        func hand(_ x: Int, _ y: Int) -> Bool { (120..<150).contains(x) && (200..<230).contains(y) }
        let image = try drawn(400, 300) { x, y in hand(x, y) ? (220, 180, 160) : x < 200 ? (150, 60, 50) : (60, 80, 150) }
        let heads = [Head(face: CGRect(x: 80, y: 40, width: 40, height: 40)), Head(face: CGRect(x: 280, y: 40, width: 40, height: 40))]
        let claims = [PeopleInPicture.Claim(members: [0], mask: mask(400, 300) { x, y in x >= 200 ? 0 : patch(x, y) || hand(x, y) ? 150 : 255 }),
                      PeopleInPicture.Claim(members: [1], mask: mask(400, 300) { x, y in x >= 200 || patch(x, y) || hand(x, y) ? 255 : 0 })]
        let found = try PeopleInPicture.apart(heads, claims: claims, in: image)
        var wrong = 0
        for y in 0..<300 { for x in 0..<400 where Int(found.owners[y * 400 + x]) != (x >= 200 || hand(x, y) ? 1 : 0) { wrong += 1 } }
        #expect(wrong == 0, "\(wrong) places are the other's")
    }

    /// The outline of everyone has only the large one in it: kept to the small one, whom a closer look found, the mask is theirs.
    @Test func someoneTheOutlinePassesOverIsStillTheirOwn() throws {
        func isSmall(_ x: Int, _ y: Int) -> Bool { (300..<340).contains(x) && (100..<200).contains(y) }
        let image = try drawn(400, 300) { x, y in x < 200 ? (150, 60, 50) : isSmall(x, y) ? (60, 80, 150) : (170, 170, 170) }
        let heads = [Head(face: CGRect(x: 80, y: 40, width: 40, height: 40)), Head(face: CGRect(x: 312, y: 100, width: 16, height: 16))]
        let claims = [PeopleInPicture.Claim(members: [0], mask: mask(400, 300) { x, _ in x < 200 ? 255 : 0 }), PeopleInPicture.Claim(members: [1], mask: mask(400, 300) { x, y in isSmall(x, y) ? 255 : 0 })]
        let found = try PeopleInPicture.apart(heads, claims: claims, in: image), large = mask(400, 300) { x, _ in x < 200 ? 255 : 0 }
        let everyone = try large.image(width: 400, height: 300)
        let own = try FaceMasks.plane(of: found.outline(of: 1, in: everyone, image), width: 400, height: 300)
        #expect(own.data[150 * 400 + 320] > 240 && own.data[150 * 400 + 260] < 10 && own.data[250 * 400 + 320] < 10)
        #expect(own.data[150 * 400 + 100] == 255, "and nobody loses anything by it")
        #expect(try found.outline(of: 0, in: everyone, image) === everyone)
        // Someone it has at least half of is as it has them.
        let half = try mask(400, 300) { x, y in x < 200 || isSmall(x, y) && y < 160 ? 255 : 0 }.image(width: 400, height: 300)
        #expect(try found.outline(of: 1, in: half, image) === half)
    }

    @Test func aHeadIsCountedOnceHoweverItWasFound() {
        let face = CGRect(x: 100, y: 60, width: 40, height: 40)
        func heads(_ faces: [CGRect], _ bodies: [CGRect], _ posed: [CGRect]) -> [CGRect] { PeopleInPicture.heads(faces: faces, bodies: bodies, posed: posed).map(\.face) }
        // A face, the body under it and the pose of the same one.
        #expect(heads([face], [CGRect(x: 60, y: 30, width: 120, height: 200)], [face.offsetBy(dx: 6, dy: 3)]) == [face])
        // Someone's back beside them, with no face: a head at the top of that body, or where the pose has it.
        let back = CGRect(x: 300, y: 40, width: 120, height: 180), guessed = heads([face], [CGRect(x: 60, y: 30, width: 120, height: 200), back], [])
        #expect(guessed.count == 2 && back.contains(guessed[0]) && guessed[0].midY < 100 && abs(guessed[0].midX - 360) < 1)
        let posed = CGRect(x: 330, y: 70, width: 38, height: 38)
        #expect(Set(heads([face], [back], [posed, face]).map(\.minX)) == [100, 330])
        // Of a crowd, the largest.
        let crowd = (0..<60).map { CGRect(x: $0 * 50, y: 0, width: 10 + $0 % 30, height: 20) }
        #expect(heads(crowd, [], []).count == PeopleInPicture.limit && heads(crowd, [], []).allSatisfy { $0.width >= 27 })
    }

    @Test func aMaskGoesToTheHeadItCovers() {
        let heads = [Head(face: CGRect(x: 40, y: 40, width: 40, height: 40)), Head(face: CGRect(x: 200, y: 40, width: 40, height: 40))]
        func members(_ masks: [MaskPlane], _ heads: [Head]) -> (claims: [[Int]], heads: Int) {
            var heads = heads
            return (PeopleInPicture.claims(of: masks, heads: &heads).map(\.members), heads.count)
        }
        let first = mask(400, 300) { x, y in (20..<100).contains(x) && y > 20 ? 255 : 0 }, both = mask(400, 300) { x, y in x < 260 && y > 20 ? 255 : 0 }
        #expect(members([first], heads) == ([[0]], 2) && members([both], heads) == ([[0, 1]], 2))
        // One that ends under a chin is that head's body; one with no head near is someone no one saw; a speck is no one.
        let body = mask(400, 300) { x, y in (180..<260).contains(x) && y > 90 ? 255 : 0 }, other = mask(400, 300) { x, y in x > 300 && y > 100 ? 255 : 0 }
        #expect(members([first, body], heads) == ([[0], [1]], 2) && members([first, other], heads) == ([[0], [2]], 3))
        #expect(members([first, mask(400, 300) { x, y in x > 390 && y > 290 ? 255 : 0 }], heads) == ([[0]], 2))
        // Hands reaching in from outside the picture are no one to choose.
        #expect(members([body, other], []) == ([], 0))
    }

    @Test func nobodyIsFoundInADrawing() throws {
        #expect(try PeopleInPicture.find(in: CameraRawMaskPanelTests.picture(400, 300)).people.isEmpty)
        #expect(try PeopleInPicture.find(in: CameraRawMaskPanelTests.picture(40, 32)).people.isEmpty)
    }
}
