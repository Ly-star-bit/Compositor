import AppKit
import Testing
@testable import Compositor

/// Healing on an empty layer over the photo: the retouch works from the photo with that healing on it, and the panel says when
/// the photo isn't what the retouch was made from any more.
@MainActor struct HealedPhotoTests {
    static let width = RetouchPlacementTests.width, height = RetouchPlacementTests.height

    /// A layer holding `rect` alone, in the photo's own colors from `shift` pixels to the right, as a layer healed on does.
    static func healed(_ rect: CGRect, shift: CGFloat = 12, from picture: CGImage? = nil) throws -> ImageLayer {
        let picture = try picture ?? RetouchPlacementTests.photo()
        let context = try BrushRaster.context(width: Int(rect.width), height: Int(rect.height), mask: false)
        BrushRaster.draw(picture, in: CGRect(x: -rect.minX - shift, y: -rect.minY, width: CGFloat(picture.width), height: CGFloat(picture.height)), mask: false, context: context)
        let image = try #require(context.makeImage())
        return ImageLayer(asset: ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Healed"), origin: rect.origin)
    }

    static func filled(_ color: CGColor, _ rect: CGRect) throws -> ImageLayer {
        let context = try BrushRaster.context(width: Int(rect.width), height: Int(rect.height), mask: false)
        context.setFillColor(color)
        context.fill(CGRect(origin: .zero, size: rect.size))
        let image = try #require(context.makeImage())
        return ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "Filled"), origin: rect.origin)
    }

    static let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    static func source(_ session: EditorSession) throws -> HealedPhoto {
        let photo = try #require(session.document?.layers.first)
        return try #require(session.healedPhoto(photo))
    }

    /// Puts `layer` just above the photo, as one undo step.
    static func add(_ layer: ImageLayer, to session: EditorSession) {
        session.beginEdit("Heal")
        session.document?.layers.insert(layer, at: 1)
        session.endEdit()
    }

    private func same(_ a: CGImage, _ b: CGImage) throws -> Bool { try RetouchPlacementTests.bytes(a) == RetouchPlacementTests.bytes(b) }

    // MARK: Which layer is the photo

    @Test func aLayerHealedOnGivesThePhotoUnderIt() throws {
        let session = try RetouchPlacementTests.session(), photo = try #require(session.activeLayerID)
        let first = try Self.healed(CGRect(x: 100, y: 80, width: 60, height: 40)), second = try Self.healed(CGRect(x: 110, y: 90, width: 14, height: 14))
        session.document?.layers += [first, second]
        for id in [first.id, second.id] {
            session.selectLayer(id)
            #expect(session.retouchPhotoLayer?.id == photo)
        }
    }

    /// Someone cut out is a photo: alone, and laid small on a picture that isn't theirs.
    @Test func someoneCutOutIsStillThePhoto() throws {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.85, green: 0.1, blue: 0.05, alpha: 1))
        context.fillEllipse(in: CGRect(x: 200, y: 100, width: 90, height: 100))
        let image = try #require(context.makeImage())
        let person = ImageLayer(asset: ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Person"), origin: .zero)
        #expect(PortraitPixels.coverage(image) < 0.1, "mostly clear")
        let (session, sky, photo) = try RetouchPlacementTests.session(over: .sky)
        session.document?.layers.removeAll { $0.id == photo }
        session.document?.layers.append(person)
        session.selectLayer(person.id)
        #expect(session.retouchPhotoLayer?.id == person.id)
        session.document?.layers.removeAll { $0.id == sky }
        #expect(session.retouchPhotoLayer?.id == person.id)
        // Nor is a photo that fills its layer anything but a photo.
        let two = try RetouchPlacementTests.session(over: .sky)
        #expect(two.session.retouchPhotoLayer?.id == two.photo)
        let layers = try #require(two.session.document?.layers)
        #expect(HealedPhoto.healingLayers(on: layers[0], in: layers).isEmpty)
    }

    /// However small it is, and whatever colors it is in: a little person on a landscape, a dark logo.
    @Test func aSmallPictureOfItsOwnIsntHealing() throws {
        for gray in [0.02, 0.98] {
            let session = try RetouchPlacementTests.session(), photo = try #require(session.document?.layers.first)
            let small = try Self.filled(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1), CGRect(x: 180, y: 90, width: 14, height: 30))
            session.document?.layers.append(small)
            session.selectLayer(small.id)
            #expect(session.retouchPhotoLayer?.id == small.id)
            #expect(HealedPhoto.healingLayers(on: photo, in: [photo, small]).isEmpty)
        }
    }

    /// Healed or cloned on from empty it is healing in any colors, as with something dark taken off a bright wall, and however
    /// far it grows; on a layer holding a picture a stroke makes no difference.
    @Test(arguments: [true, false]) func whatTheHealingToolsBeganIsHealing(empty: Bool) async throws {
        let session = try RetouchPlacementTests.session(), photo = try #require(session.document?.layers.first)
        let filled = try Self.filled(Self.white, CGRect(x: 60, y: 40, width: 180, height: 120))
        var layer = empty ? ImageLayer(name: "Healing", blankSize: photo.size) : filled
        session.document?.layers.append(layer)
        session.selectLayer(layer.id)
        session.selectTool(.spotHealing)
        session.spotHealingSamplesAllLayers = true
        session.beginBrush(at: CGPoint(x: 100, y: 80))
        #expect(session.brushStroke != nil)
        session.cancelBrush()
        layer.asset = filled.asset
        layer.transform = filled.transform
        session.document?.layers[1] = layer
        #expect(session.retouchPhotoLayer?.id == (empty ? photo.id : layer.id))
        #expect(HealedPhoto.healingLayers(on: photo, in: [photo, layer]).map(\.id) == (empty ? [layer.id] : []))
    }

    /// Under a retouch of the photo a logo is still a logo, there or not.
    @Test func aLogoUnderARetouchIsntHealing() throws {
        let session = try project(), photo = try #require(session.document?.layers.first)
        let logo = try Self.filled(Self.white, CGRect(x: 60, y: 40, width: 40, height: 30))
        Self.add(logo, to: session)
        #expect(try Self.source(session).healing.isEmpty)
        session.selectLayer(logo.id)
        #expect(session.retouchPhotoLayer?.id == logo.id && photo.id != logo.id)
    }

    /// Healed along the edge of someone cut out, partly beside them: it is theirs, not the backdrop's.
    @Test func healingAlongACutOutIsItsOwn() throws {
        let (session, sky, photo) = try RetouchPlacementTests.session(over: .sky)
        let person = try Self.healed(CGRect(x: 100, y: 60, width: 160, height: 200))
        let layer = try Self.filled(Self.white, CGRect(x: 240, y: 80, width: 40, height: 40))
        HealedPhoto.isHealed(layer)
        session.document?.layers.removeAll { $0.id == photo }
        session.document?.layers += [person, layer]
        session.selectLayer(layer.id)
        #expect(session.retouchPhotoLayer?.id == person.id && session.document?.layers.first?.id == sky)
        #expect(session.healedPhoto(person)?.healing.map(\.id) == [layer.id])
    }

    // MARK: Its pixels

    @Test func withNothingHealedThePicturesAreThePhotosOwn() throws {
        let session = try RetouchPlacementTests.session(), image = session.document?.layers[0].asset?.image
        let plain = try Self.source(session).pixels()
        #expect(plain.image === image && plain.deep == nil)
        session.document?.layers[0].asset = try DeepLayer.asset(try DeepLayer.image(try RetouchPlacementTests.photo()), name: "Photo")
        let asset = session.document?.layers[0].asset, deep = try Self.source(session).pixels()
        #expect(deep.image === asset?.image && deep.deep === asset?.deep)
    }

    /// The photo with its healing is the picture the two make together, at any opacity, behind a mask, and wherever the photo is.
    @Test(arguments: [false, true]) func theHealingIsLaidOnAsItShows(flipped: Bool) async throws {
        let at = CGPoint(x: 60, y: 40), canvas = CGSize(width: 600, height: 400)
        var transform = LayerTransform(origin: at, size: CGSize(width: Self.width, height: Self.height))
        transform.flipX = flipped
        let session = try RetouchPlacementTests.session(canvas: canvas, transform: transform)
        var layer = try Self.healed(CGRect(x: 200, y: 120, width: 60, height: 40), from: try await RetouchPlacementTests.exported(session))
        layer.opacity = 0.6
        var plane = MaskPlane(width: 60, height: 40)
        for y in 0..<40 { for x in 0..<30 { plane.data[y * 60 + x] = y < 20 ? 255 : 90 } }
        layer.mask = LayerMask(asset: try LayerMask.asset(from: try plane.image(width: 60, height: 40)))
        session.document?.layers.append(layer)
        let source = try Self.source(session)
        #expect(source.healing.map(\.id) == [layer.id])
        let shown = try #require(try await RetouchPlacementTests.exported(session).cropping(to: CGRect(origin: at, size: transform.size)))
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        if flipped { context.translateBy(x: CGFloat(Self.width), y: 0); context.scaleBy(x: -1, y: 1) }
        BrushRaster.draw(try source.pixels().image, in: CGRect(origin: .zero, size: transform.size), mask: false, context: context)
        let made = try #require(context.makeImage())
        #expect(try RetouchPlacementTests.difference(made, shown).most <= 2)
        #expect(try RetouchPlacementTests.difference(try source.pixels().image, try RetouchPlacementTests.photo()).most > 4, "it shows")
    }

    @Test func aSixteenBitPhotoKeepsItsDepth() throws {
        let session = try RetouchPlacementTests.session()
        session.document?.layers[0].asset = try DeepLayer.asset(try DeepLayer.image(try RetouchPlacementTests.photo()), name: "Photo")
        session.document?.layers.append(try Self.healed(CGRect(x: 200, y: 120, width: 40, height: 40)))
        let own = try #require(session.document?.layers[0].asset?.deep), pixels = try Self.source(session).pixels(), deep = try #require(pixels.deep)
        #expect(deep.bitsPerComponent == 16 && !DeepLayer.isHDR(deep) && pixels.image.bitsPerComponent == 8)
        let before = try DeepLayer.canonical(own), after = try DeepLayer.canonical(deep)
        let a = try #require(before.data).assumingMemoryBound(to: UInt16.self), b = try #require(after.data).assumingMemoryBound(to: UInt16.self)
        var elsewhere = 0, there = 0
        withExtendedLifetime((before, after)) {
            for y in 0..<Self.height { for x in 0..<Self.width where a[(y * Self.width + x) * 4] != b[(y * Self.width + x) * 4] {
                if CGRect(x: 200, y: 120, width: 40, height: 40).contains(CGPoint(x: x, y: y)) { there += 1 } else { elsewhere += 1 }
            } }
        }
        #expect(there > 800 && elsewhere == 0)
    }

    /// The first layer over the photo that isn't healing ends it; one hidden or empty is passed over.
    @Test func onlyHealingRightOverThePhotoCounts() throws {
        let session = try RetouchPlacementTests.session(), photo = try #require(session.document?.layers.first)
        let one = try Self.healed(CGRect(x: 100, y: 80, width: 30, height: 30), shift: 4), two = try Self.healed(CGRect(x: 200, y: 80, width: 30, height: 30), shift: 4)
        func healing(_ between: ImageLayer) -> [UUID] { HealedPhoto.healingLayers(on: photo, in: [photo, one, between, two]).map(\.id) }
        var hidden = try Self.healed(CGRect(x: 150, y: 150, width: 30, height: 30))
        hidden.isVisible = false
        #expect(healing(hidden) == [one.id, two.id])
        #expect(healing(ImageLayer(name: "Empty", blankSize: photo.size)) == [one.id, two.id])
        var curves = ImageLayer(name: "Curves", blankSize: photo.size), folder = ImageLayer(name: PortraitRetouchNames.autoFolder, blankSize: photo.size)
        curves.adjustment = LayerAdjustment(kind: .curves)
        folder.isGroup = true
        var blended = try Self.healed(CGRect(x: 150, y: 150, width: 30, height: 30))
        blended.blendMode = .multiply
        let logo = try Self.filled(Self.white, CGRect(x: 150, y: 150, width: 30, height: 30))
        for other in [curves, folder, blended, logo] { #expect(healing(other) == [one.id], "\(other.name)") }
        // Clipped to the photo it is the photo's; clipped to another layer it isn't.
        var clipped = hidden
        clipped.isVisible = true
        clipped.maskSourceID = photo.id
        #expect(healing(clipped) == [one.id, clipped.id, two.id])
        clipped.maskSourceID = one.id
        #expect(healing(clipped) == [], "what it is clipped to isn't only what it holds")
        // A retouch goes over what was healed, and under anything else.
        #expect(EditorSession.retouchInsertionIndex(in: [photo, one, logo, two], photo: photo, above: []) == 2)
    }

    // MARK: Builds

    @Test func setUpSmoothsTheHealedPhotoAndGoesOverIt() async throws {
        let session = try RetouchPlacementTests.session(), photo = try #require(session.document?.layers.first)
        let spot = CGRect(x: 200, y: 120, width: 40, height: 40), layer = try Self.healed(spot)
        session.document?.layers.append(layer)
        session.selectLayer(layer.id)
        await session.buildPortraitRetouch(.daily)
        #expect(session.brushError == nil && session.document?.layers.prefix(2).map(\.id) == [photo.id, layer.id])
        let made = try #require(session.skinSmoothingLayer?.asset?.image), source = try Self.source(session).pixels().image
        let expected = try PortraitPixels.evened(source, deep: nil, faces: PortraitPixels.facePlaces(in: source), settings: SkinSmoothingSettings())
        #expect(try same(made, expected))
        // Without the healing it is what it always was.
        let plain = try RetouchPlacementTests.session(), own = try RetouchPlacementTests.photo()
        await plain.buildPortraitRetouch(.daily)
        let copy = try #require(plain.skinSmoothingLayer?.asset?.image)
        #expect(try same(copy, try PortraitPixels.evened(own, deep: nil, faces: PortraitPixels.facePlaces(in: own), settings: SkinSmoothingSettings())))
        #expect(try RetouchPlacementTests.difference(try #require(made.cropping(to: spot)), try #require(copy.cropping(to: spot))).mean > 1)
        // Healed since, on a layer under the retouch: smoothed again, that is in it.
        Self.add(layer, to: plain)
        let state = PortraitPanelState(reading: plain)
        await state.redoSmoothing(in: plain, anyway: true)
        #expect(plain.brushError == nil)
        #expect(try same(try #require(plain.skinSmoothingLayer?.asset?.image), made))
    }

    // MARK: The note

    /// As a build ends: what is in the folders now was made from the photo as it is now.
    private func built(_ session: EditorSession) throws {
        let source = try Self.source(session), layers = try #require(session.document?.layers)
        for folder in [session.autoPortraitFolder, session.makeupFolder].compactMap({ $0 }) { RetouchSourceMemory.shared.remember(folder.id, in: layers, madeFrom: source) }
    }

    private func project() throws -> EditorSession {
        try RetouchReadbackTests.project(RetouchReadbackTests.everything(), makeup: MakeupLook.rose.options)
    }

    private func isBehind(_ session: EditorSession) -> Bool {
        #expect(session.isAutoPortraitBehind == session.isMakeupBehind)
        return session.isAutoPortraitBehind
    }

    private func change(_ session: EditorSession, _ change: (inout CanvasDocument) throws -> Void) rethrows {
        session.beginEdit("Change")
        try change(&session.document!)
        session.endEdit()
    }

    @Test func thePanelKnowsThePhotoHasChangedSince() throws {
        let session = try project()
        #expect(!isBehind(session), "opened again, nothing is known")
        try built(session)
        #expect(!isBehind(session))
        let other = try project()
        try built(other)
        // Neither how it shows nor where it is makes other pixels of it.
        change(session) { $0.layers[0].opacity = 0.5 }
        change(session) { for index in $0.layers.indices { $0.layers[index].transform.origin.x += 33.3 } }
        #expect(!isBehind(session))
        // Healed on the photo itself.
        try change(session) { $0.layers[0].asset = try Self.filled(Self.white, CGRect(x: 0, y: 0, width: Self.width, height: Self.height)).asset }
        #expect(isBehind(session) && !isBehind(other))
        session.undo()
        #expect(!isBehind(session))
        session.redo()
        #expect(isBehind(session))
        try built(session)
        #expect(!isBehind(session), "Update")
    }

    @Test func healingOnALayerOfItsOwnCountsToo() throws {
        let session = try project()
        try built(session)
        Self.add(try Self.healed(CGRect(x: 100, y: 80, width: 30, height: 30)), to: session)
        #expect(isBehind(session))
        change(session) { $0.layers[1].isVisible = false }
        #expect(!isBehind(session), "hidden, there is nothing of it")
        session.undo()
        try built(session)
        #expect(!isBehind(session))
        change(session) { for index in $0.layers.indices { $0.layers[index].transform.origin.y += 21.7 } }
        #expect(!isBehind(session), "moved with the photo")
        change(session) { $0.layers[1].transform.origin.x += 5 }
        #expect(isBehind(session))
        change(session) { $0.layers.remove(at: 1) }
        #expect(isBehind(session))
    }

    /// An update taken back leaves the retouch as it was, made from the photo before.
    @Test func anUpdateUndoneIsBehindAgain() throws {
        let session = try project()
        try built(session)
        let new = try Self.filled(Self.white, CGRect(x: 0, y: 0, width: Self.width, height: Self.height)).asset
        change(session) { $0.layers[0].asset = new }
        try change(session) { document in
            // Each part's pictures afresh, but for one mask painted by hand.
            for index in document.layers.indices where document.layers[index].parentID != nil && !document.layers[index].name.hasPrefix(PortraitRetouchNames.glowMark) {
                if let image = document.layers[index].mask?.asset.image {
                    let plane = try FaceMasks.plane(of: image, width: image.width, height: image.height)
                    document.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try plane.image(width: plane.width, height: plane.height)))
                }
            }
        }
        try built(session)
        #expect(!isBehind(session))
        session.undo()
        #expect(isBehind(session))
        session.undo()
        #expect(!isBehind(session))
        session.redo(); session.redo()
        #expect(!isBehind(session))
    }

    // MARK: Background Blur

    /// Counts who asks for the person, and keeps the first of them waiting until it is let go.
    private nonisolated final class Finder: @unchecked Sendable {
        private let lock = NSLock(), gate = DispatchSemaphore(value: 0)
        private var count = 0
        let waits: Bool
        init(waits: Bool) { self.waits = waits }
        var calls: Int { lock.withLock { count } }
        func letGo() { gate.signal() }
        func find(_ image: CGImage) throws -> CGImage? {
            let isFirst = lock.withLock { count += 1; return count == 1 }
            if waits, isFirst { gate.wait() }
            return try MaskPlane.ellipse(center: CGPoint(x: 100, y: 100), radiusX: 50, radiusY: 70, angle: 0, width: 200, height: 160).image(width: 200, height: 160)
        }
    }

    /// Moved again while the last strength is still being worked out, the slider stays, nothing is refused, and the blur ends
    /// where it was last left.
    @Test func theLastStrengthOfTheBlurCounts() async throws {
        let session = try RetouchPlacementTests.session(), state = PortraitPanelState(reading: session), finder = Finder(waits: true)
        state.blur = BackgroundBlurSettings(amount: 60, usesDepth: false)
        async let first: Void = state.redoBlur(in: session, rebuild: true, findPerson: { try finder.find($0) })
        while finder.calls == 0 { await Task.yield() }
        for amount in [30.0, 80] {
            state.blur.amount = amount
            await state.redoBlur(in: session, findPerson: { try finder.find($0) })
            state.read(session)
            #expect(state.blur.amount == amount && session.brushError == nil)
        }
        finder.letGo()
        await first
        state.read(session)
        #expect(state.blur.amount == 80 && session.backgroundBlurSettings?.amount == 80 && session.brushError == nil)
        // An undo is still read back.
        session.undo()
        state.read(session)
        #expect(state.blur.amount == 60)
    }

    @Test func anotherStrengthLooksForNobodyAgain() async throws {
        let session = try RetouchPlacementTests.session(), finder = Finder(waits: false)
        func build(_ session: EditorSession, _ amount: Double, rebuild: Bool) async -> Bool {
            await session.buildBackgroundBlur(amount: amount, usesDepth: false, rebuild: rebuild, findPerson: { try finder.find($0) })
        }
        #expect(await build(session, 40, rebuild: true))
        let source = try Self.source(session), person = try #require(BackgroundPersonMemory.shared.person(in: source)), mask = session.backgroundBlurLayer?.mask?.asset.image
        // There is one place, and another test's blur may have it by now.
        BackgroundPersonMemory.shared.remember(person, in: source)
        #expect(await build(session, 70, rebuild: false))
        #expect(finder.calls == 1)
        #expect(session.backgroundBlurLayer?.mask?.asset.image === mask)
        // The same as one made at that strength from the start.
        let fresh = try RetouchPlacementTests.session()
        #expect(await build(fresh, 70, rebuild: true))
        #expect(try same(try #require(session.backgroundBlurLayer?.asset?.image), try #require(fresh.backgroundBlurLayer?.asset?.image)))
        // What it is known by: these pixels, and with no healing on them.
        BackgroundPersonMemory.shared.remember(MaskPlane(width: 4, height: 4), in: source)
        #expect(BackgroundPersonMemory.shared.person(in: source) != nil)
        #expect(BackgroundPersonMemory.shared.person(in: try Self.source(fresh)) == nil)
        Self.add(try Self.healed(CGRect(x: 100, y: 80, width: 30, height: 30)), to: session)
        #expect(BackgroundPersonMemory.shared.person(in: try Self.source(session)) == nil)
    }
}
