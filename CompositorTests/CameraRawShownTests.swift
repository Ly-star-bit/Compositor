import AppKit
import Testing
@testable import Compositor

/// Where what's shown, or read from the canvas, parts from the export while Camera Raw and Liquify layers are there.
@Suite(.enabled(if: GPUCanvasRenderer.shared != nil))
@MainActor struct CameraRawShownTests {
    private typealias Made = CameraRawLayerRenderingTests

    private func canvas(_ session: EditorSession, scale: CGFloat,
                        size: CGSize = CGSize(width: Made.width, height: Made.height)) -> (CanvasView, NSWindow) {
        session.selectLayer(nil)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: size)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        session.zoom(to: 1)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }

    /// The page as the canvas shows it, or what of it the canvas holds.
    private func shot(_ canvas: CanvasView) throws -> CGImage {
        let renderer = try #require(GPUCanvasRenderer.shared), scale = canvas.session.viewport.backingScale
        let size = CGSize(width: canvas.bounds.width * scale, height: canvas.bounds.height * scale)
        let frame = try #require(canvas.gpuFrame(size: size)), document = try #require(canvas.session.document?.size)
        let turned = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        let page = canvas.session.viewport.documentRect(document).applying(CGAffineTransform(scaleX: scale, y: scale)).applying(turned).intersection(CGRect(origin: .zero, size: size))
        let image = try #require(renderer.context.createCGImage(frame.transformed(by: turned), from: page, format: .RGBA8, colorSpace: renderer.space))
        renderer.endFrame()
        return image
    }

    private func settle(_ canvas: CanvasView) async throws {
        _ = try shot(canvas)
        for _ in 0..<600 where !canvas.adjustmentsSettled {
            try await Task.sleep(for: .milliseconds(20))
            _ = try shot(canvas)
        }
        #expect(canvas.adjustmentsSettled)
    }

    /// Something going on under a Camera Raw layer while the view is moved.
    enum Change: CaseIterable { case panel, text, slider }
    private func begin(_ change: Change, in session: EditorSession) async throws {
        let under = try #require(session.document?.layers.first { $0.name == "Under" }?.id)
        switch change {
        case .panel:
            session.selectLayer(under)
            session.beginFilter(.sharpen)
            let edit = try #require(session.filterEdit)
            for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil || edit.preparedPreview == nil { try await Task.sleep(for: .milliseconds(10)) }
        case .text:
            session.beginText(at: CGPoint(x: 60, y: 80), newLayer: true)
            session.textDraft?.style.content = "Under it"
        case .slider:
            try Made.change(session, under) { $0.adjustment?.cameraRaw.exposure = 0.7 }
        }
    }

    /// While a panel is open under a Camera Raw layer, text is edited there, or a slider's result is on its way, the view
    /// is scrolled and zoomed: what the layer does shows as it would had the view been there from the start, in the parts
    /// that weren't in view too.
    @Test(arguments: Change.allCases, [1.0, 2.0]) func movingTheViewKeepsTheGrade(change: Change, scale: CGFloat) async throws {
        let views: [(name: String, from: CGFloat, to: CGFloat, by: CGSize)] = [
            ("scrolled", 1, 1, CGSize(width: -90, height: -60)), ("zoomed in", 0.6, 1.4, .zero), ("zoomed out", 1.5, 0.7, CGSize(width: 20, height: 0)),
            ("to whole pixels", 1, 3, CGSize(width: 40, height: 30))]
        for grade in [1, 4] {
            for view in views {
                func shown(from start: CGFloat?) async throws -> CGImage {
                    let session = try Made.session(), photo = try #require(session.activeLayerID)
                    let under = change == .slider ? try Made.addRaw(Made.grades[0].raw, to: session, seed: 3) : photo
                    try Made.change(session, under) { $0.name = "Under" }
                    try Made.addRaw(Made.grades[grade].raw, to: session)
                    let (canvas, window) = canvas(session, scale: scale, size: CGSize(width: 220, height: 160))
                    defer { withExtendedLifetime(window) {} }
                    func move() { session.zoom(to: view.to); session.viewport.translate(by: view.by) }
                    if let start { session.zoom(to: start) } else { move() }
                    try await settle(canvas)
                    session.selectLayer(under)
                    try await begin(change, in: session)
                    canvas.synchronizeDisplay()
                    _ = try shot(canvas)
                    #expect(!canvas.adjustmentsSettled)
                    if start != nil { move() }
                    let result = try shot(canvas)
                    if change == .panel { session.cancelFilter() }
                    return result
                }
                let moved = try await shown(from: view.from), there = try await shown(from: nil)
                let apart = try Made.apart(moved, there)
                // Zoomed, what the grade adds to each color alone is as fine as it was drawn before.
                #expect(view.from == view.to ? apart.worst <= 2 : apart.mean < 2, "\(view.name), \(Made.grades[grade].name): worst \(apart.worst), mean \(apart.mean)")
            }
        }
    }

    /// The frame a movie is showing stays up under a layer whose picture is made apart from the frame, once that is there.
    @Test(arguments: [AdjustmentKind.cameraRaw, .reduceNoise, .lensEffects], [1.0, 2.0])
    func aMoviesFrameStaysUpUnderIt(kind: AdjustmentKind, scale: CGFloat) async throws {
        let session = try Made.session(), photo = try #require(session.activeLayerID)
        if kind == .cameraRaw { try Made.addRaw(Made.grades[4].raw, to: session) } else { session.addAdjustment(kind, opensEditor: false) }
        let (canvas, window) = canvas(session, scale: scale)
        defer { withExtendedLifetime(window) {} }
        try await settle(canvas)
        let poster = try shot(canvas)
        let context = try BrushRaster.context(width: Made.width, height: Made.height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.8, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Made.width, height: Made.height))
        session.moviePreview = (photo, Made.imported(try #require(context.makeImage()), "Frame"))
        let atOnce = try Made.apart(try shot(canvas), poster)
        #expect(atOnce.mean > 20, "the frame shows: mean \(atOnce.mean)")
        try await settle(canvas)
        // As with those pixels the layer's own: another image of them, or the picture there would do for both.
        let shown = try shot(canvas), own = try BrushRaster.copy(try #require(context.makeImage()))
        session.moviePreview = nil
        try Made.change(session, photo) { $0.asset = Made.imported(try #require(own.makeImage()), "Photo") }
        try await settle(canvas)
        let apart = try Made.apart(shown, try shot(canvas))
        #expect(apart.worst <= 1, "\(kind): worst \(apart.worst), mean \(apart.mean)")
    }

    /// A frame of a movie gone and another in the very place in memory it had: what is kept for the first isn't shown for
    /// the second.
    @Test(arguments: [AdjustmentKind.cameraRaw, .reduceNoise, .levels]) func anImageInThePlaceOfOneThatIsGoneIsShown(kind: AdjustmentKind) async throws {
        let session = try Made.session(), photo = try #require(session.activeLayerID)
        if kind == .cameraRaw { try Made.addRaw(Made.grades[4].raw, to: session) } else { session.addAdjustment(kind, opensEditor: false) }
        let (canvas, window) = canvas(session, scale: 1)
        defer { withExtendedLifetime(window) {} }
        func frame(_ red: CGFloat) throws -> ImportedImage {
            let context = try BrushRaster.context(width: Made.width, height: Made.height, mask: false)
            context.setFillColor(CGColor(srgbRed: red, green: 0.4, blue: 0.3, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: Made.width, height: Made.height))
            return Made.imported(try #require(context.makeImage()), "Frame")
        }
        session.moviePreview = (photo, try frame(0.1))
        try await settle(canvas)
        let first = try shot(canvas), place = try ObjectIdentifier(#require(session.moviePreview).frame.image)
        session.moviePreview = nil
        // The renderer lets go of what hasn't been drawn for a while.
        for _ in 0..<200 { GPUCanvasRenderer.shared?.endFrame() }
        var others: [ImportedImage] = []
        for _ in 0..<400 {
            let other = try frame(0.9)
            if ObjectIdentifier(other.image) == place { session.moviePreview = (photo, other); break }
            others.append(other)
        }
        // Kept, its place is never free.
        guard session.moviePreview != nil else { return }
        #expect(try Made.apart(try shot(canvas), first).mean > 20)
    }

    /// A picture too long for the GPU, larger than the window: graded as it's exported, not without its shadows.
    @Test(arguments: [0, 1], [1.0, 2.0]) func aLongPicturesGradeShowsWhenPartOfItIsInView(grade: Int, scale: CGFloat) throws {
        let width = 17_000, height = 600
        let session = try Made.session(.eight, try Made.picture(width, height))
        try Made.addRaw(Made.grades[grade].raw, to: session)
        let merged = EditorSession()
        merged.createDocument(width: width, height: height)
        merged.insert(Made.imported(try Made.composite(session, .eight), "Merged"))
        func drawn(_ session: EditorSession) throws -> CGImage {
            let (canvas, window) = canvas(session, scale: scale)
            defer { withExtendedLifetime(window) {} }
            #expect(canvas.gpuFrame(size: CGSize(width: canvas.bounds.width * scale, height: canvas.bounds.height * scale)) == nil)
            let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            return try #require(rep.cgImage)
        }
        let apart = try Made.apart(try drawn(session), try drawn(merged))
        #expect(apart.mean < 2, "\(Made.grades[grade].name): worst \(apart.worst), mean \(apart.mean)")
    }

    /// A frame of the canvas as Core Graphics draws it on screen.
    private func drawn(_ canvas: CanvasView) throws -> CGImage {
        let scale = canvas.session.viewport.backingScale, size = canvas.bounds.size
        let context = try BrushRaster.context(width: Int(size.width * scale), height: Int(size.height * scale), mask: false)
        // The raster's rows already run down, as the view's do.
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        canvas.draw(canvas.bounds)
        return try #require(context.makeImage())
    }

    /// Pictures too long for the GPU, on screen: a frame doesn't wait for the grade but shows each color's alone, and once
    /// the picture is made it is the export's, all of it in view, at full size and scrolled, clipped too. Settings changed
    /// after that keep the last picture up until the next is there.
    @Test(arguments: [CGSize(width: 17_000, height: 600), CGSize(width: 600, height: 17_000)], [false, true])
    func aLongPicturesGradeIsMadeOnceAndStays(size: CGSize, clipped: Bool) async throws {
        for scale in [CGFloat(1), 2] {
            let session = try Made.session(.eight, try Made.picture(Int(size.width), Int(size.height)))
            let raw = try Made.addRaw(Made.grades[1].raw, to: session)
            if clipped { session.toggleClippingMask(raw) }
            let merged = EditorSession()
            merged.createDocument(width: Int(size.width), height: Int(size.height))
            merged.insert(Made.imported(try Made.composite(session, .eight), "Merged"))
            let (canvas, window) = canvas(session, scale: scale), (other, second) = self.canvas(merged, scale: scale)
            defer { withExtendedLifetime((window, second)) {} }
            _ = try drawn(canvas)
            #expect(session.cameraRawPictures.made == 0 && !canvas.adjustmentsSettled)
            for _ in 0..<1000 where !canvas.adjustmentsSettled { try await Task.sleep(for: .milliseconds(20)); _ = try drawn(canvas) }
            #expect(session.cameraRawPictures.made == 1)
            let along = CGSize(width: size.width > size.height ? -3_000 : 0, height: size.height > size.width ? -3_000 : 0)
            for (zoom, by) in [(CGFloat(1), CGSize.zero), (1, along), (0.02, .zero), (3, along)] {
                for each in [session, merged] { each.zoom(to: zoom); each.viewport.translate(by: by) }
                let apart = try Made.apart(try drawn(canvas), try drawn(other))
                #expect(try session.viewport.documentRect(#require(session.document?.size)).intersects(canvas.bounds))
                #expect(apart.mean < 0.5, "at \(zoom), \(by): worst \(apart.worst), mean \(apart.mean)")
            }
            #expect(session.cameraRawPictures.made == 1, "moving the view makes nothing")
            let before = try drawn(canvas)
            try Made.change(session, raw) { $0.adjustment?.cameraRaw.exposure += 0.6 }
            let changed = try Made.apart(try drawn(canvas), before)
            #expect(changed.worst == 0 && !canvas.adjustmentsSettled, "scale \(scale): \(changed)")
        }
    }

    /// A document closed while its picture is being made, or with one there: nothing of either stays in memory.
    @Test(arguments: [false, true]) func aClosedDocumentLeavesNothingBehind(made: Bool) async throws {
        weak var photo: CGImage?, picture: CGImage?
        // The canvas stays, behind the welcome screen.
        let session = EditorSession(), (canvas, window) = canvas(session, scale: 1)
        do {
            session.createDocument(width: 1200, height: 900)
            session.insert(Made.imported(try Made.picture(1200, 900), "Photo"))
            photo = session.activeLayer?.asset?.image
            session.addAdjustment(.reduceNoise, opensEditor: false)
            session.addAdjustment(.levels, opensEditor: false)
            try Made.change(session) { $0.adjustment?.levels.ranges[0].gamma = 1.3 }
            let raw = try Made.addRaw(Made.grades[1].raw, to: session)
            canvas.synchronizeDisplay()
            if made { try await settle(canvas) } else {
                _ = try shot(canvas)
                try await Task.sleep(for: .milliseconds(160))
            }
            _ = session.sampleCompositeColor(at: CGPoint(x: 100, y: 100))
            picture = session.cameraRawPictures.standing(raw)?.image
            #expect((picture != nil) == made && photo != nil)
        }
        let count = session.cameraRawPictures.made
        session.clearProject()
        canvas.synchronizeDisplay()
        try await Task.sleep(for: .seconds(1))
        #expect(session.cameraRawPictures.made == count && session.sampledWhole == nil)
        for _ in 0..<200 { GPUCanvasRenderer.shared?.endFrame() }
        #expect(photo == nil && picture == nil, "photo \(photo != nil), picture \(picture != nil)")
        withExtendedLifetime((session, window)) {}
    }

    /// Cropped, the picture made for the whole page isn't laid over what is left of it.
    @Test(arguments: [1.0, 2.0]) func aCroppedPageShowsNothingOfThePictureBefore(scale: CGFloat) async throws {
        let session = try Made.session()
        try Made.addRaw(Made.grades[1].raw, to: session)
        let (canvas, window) = canvas(session, scale: scale)
        defer { withExtendedLifetime(window) {} }
        try await settle(canvas)
        session.selectTool(.crop)
        session.cropRect = CGRect(x: 60, y: 20, width: 300, height: 200)
        await session.commitCrop()
        session.zoom(to: 1)
        let first = try shot(canvas)
        #expect(!canvas.adjustmentsSettled)
        // The same page with no picture made yet: each color graded alone.
        session.cameraRawPictures.clear()
        #expect(try Made.apart(first, try shot(canvas)).worst <= 1)
    }

    /// A frame drawn with Core Graphics between two of the GPU's shows the same picture, and nothing is made again.
    @Test func aFrameDrawnTheOtherWayShowsTheSamePicture() async throws {
        let session = try Made.session()
        let raw = try Made.addRaw(Made.grades[1].raw, to: session)
        let (canvas, window) = canvas(session, scale: 1)
        defer { withExtendedLifetime(window) {} }
        try await settle(canvas)
        let made = session.cameraRawPictures.made, before = try #require(session.cameraRawPictures.standing(raw)).image
        canvas.allowsGPU = false
        let other = try drawn(canvas)
        #expect(session.cameraRawPictures.standing(raw)?.image === before && canvas.adjustmentsSettled)
        try await Task.sleep(for: .milliseconds(400))
        _ = try shot(canvas)
        #expect(canvas.adjustmentsSettled && session.cameraRawPictures.made == made)
        let merged = EditorSession()
        merged.createDocument(width: Made.width, height: Made.height)
        merged.insert(Made.imported(try Made.composite(session, .eight), "Merged"))
        let (plain, second) = self.canvas(merged, scale: 1)
        defer { withExtendedLifetime(second) {} }
        plain.allowsGPU = false
        let apart = try Made.apart(other, try drawn(plain))
        #expect(apart.worst <= 2, "\(apart)")
    }

    /// Another document with the same layers opened in its place while a picture is being made: it gets its own.
    @Test func anotherDocumentsPictureDoesNotLandInIt() async throws {
        let session = try Made.session()
        try Made.addRaw(Made.grades[4].raw, to: session)
        let photo = try #require(session.document?.layers.first?.id), first = try #require(session.projectSnapshot())
        var images = first.images
        let context = try BrushRaster.context(width: Made.width, height: Made.height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.1, green: 0.7, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Made.width, height: Made.height))
        images[photo] = Made.imported(try #require(context.makeImage()), "Photo")
        let second = ProjectSnapshot(manifest: first.manifest, images: images, masks: first.masks)
        let (canvas, window) = canvas(session, scale: 1)
        defer { withExtendedLifetime(window) {} }
        for wait in [0, 100, 160, 200] {
            for (snapshot, other) in [(second, first), (first, second)] {
                session.installProject(snapshot, from: nil)
                session.zoom(to: 1)
                try await settle(canvas)
                let apart = try Made.apart(try shot(canvas), try #require(try BrushRaster.copy(try Made.composite(session, .eight)).makeImage()))
                #expect(apart.mean < 0.5, "after \(wait) ms: \(apart)")
                // The other's is asked for, and maybe begun.
                session.installProject(other, from: nil)
                session.zoom(to: 1)
                _ = try shot(canvas)
                try await Task.sleep(for: .milliseconds(wait))
            }
        }
    }

    /// In a blend mode, where a lens profile bends the picture's edges in: pixels hardly covered keep their own color, on the
    /// canvas and in the export.
    @Test(arguments: [LayerBlendMode.multiply, .screen], [CameraRawLayerRenderingTests.Depth.eight, .sixteen])
    func edgesBentInBlendAsTheyAreExported(mode: LayerBlendMode, depth: CameraRawLayerRenderingTests.Depth) async throws {
        let session = try Made.session(depth)
        var raw = CameraRawSettings()
        raw.optics.distortion = -20
        try Made.addRaw(raw, to: session)
        try Made.change(session) { $0.blendMode = mode }
        let (canvas, window) = canvas(session, scale: 1)
        defer { withExtendedLifetime(window) {} }
        try await settle(canvas)
        // The page's very edge is drawn half over what's round it.
        let inside = CGRect(x: 0, y: 0, width: Made.width, height: Made.height).insetBy(dx: 2, dy: 2)
        let shown = try #require(try shot(canvas).cropping(to: inside))
        let export = try #require(try BrushRaster.copy(try Made.composite(session, depth)).makeImage()?.cropping(to: inside))
        let apart = try Made.apart(shown, export)
        #expect(apart.worst <= 4, "\(apart)")
    }

    /// A photo with everything pushed 15 pixels along by a Liquify layer.
    private func pushedSession() throws -> EditorSession {
        let session = try Made.session()
        session.addAdjustment(.liquify, opensEditor: false)
        let size = try #require(session.document?.size)
        try Made.change(session) { layer in
            var settings = LiquifyLayerSettings(canvas: size)
            var moves = [Float](repeating: 0, count: settings.columns * settings.rows * 2)
            for index in 0..<settings.columns * settings.rows { moves[index * 2] = 15 }
            settings.setBrush(LiquifyField(columns: settings.columns, rows: settings.rows, values: moves))
            layer.adjustment?.liquifySettings = settings
        }
        return session
    }

    /// The colors read over the whole picture, its edges too, against the export's: how many are off, and the most.
    private func misread(_ session: EditorSession) throws -> (wrong: Int, worst: Int) {
        let export = try BrushRaster.copy(try Made.composite(session, .eight))
        let pixels = try #require(export.data).assumingMemoryBound(to: UInt8.self)
        var worst = 0, wrong = 0
        for y in stride(from: 0, to: Made.height, by: 13) {
            for x in stride(from: 0, to: Made.width, by: 13) {
                let pixel = pixels + y * export.bytesPerRow + x * 4
                // The colors of a pixel hardly there are only as good as its few levels.
                guard pixel[3] > 200 else { continue }
                guard let color = session.sampleCompositeColor(at: CGPoint(x: x, y: y)) else { wrong += 1; continue }
                let off = zip([color.red, color.green, color.blue], 0..<3).map {
                    abs(Int(($0 * 255).rounded()) - min(255, Int((Double(pixel[$1]) * 255 / Double(pixel[3])).rounded())))
                }.max() ?? 0
                worst = max(worst, off)
                if off > 2 { wrong += 1 }
            }
        }
        withExtendedLifetime(export) {}
        return (wrong, worst)
    }

    /// The eyedropper over a Liquify layer reads the color shown there, not the one that was there before the warp.
    @Test func theEyedropperReadsWhatLiquifyPutThere() throws {
        let read = try misread(try pushedSession())
        #expect(read.wrong == 0, "\(read.wrong) wrong, worst \(read.worst)")
    }

    /// Over filter layers it reads what they make of what's round the pixel: one that reads near it, two of them one on
    /// the other, one that reads farther than a part of the picture is drawn for, and one that reads all of it.
    @Test(arguments: [[12.0], [6, 15], [60], []]) func theEyedropperReadsOverFilters(radii: [Double]) throws {
        let session = try Made.session()
        for radius in radii {
            session.addAdjustment(.gaussianBlur, opensEditor: false)
            try Made.change(session) { $0.adjustment?.gaussianRadius = radius }
        }
        if radii.isEmpty { session.addAdjustment(.lensEffects, opensEditor: false) }
        let read = try misread(session)
        #expect(read.wrong == 0, "\(read.wrong) wrong, worst \(read.worst)")
        #expect((session.sampledWhole != nil) == (radii != [12] && radii != [6, 15]))
    }

    /// A magnified part, as Clone Stamp's cursor shows until there is a picture to copy from.
    @Test func aMagnifiedPartShowsWhatLiquifyPutThere() throws {
        func part(_ session: EditorSession) throws -> CGImage {
            let context = try BrushRaster.context(width: 80, height: 80, mask: false)
            context.scaleBy(x: 2, y: 2)
            context.translateBy(x: -190, y: -120)
            session.drawLiveComposite(try #require(session.document), in: context)
            return try #require(context.makeImage())
        }
        let session = try pushedSession(), merged = EditorSession()
        merged.createDocument(width: Made.width, height: Made.height)
        merged.insert(Made.imported(try Made.composite(session, .eight), "Merged"))
        let apart = try Made.apart(try part(session), try part(merged))
        #expect(apart.mean < 1, "worst \(apart.worst), mean \(apart.mean)")
    }
}
