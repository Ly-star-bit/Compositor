import AppKit
import Testing
@testable import Compositor

/// The masks and the selections of a part of the people in a picture: skin, hair, lips, eyes and clothes. No face is found in a
/// drawing, so what finds them is put in by hand, and what tells skin from hair is given a head drawn by hand.
@MainActor struct PeopleMaskTests {
    /// 40 × 30: skin on the left half, hair in the top rows of the right one, lips in the middle; the eyes are shut.
    nonisolated static func parts() -> PeopleParts {
        var skin = MaskPlane(width: 40, height: 30), hair = skin, lips = skin
        for y in 0..<30 { for x in 0..<40 {
            if x < 20 { skin.data[y * 40 + x] = 255 } else if y < 10 { hair.data[y * 40 + x] = 255 }
            if (18..<23).contains(x), (14..<17).contains(y) { lips.data[y * 40 + x] = 255 }
        } }
        return PeopleParts(skin: skin, hair: hair, lips: lips, eyes: MaskPlane(width: 40, height: 30))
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
    /// The mask's gray at places on the 120 × 90 canvas.
    private func grays(_ session: EditorSession, _ points: [(Int, Int)]) throws -> [Int] {
        let image = try #require(try layer(session).mask?.asset.image)
        let plane = try FaceMasks.plane(of: image, width: image.width, height: image.height)
        #expect(image.width == 120 && image.height == 90)
        return points.map { Int(plane.data[$0.1 * 120 + $0.0]) }
    }
    /// The panel open, with the parts given by `parts()`, and how often they were looked for.
    private func panel() async throws -> (session: EditorSession, asked: Counter) {
        let session = try await CameraRawMaskPanelTests.panel(), asked = Counter()
        session.cameraRawMaskEdit?.picture.findParts = { _ in asked.add(); return Self.parts() }
        return (session, asked)
    }

    // MARK: The panel's masks

    @Test func eachPartIsMaskedAndThePeopleAreLookedForOnce() async throws {
        let (session, asked) = try await panel()
        let places = [(20, 60), (100, 10), (66, 46), (100, 80)]
        for (kind, expected) in [(CameraRawMaskSource.Kind.skin, [255, 0, 0, 0]), (.hair, [0, 255, 0, 0]), (.lips, [0, 0, 255, 0])] {
            await session.makeCameraRawMask(kind)
            await session.settleCameraRawMask()
            #expect(try grays(session, places) == expected, "\(kind)")
            let source = try #require(try layer(session).adjustment?.cameraRawMask)
            #expect(source.kind == kind && source.picture?.count == CameraRawMaskPicture.sampleLength && !source.isInverted)
        }
        #expect(asked.value == 1)
        session.cancelFilter()
        #expect(try layer(session).mask == nil && (layer(session)).adjustment?.cameraRawMask == nil)
    }

    @Test func aPartGoesTogetherWithOtherShapesInvertsAndIsUndone() async throws {
        let (session, asked) = try await panel()
        await session.makeCameraRawMask(.skin)
        session.changeCameraRawMask { $0.isInverted = true }
        await session.settleCameraRawMask()
        #expect(try grays(session, [(20, 60), (100, 60)]) == [0, 255])
        session.undoFilterChange()
        #expect(try grays(session, [(20, 60), (100, 60)]) == [255, 0] && (layer(session)).adjustment?.cameraRawMask?.isInverted == false)
        // Hair added to it, and the lips taken out.
        await session.makeCameraRawMask(.hair, .add)
        await session.settleCameraRawMask()
        #expect(try grays(session, [(20, 60), (100, 10), (100, 60)]) == [255, 255, 0])
        await session.makeCameraRawMask(.lips, .subtract)
        await session.settleCameraRawMask()
        #expect(try grays(session, [(20, 60), (100, 10), (57, 46)]) == [255, 255, 0])
        session.undoFilterChange()
        #expect(try grays(session, [(57, 46)]) == [255])
        await session.commitFilter()
        #expect(asked.value == 1)
        // Opened again it is another picture to look in; Update makes the mask again.
        try await CameraRawMaskPanelTests.open(session)
        session.cameraRawMaskEdit?.picture.findParts = { _ in asked.add(); return Self.parts() }
        await session.makeCameraRawMask(.skin)
        await session.updateCameraRawMask()
        await session.settleCameraRawMask()
        #expect(asked.value == 2 && session.cameraRawMaskEdit?.message == nil)
        #expect(try layer(session).adjustment?.cameraRawMask?.kind == .skin)
        session.cancelFilter()
    }

    @Test func noFaceAndNoSuchPartSaySoAndLeaveTheMask() async throws {
        let (session, _) = try await panel(), masks = try #require(session.cameraRawMaskEdit)
        await session.makeCameraRawMask(.linear)
        await session.settleCameraRawMask()
        let kept = try layer(session)
        await session.makeCameraRawMask(.eyes)
        #expect(try masks.message == PeopleParts.Failure.none(.eyes).localizedDescription && masks.finding == nil && (layer(session)) == kept)
        session.cancelFilter()
        // The finder itself, on a picture with nobody in it.
        let empty = CameraRawMaskPicture(try CameraRawMaskPanelTests.picture(400, 300))
        for kind in [CameraRawMaskSource.Kind.skin, .hair, .lips, .eyes] {
            #expect(throws: PeopleParts.Failure.self) { try empty.cutout(kind) }
        }
        #expect(PeopleParts.Failure.noFace.localizedDescription.hasPrefix("No face was found"))
    }

    @Test func aSystemWithoutAFinderSaysSoRatherThanThatThereIsNone() throws {
        var parts = Self.parts()
        for part in [PeoplePart.beard, .glasses] {
            #expect(throws: PeopleParts.Failure.noFinder(part)) { try parts.mask(part, width: 40, height: 30) }
            #expect(PeopleParts.Failure.noFinder(part).localizedDescription.hasPrefix("This version of macOS can’t find"))
        }
        parts.beard = MaskPlane(width: 40, height: 30)
        parts.glasses = parts.beard
        for part in [PeoplePart.beard, .glasses] { #expect(throws: PeopleParts.Failure.none(part)) { try parts.mask(part, width: 40, height: 30) } }
        #expect(PeopleParts.Failure.noFinder(.clothes).localizedDescription.contains("Settings › AI"))
        // Nor would a face help there: these say so in a picture without one too.
        let picture = CameraRawMaskPicture(try CameraRawMaskPanelTests.picture(40, 30))
        picture.findParts = { _ in throw PeopleParts.Failure.noFaceToGoBy }
        for (kind, failure) in [(CameraRawMaskSource.Kind.beard, PeopleParts.Failure.noFinder(.beard)), (.glasses, .noFinder(.glasses)), (.skin, .noFaceToGoBy), (.lips, .noFaceToGoBy)] {
            #expect(throws: failure) { try picture.cutout(kind) }
        }
    }

    // MARK: Clothes

    /// The lower right quarter of the picture, once the model is there.
    private nonisolated static func clothes() -> MaskPlane {
        var plane = MaskPlane(width: 40, height: 30)
        for y in 15..<30 { for x in 20..<40 { plane.data[y * 40 + x] = 255 } }
        return plane
    }
    /// `panel()` with clothes found by a model that isn't there until `arrives` is raised, and how often they were looked for.
    private func clothesPanel() async throws -> (session: EditorSession, parts: Counter, clothes: Counter, arrives: Counter) {
        let (session, parts) = try await panel(), clothes = Counter(), arrives = Counter()
        lookForClothes(session, clothes, arrives)
        return (session, parts, clothes, arrives)
    }
    private func lookForClothes(_ session: EditorSession, _ asked: Counter, _ arrives: Counter) {
        session.cameraRawMaskEdit?.picture.findClothes = { _ in
            asked.add()
            guard arrives.value > 0 else { throw PeopleParts.Failure.noFinder(.clothes) }
            return Self.clothes()
        }
    }

    @Test func clothesAreLookedForByThemselvesAndOnlyWhenAskedFor() async throws {
        let (session, parts, clothes, arrives) = try await clothesPanel()
        arrives.add()
        await session.makeCameraRawMask(.skin)
        await session.settleCameraRawMask()
        #expect(parts.value == 1 && clothes.value == 0)
        await session.makeCameraRawMask(.clothes, .add)
        await session.settleCameraRawMask()
        #expect(try grays(session, [(20, 60), (100, 60), (100, 10)]) == [255, 255, 0])
        await session.makeCameraRawMask(.clothes)
        await session.settleCameraRawMask()
        #expect(try grays(session, [(20, 60), (100, 60), (100, 10)]) == [0, 255, 0])
        #expect(try layer(session).adjustment?.cameraRawMask?.kind == .clothes && parts.value == 1 && clothes.value == 1)
        session.cancelFilter()
        // Nor do they wait for a face to be found.
        let (other, faces, _, there) = try await clothesPanel()
        there.add()
        await other.makeCameraRawMask(.clothes)
        #expect(faces.value == 0 && other.cameraRawMaskEdit?.message == nil && other.cameraRawMaskEdit?.hasMask == true)
        other.cancelFilter()
    }

    @Test func clothesAskedForBeforeTheirModelIsThereAreMaskedOnceItIs() async throws {
        let (session, _, clothes, arrives) = try await clothesPanel(), masks = try #require(session.cameraRawMaskEdit)
        await session.makeCameraRawMask(.skin)
        await session.settleCameraRawMask()
        let kept = try layer(session), steps = masks.past.count
        await session.makeCameraRawMask(.clothes, .add)
        #expect(try masks.message == PeopleParts.Failure.noFinder(.clothes).localizedDescription && layer(session) == kept && masks.past.count == steps)
        #expect(masks.waiting?.shape.kind == .clothes && masks.waiting?.how == .add && masks.finding == nil)
        // The sliders may be moved meanwhile, and it goes on waiting.
        var settings = try #require(session.filterEdit?.settings)
        settings.cameraRaw.exposure = 1
        session.updateFilter(settings, preview: true)
        #expect(masks.waiting != nil && masks.message != nil)
        arrives.add()
        await session.makeWaitingCameraRawMask()
        await session.settleCameraRawMask()
        #expect(try grays(session, [(20, 60), (100, 60), (100, 10)]) == [255, 255, 0])
        #expect(masks.waiting == nil && masks.message == nil && clothes.value == 2)
        // Nothing waits any more: nothing more is made.
        let made = try layer(session)
        await session.makeWaitingCameraRawMask()
        #expect(try layer(session) == made && clothes.value == 2)
        await session.commitFilter()
        #expect(try layer(session).adjustment?.cameraRaw.exposure == 1)
    }

    @Test func clothesNoLongerAskedForAreNotMadeWhenTheirModelComes() async throws {
        for other in 0..<7 {
            let (session, _, clothes, arrives) = try await clothesPanel(), masks = try #require(session.cameraRawMaskEdit)
            await session.makeCameraRawMask(.linear)
            await session.settleCameraRawMask()
            if other == 6 { session.undoFilterChange() }
            await session.makeCameraRawMask(.clothes)
            #expect(masks.waiting != nil)
            switch other {
            case 0: await session.makeCameraRawMask(.radial)
            case 1: session.invertCameraRawMask()
            case 2: session.removeCameraRawMask()
            case 3: await session.makeCameraRawMask(.color)
            case 4: session.cancelFilter()
            case 5: session.undoFilterChange()
            default: session.redoFilterChange()
            }
            await session.settleCameraRawMask()
            #expect(other == 4 || masks.waiting == nil && masks.message == nil, "\(other)")
            let kept = try layer(session)
            arrives.add()
            await session.makeWaitingCameraRawMask()
            #expect(try layer(session) == kept && clothes.value == 1, "\(other)")
            if other != 4 { session.cancelFilter() }
        }
    }

    @Test func aMessageGoesWithTheNextStepOfTheMaskAndNotWithTheSliders() async throws {
        for (other, stays) in [(0, false), (1, false), (2, true), (3, true)] {
            let (session, _) = try await panel(), masks = try #require(session.cameraRawMaskEdit)
            await session.makeCameraRawMask(.linear)
            await session.settleCameraRawMask()
            var settings = try #require(session.filterEdit?.settings)
            settings.cameraRaw.exposure = 1
            if other == 3 { session.updateFilter(settings, preview: true) }
            await session.makeCameraRawMask(.eyes)
            #expect(masks.message != nil)
            switch other {
            case 0: session.invertCameraRawMask()
            case 1: session.undoFilterChange()
            case 2: session.updateFilter(settings, preview: true)
            // The step taken back is the sliders'.
            default: session.undoFilterChange()
            }
            await session.settleCameraRawMask()
            #expect((masks.message != nil) == stays, "\(other)")
            session.cancelFilter()
        }
    }

    @Test func aSavedClothesMaskLooksAsItDidWithoutTheModel() async throws {
        let (session, _, _, arrives) = try await clothesPanel()
        arrives.add()
        await session.makeCameraRawMask(.clothes)
        session.changeCameraRawMask { $0.isInverted = true }
        await session.commitFilter()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Clothes-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        // Opened on a Mac without it.
        let opened = EditorSession()
        opened.installProject(try await ProjectStore.shared.load(from: url), from: nil)
        let places = [(20, 60), (100, 60), (100, 10)]
        #expect(try grays(opened, places) == [255, 0, 255])
        try await CameraRawMaskPanelTests.open(opened)
        let clothes = Counter(), none = Counter(), masks = try #require(opened.cameraRawMaskEdit)
        lookForClothes(opened, clothes, none)
        #expect(try grays(opened, places) == [255, 0, 255] && masks.recipe.shape?.kind == .clothes && clothes.value == 0 && masks.message == nil)
        // Update can't make it again: it says why, and what is there stays.
        let kept = try layer(opened)
        await opened.updateCameraRawMask()
        await opened.settleCameraRawMask()
        #expect(try layer(opened) == kept && masks.message == PeopleParts.Failure.noFinder(.clothes).localizedDescription && masks.waiting != nil)
        // It can still be turned round, being there.
        opened.invertCameraRawMask()
        await opened.settleCameraRawMask()
        #expect(try grays(opened, places) == [0, 255, 0] && masks.message == nil && masks.waiting == nil)
        opened.undoFilterChange()
        await opened.settleCameraRawMask()
        #expect(try grays(opened, places) == [255, 0, 255])
        // With the model there, it goes on as ever.
        none.add()
        await opened.updateCameraRawMask()
        await opened.settleCameraRawMask()
        #expect(try grays(opened, places) == [255, 0, 255] && masks.message == nil)
        opened.cancelFilter()
        #expect(try layer(opened) == kept)
    }

    // MARK: Files

    @Test func aPartsMaskTakesItsVersionAndTheKindsBeforeStayWhereTheyWere() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PeopleMask-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = try CameraRawMaskPanelTests.document()
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
        for kind in CameraRawMaskSource.Kind.allCases {
            let isLater = [CameraRawMaskSource.Kind.beard, .glasses, .clothes].contains(kind)
            let isPart = [CameraRawMaskSource.Kind.skin, .hair, .lips, .eyes].contains(kind) || isLater, version = isLater ? 32 : isPart ? 31 : 28
            #expect((kind.part != nil) == isPart && kind.part.map { $0.rawValue == kind.rawValue } != false)
            session.document?.layers[index].adjustment?.cameraRawMask = .starting(kind, on: CGSize(width: 120, height: 90))
            let snapshot = try #require(session.projectSnapshot())
            _ = try await ProjectStore.shared.save(snapshot, to: url)
            let loaded = try await ProjectStore.shared.load(from: url).manifest
            #expect(loaded.version == version, "\(kind)")
            #expect(loaded.layers[index].adjustment == snapshot.manifest.layers[index].adjustment)
            guard isPart else { continue }
            // Said to be from before there were any, it is refused as a whole.
            let file = url.appendingPathComponent("manifest.json")
            var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            for version in 28..<version {
                saved["version"] = version
                try JSONSerialization.data(withJSONObject: saved).write(to: file)
                await #expect(throws: (any Error).self, "\(kind) at \(version)") { _ = try await ProjectStore.shared.load(from: url) }
            }
        }
    }

    // MARK: The Select menu

    @Test func aPartIsSelectedAsTheSubjectIs() async throws {
        let session = try CameraRawMaskPanelTests.document()
        await session.selectPeople(.skin) { _ in Self.parts() }
        var box = try #require(session.document?.selection).path.boundingBoxOfPath
        #expect(abs(box.minX) < 1 && abs(box.maxX - 60) < 2 && abs(box.maxY - 90) < 1)
        #expect(session.history.undoName == "Select Skin" && !session.isProjectBusy && session.brushError == nil)
        await session.selectPeople(.hair, mode: .add) { _ in Self.parts() }
        box = try #require(session.document?.selection).path.boundingBoxOfPath
        #expect(abs(box.maxX - 120) < 1)
        await session.selectPeople(.skin, mode: .subtract) { _ in Self.parts() }
        box = try #require(session.document?.selection).path.boundingBoxOfPath
        #expect(abs(box.minX - 60) < 2 && abs(box.maxY - 30) < 2)
        // Nobody there, or none of it: said, and the selection stays.
        let kept = session.document?.selection
        await session.selectPeople(.lips) { _ in nil }
        #expect(session.brushError == PeopleParts.Failure.nobody.localizedDescription && session.document?.selection == kept)
        await session.selectPeople(.eyes) { _ in Self.parts() }
        #expect(session.brushError == PeopleParts.Failure.none(.eyes).localizedDescription && session.document?.selection == kept && !session.isProjectBusy)
        session.undo(); session.undo(); session.undo()
        #expect(session.document?.selection == nil)
    }

    @Test func theCommandsHaveNoKeyOfTheirOwnAndAreFoundInChinese() throws {
        for title in ["Select Skin", "Select Hair", "Select Lips"] {
            let action = try #require(ShortcutDefinition.all.first { $0.id == "Menus:" + title })
            #expect(action.original.isNone, "\(title)")
        }
        let entries = ["选择 › 主体", "选择 › 皮肤", "选择 › 头发", "选择 › 嘴唇"].map {
            CommandPaletteSearch.withOtherNames(CommandPaletteEntry(id: $0, shortcut: nil, isEnabled: true, perform: {}),
                                                english: ["选择": ["Select"], "主体": ["Subject"], "皮肤": ["Skin"], "头发": ["Hair"], "嘴唇": ["Lips"]])
        }
        for (query, title) in [("pifu", "皮肤"), ("皮肤", "皮肤"), ("skin", "皮肤"), ("toufa", "头发"), ("hair", "头发"), ("zuichun", "嘴唇"), ("zc", "嘴唇")] {
            #expect(CommandPaletteSearch.rank(entries, query: query).first?.id == "选择 › " + title, "\(query)")
        }
    }

    // MARK: A head

    /// Skin and hair of the drawn head as the masks have them, at places of its layout.
    private func head(_ drawn: (pixels: [UInt8], person: MaskPlane)) throws -> (skin: (Int, Int) -> Int, hair: (Int, Int) -> Int) {
        let width = HairMaskTests.width, height = HairMaskTests.height
        let face = AutoPortraitTests.face(center: CGPoint(x: 500, y: 500)).scaled(by: 0.5), frame = try #require(FaceFrame(face))
        let masks = try #require(try FaceMasks.masks(for: [face], over: drawn.pixels, width: width, height: height, includeHair: true, person: drawn.person))
        var skin = masks.skin, hair = masks.hair
        let found = try #require(try PeopleHead(face, frame: frame, pixels: drawn.pixels, masks: masks, body: nil, person: drawn.person))
        try found.lay(over: &skin, &hair, masks: masks, pixels: drawn.pixels, person: drawn.person, unit: frame.eyeDistance) { _, _ in true }
        return ({ Int(skin.data[$1 / 2 * width + $0 / 2]) }, { Int(hair.data[$1 / 2 * width + $0 / 2]) })
    }

    /// The same drawing without any color.
    private func gray(_ drawn: (pixels: [UInt8], person: MaskPlane)) -> (pixels: [UInt8], person: MaskPlane) {
        var pixels = drawn.pixels
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let red = Int(pixels[i]) * 77, green = Int(pixels[i + 1]) * 150, blue = Int(pixels[i + 2]) * 29
            for part in 0..<3 { pixels[i + part] = UInt8((red + green + blue) / 256) }
        }
        return (pixels, drawn.person)
    }

    /// The drawn head with other colors at places of its layout, where `color` gives any; elsewhere `isBackdrop` is where nobody is.
    private func painted(_ drawn: (pixels: [UInt8], person: MaskPlane) = HairMaskTests.head(), isBackdrop: (Double, Double) -> Bool = { _, _ in false },
                         _ color: (Double, Double, [Double]) -> [Double]?) -> (pixels: [UInt8], person: MaskPlane) {
        var drawn = drawn
        for row in 0..<HairMaskTests.height { for column in 0..<HairMaskTests.width {
            let i = row * HairMaskTests.width + column, x = Double(column * 2), y = Double(row * 2), now = (0..<3).map { Double(drawn.pixels[i * 4 + $0]) }
            let painted = color(x, y, now)
            guard let new = painted ?? (isBackdrop(x, y) ? [110, 140, 90] : nil) else { continue }
            for part in 0..<3 { drawn.pixels[i * 4 + part] = UInt8(max(0, min(255, new[part]))) }
            drawn.person.data[i] = painted == nil ? 0 : 255
        } }
        return drawn
    }
    private nonisolated static func isIn(_ x: Double, _ y: Double, _ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> Bool {
        (x - cx) * (x - cx) / (rx * rx) + (y - cy) * (y - cy) / (ry * ry) < 1
    }
    /// The drawn skin, as rough as freckles make it, at a place of its layout.
    private nonisolated static func freckled(_ skin: [Double], _ x: Double, _ y: Double) -> [Double] {
        let isFreckle = (Int(x / 8) * 7919 + Int(y / 8) * 104729) % 97 % 2 == 0
        return skin.map { $0 + (isFreckle ? -16 : 12) }
    }
    /// Beside the face and under it, where the drawn head's locks hang.
    private nonisolated static func isLock(_ x: Double, _ y: Double) -> Bool { y > 480 && y < 1400 && abs(x - 500) > 80 && !isIn(x, y, 500, 510, 190, 330) }

    @Test(arguments: [false, true]) func theNeckIsSkinAndTheHairIsAllOfIt(inGray: Bool) throws {
        let drawn = HairMaskTests.head(), found = try head(inGray ? gray(drawn) : drawn)
        for (x, y) in [(500, 330), (500, 600), (380, 640)] { #expect(found.skin(x, y) > 200 && found.hair(x, y) < 20, "skin at \(x), \(y)") }
        for (x, y) in [(500, 130), (250, 420), (750, 420), (240, 700), (760, 700)] { #expect(found.hair(x, y) > 200 && found.skin(x, y) < 20, "hair at \(x), \(y)") }
        // Not the eyes, the brows, the lips, the shirt nor the backdrop.
        for (x, y) in [(400, 500), (600, 500), (500, 710), (400, 455), (500, 1200), (60, 500)] { #expect(found.skin(x, y) < 30, "no skin at \(x), \(y)") }
        #expect(found.hair(60, 500) < 5 && found.hair(500, 1200) < 5)
        if !inGray { #expect(found.skin(500, 950) > 200, "the neck") }
    }

    /// To its ends, a long way under the chin, and with no level line across it.
    @Test(arguments: [false, true]) func longHairIsHairToItsEnds(inGray: Bool) throws {
        // Locks that hang wide of the head, softer in its shade, about a dark blouse.
        let drawn = painted { x, y, now in
            if now[0] == 224 { return Self.freckled(now, x, y) }
            guard y > 480, y < 1400, abs(x - 500) > 190, abs(x - 500) < 440, !Self.isIn(x, y, 500, 510, 190, 330) else { return y > 1000 ? [70, 48, 36] : nil }
            let shade = min(1, max(0, (y - 700) / 200)), strand = 45 * sin(x * 0.65 + 3 * sin(y * 0.011)) * (1 - 0.5 * shade), light = 1 - 0.3 * shade
            return [(92 + strand) * light, (62 + strand * 0.8) * light, (46 + strand * 0.7) * light]
        }
        let found = try head(inGray ? gray(drawn) : drawn)
        for x in [120, 255, 745, 880] { for y in stride(from: 700, through: 1360, by: 20) { #expect(found.hair(x, y) > 200, "at \(x), \(y)") } }
        #expect(found.hair(255, 1450) < 15 && found.hair(500, 1100) < 5)
    }

    /// Freckles are as rough as light hair, and its color is near the skin's: it is looked for over the head by itself.
    @Test(arguments: [0.5, 1]) func lightHairOverAFreckledFaceIsHair(strands: Double) throws {
        let found = try head(painted { x, y, now in
            if now[0] < 140 && y < 1400 && now[1] < 125 { return [222 + (now[0] - 92) * strands, 182 + (now[0] - 92) * strands * 0.8, 138 + (now[0] - 92) * strands * 0.7] }
            return now[0] == 224 ? Self.freckled(now, x, y) : nil
        })
        for (x, y) in [(500, 130), (250, 420), (750, 420), (240, 700), (255, 1200)] { #expect(found.hair(x, y) > 200 && found.skin(x, y) < 40, "hair at \(x), \(y)") }
        for (x, y) in [(500, 330), (500, 600), (380, 640)] { #expect(found.skin(x, y) > 200 && found.hair(x, y) < 20, "skin at \(x), \(y)") }
    }

    /// Short dark hair over the collar of a jacket as dark: the jacket has none of its strands.
    @Test(arguments: [false, true]) func aDarkJacketUpToShortHairIsNotHair(inGray: Bool) throws {
        let drawn = painted(isBackdrop: { x, y in Self.isLock(x, y) && y < 1000 && !Self.isIn(x, y, 500, 480, 300, 400) }) { x, y, _ in
            if y > 1000, abs(x - 500) < 120 { return [236, 236, 238] }
            return y > 1000 || y > 780 && abs(x - 500) > 80 && abs(x - 500) < 260 && !Self.isIn(x, y, 500, 510, 190, 330) ? [70, 50, 40] : nil
        }
        let found = try head(inGray ? gray(drawn) : drawn)
        for (x, y) in [(500, 130), (250, 420), (750, 420)] { #expect(found.hair(x, y) > 200, "hair at \(x), \(y)") }
        for (x, y) in [(300, 960), (700, 960), (250, 1100), (750, 1100), (150, 1300), (850, 1300)] { #expect(found.hair(x, y) < 30 && found.skin(x, y) < 30, "jacket at \(x), \(y)") }
    }

    /// Without color a shirt as light as the neck is none of the skin, whose end is soft where no edge shows.
    @Test func aShirtAsLightAsTheNeckIsNotSkinInGray() throws {
        let found = try head(gray(painted(isBackdrop: { x, y in Self.isLock(x, y) && y < 1000 && !Self.isIn(x, y, 500, 480, 300, 400) }) { _, y, _ in y > 1000 ? [186, 186, 186] : nil }))
        for (x, y) in [(500, 330), (500, 600), (500, 840)] { #expect(found.skin(x, y) > 200, "skin at \(x), \(y)") }
        for (x, y) in [(500, 1100), (300, 1100), (700, 1100), (500, 1300), (100, 1300)] { #expect(found.skin(x, y) < 20, "shirt at \(x), \(y)") }
        #expect(stride(from: 880, to: 1100, by: 10).allSatisfy { abs(found.skin(500, $0) - found.skin(500, $0 + 10)) < 60 })
    }

    /// Dark, smooth hair over a rough face: without color it looks like that skin in its shade.
    @Test func darkHairIsNotSkinInGray() throws {
        let found = try head(gray(painted { x, y, now in
            if now[0] == 224 { return Self.freckled(now, x, y) }
            return now[0] < 140 && now[1] < 125 ? now.map { 82 + ($0 - 62) * 0.05 } : nil
        }))
        for (x, y) in [(500, 130), (250, 420), (750, 420), (240, 700)] { #expect(found.hair(x, y) > 200 && found.skin(x, y) < 20, "hair at \(x), \(y)") }
        #expect(found.skin(500, 330) > 200 && found.skin(500, 600) > 200)
    }

    /// A shine, a vein and fine wrinkles on the forehead, near the hair: skin, as what goes all the way round them.
    @Test func aShineAVeinAndWrinklesOnTheForeheadAreSkin() throws {
        let found = try head(painted { x, y, now in
            if Self.isIn(x, y, 590, 330, 34, 26) { return [250, 222, 208] }
            if Self.isIn(x, y, 350, 400, 34, 60) { return now.map { $0 + 22 * sin(x * 0.65) } }
            return abs(x - 410 - (y - 320) * 0.3) < 5 && abs(y - 320) < 50 ? [200, 150, 136] : nil
        })
        for (x, y) in [(590, 330), (575, 330), (605, 338), (410, 320), (404, 304), (350, 400), (365, 385), (360, 430)] { #expect(found.skin(x, y) > 170 && found.hair(x, y) < 20, "forehead at \(x), \(y)") }
    }

    /// Bare shoulders where no body is found: the neck's skin fades out over them, without a line across.
    @Test func theNecksSkinHasNoStraightEnd() throws {
        let found = try head(painted(isBackdrop: { x, y in Self.isLock(x, y) && y < 1000 && !Self.isIn(x, y, 500, 480, 300, 400) }) { _, y, _ in y > 1000 ? [224, 172, 150] : nil })
        #expect(found.skin(500, 950) > 200 && found.skin(500, 1040) > 200 && found.skin(500, 1300) < 20)
        // Nor is there a gap where the face's own mask meets the neck's.
        #expect(stride(from: 780, through: 1040, by: 5).allSatisfy { found.skin(500, $0) > 210 })
        #expect(stride(from: 940, to: 1300, by: 10).allSatisfy { abs(found.skin(500, $0) - found.skin(500, $0 + 10)) < 60 })
        #expect(stride(from: 500, to: 980, by: 10).allSatisfy { abs(found.skin($0, 1040) - found.skin($0 + 10, 1040)) < 60 })
    }

    /// Ears, redder and darker than the cheeks, with the arm of dark glasses over one: skin, and neither of them hair.
    @Test func anEarIsSkinAndTheArmOfGlassesIsNotHair() throws {
        let found = try head(painted(isBackdrop: { x, y in Self.isLock(x, y) && y < 1000 && !(y < 520 && Self.isIn(x, y, 500, 480, 300, 400)) }) { x, y, _ in
            if x > 640, x < 790, abs(y - 550) < 9 { return [70, 48, 36] }
            return Self.isIn(x, y, 310, 570, 40, 80) || Self.isIn(x, y, 690, 570, 40, 80) ? [205, 135, 115] : nil
        })
        for (x, y) in [(295, 570), (705, 570), (298, 610), (702, 610)] { #expect(found.skin(x, y) > 170 && found.hair(x, y) < 20, "ear at \(x), \(y)") }
        #expect(found.hair(500, 130) > 200 && found.hair(250, 420) > 200)
        for x in [700, 720, 750, 775] { #expect(found.hair(x, 550) < 20, "the arm at \(x)") }
    }

    /// A coat as brown and as finely patterned as the hair, with the hair falling over it: its front is none of the hair.
    @Test func aCoatOfTheHairsColorIsNotHair() throws {
        let found = try head(HairMaskTests.head(.coat))
        #expect(found.hair(500, 130) > 200 && found.hair(250, 700) > 200)
        for (x, y) in [(500, 1300), (420, 1250), (900, 1500)] { #expect(found.hair(x, y) < 30, "coat at \(x), \(y)") }
    }

    /// A head without hair is skin to its top, where the retouch's masks end with the forehead.
    @Test func aBaldHeadIsSkinToItsTop() throws {
        var drawn = HairMaskTests.head()
        let width = HairMaskTests.width
        for row in 0..<HairMaskTests.height { for column in 0..<width {
            let x = Double(column * 2) - 500, y = Double(row * 2) - 480, i = row * width + column
            guard drawn.pixels[i * 4] < 140, drawn.person.data[i] > 0 else { continue }
            let onHead = x * x / 52900 + y * y / 160000 < 1, color: [UInt8] = onHead ? [224, 172, 150] : [110, 140, 90]
            for part in 0..<3 { drawn.pixels[i * 4 + part] = color[part] }
            drawn.person.data[i] = onHead ? 255 : 0
        } }
        let found = try head(drawn)
        for (x, y) in [(500, 110), (500, 200), (340, 260), (660, 260)] { #expect(found.skin(x, y) > 200 && found.hair(x, y) < 20, "the head at \(x), \(y)") }
        #expect(found.skin(60, 500) < 10)
    }

    /// Teeth in the shade of a smile's corners, past the opening the landmarks give, are none of the lips; without color where
    /// they are lighter than those.
    @Test(arguments: [false, true]) func theLipsLeaveOutTheTeethInTheMouthsCorners(inGray: Bool) throws {
        let width = HairMaskTests.width, height = HairMaskTests.height
        let face = AutoPortraitTests.face(center: CGPoint(x: 500, y: 500)).scaled(by: 0.5), frame = try #require(FaceFrame(face))
        var pixels = HairMaskTests.head().pixels
        // The lips 160 across and 56 high about (500, 710), and between them teeth nearly to the corners, dark beside the middle.
        for row in 0..<height { for column in 0..<width {
            let x = Double(column * 2) - 500, y = Double(row * 2) - 710, i = (row * width + column) * 4
            guard x * x / 6400 + y * y / 784 < 1 else { continue }
            let isTooth = x * x / 5476 + y * y / 144 < 1
            let color: [UInt8] = !isTooth ? [176, 84, 88] : abs(x) < 40 ? [235, 228, 210] : inGray ? [190, 180, 160] : [96, 84, 66]
            for part in 0..<3 { pixels[i + part] = color[part] }
        } }
        if inGray { pixels = gray((pixels, MaskPlane(width: 0, height: 0))).pixels }
        let masks = try #require(try FaceMasks.masks(for: [face], over: pixels, width: width, height: height))
        let head = try #require(try PeopleHead(face, frame: frame, pixels: pixels, masks: masks, body: nil, person: nil))
        var lips = masks.lips, eyes = masks.irises
        try head.finish(face, eyes: &eyes, lips: &lips, frame: frame, pixels: pixels)
        func at(_ plane: MaskPlane, _ x: Int, _ y: Int) -> Int { Int(plane.data[y / 2 * width + x / 2]) }
        #expect(at(masks.lips, 562, 710) > 120, "the retouch's own mask has them")
        for (x, y) in [(438, 710), (562, 710), (500, 710)] { #expect(at(lips, x, y) < 40, "tooth at \(x), \(y)") }
        for (x, y) in [(500, 690), (500, 730), (460, 728)] { #expect(at(lips, x, y) > 200, "lip at \(x), \(y)") }
    }

    /// Behind sunglasses there are no eyes to mask, whatever the landmarks guess; beside clear glasses' frames there are.
    @Test(arguments: [false, true]) func thereAreNoEyesBehindDarkGlasses(areDark: Bool) throws {
        let width = HairMaskTests.width, height = HairMaskTests.height
        let face = AutoPortraitTests.face(center: CGPoint(x: 500, y: 500)).scaled(by: 0.5), frame = try #require(FaceFrame(face))
        let pixels = painted { x, y, _ in
            let dx = abs(abs(x - 500) - 100), dy = abs(y - 505)
            if dx < 78, dy < 58, areDark || dx > 68 || dy > 48 { return [34, 32, 38 + (y - 447) * 0.1] }
            if Self.isIn(abs(x - 500), y, 100, 500, 14, 14) { return [90, 60, 40] }
            return Self.isIn(abs(x - 500), y, 100, 500, 40, 14) ? [240, 240, 240] : nil
        }.pixels
        let masks = try #require(try FaceMasks.masks(for: [face], over: pixels, width: width, height: height))
        let head = try #require(try PeopleHead(face, frame: frame, pixels: pixels, masks: masks, body: nil, person: nil))
        var lips = masks.lips, eyes = masks.eyeWhites.union(masks.irises)
        try head.finish(face, eyes: &eyes, lips: &lips, frame: frame, pixels: pixels)
        #expect(areDark ? eyes.data.max() == 0 : [200, 300].allSatisfy { eyes.data[250 * width + $0] > 200 })
    }
}
