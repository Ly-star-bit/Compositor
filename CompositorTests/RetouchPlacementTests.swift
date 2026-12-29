import AppKit
import Testing
@testable import Compositor

/// A retouch lies on its photo: it changes the same pixels of it wherever the photo is placed, and goes with it when the
/// two are moved, turned, sized or cropped; and nothing it takes away leaves a layer clipped to a layer that's gone.
@MainActor struct RetouchPlacementTests {
    static let width = 480, height = 320

    /// A photo with something different everywhere, and no hard edges for resampling to disagree over.
    static func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let i = y * context.bytesPerRow + x * 4, u = Double(x), v = Double(y)
            data[i] = UInt8(130 + 70 * sin(u / 23) * cos(v / 31))
            data[i + 1] = UInt8(120 + 60 * cos(u / 37 + v / 19))
            data[i + 2] = UInt8(110 + 60 * sin(u / 41 - v / 27))
            data[i + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    /// Masks a third of the photo's size, as a large photo's are smaller than it: the skin an oval to the left, the lips a
    /// small one near the right edge.
    static func masks() throws -> FaceMaskSet {
        let w = width / 3, h = height / 3, none = MaskPlane(width: w, height: h)
        func oval(_ x: Double, _ y: Double, _ rx: Double, _ ry: Double) throws -> MaskPlane {
            try MaskPlane.ellipse(center: CGPoint(x: x * Double(w), y: y * Double(h)), radiusX: rx * Double(w), radiusY: ry * Double(h), angle: 0.3,
                                  width: w, height: h).blurred(sigma: 2)
        }
        let skin = try oval(0.3, 0.55, 0.2, 0.3), lips = try oval(0.8, 0.3, 0.1, 0.12)
        return FaceMaskSet(skin: skin, eyeWhites: none, irises: none, lips: lips, teeth: nil, underEyes: none, brows: none, cheeks: skin, face: skin,
                           highlights: none, rim: none, blemishes: nil, lids: none, liner: none, lipGloss: lips, hair: none, catchlights: none,
                           shine: none, wrinkles: none, aegyo: none, aegyoShade: none, boxes: [CGRect(x: 0.2 * Double(w), y: 0.4 * Double(h), width: 40, height: 40)])
    }

    /// A document with the photo in it, placed by `transform`, with a gray background under it when it doesn't fill it.
    static func session(canvas: CGSize = CGSize(width: width, height: height), transform: LayerTransform? = nil) throws -> EditorSession {
        let session = EditorSession(), photo = try photo()
        session.viewport.resize(to: CGSize(width: 700, height: 500), backingScale: 1, documentSize: nil)
        session.createDocument(width: Int(canvas.width), height: Int(canvas.height))
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].transform = transform ?? LayerTransform(origin: .zero, size: CGSize(width: width, height: height))
        return session
    }

    /// An Auto Portrait (a pixel part, three Curves parts and a face's share) and a makeup, as their builds lay them, from
    /// masks at hand rather than a face to find.
    static func retouch(_ session: EditorSession, share: Bool = true) throws {
        let photo = try #require(session.retouchPhotoLayer), masks = try masks(), names = PortraitRetouchNames.self
        let inverted = try BrushRaster.copy(try #require(photo.asset?.image)), data = try #require(inverted.data).assumingMemoryBound(to: UInt8.self)
        for i in 0..<(inverted.bytesPerRow * inverted.height) where i % 4 != 3 { data[i] = 255 - data[i] }
        let build = AutoPortraitBuild(masks: masks, smooth: try #require(inverted.makeImage()), faceWidth: 120)
        var options = AutoPortraitOptions()
        options.strength = 100; options.glowLift = 60; options.lipsRed = 60; options.eyes = false; options.teeth = false; options.tone = false; options.blemishes = false
        func folder(_ name: String, _ parts: [ImageLayer]) -> [ImageLayer] {
            var folder = ImageLayer(name: name, over: photo, canvas: .zero)
            folder.isGroup = true
            return [folder] + parts.map { var part = $0; part.parentID = folder.id; return part }
        }
        var auto = folder(names.autoFolder, try build.layers(photo: photo, options: options))
        if share {
            let plane = try #require(try AutoPortraitFaces.shareMask(faces: [CGRect(x: 90, y: 100, width: 90, height: 90)], shares: [0.4],
                                                                     pixelSize: CGSize(width: width, height: height)))
            auto[0].mask = LayerMask(asset: try LayerMask.asset(from: try plane.image(width: plane.width, height: plane.height)))
        }
        var makeup = MakeupOptions(); makeup.lipstick.isOn = true; makeup.lipstick.amount = 100; makeup.finish = .gloss
        session.document?.layers += auto + folder(names.makeupFolder, try EditorSession.makeupLayers(makeup, masks: masks, photo: photo))
    }

    /// What may lie under a photo: one color, or a picture of its own.
    enum Backdrop: CaseIterable { case white, gray, sky }

    /// `session()`'s photo over a backdrop of its size.
    static func session(over backdrop: Backdrop) throws -> (session: EditorSession, backdrop: UUID, photo: UUID) {
        let session = EditorSession(), context = try BrushRaster.context(width: width, height: height, mask: false)
        for y in 0..<height {
            let level = backdrop == .white ? 1 : backdrop == .gray ? 0.5 : 0.35 + 0.6 * Double(y) / Double(height)
            context.setFillColor(CGColor(srgbRed: backdrop == .sky ? level * 0.6 : level, green: level, blue: backdrop == .sky ? 1 : level, alpha: 1))
            context.fill(CGRect(x: 0, y: y, width: width, height: 1))
        }
        let filled = try #require(context.makeImage()), photo = try photo()
        session.viewport.resize(to: CGSize(width: 700, height: 500), backingScale: 1, documentSize: nil)
        session.createDocument(width: width, height: height)
        session.insert(ImportedImage(image: filled, thumbnail: try PixelAdjust.thumbnail(of: filled), name: "Backdrop"))
        let under = try #require(session.activeLayerID)
        session.insert(ImportedImage(image: photo, thumbnail: try PixelAdjust.thumbnail(of: photo), name: "Photo"))
        return (session, under, try #require(session.activeLayerID))
    }

    static func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * context.height))
    }

    static func exported(_ session: EditorSession) async throws -> CGImage {
        try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image
    }

    /// The document as it is composited for the canvas's own uses (the eyedropper, a stamp, a Clone Stamp's sample).
    static func composited(_ session: EditorSession) throws -> CGImage {
        let document = try #require(session.document)
        let context = try BrushRaster.context(width: document.width, height: document.height, mask: false)
        session.drawLiveComposite(document, in: context)
        return try #require(context.makeImage())
    }

    /// The canvas on the screen, by the GPU: nil without one.
    static func onScreen(_ session: EditorSession) throws -> CGImage? {
        guard let renderer = GPUCanvasRenderer.shared else { return nil }
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 700, height: 500)
        let frame = try #require(canvas.gpuFrame(size: CGSize(width: 700, height: 500)))
        return renderer.context.createCGImage(frame, from: CGRect(x: 0, y: 0, width: 700, height: 500), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    /// The mean difference of two pictures' levels, and the most of any pixel.
    static func difference(_ a: CGImage, _ b: CGImage) throws -> (mean: Double, most: Int) {
        guard a.width == b.width, a.height == b.height else { Issue.record("\(a.width)×\(a.height) against \(b.width)×\(b.height)"); return (255, 255) }
        let a = try bytes(a), b = try bytes(b)
        var total = 0, most = 0
        for i in a.indices { let d = abs(Int(a[i]) - Int(b[i])); total += d; most = max(most, d) }
        return (Double(total) / Double(a.count), most)
    }

    static func select(_ session: EditorSession) {
        guard let layers = session.document?.layers, let photo = layers.first else { return }
        session.selectLayers(Set(layers.map(\.id)), primary: photo.id)
    }

    // MARK: The photo a retouch lies on

    /// Over a backdrop a retouch works from the photo it lies on, whichever of its layers is active, so what is made next is
    /// the photo's too.
    @Test(arguments: Backdrop.allCases) func aRetouchOverABackdropIsThePhotos(_ backdrop: Backdrop) async throws {
        let (session, under, photo) = try Self.session(over: backdrop)
        await session.buildPortraitRetouch(.studio)
        #expect(session.brushError == nil && session.activeLayerID != photo && session.activeLayerID != under)
        let made = try #require(session.document?.layers).filter { EditorSession.isRetouch($0, in: session.document?.layers ?? []) }
        #expect(made.count > 6)
        for layer in made where !layer.name.hasPrefix(PortraitRetouchNames.inspectionMark) {
            session.selectLayer(layer.id)
            #expect(session.retouchPhotoLayer?.id == photo, "from \(layer.name)")
        }
        // The looks are made from the photo's pixels, and lie on it.
        session.selectLayer(try #require(made.first?.id))
        let pixels = try #require(session.document?.layers.first { $0.id == photo }?.asset?.image)
        var look = ColorLookSettings()
        look.look = "Teal & Orange"
        await session.applyPortraitLooks(person: look, background: nil, findPerson: { image in
            #expect(image === pixels)
            return nil
        })
    }

    /// A layer healed on between the photo and its retouch isn't the photo, nor is a photo beneath the one retouched; with
    /// curves alone in the retouch, nothing in it to compare with, as well.
    @Test(arguments: [false, true]) func theRetouchedPhotoIsToldFromTheOthersUnderIt(curvesOnly: Bool) throws {
        let (session, _, photo) = try Self.session(over: .sky)
        try Self.retouch(session, share: false)
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.5, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 100, y: 100, width: 20, height: 20))
        let spot = try #require(context.makeImage()), healed = ImageLayer(asset: ImportedImage(image: spot, thumbnail: spot, name: "Healed"), origin: .zero)
        let at = try #require(session.document?.layers.firstIndex { $0.id == photo }), pixels = session.document?.layers[at].asset
        session.document?.layers.insert(healed, at: at + 1)
        if curvesOnly { session.document?.layers.removeAll { $0.asset != nil && $0.parentID != nil } } else {
            // The pixel part stands for a smoothed copy.
            let copy = try #require(session.document?.layers.firstIndex { $0.asset != nil && $0.parentID != nil })
            session.document?.layers[copy].asset = pixels
        }
        for folder in try #require(session.document?.layers).filter(\.isGroup) {
            session.selectLayer(folder.id)
            #expect(session.retouchPhotoLayer?.id == photo)
        }
        session.selectLayer(healed.id)
        #expect(session.retouchPhotoLayer?.id == healed.id, "the active layer of pixels, as ever")
        HealedPhoto.isHealed(healed)
        #expect(session.retouchPhotoLayer?.id == photo, "known to be healed on, it is the photo's")
    }

    /// With a layer active that is neither a photo nor a retouch's, the photo is the lowest that is a picture.
    @Test(arguments: Backdrop.allCases) func aPlainBackdropIsNoPhoto(_ backdrop: Backdrop) throws {
        let (session, under, photo) = try Self.session(over: backdrop)
        var curves = ImageLayer(name: "Curves", blankSize: CGSize(width: Self.width, height: Self.height))
        curves.adjustment = LayerAdjustment(kind: .curves)
        session.document?.layers.append(curves)
        session.selectLayer(curves.id)
        #expect(session.retouchPhotoLayer?.id == (backdrop == .sky ? under : photo))
        session.document?.layers.removeAll { $0.id == photo }
        #expect(session.retouchPhotoLayer?.id == under, "the only one there is")
    }

    // MARK: The same pixels wherever the photo is

    @Test func theSameRetouchOnThePhotoPlacedAndCropped() async throws {
        let plain = try Self.photo()
        let whole = try Self.session(); try Self.retouch(whole)
        let expected = try await Self.exported(whole)
        #expect(try Self.difference(plain, expected).mean > 4, "the retouch shows")

        let origin = CGPoint(x: 130, y: 90)
        let placed = try Self.session(canvas: CGSize(width: 800, height: 560), transform: LayerTransform(origin: origin, size: CGSize(width: Self.width, height: Self.height)))
        try Self.retouch(placed)
        let there = CGRect(origin: origin, size: CGSize(width: Self.width, height: Self.height))
        for picture in [try await Self.exported(placed), try Self.composited(placed)] {
            #expect(try Self.difference(try #require(picture.cropping(to: there)), expected).most <= 2)
        }

        // Cropped first, then retouched.
        let cropped = try Self.session(), crop = CGRect(x: 60, y: 50, width: 360, height: 240)
        cropped.selectTool(.crop); cropped.cropRect = crop
        await cropped.commitCrop()
        #expect(cropped.document?.width == 360)
        try Self.retouch(cropped)
        #expect(try Self.difference(try await Self.exported(cropped), try #require(expected.cropping(to: crop))).most <= 2)
        // And retouched first, then cropped.
        whole.selectTool(.crop); whole.cropRect = crop
        await whole.commitCrop()
        #expect(try Self.difference(try await Self.exported(whole), try #require(expected.cropping(to: crop))).most <= 2)
    }

    // MARK: Goes with the photo

    enum Move: CaseIterable { case nudged, sizedAndTurned, flipped, aligned, duplicated, distorted }

    /// Photo and retouch selected and moved together come out as the photo moved first and retouched after.
    @Test(arguments: Move.allCases) func theRetouchGoesWithThePhoto(_ move: Move) async throws {
        let canvas = CGSize(width: 700, height: 500), at = LayerTransform(origin: CGPoint(x: 40, y: 30), size: CGSize(width: Self.width, height: Self.height))
        let session = try Self.session(canvas: canvas, transform: at)
        try Self.retouch(session)
        let photo = try #require(session.document?.layers.first?.id)
        // The picture merged into one layer, moved the same way: what a retouch that is part of the photo does.
        let merged = try Self.session(canvas: canvas, transform: at)
        let flat = try #require(try await Self.exported(session).cropping(to: CGRect(x: 40, y: 30, width: Self.width, height: Self.height)))
        merged.document?.layers[0].asset = ImportedImage(image: flat, thumbnail: flat, name: "Merged")
        Self.select(session); Self.select(merged)
        for one in [session, merged] {
            switch move {
            case .nudged: one.nudgeLayer(dx: 57, dy: 33)
            case .sizedAndTurned:
                one.beginTransform()
                var draft = try #require(one.transformEdit?.draft)
                draft.origin = CGPoint(x: 90, y: 80); draft.size = CGSize(width: Self.width * 3 / 4, height: Self.height * 3 / 4); draft.rotation = 20
                one.previewTransform(draft)
                // While it is dragged, too.
                if one === session, let shown = try Self.onScreen(session) {
                    merged.beginTransform(); merged.previewTransform(draft)
                    let expected = try #require(try Self.onScreen(merged))
                    merged.cancelTransform()
                    #expect(try Self.difference(shown, expected).mean < 0.8)
                }
                one.commitTransform()
            case .flipped: one.flipLayers(horizontally: true)
            case .aligned: one.applySelection(CGPath(rect: CGRect(x: 0, y: 0, width: 690, height: 490), transform: nil), mode: .replace, name: "Select")
                one.alignLayers(.right); one.alignLayers(.bottom); one.deselect()
            case .duplicated: one.duplicateAndNudgeLayer(dx: 120, dy: 90)
            case .distorted:
                one.beginTransform(); one.beginDistort()
                one.previewCorners([CGPoint(x: 60, y: 60), CGPoint(x: 560, y: 20), CGPoint(x: 600, y: 420), CGPoint(x: 30, y: 380)])
                one.commitTransform()
            }
            #expect(one.brushError == nil)
        }
        let result = try await Self.exported(session), expected = try await Self.exported(merged)
        let apart = try Self.difference(result, expected)
        // Resampled together or one by one, soft edges come out a little apart; laid elsewhere they'd be far apart.
        #expect(apart.mean < 0.6, "\(move): \(apart)")
        if let shown = try Self.onScreen(session), let wanted = try Self.onScreen(merged) { #expect(try Self.difference(shown, wanted).mean < 0.8, "\(move) on screen") }
        // Every part is still laid on the photo, with the mask it was made with.
        if move != .duplicated {
            let layers = try #require(session.document?.layers), place = try #require(layers.first { $0.id == photo }).transform
            if move != .distorted { #expect(layers.allSatisfy { $0.transform.samePlacement(as: place) }, "\(move)") }
            #expect(layers.allSatisfy { $0.mask == nil || ($0.mask?.placement == nil && $0.mask?.isLinked == true) })
        }
    }

    enum Resize: CaseIterable { case rotatedCanvas, flippedCanvas, larger, smaller, turnedThenSmaller, canvasSize, perspective }

    /// What is done to the whole document keeps the retouch on the photo.
    @Test(arguments: Resize.allCases) func theRetouchStaysOnThePhotoWhenTheDocumentChanges(_ change: Resize) async throws {
        let canvas = CGSize(width: 640, height: 480)
        var at = LayerTransform(origin: CGPoint(x: 70, y: 60), size: CGSize(width: Self.width, height: Self.height))
        if change == .turnedThenSmaller { at.rotation = 25 }
        let session = try Self.session(canvas: canvas, transform: at)
        try Self.retouch(session)
        let merged = try Self.session(canvas: canvas, transform: LayerTransform(origin: .zero, size: canvas))
        let flat = try await Self.exported(session)
        merged.document?.layers[0].asset = ImportedImage(image: flat, thumbnail: flat, name: "Merged")
        let pixels = session.document?.layers.map { $0.mask?.asset.image.width }
        for one in [session, merged] {
            switch change {
            case .rotatedCanvas: one.rotateCanvas(clockwise: true)
            case .flippedCanvas: one.flipCanvas(horizontally: true)
            case .larger: one.applyImageSize(try await ImageResizer.shared.resize(try #require(one.projectSnapshot()), to: ImageSizeOptions(width: 1280, height: 960, resolution: 72)))
            case .smaller, .turnedThenSmaller: one.applyImageSize(try await ImageResizer.shared.resize(try #require(one.projectSnapshot()), to: ImageSizeOptions(width: 320, height: 240, resolution: 72)))
            case .canvasSize: one.applyDocumentSize(try await CanvasResizer.shared.resize(try #require(one.projectSnapshot()), to: CanvasSizeOptions(width: 760, height: 420, anchor: 8)), actionName: "Canvas Size")
            case .perspective: await one.commitPerspectiveCrop([CGPoint(x: 90, y: 80), CGPoint(x: 530, y: 60), CGPoint(x: 545, y: 370), CGPoint(x: 80, y: 350)])
            }
            #expect(one.brushError == nil)
        }
        let apart = try Self.difference(try await Self.exported(session), try await Self.exported(merged))
        #expect(apart.mean < 0.8, "\(change): \(apart)")
        // A mask smaller than its layer isn't made as large as the layer by a resize: a large photo's dozen would come to
        // hundreds of megapixels.
        if change == .larger || change == .smaller {
            let after = session.document?.layers.map { $0.mask?.asset.image.width }
            #expect(after?.count == pixels?.count && zip(pixels ?? [], after ?? []).allSatisfy { $0 == $1 || $0 == Self.width }, "\(change)")
        }
        if change == .turnedThenSmaller { #expect(session.document?.layers.allSatisfy { ($0.mask?.asset.image.width ?? 0) <= 320 } == true) }
    }

    @Test func aSavedProjectOpensWithTheRetouchInPlace() async throws {
        let session = try Self.session(canvas: CGSize(width: 700, height: 500), transform: LayerTransform(origin: CGPoint(x: 90, y: 70), size: CGSize(width: Self.width * 5 / 6, height: Self.height * 5 / 6), rotation: 12))
        try Self.retouch(session)
        let before = try await Self.exported(session)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Retouch-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(try Self.difference(before, try await ImageExporter.shared.render(loaded).image).most <= 1)
        #expect(loaded.manifest.layers.dropFirst().allSatisfy { $0.maskPlacement == nil && $0.transform == loaded.manifest.layers[0].transform })
    }

    // MARK: Painting

    /// Painting on a part's mask, smaller than the photo, changes it under the brush and nowhere else: it isn't taken into
    /// the photo's pixels, which would leave it blocky.
    @Test(arguments: [PortraitRetouchNames.smoothingMark, PortraitRetouchNames.glowMark, PortraitRetouchNames.lipsMark, MakeupPart.lipstick.mark])
    func paintingOnASmallMaskKeepsTheRestOfIt(_ mark: String) async throws {
        let session = try Self.session(canvas: CGSize(width: 700, height: 500), transform: LayerTransform(origin: CGPoint(x: 60, y: 50), size: CGSize(width: Self.width, height: Self.height)))
        try Self.retouch(session, share: false)
        let layer = try #require(session.document?.layers.first { $0.name.hasPrefix(mark) }), old = try #require(layer.mask)
        let before = try await Self.exported(session)
        session.selectLayerTarget(layer.id, mask: true)
        session.selectTool(.brush)
        session.brushSettings.diameter = 40; session.brushSettings.hardness = 1; session.brushSettings.opacity = 1
        session.maskPaintWhite = true
        let dab = CGPoint(x: 60 + 230, y: 50 + 60)
        session.beginBrush(at: dab); session.continueBrush(at: CGPoint(x: dab.x + 30, y: dab.y))
        let wet = try Self.onScreen(session)
        await session.finishBrush()
        #expect(session.brushError == nil)
        let painted = try #require(session.document?.layers.first { $0.id == layer.id }?.mask)
        #expect(painted.asset.image !== old.asset.image)
        #expect(painted.asset.image.width == old.asset.image.width && painted.placement == nil && painted.isLinked)
        // Away from the brush, the mask's own values, to the last one.
        let a = try FaceMasks.plane(of: old.asset.image, width: old.asset.image.width, height: old.asset.image.height)
        let b = try FaceMasks.plane(of: painted.asset.image, width: a.width, height: a.height)
        let brush = CGRect(x: 230 - 24, y: 60 - 24, width: 78, height: 48).applying(CGAffineTransform(scaleX: 1.0 / 3, y: 1.0 / 3))
        var changed = 0, elsewhere = 0
        for y in 0..<a.height { for x in 0..<a.width where a.data[y * a.width + x] != b.data[y * a.width + x] {
            if brush.insetBy(dx: -1, dy: -1).contains(CGPoint(x: x, y: y)) { changed += 1 } else { elsewhere += 1 }
        } }
        #expect(changed > 100 && elsewhere == 0, "\(elsewhere) elsewhere")
        #expect(b.data[20 * b.width + 82] == 255)
        let after = try await Self.exported(session)
        let far = CGRect(x: 0, y: 200, width: 700, height: 300)
        let still = try Self.difference(try #require(before.cropping(to: far)), try #require(after.cropping(to: far)))
        #expect(still.most == 0, "\(still)")
        #expect(try Self.difference(before, after).most > 8, "the paint shows")
        // As it was being painted, it showed what it came to.
        if let wet, let dry = try Self.onScreen(session) { let apart = try Self.difference(wet, dry); #expect(apart.mean < 0.5, "\(apart)") }
    }

    // MARK: Projects made before

    /// Turns the retouch into one made before: each mask unlinked on a placement of its own, the adjustments and folders
    /// over the canvas.
    static func age(_ session: EditorSession) throws {
        guard let document = session.document else { return }
        let photo = document.layers[0].transform
        for index in document.layers.indices.dropFirst() {
            var layer = document.layers[index]
            if layer.asset == nil { layer.transform = LayerTransform(origin: .zero, size: document.size) }
            layer.mask?.placement = layer.isGroup ? layer.transform : photo
            layer.mask?.isLinked = false
            session.document?.layers[index] = layer
        }
    }

    @Test func updateLaysARetouchMadeBeforeOnThePhoto() async throws {
        let marks = AutoPortraitPart.allCases.map(\.mark) + MakeupPart.allCases.map(\.mark)
        let place = LayerTransform(origin: CGPoint(x: 110, y: 80), size: CGSize(width: Self.width, height: Self.height))
        let now = try Self.session(canvas: CGSize(width: 700, height: 500), transform: place); try Self.retouch(now, share: false)
        let expected = try await Self.exported(now)
        let session = try Self.session(canvas: CGSize(width: 700, height: 500), transform: place); try Self.retouch(session, share: false)
        try Self.age(session)
        // One was painted on; its pixels are the user's.
        let glow = try #require(session.document?.layers.first { $0.name.hasPrefix(PortraitRetouchNames.glowMark) }), painted = glow.mask?.asset.image
        func update(_ session: EditorSession) throws {
            var layers = try #require(session.document?.layers)
            for folder in layers.filter(\.isGroup) { layers = EditorSession.settlingRetouch(layers, folder: folder.id, marks: marks, on: layers[0]) }
            session.document?.layers = layers
        }
        try update(session)
        #expect(session.document?.layers.first { $0.id == glow.id }?.mask?.asset.image === painted)
        #expect(session.document?.layers.dropFirst().allSatisfy { $0.transform == place && $0.mask?.isLinked != false && $0.mask?.placement == nil } == true)
        #expect(try Self.difference(try await Self.exported(session), expected).most <= 1)

        // One whose photo had been moved, its masks staying behind, comes back to the photo.
        let moved = try Self.session(canvas: CGSize(width: 700, height: 500), transform: place); try Self.retouch(moved, share: false)
        try Self.age(moved)
        for index in try #require(moved.document?.layers.indices) where moved.document?.layers[index].asset != nil { moved.document?.layers[index].transform.origin = CGPoint(x: 20, y: 10) }
        try update(moved)
        let shifted = try await Self.exported(moved), size = CGSize(width: Self.width, height: Self.height)
        #expect(try Self.difference(try #require(shifted.cropping(to: CGRect(origin: CGPoint(x: 20, y: 10), size: size))),
                                    try #require(expected.cropping(to: CGRect(origin: place.origin, size: size)))).most <= 1)

        // A mask unlinked by hand, among linked ones, stays where it was put.
        let own = try Self.session(canvas: CGSize(width: 700, height: 500), transform: place); try Self.retouch(own, share: false)
        let index = try #require(own.document?.layers.firstIndex { $0.name.hasPrefix(PortraitRetouchNames.smoothingMark) })
        own.document?.layers[index].mask?.isLinked = false
        own.document?.layers[index].mask?.placement = LayerTransform(origin: .zero, size: size)
        let kept = own.document?.layers[index]
        try update(own)
        #expect(own.document?.layers[index] == kept)
        // Nor does an update stretch a mask over a photo that has grown since: what it covered, it covers.
        let grown = try Self.session(canvas: CGSize(width: 700, height: 500), transform: place); try Self.retouch(grown, share: false)
        let photo = try #require(grown.document?.layers[0].asset?.image), wide = try BrushRaster.context(width: Self.width + 100, height: Self.height, mask: false)
        BrushRaster.draw(photo, in: CGRect(origin: .zero, size: size), mask: false, context: wide)
        let image = try #require(wide.makeImage())
        grown.document?.layers[0].asset = ImportedImage(image: image, thumbnail: image, name: "Photo")
        grown.document?.layers[0].transform.size.width += 100
        try update(grown)
        #expect(grown.document?.layers.dropFirst().allSatisfy { $0.mask == nil || $0.maskTransform == place } == true)
    }

    @Test func faceSharesReadBackFromAMaskMadeBefore() throws {
        let session = try Self.session(canvas: CGSize(width: 700, height: 500), transform: LayerTransform(origin: CGPoint(x: 200, y: 150), size: CGSize(width: 240, height: 160)))
        try Self.retouch(session, share: false)
        let image = try #require(session.document?.layers[0].asset?.image)
        AutoPortraitReport.shared.remember(faces: [CGRect(x: 60, y: 60, width: 100, height: 100), CGRect(x: 320, y: 60, width: 100, height: 100)], in: image, layer: try #require(session.document).layers[0].id)
        session.setAutoPortraitFaceShares([0.3, 1])
        #expect(session.autoPortraitFolder?.transform == session.document?.layers[0].transform && session.autoPortraitFolder?.mask?.placement == nil)
        #expect(zip(session.autoPortraitFaceShares, [0.3, 1]).allSatisfy { abs($0 - $1) < 0.02 })
        // Before, the mask was the canvas's: the second face, in the photo's right half, is right of 320 on it.
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.autoPortraitFolder?.id })
        var plane = MaskPlane(width: 70, height: 50)
        for y in 0..<50 { for x in 0..<70 { plane.data[y * 70 + x] = x < 32 ? 255 : 128 } }
        session.document?.layers[index].transform = LayerTransform(origin: .zero, size: CGSize(width: 700, height: 500))
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try plane.image(width: 70, height: 50)), placement: LayerTransform(origin: .zero, size: CGSize(width: 700, height: 500)), isLinked: false)
        #expect(zip(session.autoPortraitFaceShares, [1, 0.5]).allSatisfy { abs($0 - $1) < 0.02 })
    }

    // MARK: What was clipped to a layer taken away

    /// Clips a new Curves layer to the layer `id`.
    static func clip(to id: UUID, in session: EditorSession) throws -> UUID {
        session.selectLayer(id)
        session.addAdjustment(.curves, opensEditor: false)
        let curves = try #require(session.activeLayerID)
        let index = try #require(session.document?.layers.firstIndex { $0.id == curves })
        session.document?.layers[index].maskSourceID = id
        return curves
    }

    static func canBeSaved(_ session: EditorSession) async -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Clip-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        guard let snapshot = session.projectSnapshot() else { return false }
        do { try await ProjectStore.shared.save(snapshot, to: url); _ = try await ImageExporter.shared.render(snapshot); return true } catch { return false }
    }

    @Test(arguments: ["remove", "redo", "looks", "auto", "makeup"]) func layersClippedToARetouchAreReleasedWithIt(_ what: String) async throws {
        let session = try Self.session(), photo = try #require(session.activeLayerID), names = PortraitRetouchNames.self
        let half: @Sendable (CGImage) throws -> CGImage? = { image in
            var plane = MaskPlane(width: 60, height: 40)
            for y in 0..<40 { for x in 0..<30 { plane.data[y * 60 + x] = 255 } }
            return try plane.image(width: image.width, height: image.height)
        }
        let base: UUID, act: () async -> Void
        switch what {
        case "remove", "redo":
            #expect(await session.buildBackgroundBlur(amount: 40, usesDepth: false, findPerson: half))
            base = try #require(session.backgroundBlurLayer?.id)
            act = what == "remove" ? { session.removeBackgroundBlur() } : { _ = await session.buildBackgroundBlur(amount: 60, usesDepth: false, findPerson: half) }
        case "looks":
            var look = ColorLookSettings(); look.amount = 80
            await session.applyPortraitLooks(person: look, background: nil, findPerson: half)
            base = try #require(session.retouchLayer(marked: names.personLookMark)?.id)
            act = { await session.applyPortraitLooks(person: nil, background: nil, findPerson: half) }
        default:
            try Self.retouch(session)
            base = try #require(session.document?.layers.first { $0.name.hasPrefix(what == "auto" ? names.smoothingMark : MakeupPart.lipstick.mark) }?.id)
            act = what == "auto" ? { session.removeAutoPortrait() } : { session.removeMakeup() }
        }
        let curves = try Self.clip(to: base, in: session)
        // Beside the folder, so it isn't taken out with it.
        let index = try #require(session.document?.layers.firstIndex { $0.id == curves })
        session.document?.layers[index].parentID = nil
        session.selectLayer(photo)
        await act()
        #expect(session.brushError == nil)
        #expect(session.document?.layers.contains { $0.id == base } == false)
        #expect(session.document?.layers.first { $0.id == curves }?.maskSourceID == nil)
        #expect(await Self.canBeSaved(session))
        // One step back, and it is clipped again.
        session.undo()
        #expect(session.document?.layers.first { $0.id == curves }?.maskSourceID == base)
    }

    /// Taking away a retouch whose own layer is selected leaves the photo selected, not a layer that is gone.
    @Test func thePhotoIsSelectedWhenTheSelectedPartGoes() throws {
        let session = try Self.session(), photo = session.activeLayerID
        try Self.retouch(session)
        session.selectLayer(session.document?.layers.first { $0.name.hasPrefix(PortraitRetouchNames.glowMark) }?.id)
        session.removeAutoPortrait()
        #expect(session.activeLayerID == photo && session.selectedLayerIDs == [photo])
    }
}
