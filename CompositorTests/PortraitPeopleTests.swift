import AppKit
import Combine
import Testing
@testable import Compositor

/// A whole look in a recipe, and its versions for women, men and children: what each person takes of it, and that nobody is
/// treated apart who wasn't said to be someone.
@MainActor struct PortraitPeopleTests {
    private func decode(_ json: String) throws -> PortraitRecipe { try JSONDecoder().decode(PortraitRecipe.self, from: Data(json.utf8)) }

    /// Three faces in the 480 × 320 test photo, left to right.
    static let faces = [CGRect(x: 60, y: 100, width: 60, height: 60), CGRect(x: 210, y: 100, width: 60, height: 60), CGRect(x: 360, y: 100, width: 60, height: 60)]

    static func versions(_ kinds: [PersonKind?], everyone: PersonKind? = nil) -> PortraitVersions {
        PortraitVersions(variants: Dictionary(uniqueKeysWithValues: PersonKind.allCases.map { ($0, .starting($0)) }),
                         people: PortraitPeople(faces: zip(faces, kinds).map { .init(box: $0, kind: $1) }, everyone: everyone))
    }

    // MARK: The recipe

    @Test func anOlderRecipeIsReadAsItWas() throws {
        let recipe = try decode(#"{"name":"Old","auto":{"strength":70,"parts":{"teeth":false}},"makeup":{"look":"Rose"},"body":{"waist":20}}"#)
        #expect(recipe.faceShape == nil && recipe.blur == nil && recipe.looks == nil && recipe.variants == nil && !recipe.hasVariants && !recipe.isEmpty)
        #expect(recipe.versions(for: PortraitPeople(everyone: .child)).shares(Self.faces) { variant, _ in variant.share(of: .smoothing) } == [1, 1, 1])
        // Written again it has only what it had.
        let written = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)) as? [String: Any])
        #expect(Set(written.keys) == ["version", "name", "auto", "makeup", "body"])
    }

    @Test func aWholeLookSurvivesAWriteAndRead() throws {
        var shape = FaceAdjustments(); shape.eyeSize = 20; shape.jawline = -15; shape.leftEye.tilt = 5
        let recipe = PortraitRecipe(name: "Whole", auto: AutoRecipe(AutoPortraitOptions()), faceShape: FaceShapeRecipe.values(shape),
                                    blur: BlurRecipe(amount: 35, byDistance: false),
                                    looks: LooksRecipe(person: LookRecipe(look: "Creamy Skin", amount: 70, skinProtection: 40), background: LookRecipe(look: "Muted Gray")),
                                    variants: VariantRecipe.starting)
        let back = try JSONDecoder().decode(PortraitRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(back == recipe && back.faceAdjustments == shape && back.faceShape?.count == 3 && back.hasVariants)
        #expect(back.blur?.settings == BackgroundBlurSettings(amount: 35, usesDepth: false))
        #expect(back.looks?.person?.settings(protection: 60)?.skinProtection == 40 && back.looks?.background?.settings(protection: 0)?.skinProtection == 0)
        // Every slider the filter has can be kept.
        for (name, path) in FaceShapeRecipe.keys {
            var one = FaceAdjustments(); one[keyPath: path] = 33
            #expect(FaceShapeRecipe.values(one) == [name: 33] && FaceShapeRecipe.adjustments([name: 33]) == one, "\(name)")
        }
    }

    @Test func onePartIsEnoughAndJunkIsKeptOut() throws {
        #expect(try !decode(#"{"name":"x","blur":{}}"#).isEmpty && !decode(#"{"name":"x","looks":{"person":{"look":"Creamy Skin"}}}"#).isEmpty)
        #expect(try !decode(#"{"name":"x","faceShape":{"eyeSize":5}}"#).isEmpty)
        #expect(try decode(#"{"name":"x","faceShape":{"eyeSize":0,"nose":50},"looks":{}}"#).isEmpty)
        #expect(try decode(#"{"name":"x","faceShape":{"eyeSize":900,"smile":-900}}"#).faceAdjustments.eyeSize == 100)
        #expect(BlurRecipe(amount: 900).settings.amount == 100 && LookRecipe(look: "No Such Look").settings(protection: 60) == nil)
        let variant = try #require(try decode(#"{"name":"x","variants":{"men":{"amounts":{"smoothing":250,"tone":-5}},"robots":{}}}"#).variants?["men"])
        #expect(variant.share(of: .smoothing) == 1 && variant.share(of: .tone) == 0 && variant.share(of: .teeth) == 1)
        // An imported table isn't in a recipe.
        var imported = ColorLookSettings(); imported.look = ColorLook.importedID
        #expect(LookRecipe(imported) == nil && LookRecipe(nil) == nil)
    }

    // MARK: The versions

    @Test func menAndChildrenStartLighterAndUnpainted() {
        let man = VariantRecipe.starting(.man), child = VariantRecipe.starting(.child)
        for part in AutoPortraitPart.allCases { #expect(VariantRecipe.starting(.woman).share(of: part) == 1 && child.share(of: part) <= 1 && man.share(of: part) <= 1) }
        for part in [AutoPortraitPart.smoothing, .pores, .wrinkles, .tone, .lips, .brows, .teeth, .contour, .bodySmoothing] {
            #expect(child.share(of: part) < man.share(of: part) && man.share(of: part) <= 1, "\(part)")
        }
        // No makeup unless asked for, by a version that doesn't say as well.
        for kind in [PersonKind.man, .child] { #expect(VariantRecipe.starting(kind).makeupShare(for: kind) == 0 && VariantRecipe().makeupShare(for: kind) == 0) }
        #expect(VariantRecipe.starting(.child).faceShapeShare == 0 && VariantRecipe.starting(.child).bodyShare == 0 && VariantRecipe.starting(.man).bodyShare == 0.5)
        #expect(VariantRecipe().faceShapeShare == 1 && VariantRecipe().bodyShare == 1 && VariantRecipe().makeupShare(for: .woman) == 1 && VariantRecipe(makeup: 40).makeupShare(for: .man) == 0.4)
        #expect(BuiltInRecipes.all.allSatisfy { $0.variants == VariantRecipe.starting })
        // Every name in them is a part's.
        let names = Set(AutoPortraitPart.allCases.map { "\($0.amountPart)" })
        for variant in VariantRecipe.starting.values { #expect(Set((variant.amounts ?? [:]).keys).isSubset(of: names)) }
    }

    @Test func aVersionTheRecipeHasNotIsTheStartingOne() throws {
        let recipe = try decode(#"{"name":"x","makeup":{"look":"Rose"},"variants":{"men":{"amounts":{"smoothing":90}}}}"#)
        let child = recipe.versions(for: PortraitPeople(everyone: .child)), man = recipe.versions(for: PortraitPeople(everyone: .man))
        #expect(child.shares(Self.faces) { $0.makeupShare(for: $1) } == [0, 0, 0] && child.shares(Self.faces) { variant, _ in variant.share(of: .smoothing) } == [0.3, 0.3, 0.3])
        #expect(child.reshapeShares(\.faceShapeShare) == [0] && man.shares(Self.faces) { variant, _ in variant.share(of: .smoothing) } == [0.9, 0.9, 0.9])
        #expect(recipe.versions(for: PortraitPeople()).shares(Self.faces) { $0.makeupShare(for: $1) } == [1, 1, 1])
    }

    @Test func nobodyIsGuessed() {
        let options = RetouchReadbackTests.everything(), makeup = MakeupLook.rose.options
        let split = PersonShares.split(options, versions: Self.versions([nil, nil, nil]), faces: Self.faces)
        #expect(split.options == options && split.shares == nil)
        let worn = PersonShares.split(makeup, versions: Self.versions([]), faces: Self.faces)
        #expect(worn.options == makeup && worn.shares == nil)
    }

    @Test func peopleAllAlikeAreInTheAmounts() {
        var options = RetouchReadbackTests.everything(); options.amounts = [.smoothing: 80, .lips: 50, .pores: 65, .contour: 35]
        let men = PersonShares.split(options, versions: Self.versions([], everyone: .man), faces: Self.faces)
        #expect(men.options.amount(.smoothing) == 48 && men.options.amount(.lips) == 15 && men.options.amount(.blemishes) == 100 && men.shares?.parts.isEmpty == true)
        #expect(men.shares?.whole(men.options).amount(.smoothing) == 80 && men.shares?.whole(men.options).amount(.lips) == 50)
        // What a child has none of isn't made, and comes back when the look is kept.
        let children = PersonShares.split(options, versions: Self.versions([], everyone: .child), faces: Self.faces)
        #expect(!children.options.pores && !children.options.wrinkles && !children.options.brows && children.options.smoothing)
        let whole = children.shares?.whole(children.options)
        #expect(whole?.pores == true && whole?.wrinkles == true && whole?.amount(.pores) == 65 && whole?.amount(.contour) == 35 && abs((whole?.amount(.smoothing) ?? 0) - 80) < 0.001)
        #expect(PersonShares.split(MakeupLook.rose.options, versions: Self.versions([.man, .child, .man]), faces: Self.faces).options == nil)
    }

    @Test func aGroupKeepsEachOnesShare() throws {
        let options = RetouchReadbackTests.everything(), versions = Self.versions([.man, nil, .child])
        let (result, found) = PersonShares.split(options, versions: versions, faces: Self.faces), shares = try #require(found)
        for part in AutoPortraitPart.allCases where part.amountPart == part {
            let wanted = [VariantRecipe.starting(.man).share(of: part), 1, VariantRecipe.starting(.child).share(of: part)]
            let got = (shares.parts[part] ?? [1, 1, 1]).map { $0 * result.amount(part) / options.amount(part) }
            #expect(zip(wanted, got).allSatisfy { abs($0 - $1) < 0.0001 }, "\(part)")
        }
        let makeup = PersonShares.split(MakeupLook.rose.options, versions: versions, faces: Self.faces)
        #expect(makeup.options == MakeupLook.rose.options && makeup.shares?.makeup == [0, 1, 0])
    }

    // MARK: Who is who

    @Test func aChoiceStaysWithItsFace() {
        let faces = Self.faces
        let people = PortraitPeople(faces: zip(faces, [PersonKind.man, .woman, .child]).map { .init(box: $0, kind: $1) })
        // Found again a little off and in another order; one missing; one that wasn't there.
        #expect(people.kinds(of: [faces[2].offsetBy(dx: 9, dy: -6), faces[0].insetBy(dx: 4, dy: 4), faces[1]]) == [.child, .man, .woman])
        #expect(people.kinds(of: [faces[1], faces[2]]) == [.woman, .child])
        #expect(people.kinds(of: faces + [CGRect(x: 20, y: 250, width: 30, height: 30)]) == [.man, .woman, .child, nil])
        // Moved by more than its width, as longer legs move a small face: as many as there were, from left to right.
        #expect(people.kinds(of: faces.map { $0.offsetBy(dx: 0, dy: -90) }) == [.man, .woman, .child])
        #expect(PortraitPeople(everyone: .man).kinds(of: faces) == [.man, .man, .man])
        // A face chosen to be anyone isn't the default's.
        #expect(PortraitPeople(faces: [.init(box: faces[0], kind: nil)], everyone: .man).kinds(of: [faces[0], faces[2]]) == [nil, .man])
    }

    @Test func eachBodyIsReshapedByItsPersonsShare() {
        let people = Self.versions([.man, .woman, .child], everyone: .child).people
        func body(_ face: Int, nose: Bool = true) -> BodyPose {
            let box = Self.faces[face]
            var joints: [BodyJoint: CGPoint] = [.neck: CGPoint(x: box.midX, y: box.maxY + 24), .leftShoulder: CGPoint(x: box.midX - 50, y: box.maxY + 40),
                                                .rightShoulder: CGPoint(x: box.midX + 50, y: box.maxY + 40)]
            if nose { joints[.nose] = CGPoint(x: box.midX, y: box.midY + 6) }
            return BodyPose(joints: joints)
        }
        #expect((0..<3).map { people.kind(ofBody: body($0).joints) } == [.man, .woman, .child] && (0..<3).map { people.kind(ofBody: body($0, nose: false).joints) } == [.man, .woman, .child])
        #expect(people.kind(ofBody: [.neck: CGPoint(x: 165, y: 300)]) == .child && PortraitPeople().kind(ofBody: body(0).joints) == nil)
        var half = body(0), none = body(1); half.share = 0.5; none.share = 0
        let settings = BodyAdjustments(shoulders: 40), whole = BodyLiquify.primitives(settings, bodies: [body(0)])
        #expect(!whole.isEmpty && BodyLiquify.primitives(settings, bodies: [none]).isEmpty && half.scaled(by: 2).share == 0.5)
        #expect(BodyLiquify.primitives(settings, bodies: [half]).count == BodyLiquify.primitives(BodyAdjustments(shoulders: 20), bodies: [body(0)]).count)
        // Told apart only where they differ: chosen or not, everyone at the same share is one share.
        #expect(Self.versions([.man, .man], everyone: .man).reshapeShares(\.bodyShare) == [0.5] && PortraitVersions.none.reshapeShares(\.bodyShare) == [1])
        #expect(Self.versions([.man, nil]).reshapeShares(\.bodyShare) == [0.5, 1, 1])
    }

    @Test func theBookGoesByThePhotosPixels() throws {
        let one = try RetouchPlacementTests.photo(), two = try RetouchPlacementTests.photo(), layer = UUID(), book = PortraitFaceBook()
        #expect(book.people(in: one, layer: layer) == nil)
        book.remember(faces: [Self.faces[1], Self.faces[0]], in: one, layer: layer)
        book.choose(.child, for: 0, layer: layer)
        book.choose(.man, for: 5, layer: layer)
        #expect(book.people(in: one, layer: layer)?.map(\.kind) == [.child, nil] && book.people(in: two, layer: layer) == nil && book.people(in: one, layer: UUID()) == nil)
        // The photo's pixels changed, by a reshape: the same people.
        book.remember(faces: [Self.faces[0].offsetBy(dx: 5, dy: 0), Self.faces[1]], in: two, layer: layer)
        #expect(book.people(in: two, layer: layer)?.map(\.kind) == [.child, nil])
    }

    // MARK: On the photo

    /// The test photo with its skin all over, so what each place gets is what the person there takes.
    static func build() throws -> (session: EditorSession, photo: ImageLayer, build: AutoPortraitBuild, masks: FaceMaskSet) {
        let session = try RetouchPlacementTests.session(), photo = try #require(session.retouchPhotoLayer)
        var masks = try RetouchPlacementTests.masks(), full = MaskPlane(width: masks.width, height: masks.height)
        full.data = [UInt8](repeating: 255, count: full.data.count)
        masks.skin = full; masks.lips = full; masks.lipGloss = full; masks.cheeks = full; masks.lids = full
        let inverted = try BrushRaster.copy(try #require(photo.asset?.image)), data = try #require(inverted.data).assumingMemoryBound(to: UInt8.self)
        for i in 0..<(inverted.bytesPerRow * inverted.height) where i % 4 != 3 { data[i] = 255 - data[i] }
        return (session, photo, AutoPortraitBuild(masks: masks, smooth: try #require(inverted.makeImage()), faceWidth: 60), masks)
    }

    @Test func eachPersonTakesTheirOwnShare() throws {
        let (session, photo, build, _) = try Self.build()
        var options = AutoPortraitOptions()
        options.strength = 100
        for (_, path) in AutoRecipe.partKeys { options[keyPath: path] = false }
        options.smoothing = true
        /// What each pixel of a row across the three faces gets.
        func row(_ shares: PersonShares?, _ options: AutoPortraitOptions) throws -> [Double] {
            let layer = try #require(try build.layers(photo: photo, options: options, shares: shares).first), mask = try #require(layer.mask)
            let plane = try FaceMasks.plane(of: mask.asset.image, width: RetouchPlacementTests.width, height: RetouchPlacementTests.height)
            return plane.data[(130 * plane.width)..<(131 * plane.width)].map { Double($0) / 255 * Double(layer.opacity) }
        }
        let plain = try row(nil, options)[240]
        let (result, shares) = PersonShares.split(options, versions: Self.versions([.man, nil, .child]), faces: Self.faces), across = try row(shares, result)
        for (index, face) in Self.faces.enumerated() {
            #expect(across[Int(face.minX)...Int(face.maxX)].allSatisfy { abs($0 - plain * [0.6, 1, 0.3][index]) < 0.01 })
        }
        // From one to the next without an edge: over a sixth of a face's width or more.
        #expect(across[121..<210].filter { $0 > plain * 0.61 && $0 < plain * 0.99 }.count >= 10)
        #expect(across[271..<360].filter { $0 > plain * 0.31 && $0 < plain * 0.99 }.count >= 10)
        session.document = nil
    }

    @Test func anArmIsItsOwnPersonsWhereverItLies() throws {
        // The first person's arm reaches down and across under the second face, to where that one's own body is.
        let faces = Array(Self.faces.prefix(2)), shares = PersonShares(faces: faces), size = CGSize(width: RetouchPlacementTests.width, height: RetouchPlacementTests.height)
        func joint(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x / size.width, y: y / size.height) }
        let bodies = [BodyPose(joints: [.nose: joint(90, 135), .rightShoulder: joint(130, 200), .rightElbow: joint(180, 260), .rightWrist: joint(250, 260)]),
                      BodyPose(joints: [.leftElbow: joint(20, 20), .leftWrist: joint(20, 60)])]
        func level(_ x: Int, _ y: Int, _ bodies: [BodyPose]) throws -> Int {
            let map = try #require(try shares.map([0.2, 1], over: size, width: RetouchPlacementTests.width, height: RetouchPlacementTests.height, bodies: bodies))
            return Int(map.data[y * map.width + x])
        }
        // Going by the faces alone the hand is the second person's; with the arm known it is the first's, past the wrist too.
        #expect(try level(250, 260, []) == 255 && level(250, 260, bodies) == 51 && level(270, 260, bodies) == 51 && level(180, 260, bodies) == 51)
        // The faces are their own, and what is no one's arm goes by them; a body with no face of its own changes nothing.
        #expect(try level(240, 130, bodies) == 255 && level(90, 130, bodies) == 51 && level(360, 260, bodies) == 255)
        #expect(try level(250, 260, [bodies[1]]) == 255)
    }

    @Test func onlyTheOnesWhoWearItAreMadeUp() throws {
        let (session, photo, _, masks) = try Self.build()
        var makeup = MakeupOptions(); makeup.lipstick.isOn = true; makeup.finish = .gloss
        let (options, shares) = PersonShares.split(makeup, versions: Self.versions([.man, .woman, .child]), faces: Self.faces)
        let layers = try EditorSession.makeupLayers(try #require(options), masks: masks, photo: photo, shares: shares)
        #expect(layers.count >= 2)
        for layer in layers {
            let plane = try FaceMasks.plane(of: try #require(layer.mask).asset.image, width: RetouchPlacementTests.width, height: RetouchPlacementTests.height)
            let row = 130 * RetouchPlacementTests.width
            #expect(plane.data[row + 90] == 0 && plane.data[row + 240] >= 254 && plane.data[row + 390] == 0, "\(layer.name)")
        }
        session.document = nil
    }

    // MARK: Applying it

    /// A person's mask for the test photo: its left half.
    private static func person(_ image: CGImage) throws -> CGImage {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: true)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: image.width / 2, height: image.height))
        return try #require(context.makeImage())
    }

    private static let backdrop = PortraitRecipe(name: "Backdrop", blur: BlurRecipe(amount: 45, byDistance: false),
                                                 looks: LooksRecipe(person: LookRecipe(look: "Creamy Skin", amount: 70), background: LookRecipe(look: "Muted Gray", amount: 55)))

    @Test func theBlurAndTheLooksGoOnFromARecipe() async throws {
        let session = try RetouchPlacementTests.session(), before = try await RetouchPlacementTests.exported(session)
        #expect(await session.applyPortraitRecipe(Self.backdrop, findPerson: { try Self.person($0) }), "\(session.brushError ?? "")")
        #expect(session.backgroundBlurSettings == BackgroundBlurSettings(amount: 45, usesDepth: false))
        let looks = session.portraitLooks
        #expect(looks.person?.look == "Creamy Skin" && looks.person?.amount == 70 && looks.person?.skinProtection == 60)
        #expect(looks.background?.look == "Muted Gray" && looks.background?.amount == 55 && looks.background?.skinProtection == 0)
        let once = try await RetouchPlacementTests.exported(session), count = session.document?.layers.count
        #expect(try RetouchPlacementTests.difference(before, once).mean > 1)
        // Again: in place of what it made, not over it.
        #expect(await session.applyPortraitRecipe(Self.backdrop, findPerson: { try Self.person($0) }))
        #expect(session.document?.layers.count == count)
        #expect(try RetouchPlacementTests.difference(once, try await RetouchPlacementTests.exported(session)).most <= 1)
    }

    @Test func theLookAProjectHasIsKeptAndPutOnAnother() async throws {
        let session = try RetouchPlacementTests.session(), other = try RetouchPlacementTests.session()
        #expect(await session.applyPortraitRecipe(Self.backdrop, findPerson: { try Self.person($0) }))
        var kept = session.portraitLook(named: "Kept", auto: AutoPortraitOptions(), makeup: MakeupOptions(), blur: PortraitPanelState(reading: session).blur, variants: VariantRecipe.starting)
        #expect(kept.blur?.settings == Self.backdrop.blur?.settings && kept.looks?.person?.amount == 70 && kept.looks?.background?.look == "Muted Gray" && kept.faceShape == nil)
        #expect(kept.hasVariants && kept.auto?.options() == AutoPortraitOptions())
        // By way of its file, onto another photo: the same picture. (No face in this one for the rest.)
        kept.auto = nil; kept.makeup = nil
        let read = try JSONDecoder().decode(PortraitRecipe.self, from: JSONEncoder().encode(kept))
        #expect(await other.applyPortraitRecipe(read, findPerson: { try Self.person($0) }), "\(other.brushError ?? "")")
        #expect(try RetouchPlacementTests.difference(try await RetouchPlacementTests.exported(session), try await RetouchPlacementTests.exported(other)).most <= 1)
        // A project with none of it keeps none.
        let bare = try RetouchPlacementTests.session().portraitLook(named: "Bare", auto: AutoPortraitOptions(), makeup: MakeupOptions(), blur: BackgroundBlurSettings(), variants: nil)
        #expect(bare.blur == nil && bare.looks == nil && bare.faceShape == nil && !bare.hasVariants)
    }

    @Test func aRecipeThatCantBeFinishedLeavesNothingBehind() async throws {
        let session = try RetouchPlacementTests.session(), layers = session.document?.layers.map(\.id), steps = session.history.undoCount
        nonisolated(unsafe) var asked = 0
        #expect(await !session.applyPortraitRecipe(Self.backdrop, findPerson: { asked += 1; return asked == 1 ? try Self.person($0) : nil }))
        #expect(asked == 2 && session.brushError != nil && session.document?.layers.map(\.id) == layers && session.history.undoCount == steps && !session.isProjectBusy)
        // A look this version hasn't got: said before anything is made.
        var other = Self.backdrop; other.looks?.background = LookRecipe(look: "Not Here")
        #expect(await !session.applyPortraitRecipe(other, findPerson: { asked += 1; return try Self.person($0) }))
        #expect(asked == 2 && session.brushError?.contains("Not Here") == true && session.document?.layers.map(\.id) == layers)
        // No face to shape: the same.
        #expect(await !session.applyPortraitRecipe(PortraitRecipe(name: "x", faceShape: ["eyeSize": 30])))
        #expect(session.brushError != nil && session.document?.layers.map(\.id) == layers && session.history.undoCount == steps && !session.isProjectBusy)
    }

    @Test func aBatchStopsBetweenPhotos() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PortraitPeople-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = NSBitmapImageRep(cgImage: try RetouchPlacementTests.photo()), files = (1...3).map { folder.appendingPathComponent("\($0).png") }
        for file in files { try #require(photo.representation(using: .png, properties: [:])).write(to: file) }
        let batch = PortraitBatch(), workspace = ProjectWorkspace(), tabs = workspace.tabs.count
        let watching = batch.$done.sink { if $0 == 1 { batch.cancel() } }
        // No face in it: each photo is reported, and the next one is still tried.
        await batch.run(files: files, recipe: PortraitRecipe(name: "x", faceShape: ["eyeSize": 30]), into: folder, format: .png, everyone: .man,
                        people: [files[0]: .child, files[1]: nil], atMost: 1, workspace: workspace)
        #expect(batch.done == 1 && batch.failures.count == 1 && !batch.isRunning && workspace.tabs.count == tabs)
        watching.cancel()
        await batch.run(files: files, recipe: PortraitRecipe(name: "x", faceShape: ["eyeSize": 30]), into: folder, format: .png, workspace: workspace)
        #expect(batch.done == 3 && batch.failures.count == 3 && workspace.tabs.count == tabs)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }
}
