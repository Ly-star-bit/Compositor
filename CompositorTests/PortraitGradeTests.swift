import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// A recipe's Camera Raw grade: kept from the document's Camera Raw layer, and put on another as a layer over the retouch.
@MainActor struct PortraitGradeTests {
    typealias Placement = RetouchPlacementTests

    static var raw: CameraRawSettings {
        var raw = CameraRawSettings()
        raw.exposure = 0.4; raw.contrast = 20; raw.saturation = -30; raw.temperature = 15; raw.curve.lights = 10; raw.grading.shadows.saturation = 20
        return raw
    }

    /// A Camera Raw layer holding `raw`, on top of everything or at `index`.
    @discardableResult
    static func addGrade(_ session: EditorSession, _ raw: CameraRawSettings, at index: Int? = nil, _ change: (inout ImageLayer) throws -> Void = { _ in }) throws -> UUID {
        var layer = ImageLayer(name: "Camera Raw", blankSize: try #require(session.document).size), adjustment = LayerAdjustment(kind: .cameraRaw)
        adjustment.cameraRaw = raw
        layer.adjustment = adjustment
        try change(&layer)
        let layers = try #require(session.document).layers
        session.beginEdit("Set up"); session.document?.layers.insert(layer, at: index ?? layers.count); session.endEdit()
        return layer.id
    }

    static func recipe(_ grade: GradeRecipe?) -> PortraitRecipe { PortraitRecipe(name: "x", cameraRaw: grade) }

    static func grades(_ session: EditorSession) -> [ImageLayer] { (session.document?.layers ?? []).filter { $0.adjustment?.kind == .cameraRaw } }

    private static func look(_ session: EditorSession) -> PortraitRecipe {
        session.portraitLook(named: "x", auto: AutoPortraitOptions(), makeup: MakeupOptions(), blur: BackgroundBlurSettings(), variants: nil)
    }

    // MARK: The file

    @Test func aRecipeFromBeforeOpensAsItWasAndIsWrittenAsItWas() throws {
        let old = #"{"name":"x","version":1,"auto":{"strength":70},"looks":{"person":{"look":"Creamy Skin","amount":70}}}"#
        let recipe = try JSONDecoder().decode(PortraitRecipe.self, from: Data(old.utf8))
        #expect(recipe.cameraRaw == nil && recipe.auto?.strength == 70 && recipe.looks?.person?.amount == 70)
        let written = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)) as? [String: Any])
        #expect(Set(written.keys) == ["name", "version", "auto", "looks"])
    }

    @Test func aGradeSurvivesTheFileAndMayBeWrittenByHand() throws {
        let grade = GradeRecipe(settings: Self.raw, opacity: 60, blend: LayerBlendMode.softLight.rawValue, underLooks: true)
        let data = try JSONEncoder().encode(Self.recipe(grade))
        #expect(try JSONDecoder().decode(PortraitRecipe.self, from: data).cameraRaw == grade && data.count < 32 * 1024)
        let hand = #"{"name":"x","cameraRaw":{"settings":{"exposure":0.5,"contrast":900}}}"#
        let read = try JSONDecoder().decode(PortraitRecipe.self, from: Data(hand.utf8)), settings = try #require(read.cameraRaw).settings
        #expect(settings.exposure == 0.5 && settings.contrast == 100 && settings.saturation == 0 && read.cameraRaw?.share == 1 && read.cameraRaw?.blendMode == .normal)
        #expect(!read.isEmpty && read.summary == String(localized: "Camera Raw"))
        // One that does nothing is nothing, and one whose color sliders aren't all there isn't read.
        #expect(Self.recipe(GradeRecipe(settings: CameraRawSettings())).isEmpty && Self.recipe(GradeRecipe(settings: Self.raw, opacity: 0)).isEmpty)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(PortraitRecipe.self, from: Data(#"{"name":"x","cameraRaw":{"settings":{"mixer":{"hue":[1,2]}}}}"#.utf8))
        }
    }

    // MARK: Kept from the document

    @Test func theLookKeepsTheGradeOverTheWholePhoto() throws {
        let session = try Placement.session()
        #expect(Self.look(session).cameraRaw == nil)
        let below = try Self.addGrade(session, { var raw = CameraRawSettings(); raw.exposure = 1; return raw }())
        try Self.addGrade(session, Self.raw) { $0.opacity = 0.7; $0.blendMode = .luminosity }
        var grade = try #require(Self.look(session).cameraRaw)
        #expect(grade.settings == Self.raw.asLayer && abs(grade.share - 0.7) < 1e-9 && grade.blendMode == .luminosity && grade.underLooks == nil)
        // One for a part of the photo, one that's hidden and one that does nothing aren't it.
        let part = try #require(try MaskPlane.ellipse(center: CGPoint(x: 20, y: 20), radiusX: 9, radiusY: 9, angle: 0, width: 48, height: 32).image(width: 48, height: 32))
        let count = try #require(session.document).layers.count
        try Self.addGrade(session, Self.raw) { $0.mask = LayerMask(asset: try LayerMask.asset(from: part)) }
        try Self.addGrade(session, Self.raw) { $0.isVisible = false }
        // Nor is one that only evens skin, or that was opened for it and left.
        try Self.addGrade(session, CameraRawSettings())
        try Self.addGrade(session, { var raw = CameraRawSettings(); raw.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.6, blue: 0.5)); return raw }())
        #expect(session.portraitGradeLayer?.id == session.document?.layers[count - 1].id)
        session.document?.layers.remove(at: count - 1)
        #expect(session.portraitGradeLayer?.id == below)
        grade = try #require(session.portraitGrade)
        #expect(grade.settings.exposure == 1)
        session.document?.layers.removeAll { $0.id == below }
        try Self.addGrade(session, CameraRawSettings())
        #expect(session.portraitGrade == nil && Self.look(session).cameraRaw == nil)
    }

    // MARK: Put on

    /// Over the retouch, whose layers hold the ungraded photo: the picture comes out as the retouched one graded.
    @Test func theGradeGoesOverTheRetouchInOneStep() async throws {
        let session = try Placement.session()
        try Placement.retouch(session)
        let retouched = try await Placement.exported(session), steps = session.history.undoCount
        #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: Self.raw))), "\(session.brushError ?? "")")
        let layers = try #require(session.document).layers
        #expect(layers.last?.adjustment?.kind == .cameraRaw && layers.last?.parentID == nil && layers.last?.maskSourceID == nil && layers.last?.mask == nil)
        #expect(session.history.undoCount == steps + 1)
        let shown = try Placement.bytes(try await Placement.exported(session))
        let wanted = try Placement.bytes(try Self.raw.applyAsLayer(retouched, scale: 1, seed: 0, sixteenBit: false, place: .identity))
        let ungraded = try Placement.bytes(retouched)
        #expect(zip(shown, wanted).allSatisfy { abs(Int($0) - Int($1)) <= 1 } && shown != ungraded)
        // Again, and with other settings: one grade, where it was.
        #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: Self.raw))))
        #expect(try Placement.bytes(try await Placement.exported(session)) == shown && Self.grades(session).count == 1)
        var other = Self.raw; other.exposure = -1
        #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: other, opacity: 50, blend: "Screen"))))
        let grade = try #require(Self.grades(session).first)
        #expect(Self.grades(session).count == 1 && grade.id == layers.last?.id && grade.adjustment?.cameraRaw.exposure == -1 && grade.opacity == 0.5 && grade.blendMode == .screen)
        while session.history.undoCount > steps { session.undo() }
        #expect(try Placement.bytes(try await Placement.exported(session)) == ungraded)
    }

    /// A grade that lies under the retouch, where the retouch's copies of the photo cover it, goes for one above; what was
    /// the person's own, hidden or for a part, stays.
    @Test func aGradeUnderTheRetouchGivesWayToOneAboveIt() async throws {
        let session = try Placement.session(), first = try #require(session.activeLayerID)
        try Placement.retouch(session, share: false)
        try Self.addGrade(session, Self.raw, at: 1) { $0.maskSourceID = first }
        let hidden = try Self.addGrade(session, Self.raw) { $0.isVisible = false }
        #expect(await session.applyPortraitRecipe(Self.recipe(try #require(session.portraitGrade))))
        let layers = try #require(session.document).layers, folder = try #require(layers.lastIndex { $0.name.hasPrefix(PortraitRetouchNames.makeupMark) })
        #expect(Self.grades(session).count == 2 && layers.contains { $0.id == hidden })
        let index = try #require(layers.firstIndex { $0.id == session.portraitGradeLayer?.id })
        #expect(index > folder && layers[(folder + 1)..<index].allSatisfy { $0.parentID == layers[folder].id })
        // One above the retouch stays among the person's own layers.
        let own = try Self.addGrade(session, CameraRawSettings()) { $0.adjustment = LayerAdjustment(kind: .curves) }
        session.document?.layers.remove(at: index)
        session.document?.layers.append(layers[index])
        #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: Self.raw, opacity: 40))))
        #expect(session.document?.layers.last?.opacity == 0.4 && session.document?.layers.dropLast().last?.id == own)
    }

    @Test func theGradeKeepsItsSideOfTheLooks() async throws {
        let person = try MaskPlane.ellipse(center: CGPoint(x: 240, y: 160), radiusX: 120, radiusY: 120, angle: 0, width: 480, height: 320).image(width: 480, height: 320)
        for under in [nil, true] {
            let session = try Placement.session()
            var recipe = Self.recipe(GradeRecipe(settings: Self.raw, underLooks: under))
            recipe.looks = LooksRecipe(person: LookRecipe(look: "Creamy Skin"))
            for _ in 0..<2 {
                #expect(await session.applyPortraitRecipe(recipe, findPerson: { _ in person }), "\(session.brushError ?? "")")
                let layers = try #require(session.document).layers
                let looks = try #require(layers.firstIndex { $0.name.hasPrefix(PortraitRetouchNames.looksMark) }), grade = try #require(layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
                #expect((grade < looks) == (under == true) && Self.grades(session).count == 1 && Self.look(session).cameraRaw?.underLooks == under)
            }
        }
    }

    /// Kept to a photo that is a part of the picture, and never put between a layer and the one clipped to it.
    @Test func theGradeKeepsToThePhoto() async throws {
        let place = LayerTransform(origin: CGPoint(x: 100, y: 90), size: CGSize(width: 480, height: 320))
        let session = try Placement.session(canvas: CGSize(width: 700, height: 500), transform: place), photo = try #require(session.activeLayerID)
        let gray = try BrushRaster.context(width: 700, height: 500, mask: false)
        gray.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1); gray.fill(CGRect(x: 0, y: 0, width: 700, height: 500))
        let back = try #require(gray.makeImage())
        session.document?.layers.insert(ImageLayer(asset: ImportedImage(image: back, thumbnail: back, name: "Back"), origin: .zero), at: 0)
        let clipped = try Self.addGrade(session, CameraRawSettings()) { $0.adjustment = LayerAdjustment(kind: .curves); $0.maskSourceID = photo }
        session.selectLayer(photo)
        let before = try Placement.bytes(try await Placement.exported(session))
        #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: Self.raw))), "\(session.brushError ?? "")")
        #expect(session.document?.layers.first { $0.id == clipped }?.maskSourceID == photo && session.document?.layers.last?.adjustment?.kind == .cameraRaw)
        let after = try Placement.bytes(try await Placement.exported(session))
        func changed(_ x: Int, _ y: Int) -> Bool { (0..<3).contains { after[(y * 700 + x) * 4 + $0] != before[(y * 700 + x) * 4 + $0] } }
        #expect(!changed(50, 250) && !changed(650, 250) && !changed(300, 40) && !changed(300, 460) && changed(200, 200) && changed(500, 350))
        // Still the photo's grade, to be kept again and replaced.
        #expect(session.portraitGrade?.settings == Self.raw.asLayer)
        #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: Self.raw))))
        #expect(try Placement.bytes(try await Placement.exported(session)) == after && Self.grades(session).count == 1)
    }

    @Test func aRawCorrectedAsItWasDevelopedIsNotCorrectedAgain() async throws {
        var raw = Self.raw
        raw.optics.enableLensProfile = true
        for corrected in [true, false] {
            let session = try Placement.session()
            session.document?.photo = { var photo = PhotoMetadata(); photo.rawLensCorrected = corrected; return photo }()
            #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: raw))))
            #expect(session.portraitGradeLayer?.adjustment?.cameraRaw.optics.enableLensProfile == !corrected)
        }
    }

    /// A picture of 16 bits, as a RAW comes in, is graded at 16.
    @Test func aDeepPhotoIsGradedAtItsDepth() async throws {
        let session = try Placement.session(), image = try #require(session.activeLayer?.asset?.image)
        session.document?.layers[0].asset = try DeepLayer.asset(try DeepLayer.image(image), name: "Photo")
        #expect(await session.applyPortraitRecipe(Self.recipe(GradeRecipe(settings: Self.raw))))
        let shown = try await ImageExporter.shared.render(try #require(session.projectSnapshot()), sixteenBit: true).image
        #expect(shown.bitsPerComponent == 16)
        let wanted = try Self.raw.applyAsLayer(try DeepLayer.image(image), scale: 1, seed: 0, sixteenBit: true, place: .identity)
        let a = try DeepLayer.canonical(shown), b = try DeepLayer.canonical(wanted)
        let one = try #require(a.data).assumingMemoryBound(to: UInt16.self), two = try #require(b.data).assumingMemoryBound(to: UInt16.self)
        var most = 0
        withExtendedLifetime((a, b)) { for i in 0..<(a.bytesPerRow / 2 * a.height) { most = max(most, abs(Int(one[i]) - Int(two[i]))) } }
        #expect(most <= 128, "\(most) of 65535")
    }
}
