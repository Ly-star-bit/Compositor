import AppKit
import Testing
@testable import Compositor

/// Camera Raw layers on the GPU canvas: once settled what the export makes, at any zoom; and in between the last picture,
/// following what changes under it.
@MainActor struct CameraRawCanvasTests {
    typealias Made = CameraRawLayerRenderingTests
    private static let width = Made.width, height = Made.height

    private func canvas(_ session: EditorSession, zoom: CGFloat = 1, scale: CGFloat = 1) -> (CanvasView, NSWindow) {
        session.selectLayer(nil)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        session.zoom(to: zoom)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }

    /// The page as the canvas shows it, a pixel to a pixel at a zoom of 1; or, `whole`, all of the frame it lies in.
    private func shot(_ canvas: CanvasView, whole: Bool = false) throws -> CGImage {
        let renderer = try #require(GPUCanvasRenderer.shared), viewport = canvas.session.viewport, scale = viewport.backingScale
        let full = CGRect(x: 0, y: 0, width: canvas.bounds.width * scale, height: canvas.bounds.height * scale)
        let frame = try #require(canvas.gpuFrame(size: full.size)), size = try #require(canvas.session.document?.size)
        let turned = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: full.height)
        let page = viewport.documentRect(size).applying(CGAffineTransform(scaleX: scale, y: scale)).applying(turned)
        return try #require(renderer.context.createCGImage(frame.transformed(by: turned), from: whole ? full : page, format: .RGBA8, colorSpace: renderer.space))
    }

    private func settle(_ canvas: CanvasView) async throws {
        _ = try shot(canvas)
        for _ in 0..<400 where !canvas.adjustmentsSettled { try await Task.sleep(for: .milliseconds(20)); _ = try shot(canvas) }
        #expect(canvas.adjustmentsSettled)
        #expect((canvas.window as? CanvasWindow)?.isFollowed == true, "the canvas took another screen's scale")
    }

    /// Until what the panel's `settings` come to is there to follow them by.
    private func follow(_ canvas: CanvasView, _ settings: FilterSettings) async throws {
        let pictures = canvas.session.cameraRawPictures
        _ = try shot(canvas)
        for _ in 0..<400 where !pictures.canFollow(settings.cameraRaw.asLayer) { try await Task.sleep(for: .milliseconds(10)); _ = try shot(canvas) }
        #expect(pictures.canFollow(settings.cameraRaw.asLayer))
    }

    /// How far apart two pictures lie, but for the outermost pixels, which the canvas's line round the page covers.
    private func apart(_ a: CGImage, _ b: CGImage, in area: CGRect? = nil, but not: CGRect = .null) throws -> (worst: Int, mean: Double) {
        let area = (area ?? CGRect(x: 0, y: 0, width: a.width, height: a.height)).insetBy(dx: 1, dy: 1)
        let (a, b) = (try BrushRaster.copy(a), try BrushRaster.copy(b))
        var worst = 0, sum = 0, count = 0
        for y in Int(area.minY)..<Int(area.maxY) { for x in Int(area.minX)..<Int(area.maxX) where !not.contains(CGPoint(x: x, y: y)) {
            let p = a.data!.assumingMemoryBound(to: UInt8.self) + y * a.bytesPerRow + x * 4, q = b.data!.assumingMemoryBound(to: UInt8.self) + y * b.bytesPerRow + x * 4
            for c in 0..<3 { let d = abs(Int(p[c]) - Int(q[c])); worst = max(worst, d); sum += d; count += 1 }
        } }
        return (worst, Double(sum) / Double(max(1, count)))
    }

    /// The document as it is exported; one with 16-bit or HDR layers at that depth, brought to 8 bits as the screen has it.
    private func export(_ session: EditorSession, _ depth: Made.Depth) throws -> CGImage {
        let image = try Made.composite(session, depth)
        guard depth != .eight else { return image }
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        return try #require(context.makeImage())
    }

    /// On a plain screen and on a Retina one.
    @Test(arguments: Made.Depth.allCases, [1, 2]) func settledItIsWhatTheExportMakes(_ depth: Made.Depth, scale: CGFloat) async throws {
        // All of them at work at once: most of the time each takes is the wait before it starts.
        let canvases = try Made.grades.map { name, raw in
            let session = try Made.session(depth)
            try Made.addRaw(raw, to: session)
            try Made.change(session) { $0.opacity = 0.8; $0.mask = try Made.mask(Self.width, Self.height) }
            let (canvas, window) = canvas(session, scale: scale)
            _ = try shot(canvas)
            return (name: name, raw: raw, session: session, canvas: canvas, window: window)
        }
        for (name, raw, session, canvas, window) in canvases {
            defer { _ = window }
            try await settle(canvas)
            // Optics bends the page's edges in, and the checkerboard shows there.
            let apart = try apart(shot(canvas), export(session, depth), in: raw.optics.movesPixels ? CGRect(x: 60, y: 60, width: 300, height: 180) : nil)
            print("canvas against export, \(depth.rawValue) \(name) at \(scale)x: \(apart)")
            #expect(apart.worst <= 2, "\(depth.rawValue) \(name) at \(scale)x: \(apart)")
        }
    }

    /// Clipped to a layer lying partly off the canvas, one in a folder over another, in blend modes.
    @Test(arguments: Made.Depth.allCases, [1, 2]) func stackedItIsWhatTheExportMakes(_ depth: Made.Depth, scale: CGFloat) async throws {
        for mode in [LayerBlendMode.normal, .softLight, .multiply] {
            let session = try Made.session(depth), raw = Made.grades.last!.raw
            session.insert(Made.imported(try Made.picture(260, 200, soft: true), "Base"))
            try Made.change(session) { $0.transform.origin = CGPoint(x: -40, y: 60); $0.opacity = 0.9 }
            let clipped = try Made.addRaw(raw, to: session)
            session.toggleClippingMask(clipped)
            try Made.change(session, clipped) { $0.blendMode = mode; $0.opacity = 0.8 }
            let whole = try Made.addRaw(Made.grades[0].raw, to: session)
            session.groupSelectedLayers()
            try Made.change(session, #require(session.document?.layers.first { $0.isGroup }?.id)) { $0.opacity = 0.6; $0.mask = try Made.mask(Self.width, Self.height) }
            try Made.change(session, whole) { $0.blendMode = mode }
            let (canvas, window) = canvas(session, scale: scale)
            defer { _ = window }
            try await settle(canvas)
            let apart = try apart(shot(canvas), export(session, depth))
            print("stacked canvas against export, \(depth.rawValue) \(mode.rawValue) at \(scale)x: \(apart)")
            #expect(apart.worst <= 2, "\(depth.rawValue) \(mode.rawValue) at \(scale)x: \(apart)")
            #expect(session.cameraRawPictures.made <= 3, "each made once, or once more as the one under it came: \(session.cameraRawPictures.made)")
        }
    }

    /// Zoomed in and out it shows what the merged picture would, and neither zooming, its opacity, its blend mode nor its
    /// mask has it made again.
    @Test func zoomedItIsTheMergedPicture() async throws {
        let session = try Made.session()
        let id = try Made.addRaw(Made.grades[2].raw, to: session)
        try Made.change(session) { $0.opacity = 0.8 }
        let merged = EditorSession()
        merged.createDocument(width: Self.width, height: Self.height)
        let (canvas, window) = canvas(session, scale: 2)
        defer { _ = window }
        try await settle(canvas)
        let made = session.cameraRawPictures.made
        for zoom in [0.37, 0.8, 1.7, 5] {
            session.zoom(to: zoom)
            merged.document?.layers.removeAll()
            merged.insert(Made.imported(try Made.composite(session, .eight), "Merged"))
            let (other, window) = self.canvas(merged, zoom: zoom, scale: 2)
            defer { _ = window }
            merged.viewport = session.viewport
            canvas.synchronizeDisplay()
            let shown = try shot(canvas, whole: true)
            #expect(canvas.adjustmentsSettled)
            // Within the page: where its edge falls within a pixel, an adjustment kept from the last frame is cut to it twice.
            let page = session.viewport.documentRect(CGSize(width: Self.width, height: Self.height)).applying(CGAffineTransform(scaleX: 2, y: 2))
                .integral.insetBy(dx: 2, dy: 2).intersection(CGRect(x: 0, y: 0, width: shown.width, height: shown.height))
            let apart = try apart(shown, shot(other, whole: true), in: page)
            print("canvas at \(zoom) against the merged picture there: \(apart)")
            #expect(apart.worst <= 2, "\(zoom): \(apart)")
        }
        for change: (inout ImageLayer) throws -> Void in [{ $0.opacity = 0.5 }, { $0.blendMode = .screen }, { $0.mask = try Made.mask(90, 60) }] {
            try Made.change(session, id, change)
            _ = try shot(canvas)
            #expect(canvas.adjustmentsSettled)
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.cameraRawPictures.made == made)
        // A change under it does.
        session.document?.layers[0].opacity = 0.9
        try await settle(canvas)
        #expect(session.cameraRawPictures.made == made + 1)
    }

    /// Painting under it: away from the brush the picture stays to the level, the paint shows graded, and once the stroke
    /// is on the layer it settles on the export again.
    @Test(arguments: [false, true]) func paintingUnderItShowsAtOnce(clipped: Bool) async throws {
        let session = try Made.session()
        let photo = try #require(session.activeLayerID)
        var raw = CameraRawSettings()
        raw.exposure = 0.8; raw.contrast = 30; raw.clarity = 40; raw.vignetteAmount = -30; raw.temperature = 25
        let id = try Made.addRaw(raw, to: session)
        if clipped { session.toggleClippingMask(id) }
        let (canvas, window) = canvas(session)
        defer { _ = window }
        try await settle(canvas)
        let before = try shot(canvas), made = session.cameraRawPictures.made
        session.selectLayer(photo)
        session.selectTool(.brush)
        session.brushSettings = BrushSettings(diameter: 30, hardness: 1, red: 0.2, green: 0.5, blue: 0.7)
        session.beginBrush(at: CGPoint(x: 200, y: 100))
        for x in stride(from: 200, through: 260, by: 6) { session.continueBrush(at: CGPoint(x: x, y: 150)) }
        let painting = try shot(canvas), box = CGRect(x: 180, y: 80, width: 100, height: 90)
        #expect(session.brushStroke != nil && !canvas.adjustmentsSettled)
        let away = try apart(painting, before, but: box)
        #expect(away.worst <= 1, "\(away)")
        await session.finishBrush()
        let committed = try shot(canvas), core = CGRect(x: 235, y: 143, width: 20, height: 14)
        #expect(try apart(committed, painting).worst <= 2, "as it was while painting")
        try await settle(canvas)
        let settled = try shot(canvas), exported = try apart(settled, export(session, .eight))
        #expect(exported.worst <= 2, "\(exported)")
        let paint = try apart(painting, settled, in: core), ungraded = try apart(before, settled, in: core)
        print("paint under it\(clipped ? ", clipped" : ""), in progress against settled: \(paint); the change itself: \(ungraded)")
        #expect(paint.mean < 12 && paint.mean < ungraded.mean / 2, "\(paint), \(ungraded)")
        #expect(session.cameraRawPictures.made == made + 1, "made once, after the stroke")
    }

    /// What stands in for the grade while the picture is on its way is close to it, also where a curve turns sharply at a
    /// black and a white point moved in.
    @Test func theLookupIsCloseToTheGrade() throws {
        var raw = CameraRawSettings()
        raw.temperature = 20; raw.contrast = 25
        raw.curve.rgb = [CurvePoint(x: 0.21, y: 0), CurvePoint(x: 0.5, y: 0.55), CurvePoint(x: 0.83, y: 1)]
        let picture = try Made.picture(), brightness = CameraRawTables.brightness(of: picture)
        let cube = try raw.perPixelCube(brightness: brightness)
        let looked = CIImage(cgImage: picture, options: [.colorSpace: NSNull()])
            .applyingFilter("CIColorCube", parameters: ["inputCubeDimension": CameraRawLayer.dimension(of: cube), "inputCubeData": cube])
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let result = try #require(context.createCGImage(looked, from: looked.extent, format: .RGBA8, colorSpace: space))
        let apart = try apart(result, try raw.apply(picture, brightness: brightness))
        print("the lookup against the grade, \(CameraRawLayer.dimension(of: cube)) to a side: \(apart)")
        #expect(apart.worst <= 8 && apart.mean < 1, "\(apart)")
    }

    /// A layer with one clipped to it, moved: the picture goes along, and nothing is made while it does.
    @Test func movedWithItsLayerThePictureGoesAlong() async throws {
        let session = try Made.session()
        session.insert(Made.imported(try Made.picture(200, 150), "Base"))
        let base = try #require(session.activeLayerID)
        try Made.change(session) { $0.transform.origin = CGPoint(x: 20, y: 30) }
        session.toggleClippingMask(try Made.addRaw(Made.grades[4].raw, to: session))
        let (canvas, window) = canvas(session)
        defer { _ = window }
        try await settle(canvas)
        try Made.change(session, base) { $0.transform.origin = CGPoint(x: 120, y: 80) }
        let moving = try shot(canvas)
        #expect(!canvas.adjustmentsSettled)
        let apart = try apart(moving, export(session, .eight))
        print("moved with its layer against the export: \(apart)")
        #expect(apart.worst <= 2, "\(apart)")
        try await settle(canvas)
        #expect(try self.apart(shot(canvas), moving).worst <= 1)
    }

    /// Reordered, hidden and shown again, and undone: each settles on what the export makes.
    @Test func reorderingAndUndoSettleOnTheExport() async throws {
        let session = try Made.session()
        session.insert(Made.imported(try Made.picture(160, 120, soft: true), "Patch"))
        try Made.change(session) { $0.transform.origin = CGPoint(x: 90, y: 70) }
        let raw = try Made.addRaw(Made.grades[2].raw, to: session)
        let (canvas, window) = canvas(session)
        defer { _ = window }
        try await settle(canvas)
        func expectExport(_ what: String) async throws {
            try await settle(canvas)
            let apart = try apart(shot(canvas), export(session, .eight))
            #expect(apart.worst <= 2, "\(what): \(apart)")
        }
        let index = try #require(session.document?.layers.firstIndex { $0.id == raw })
        session.document?.layers.swapAt(index, index - 1)
        try await expectExport("under the patch")
        let made = session.cameraRawPictures.made
        try Made.change(session, raw) { $0.isVisible = false }
        try await expectExport("hidden")
        try Made.change(session, raw) { $0.isVisible = true }
        _ = try shot(canvas)
        #expect(canvas.adjustmentsSettled && session.cameraRawPictures.made == made, "shown again at once")
        session.beginEdit("Change")
        try Made.change(session, raw) { $0.adjustment?.cameraRaw = Made.grades[1].raw }
        session.endEdit()
        try await expectExport("other settings")
        session.undo()
        try await expectExport("undone")
        // Nothing left to do, it draws no more.
        let settled = session.cameraRawPictures.made
        try await Task.sleep(for: .milliseconds(400))
        #expect(session.cameraRawPictures.made == settled)
    }

    /// With the layer's panel open the canvas shows each preview as it's made; OK and Cancel show no other picture between.
    @Test(arguments: Made.Depth.allCases) func thePanelsPreviewShowsAndStaysUp(_ depth: Made.Depth) async throws {
        let session = try Made.session(depth), id = try Made.addRaw(Made.grades[4].raw, to: session)
        try Made.change(session) { $0.opacity = 0.7 }
        let (canvas, window) = canvas(session)
        defer { _ = window }
        try await settle(canvas)
        let before = try shot(canvas), made = session.cameraRawPictures.made
        func previewed() async throws -> FilterEdit {
            let edit = try #require(session.filterEdit)
            for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
            return edit
        }
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        #expect(try apart(shot(canvas), before).worst == 0, "opening it changes nothing")
        _ = try await previewed()
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw.exposure = -1; settings.cameraRaw.clarity = 40
        session.updateFilter(settings, preview: true)
        let waiting = try apart(shot(canvas), before)
        #expect(waiting.worst <= (depth == .eight ? 0 : 4), "the last picture until the next is there: \(waiting)")
        let edit = try await previewed()
        let preview = try apart(shot(canvas), export(session, depth))
        print("the panel's preview on the canvas, \(depth.rawValue): \(preview)")
        #expect(depth == .eight ? preview.worst <= 2 : preview.mean < 0.6, "\(preview)")
        if depth == .eight { #expect(canvas.adjustmentsSettled && session.cameraRawPictures.made == made, "at 8 bits the preview is the picture") }
        // What's clipped shows over all of it, whatever the layer's opacity.
        edit.showsHighlightClipping = true; edit.showsShadowClipping = true
        settings.cameraRaw.exposure = 3
        session.updateFilter(settings, preview: true)
        _ = try await previewed()
        let clipped = try apart(shot(canvas), try #require(edit.preparedPreview))
        #expect(clipped.worst <= 1, "\(clipped)")
        edit.showsHighlightClipping = false; edit.showsShadowClipping = false
        settings.cameraRaw.exposure = -1
        session.updateFilter(settings, preview: true)
        _ = try await previewed()
        let last = try shot(canvas)
        await session.commitFilter()
        #expect(try apart(shot(canvas), last).worst <= (depth == .eight ? 0 : 8), "OK")
        try await settle(canvas)
        let settled = try apart(shot(canvas), export(session, depth))
        #expect(settled.worst <= 2, "\(settled)")
        let kept = try shot(canvas)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        settings.cameraRaw.exposure = 2
        session.updateFilter(settings, preview: true)
        _ = try await previewed()
        #expect(try apart(shot(canvas), kept).worst > 40)
        session.cancelFilter()
        #expect(try apart(shot(canvas), kept).worst == 0, "Cancel")
        #expect(canvas.adjustmentsSettled)
    }

    /// The panel of a layer over others takes up their pictures from the canvas, and gets what grading them again gives.
    @Test(arguments: Made.Depth.allCases) func thePanelTakesUpTheLowerLayersPictures(_ depth: Made.Depth) async throws {
        let session = try Made.session(depth), lower = try Made.addRaw(Made.grades[4].raw, to: session)
        try Made.addRaw(Made.grades[2].raw, to: session, seed: 8)
        let top = try Made.addRaw(Made.grades[0].raw, to: session, seed: 9)
        func input() async throws -> CGImage {
            let found = try await session.cameraRawInput(under: top), asset = try #require(found).asset
            return asset.deep ?? asset.image
        }
        func taken() -> Int { session.cameraRawPictures.standing(under: top, in: session.document!, sixteenBit: depth != .eight).count }
        #expect(taken() == 0)
        let graded = try await input(), (canvas, window) = canvas(session)
        defer { _ = window }
        try await settle(canvas)
        #expect(taken() == 2)
        #expect(try await input().dataProvider?.data == graded.dataProvider?.data)
        // Changed since the last frame, they are graded again.
        let index = try #require(session.document?.layers.firstIndex { $0.id == lower })
        session.document?.layers[index].adjustment?.cameraRaw.exposure = -2
        #expect(taken() == 0)
        #expect(try await input().dataProvider?.data != graded.dataProvider?.data)
    }

    /// Zoomed so that the page starts between two pixels, a frame kept from the last one lies where one drawn afresh does,
    /// and so does the picture a slider is followed on.
    @Test(arguments: [(AdjustmentKind.levels, 0), (.cameraRaw, 0), (.cameraRaw, 1)]) func aKeptFrameLiesWhereAFreshOneDoes(_ kind: AdjustmentKind, grade: Int) async throws {
        let session = try Made.session()
        if kind == .cameraRaw {
            try Made.addRaw(Made.grades[grade].raw, to: session)
        } else {
            session.addAdjustment(kind, opensEditor: false)
            var value = try #require(session.activeLayer?.adjustment)
            value.levels.ranges[0].gamma = 1.4
            session.updateAdjustment(try #require(session.activeLayerID), value: value)
        }
        let id = try #require(session.document?.layers.last?.id)
        let (canvas, window) = canvas(session, zoom: 0.83)
        defer { _ = window }
        session.viewport.translate(by: CGSize(width: 0.4, height: 0.6))
        try await settle(canvas)
        let kept = try shot(canvas, whole: true)
        canvas.cachesAdjustments = false
        // Inside the page's outline, whose own pixels are partly covered.
        let scale = session.viewport.backingScale
        let origin = session.viewport.documentRect(try #require(session.document).size).applying(CGAffineTransform(scaleX: scale, y: scale))
        let fresh = try shot(canvas, whole: true), page = origin.insetBy(dx: 3, dy: 3).integral, off = try apart(kept, fresh, in: page)
        print("a kept frame against a fresh one, \(kind.rawValue): \(off), the page at \(origin), all of it \(try apart(kept, fresh))")
        #expect(off.worst <= 2, "\(off)")
        guard kind == .cameraRaw else { return }
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
        let endless = Task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) } }
        edit.previewTask = endless
        defer { session.cancelFilter() }
        var settings = edit.settings
        settings.cameraRaw.exposure += 0.1
        session.updateFilter(settings, preview: true)
        try await follow(canvas, settings)
        let followed = try shot(canvas, whole: true), change = try apart(followed, fresh, in: page)
        edit.previewTask = nil
        endless.cancel()
        session.updateFilter(settings, preview: true)
        try await settle(canvas)
        let left = try apart(followed, shot(canvas, whole: true), in: page)
        print("a slider followed between two pixels: changed \(change), \(left) left")
        #expect(change.mean > 2 && left.worst <= 20 && left.mean < change.mean / 4, "\(change), \(left)")
    }

    /// A large picture's Camera Raw layer, opened again, with its slider dragged while the panel goes on making previews:
    /// the canvas keeps changing, fitted in the window or zoomed to its own pixels. It once stood still until the slider did, Core Image having worked the colors before and
    /// after the change out into one texture for the kernel that follows the slider.
    @Test(arguments: [false, true]) func aLargePictureGoesOnFollowingADraggedSlider(isZoomed: Bool) async throws {
        let width = 2400, height = 1600, picture = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(picture.data).assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 1
        for y in 0..<height { for x in 0..<width {
            seed = seed &* 1664525 &+ 1013904223
            let at = y * picture.bytesPerRow + x * 4, noise = Int(seed >> 28)
            bytes[at] = UInt8(min(255, x * 230 / width + noise)); bytes[at + 1] = UInt8(min(255, y * 220 / height + noise))
            bytes[at + 2] = UInt8(min(255, (x + y) * 200 / (width + height) + noise)); bytes[at + 3] = 255
        } }
        let session = try Made.session(.eight, try #require(picture.makeImage()))
        var start = CameraRawSettings()
        start.contrast = 10
        let id = try Made.addRaw(start, to: session)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let window = CanvasWindow(canvas)
        defer { _ = window }
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.viewport.fit(documentSize: try #require(session.document).size)
        if isZoomed { session.zoom(to: 1) }
        canvas.synchronizeDisplay()
        let renderer = try #require(GPUCanvasRenderer.shared)
        func frame() throws -> Data {
            let made = try #require(canvas.gpuFrame(size: canvas.bounds.size))
            let image = try #require(renderer.context.createCGImage(made, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space))
            return try #require(image.dataProvider?.data) as Data
        }
        try await settle(canvas)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        defer { session.cancelFilter() }
        let edit = try #require(session.filterEdit)
        for _ in 0..<600 where edit.previewTask != nil || edit.preparedPreview == nil { _ = try frame(); try await Task.sleep(for: .milliseconds(10)) }
        var last = try frame(), changes = 0
        func look() throws {
            let now = try frame()
            if now != last { changes += 1; last = now }
        }
        // As the app does, the canvas goes on drawing while the panel opens and before the slider is touched.
        for _ in 0..<60 { try look(); try await Task.sleep(for: .milliseconds(10)) }
        changes = 0
        let began = ContinuousClock.now
        var next = began, step = 0
        while ContinuousClock.now - began < .seconds(3) {
            step += 1
            let passed = ContinuousClock.now - began, seconds = Double(passed.components.seconds) + Double(passed.components.attoseconds) / 1e18
            var settings = edit.settings
            settings.cameraRaw.exposure = (sin(seconds * 6) * 100).rounded() / 100 + seconds / 1000
            session.updateFilter(settings, preview: true)
            // The canvas draws as soon as a setting changes, and again when something it was waiting for has come.
            try look()
            next += .milliseconds(16)
            repeat { try await Task.sleep(for: .milliseconds(2)) } while ContinuousClock.now < next
            try look()
            if next < ContinuousClock.now - .milliseconds(100) { next = ContinuousClock.now }
        }
        print("a slider dragged over a large picture: \(changes) changed frames in 3 s of \(step) settings")
        // Standing still it was one frame in fifty; following, a quarter of them even in a debug build. Counted against the
        // settings asked for, a busy machine asks for fewer and is not failed for it.
        #expect(changes > step / 10, "the canvas stood still under the slider: \(changes) frames changed for \(step) settings")
    }

    /// What the canvas keeps of a document is what a frame shows of it, however large: Core Image works a large one in tiles,
    /// and those of a picture following a change under it took each other's places.
    @Test func whatIsKeptOfALargeDocumentIsWhatAFrameShows() throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let size = CGSize(width: 4000, height: 3600), all = CGRect(origin: .zero, size: size)
        let picture = try #require(renderer.image(Made.picture(4000, 3600))), other = try #require(renderer.image(Made.picture(4000, 3600, soft: true)))
        func read(_ image: CIImage) throws -> CGImage { try #require(renderer.context.createCGImage(image, from: all, format: .RGBA8, colorSpace: renderer.space)) }
        let following = try #require(FollowingKernel.apply(picture, now: other, then: picture)), frame = try read(following)
        // More than once: what the tiles are worked in is used again, and the first may find some of its own.
        for _ in 0..<3 { #expect(try Made.apart(read(#require(renderer.keep(following))), frame).worst <= 1) }
    }

    /// Dragging a slider, the picture there is follows each step at once, however long the next one takes, and a large
    /// picture goes to the GPU off the main thread before a frame draws it.
    @Test(arguments: Made.Depth.allCases, [false, true]) func aSliderShowsBeforeItsPictureIsMade(_ depth: Made.Depth, isLarge: Bool) async throws {
        var start = CameraRawSettings()
        start.contrast = 15; start.clarity = 30; start.vignetteAmount = -30
        let session = try Made.session(depth), id = try Made.addRaw(start, to: session)
        if isLarge { session.cameraRawPictures.largeAbove = 0 }
        let (canvas, window) = canvas(session)
        defer { _ = window }
        try await settle(canvas)
        let before = try shot(canvas)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
        // A preview that never comes.
        let endless = Task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) } }
        edit.previewTask = endless
        for step in 1...4 {
            var settings = edit.settings
            settings.cameraRaw.exposure = Double(step) / 5; settings.cameraRaw.saturation = Double(step) * 10
            session.updateFilter(settings, preview: true)
            try await follow(canvas, settings)
            let shown = try shot(canvas)
            let change = try apart(shown, before), off = try apart(shown, export(session, depth))
            print("a slider's step \(step), \(depth.rawValue)\(isLarge ? ", large" : ""): changed \(change), from the exact picture \(off)")
            #expect(change.mean > 3 * Double(step) && off.mean < change.mean / 4, "\(change), \(off)")
        }
        // The sliders that read a pixel's neighbors or its place, on a large picture.
        if isLarge {
            for (name, slider) in [("Shadows", \CameraRawSettings.shadows), ("Vignette", \.vignetteAmount)] {
                let exact = try export(session, depth)
                edit.previewTask = nil
                session.updateFilter(edit.settings, preview: true)
                for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
                try await settle(canvas)
                edit.previewTask = endless
                var settings = edit.settings
                settings.cameraRaw[keyPath: slider] = name == "Vignette" ? -70 : 60
                session.updateFilter(settings, preview: true)
                try await follow(canvas, settings)
                let shown = try shot(canvas)
                let goal = try export(session, depth), change = try apart(goal, exact), off = try apart(shown, goal)
                print("\(name), \(depth.rawValue): to change \(change), from the exact picture \(off)")
                #expect(off.mean < change.mean / 2, "\(name), nearer than the picture before: \(change), \(off)")
            }
        }
        // Its picture arrives: what the frame shows now is that.
        edit.previewTask = nil
        endless.cancel()
        session.updateFilter(edit.settings, preview: true)
        try await settle(canvas)
        let exact = try apart(shot(canvas), export(session, depth))
        #expect(exact.worst <= 2, "\(exact)")
        // One step back and forth many times over ends on the last.
        for step in 0..<40 {
            var settings = edit.settings
            settings.cameraRaw.exposure = step % 2 == 0 ? 1.5 : -0.5
            session.updateFilter(settings, preview: true)
            _ = try shot(canvas)
            if step % 7 == 0 { try await Task.sleep(for: .milliseconds(3)) }
        }
        try await settle(canvas)
        let last = try apart(shot(canvas), export(session, depth))
        #expect(edit.settings.cameraRaw.exposure == -0.5 && last.worst <= 2, "\(last)")
        session.cancelFilter()
        #expect(try apart(shot(canvas), before).worst == 0, "Cancel")
    }
}
