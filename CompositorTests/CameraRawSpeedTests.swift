import AppKit
import Testing
@testable import Compositor

/// What Camera Raw and Liquify keep and take up again rather than work out anew, and that it comes to the same bytes.
@MainActor struct CameraRawSpeedTests {
    typealias Made = CameraRawLayerRenderingTests

    private func canvas(_ session: EditorSession) throws -> (CanvasView, NSWindow) {
        let canvas = CanvasView(session: session), size = try #require(session.document?.size)
        canvas.frame = CGRect(x: 0, y: 0, width: min(size.width, 800), height: min(size.height, 600))
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: size)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }

    private func draw(_ canvas: CanvasView) throws { _ = try #require(canvas.gpuFrame(size: canvas.bounds.size)) }
    private func shot(_ canvas: CanvasView) throws -> Data {
        let renderer = try #require(GPUCanvasRenderer.shared), frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
        return try Made.bytes(#require(renderer.context.createCGImage(frame, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space)))
    }

    private func settle(_ canvas: CanvasView) async throws {
        try draw(canvas)
        for _ in 0..<600 where !canvas.adjustmentsSettled { try await Task.sleep(for: .milliseconds(20)); try draw(canvas) }
        #expect(canvas.adjustmentsSettled)
    }

    // MARK: The filter's previews

    /// A large preview is in its texture when it's first shown, and the one before it is let go, as the last one is once
    /// the panel closes.
    @Test func aPreviewIsSentBeforeItShows() async throws {
        let session = try Made.session(.eight, Made.picture(2000, 1300)), renderer = try #require(GPUCanvasRenderer.shared)
        let (canvas, window) = try canvas(session)
        defer { _ = window }
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        var shown: [CGImage] = []
        for exposure in [0.5, 1, -0.5] {
            var settings = edit.settings
            settings.cameraRaw.exposure = exposure; settings.cameraRaw.clarity = 20
            session.updateFilter(settings, preview: true)
            for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
            let image = try #require(edit.preparedPreview)
            #expect(image.width * image.height > 2_500_000)
            let sent = renderer.cachedLevels(of: image)
            #expect(!sent.isEmpty, "sent before any frame drew it")
            let frame = try shot(canvas)
            #expect(renderer.cachedLevels(of: image) == sent, "drawn from the texture it was sent to")
            renderer.release(image)
            #expect(try shot(canvas) == frame, "as from one made for the frame")
            for old in shown { #expect(renderer.cachedLevels(of: old).isEmpty, "the one before is let go") }
            shown.append(image)
            #expect(try Made.bytes(image) == Made.bytes(CameraRawScope.preview(edit.previewJob).image), "and what the filter makes")
        }
        session.cancelFilter()
        #expect(shown.allSatisfy { renderer.cachedLevels(of: $0).isEmpty })
    }

    /// While a slider of the filter is held, its preview is made only as sharp as the screen shows the layer, and close to
    /// the whole one made small. Let go, or rested, the whole one comes, the same bytes as without the press, and OK while
    /// it's held keeps every pixel.
    @Test(arguments: [(false, false), (true, false), (false, true)]) func aHeldSlidersPreviewIsOnlyAsSharpAsTheScreen(isSelected: Bool, isBent: Bool) async throws {
        let session = try Made.session(.eight, Made.picture(2400, 1600))
        if isSelected {
            session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 1100, height: 1600), transform: nil))
        }
        let (canvas, window) = try canvas(session)
        defer { _ = window }
        session.viewport.fit(documentSize: try #require(session.document).size)
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        if isBent {
            // Settings that move pixels: they must land where the whole picture's do.
            var settings = edit.settings
            settings.cameraRaw.optics.distortion = 40
            settings.cameraRaw.geometry.vertical = 30
            session.updateFilter(settings, preview: true)
        }
        // On a Mac busy with other tests a slider would have rested before one had looked.
        edit.restsAfter = .seconds(600)
        func wait() async throws { for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) } }
        func set(_ exposure: Double) async throws {
            var settings = edit.settings
            settings.cameraRaw.exposure = exposure; settings.cameraRaw.clarity = 20
            session.updateFilter(settings, preview: true)
            try await wait()
        }
        func waitForTheWholeOne() async throws { for _ in 0..<2000 where edit.preparedIsQuick || edit.previewTask != nil { try await Task.sleep(for: .milliseconds(5)) } }
        try await set(0.6)
        let whole = try Made.bytes(#require(edit.preparedPreview))
        let wholePicture = try #require(edit.preparedPreview)
        #expect(!edit.preparedIsQuick && wholePicture.width == 2400)

        edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
        try await set(0.3)
        try await set(0.6)
        let small = try #require(edit.preparedPreview)
        #expect(edit.preparedIsQuick && edit.wholePreview == nil)
        #expect(small.width <= 1200, "\(small.width) across")
        _ = try shot(canvas)
        // Made small as the canvas does.
        let reduced = try #require(GPUCanvasRenderer.shared?.smaller(wholePicture, width: small.width, height: small.height))
        let apart = try Made.apart(reduced, small).mean
        print("a held slider's preview against the whole one made small: \(apart) levels apart on average")
        // Bent edges fall between pixels differently at the two sizes.
        #expect(apart < (isBent ? 4 : 2))

        edit.curveEditor.isTyping(false)
        try await waitForTheWholeOne()
        #expect(!edit.preparedIsQuick)
        #expect(try Made.bytes(#require(edit.preparedPreview)) == whole, "let go, it's what it was without the press")

        // Held and left where it is.
        edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
        try await set(0.4)
        #expect(edit.preparedIsQuick)
        edit.restsAfter = .milliseconds(50)
        try await waitForTheWholeOne()
        #expect(!edit.preparedIsQuick && edit.preparedPreview?.width == 2400, "rested")
        edit.restsAfter = .seconds(600)

        try await set(0.5)
        #expect(edit.preparedIsQuick, "moved again")
        await session.commitFilter()
        #expect(session.filterEdit == nil)
        #expect(session.activeLayer?.asset?.image.width == 2400)
    }

    /// Strands a pixel or two wide, each a tone of its own, over a face-like ramp.
    private static func hair(_ width: Int, _ height: Int, soft: Bool = false) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let across = x + y * 2 / 5 + Int(20 * sin(Double(y) / 90)), strand = (across / 2 &* 2_654_435_761) >> 13 & 63
            let light = 60 + x * 90 / width + strand, i = y * context.bytesPerRow + x * 4, alpha = soft && x < width / 3 ? 128 : 255
            bytes[i] = UInt8(min(255, light + 25) * alpha / 255); bytes[i + 1] = UInt8(light * alpha / 255)
            bytes[i + 2] = UInt8(max(0, light - 20) * alpha / 255); bytes[i + 3] = UInt8(alpha)
        } }
        return try #require(context.makeImage())
    }

    /// How far a pixel is from the one beside it, on average, in the middle of a frame.
    private func detail(_ frame: Data, _ size: CGSize) -> Double {
        let width = Int(size.width), height = Int(size.height)
        var sum = 0, count = 0
        for y in height / 4..<height * 3 / 4 { for x in width / 4..<width * 3 / 4 {
            let i = (y * width + x) * 4 + 1
            sum += abs(Int(frame[i]) - Int(frame[i + 4])); count += 1
        } }
        return Double(sum) / Double(count)
    }

    /// Hair looks the same while a slider is held as once it's let go: the copy the preview is made from then was every
    /// third pixel of the photo, and the canvas showed up to twice the fine detail it does at rest.
    @Test(arguments: [(1800, 1200), (2400, 1600), (3600, 2400)]) func hairIsAsFineWhileASliderIsHeld(width: Int, height: Int) async throws {
        let session = try Made.session(.eight, Self.hair(width, height))
        let canvas = CanvasView(session: session), size = CGSize(width: 1200, height: 800)
        canvas.frame = CGRect(origin: .zero, size: size)
        let window = CanvasWindow(canvas)
        defer { _ = window }
        session.viewport.resize(to: size, backingScale: 1, documentSize: try #require(session.document).size)
        canvas.synchronizeDisplay()
        session.viewport.fit(documentSize: try #require(session.document).size)
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        func set(_ exposure: Double) async throws {
            var settings = edit.settings
            settings.cameraRaw.exposure = exposure; settings.cameraRaw.contrast = 15
            session.updateFilter(settings, preview: true)
            for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await set(0.3)
        let rest = try shot(canvas)
        edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
        try await set(0.2)
        try await set(0.3)
        #expect(edit.preparedIsQuick)
        let held = try shot(canvas), ratio = detail(held, size) / detail(rest, size)
        let apart = Double(zip(held, rest).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(rest.count)
        print("held, the canvas shows \(ratio) times the fine detail it does at rest, \(apart) levels apart on average")
        #expect(ratio > 0.95 && ratio < 1.1)
        #expect(apart < 1)
        session.cancelFilter()
    }

    // MARK: OK

    private func opened(_ picture: CGImage, _ depth: Made.Depth = .eight, selected: CGRect? = nil,
                      _ change: (inout FilterSettings) -> Void) throws -> (session: EditorSession, edit: FilterEdit) {
        let session = try Made.session(depth, picture)
        if let selected { session.document?.selection = DocumentSelection(path: CGPath(ellipseIn: selected, transform: nil)) }
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        change(&settings)
        session.updateFilter(settings, preview: true)
        return (session, edit)
    }
    private func rest(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil || edit.preparedIsQuick { try await Task.sleep(for: .milliseconds(5)) }
    }
    /// What OK makes with no preview to go by.
    private func fresh(_ edit: FilterEdit) throws -> Data {
        try Made.bytes(PixelFilter.run(FilterJob(kind: .cameraRaw, image: edit.original.image, settings: edit.renderSettings(), scale: 1,
                                                 selection: edit.selection, mapping: edit.mapping, seed: edit.seed)))
    }

    /// OK leaves the finished preview on the layer rather than grading the photo again: the same bytes for whatever is set.
    @Test func okTakesTheFinishedPreview() async throws {
        var lens = CameraRawLensProfile(maker: "A", model: "B", name: "B", focal: 24, aperture: 4, distance: 0, crop: 1)
        lens.distortion = [0, -0.02, 0.03, -0.05]; lens.red = [1.0002, 0, 0]; lens.blue = [0.9998, 0, 0]; lens.vignetting = [-0.4, 0.1, -0.02]
        let picture = try Made.picture(1300, 900, soft: true), renderer = GPUCanvasRenderer.shared
        var cases = Made.grades.map { grade in (grade.name, CGRect?.none, { (settings: inout FilterSettings) in settings.cameraRaw = grade.raw }) }
        cases.append(("a selection", CGRect(x: 200, y: 100, width: 700, height: 600), { $0.cameraRaw = Made.grades.last!.raw }))
        cases.append(("a picked lens", nil, { $0.cameraRaw.contrast = 30; $0.cameraRaw.optics.enableLensProfile = true; $0.cameraRaw.optics.lens = lens }))
        cases.append(("geometry", nil, { $0.cameraRaw.exposure = 0.4; $0.cameraRaw.clarity = 30; $0.cameraRaw.geometry.vertical = 30 }))
        for (name, selected, change) in cases {
            let (session, edit) = try opened(picture, selected: selected) { change(&$0) }
            try await rest(edit)
            let shown = try #require(edit.wholePreview), before = try Made.bytes(edit.original.image), wanted = try fresh(edit)
            await renderer?.send(shown, level: 0)
            await session.commitFilter()
            let made = try #require(session.activeLayer?.asset?.image)
            #expect(session.filterEdit == nil && made === shown, "\(name)")
            #expect(try Made.bytes(made) == wanted, "\(name)")
            #expect(renderer?.cachedLevels(of: made) == [0], "\(name): its texture stays, for the canvas draws it")
            session.undo()
            #expect(try Made.bytes(#require(session.activeLayer?.asset?.image)) == before, "\(name), undone")
            session.redo()
            #expect(session.activeLayer?.asset?.image === shown, "\(name), done again")
            renderer?.release(shown)
        }
    }

    /// With Geometry, Contrast and Highlights go by the photo's brightness before it was moved, in the preview and in OK
    /// alike: whether OK takes the preview, works the picture out itself, or no preview was ever made.
    @Test func okWithGeometryIsWhatWasShown() async throws {
        func change(_ settings: inout FilterSettings) {
            settings.cameraRaw.contrast = 60; settings.cameraRaw.highlights = -80; settings.cameraRaw.geometry.vertical = 60; settings.cameraRaw.geometry.rotate = 8
        }
        let picture = try Made.picture(1300, 900)
        let (session, edit) = try opened(picture) { change(&$0) }
        try await rest(edit)
        let shown = try Made.bytes(#require(edit.wholePreview))
        #expect(try fresh(edit) != shown, "measured after Geometry it's another picture")
        await session.commitFilter()
        #expect(try Made.bytes(#require(session.activeLayer?.asset?.image)) == shown)

        let (other, off) = try opened(picture) { change(&$0) }
        try await rest(off)
        other.updateFilter(off.settings, preview: false)
        #expect(off.preparedPreview == nil)
        await other.commitFilter()
        #expect(try Made.bytes(#require(other.activeLayer?.asset?.image)) == shown, "worked out by OK")

        let (last, hurried) = try opened(picture) { change(&$0) }
        #expect(hurried.previewBrightness == nil)
        await last.commitFilter()
        #expect(try Made.bytes(#require(last.activeLayer?.asset?.image)) == shown, "before any preview")
    }

    /// Pressed while the preview of these very settings is on its way, OK waits for it.
    @Test func okWaitsForThePreviewUnderWay() async throws {
        let (session, edit) = try opened(Made.picture(2400, 1600)) { $0.cameraRaw = Made.grades.last!.raw }
        while edit.pending != nil || edit.settingsUnderWay != edit.renderSettings() { await Task.yield() }
        let before = edit.preparedPreview
        #expect(edit.previewTask != nil && (edit.preparedIsQuick || edit.preparedSettings != edit.settingsUnderWay))
        await session.commitFilter()
        #expect(edit.preparedPreview !== before && session.activeLayer?.asset?.image === edit.preparedPreview)
        #expect(try Made.bytes(#require(session.activeLayer?.asset?.image)) == fresh(edit))
    }

    /// A preview that isn't what OK makes stays off the layer: settings changed since, something of the panel's painted over
    /// it, a slider held, Preview off, or a layer with 16 bits to work on.
    @Test func okTakesNoOtherPreview() async throws {
        let picture = try Made.picture(2400, 1600)
        for name in ["changed", "clipping", "held", "off", "sixteen"] {
            let (session, edit) = try opened(picture, name == "sixteen" ? .sixteen : .eight) { $0.cameraRaw = Made.grades[0].raw }
            try await rest(edit)
            var settings = edit.settings
            switch name {
            case "changed": settings.cameraRaw.exposure = 1; session.updateFilter(settings, preview: true)
            case "clipping": edit.showsShadowClipping = true; edit.showsHighlightClipping = true; session.updateFilter(settings, preview: true); try await rest(edit)
            case "held":
                session.viewport.resize(to: CGSize(width: 800, height: 600), backingScale: 1, documentSize: session.document?.size)
                session.viewport.fit(documentSize: try #require(session.document).size)
                edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
                settings.cameraRaw.exposure = 1; session.updateFilter(settings, preview: true)
                while edit.previewTask != nil { try await Task.sleep(for: .milliseconds(5)) }
                #expect(edit.preparedIsQuick)
            case "off": session.updateFilter(settings, preview: false)
            default: break
            }
            let shown = edit.preparedPreview
            await session.commitFilter()
            let made = try #require(session.activeLayer?.asset)
            #expect(shown == nil || made.image !== shown, "\(name)")
            if name == "sixteen" {
                #expect(made.deep?.bitsPerComponent == 16)
            } else {
                #expect(try Made.bytes(made.image) == fresh(edit), "\(name)")
            }
        }
    }

    // MARK: A layer's panel

    /// While a slider of a large layer's panel is dragged, a preview another one overtakes before it shows leaves no texture
    /// behind, and none is left of any but the last once the panel closes.
    @Test func previewsThatNeverShowLeaveTheGPU() async throws {
        let session = try Made.session(.eight, Made.picture(2000, 1300)), id = try Made.addRaw(Made.grades[0].raw, to: session)
        let (canvas, window) = try canvas(session), renderer = try #require(GPUCanvasRenderer.shared)
        defer { _ = window }
        try await settle(canvas)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        // Only the frames drawn here: each takes the preview before the last off to the GPU, and finds a newer one instead.
        canvas.isHidden = true
        var made: [CGImage] = [], left = 0
        for step in 0..<30 {
            var settings = edit.settings
            settings.cameraRaw.clarity = Double(step + 1)
            session.updateFilter(settings, preview: true)
            for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(2)) }
            let image = try #require(edit.preparedPreview)
            made.append(image)
            try draw(canvas)
            for _ in 0..<1000 where renderer.cachedLevels(of: image).isEmpty { try await Task.sleep(for: .milliseconds(1)) }
            left = max(left, made.filter { !renderer.cachedLevels(of: $0).isEmpty }.count)
        }
        print("at most \(left) of 30 previews in textures at once")
        #expect(left <= 3)
        try await settle(canvas)
        #expect(made.dropLast().allSatisfy { renderer.cachedLevels(of: $0).isEmpty })
        await session.commitFilter()
        try await settle(canvas)
        #expect(made.dropLast().allSatisfy { renderer.cachedLevels(of: $0).isEmpty })
    }

    /// While a slider of a layer's panel is dragged the previews after the first give way to the canvas, until one comes late
    /// for it, and no more after two such presses in a row. Typing a curve point's value is one press too, and a test can do that.
    @Test func aDragsPreviewsGiveWayWhileTheyKeepUp() async throws {
        let session = try Made.session(), id = try Made.addRaw(Made.grades[1].raw, to: session)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        var exposure = 0.0
        func change() async throws {
            var settings = edit.settings
            exposure += 0.1
            settings.cameraRaw.exposure = exposure
            session.updateFilter(settings, preview: true)
            for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(try Made.bytes(#require(edit.preparedPreview)) == Made.bytes(CameraRawScope.preview(edit.previewJob).image))
        }
        /// Another press, its second preview in time or late.
        func press(late: Bool) async throws {
            edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
            try await change()
            #expect(edit.previewPace?.press == edit.curveEditor.typing && edit.previewPace?.isLate == false)
            edit.previewPace?.first = late ? .zero : .seconds(1000)
            try await change()
            #expect(edit.previewPace?.isLate == late)
            try await change()
            #expect(edit.previewPace?.isLate == late)
        }
        try await change()
        #expect(edit.previewPace == nil, "no press")
        try await press(late: true)
        #expect(edit.latePresses == 1)
        try await press(late: false)
        #expect(edit.latePresses == 1)
        try await press(late: true)
        #expect(edit.latePresses == 1, "not in a row")
        try await press(late: true)
        #expect(edit.latePresses == 2)
        let last = edit.previewPace?.press
        edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
        try await change()
        #expect(edit.previewPace?.press == last, "and none gives way again")
        session.cancelFilter()
    }

    // MARK: Liquify over Camera Raw layers

    /// A photo, two Camera Raw layers and a liquify layer over them.
    private func layered(_ depth: Made.Depth = .eight) throws -> (session: EditorSession, lower: UUID, upper: UUID) {
        let session = try Made.session(depth), lower = try Made.addRaw(Made.grades[2].raw, to: session), upper = try Made.addRaw(Made.grades[4].raw, to: session, seed: 8)
        session.addAdjustment(.liquify, opensEditor: false)
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.diameter = 120
        session.brushSettings.hardness = 0.3
        session.brushSettings.opacity = 1
        session.brushSettings.liquify = .push
        return (session, lower, upper)
    }

    private func composite(_ session: EditorSession) throws -> CGImage {
        let layers = try #require(session.document?.layers.filter { $0.adjustment?.kind != .liquify })
        return try SnapshotCompositor.composite(#require(session.shownSnapshot(of: layers)))
    }

    private func press(_ session: EditorSession) throws -> LiquifySession {
        session.beginBrush(at: CGPoint(x: 200, y: 150))
        #expect(session.brushError == nil)
        session.continueBrush(at: CGPoint(x: 240, y: 165))
        return try #require(session.liquifySession)
    }

    /// At 16 bits and in HDR too it starts from what the export makes: graded again at 8 bits, an HDR photo came out as
    /// much as 140 levels off.
    @Test(arguments: Made.Depth.allCases) func aStrokeStartsFromWhatTheExportMakes(_ depth: Made.Depth) async throws {
        guard MetalWarp.pipelines != nil else { return }
        let (session, _, _) = try layered(depth), (canvas, window) = try canvas(session)
        defer { _ = window }
        try await settle(canvas)
        let taken = try press(session).original
        session.finishBrushImmediately()
        let layers = try #require(session.document?.layers.filter { $0.adjustment?.kind != .liquify })
        let export = try SnapshotCompositor.composite(#require(session.shownSnapshot(of: layers)), sixteenBit: depth != .eight, hdr: depth == .hdr)
        let apart = try Made.apart(taken, #require(BrushRaster.copy(export).makeImage()))
        #expect(apart.worst <= (depth == .eight ? 0 : 1), "\(apart)")
    }

    @Test func aStrokeTakesUpTheCanvasPictures() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let (session, lower, upper) = try layered(), (canvas, window) = try canvas(session)
        defer { _ = window }
        func taken() throws -> (made: [UUID: (image: CGImage, frame: CGRect)], isExact: Bool) {
            session.cameraRawPictures.nearest(try #require(session.shownSnapshot()).manifest.layers, in: try #require(session.document))
        }
        #expect(try taken().made.isEmpty)
        try await settle(canvas)
        #expect(try Set(taken().made.keys) == [lower, upper] && taken().isExact)
        let graded = try Made.bytes(composite(session)), first = try press(session)
        #expect(try Made.bytes(first.original) == graded, "what grading them again gives")
        session.finishBrushImmediately()
        #expect(try press(session) === first, "the next stroke goes on from it")
        session.finishBrushImmediately()

        // The upper one's settings changed, its picture not there yet: the stroke starts from the one it had, and leaves
        // the layer as it would over the new one.
        let field = try #require(session.activeLayer?.adjustment?.liquifySettings?.brush)
        try Made.change(session, upper) { $0.adjustment?.cameraRaw.exposure = -1 }
        try draw(canvas)
        #expect(try Set(taken().made.keys) == [lower, upper] && !taken().isExact)
        let (other, _, otherUpper) = try layered()
        try Made.change(other, otherUpper) { $0.adjustment?.cameraRaw.exposure = -1 }
        try Made.change(other) { $0.adjustment?.liquifySettings = session.activeLayer?.adjustment?.liquifySettings }
        let hurried = try press(session), waited = try press(other)
        #expect(hurried !== first)
        #expect(try Made.bytes(hurried.original) == graded)
        #expect(try Made.bytes(waited.original) != graded)
        session.finishBrushImmediately(); other.finishBrushImmediately()
        let left = try #require(session.activeLayer?.adjustment?.liquifySettings), right = try #require(other.activeLayer?.adjustment?.liquifySettings)
        #expect(left.brush !== field)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(left) == encoder.encode(right), "only where things went is kept")
        #expect(try Made.bytes(Made.composite(session, .eight)) == Made.bytes(Made.composite(other, .eight)))
        #expect(try press(session) !== hurried, "it was for that stroke alone")
        session.finishBrushImmediately()

        // Something under them changed: nothing the canvas has will do.
        try Made.change(session, #require(session.document?.layers.first?.id)) { $0.opacity = 0.5 }
        try draw(canvas)
        #expect(try taken().made.isEmpty)
    }

    // MARK: A picked lens

    /// With a layer's panel open, moving another slider neither composites what's under it nor bends it again; another
    /// amount of the lens does, and nothing is left once the panel closes.
    @Test(arguments: [Made.Depth.sixteen, .hdr]) func aPickedLensIsTakenOutOnce(_ depth: Made.Depth) async throws {
        var lens = CameraRawLensProfile(maker: "A", model: "B", name: "B", focal: 24, aperture: 4, distance: 0, crop: 1)
        lens.distortion = [0, -0.02, 0.03, -0.05]; lens.red = [1.0002, 0, 0]; lens.blue = [0.9998, 0, 0]; lens.vignetting = [-0.4, 0.1, -0.02]
        var raw = Made.grades[0].raw
        raw.optics.enableLensProfile = true
        raw.optics.lens = lens
        let session = try Made.session(depth), id = try Made.addRaw(raw, to: session), pictures = session.cameraRawPictures
        let (canvas, window) = try canvas(session)
        defer { _ = window }
        try await settle(canvas)
        #expect(pictures.straightened == nil, "kept only while its panel is open")
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        var settings = try #require(session.filterEdit).settings
        func change(_ body: (inout CameraRawSettings) -> Void) async throws -> (image: CGImage, frame: CGRect) {
            body(&settings.cameraRaw)
            session.updateFilter(settings, preview: true)
            try await settle(canvas)
            return try #require(pictures.standing(id))
        }
        /// The same, made with nothing kept.
        func fresh() async throws -> Data {
            let (other, window) = try self.canvas(try Made.session(depth))
            defer { _ = window }
            let id = try Made.addRaw(settings.cameraRaw.asLayer, to: other.session)
            try await settle(other)
            return try Made.bytes(#require(other.session.cameraRawPictures.standing(id)).image)
        }
        #expect(try await Made.bytes(change { $0.exposure = 0.5 }.image) == fresh())
        let kept = try #require(pictures.straightened)
        for (exposure, contrast) in [(-0.7, 40.0), (0.3, 0)] {
            #expect(try await Made.bytes(change { $0.exposure = exposure; $0.contrast = contrast; $0.highlights = -contrast }.image) == fresh())
            #expect(pictures.straightened?.lens === kept.lens && pictures.straightened?.input.image === kept.input.image)
        }
        #expect(try await Made.bytes(change { $0.optics.profileDistortion = 50 }.image) == fresh())
        #expect(pictures.straightened != nil && pictures.straightened?.lens !== kept.lens)
        _ = try await change { $0.optics.enableLensProfile = false }
        #expect(pictures.straightened == nil)
        _ = try await change { $0.optics.enableLensProfile = true }
        #expect(pictures.straightened != nil)
        // Closing the document lets go of everything there, this too.
        weak var input = pictures.straightened?.input.image
        #expect(input != nil)
        pictures.clear()
        #expect(pictures.straightened == nil && input == nil)
        _ = try await change { $0.exposure = 0.6 }
        #expect(pictures.straightened != nil)
        await session.commitFilter()
        #expect(pictures.straightened == nil)
    }

    // MARK: Rounding

    private nonisolated static func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    private nonisolated static func encode(_ linear: Double) -> Double {
        if linear <= 0 { return 0 }
        if linear >= 1 { return 1 }
        return linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
    }

    /// What darkening leaves of the light at a point of the frame, as Camera Raw's vignette was fitted to Photoshop's; nil
    /// where it doesn't reach.
    private nonisolated static func gain(_ x: Int, _ y: Int, of color: [Double], in width: Int, _ height: Int,
                                         _ v: (amount: Double, highlights: Double, midpoint: Double, roundness: Double, feather: Double)) -> Double? {
        let nx = (Double(x) + 0.5) / Double(width) * 2 - 1, ny = (Double(y) + 0.5) / Double(height) * 2 - 1
        let square = max(abs(nx), abs(ny)), circle = hypot(nx, ny) / 2.0.squareRoot()
        let distance = circle + (square - circle) * (1 - min(100, 100 + v.roundness) / 100) * 0.5
        let t = min(1, max(0, (distance - (v.midpoint + 5.9) / 100 * 0.85) / max(0.05, v.feather / 100))), mask = t * t * (3 - 2 * t)
        guard mask > 0 else { return nil }
        let bright = min(1, max(0, (0.2126 * color[0] + 0.7152 * color[1] + 0.0722 * color[2] - 0.45) / 0.55))
        return exp(-5.8 * pow(-v.amount / 100, 1.43) * mask * (1 - 0.3 * bright) * (1 - v.highlights / 100 * bright))
    }

    /// The level looked up is the one the formula rounds to: at each level's own light and on either side of where it
    /// begins, and anywhere else.
    @Test func aLevelIsWhatTheFormulaRoundsTo() {
        func formula(_ linear: Double) -> UInt8 { UInt8((Self.encode(linear) * 255).rounded()) }
        var random = SystemRandomNumberGenerator(), values: [Double] = [-1, 0, 5e-324, 0.0031308, 1.0.nextDown, 1, 2, .nan]
        for level in 0...255 { values.append(Self.decode(Double(level) / 255)) }
        for level in 1...255 {
            var below = 0.0, from = 1.0
            while case let middle = below + (from - below) / 2, middle > below, middle < from { if formula(middle) >= level { from = middle } else { below = middle } }
            values += [from - 16 * from.ulp, from + 16 * from.ulp, from * 0.9999, from * 1.0001]
        }
        for _ in 0..<1_000_000 { values.append(.random(in: 0...1, using: &random)) }
        for _ in 0..<200_000 { values.append(exp(-.random(in: 0...30, using: &random))) }
        let wrong = values.filter { camera_raw_encoded_level($0) != ($0.isNaN ? 0 : formula($0)) }
        #expect(wrong.isEmpty, "\(wrong.count), the first \(wrong.prefix(4))")
    }

    /// The vignette darkens every 8-bit color, and 16-bit ones, to what its formula gives.
    @Test(arguments: [false, true]) func theVignetteIsItsFormula(_ sixteenBit: Bool) {
        let width = 256, height = 256, full = sixteenBit ? 65535.0 : 255
        var random = SystemRandomNumberGenerator()
        // Every level of each channel with each of another; or any color.
        let colors: [UInt16] = (0..<width * height).flatMap { i -> [UInt16] in
            let x = i % width, y = i / width
            return sixteenBit ? (0..<3).map { _ in .random(in: 0...65535, using: &random) } + [65535] : [UInt16(x), UInt16(y), UInt16((x * 7 + y * 3) % 256), 255]
        }
        let vignettes: [(amount: Double, highlights: Double, midpoint: Double, roundness: Double, feather: Double)] = [
            (-20, 0, 50, 0, 50), (-100, 0, 0, 0, 100), (-63, 80, 20, -40, 30), (-1, 30, 70, 60, 0)]
        for v in vignettes {
            var made = colors
            if sixteenBit {
                made.withUnsafeMutableBytes { adjust_camera_raw_effects_16($0.baseAddress!, width, height, width * 8, 0, 0, 0, 0, 0, 0, 0, 0,
                                                                          v.amount, v.midpoint, v.roundness, v.feather, v.highlights, 0, 1) }
            } else {
                var bytes = colors.map { UInt8($0) }
                adjust_camera_raw_effects(&bytes, width, height, width * 4, 0, 0, 0, 0, 0, 0, 0, 0, v.amount, v.midpoint, v.roundness, v.feather, v.highlights, 0, 1)
                made = bytes.map(UInt16.init)
            }
            var unlike = 0
            for i in 0..<width * height {
                let color = (0..<3).map { Double(colors[i * 4 + $0]) / full }, gain = Self.gain(i % width, i / width, of: color, in: width, height, v)
                for c in 0..<3 where UInt16(((gain.map { Self.encode(Self.decode(color[c]) * $0) } ?? color[c]) * full).rounded()) != made[i * 4 + c] { unlike += 1 }
            }
            #expect(unlike == 0, "\(v)")
        }
    }
}
