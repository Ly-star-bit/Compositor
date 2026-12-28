import AppKit
import Testing
@testable import Compositor

/// Camera Raw's quick pictures, made on the GPU while a slider moves: that they are only ever shown, and that whatever is
/// kept, read or saved is the filter's own picture, to the byte.
@MainActor struct CameraRawQuickPreviewTests {
    typealias Made = CameraRawLayerRenderingTests
    static let size = (width: 2000, height: 1300)

    private func canvas(_ session: EditorSession) throws -> (CanvasView, NSWindow) {
        let canvas = CanvasView(session: session), size = try #require(session.document?.size)
        canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 520)
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: size)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }
    @discardableResult private func shot(_ canvas: CanvasView) throws -> CGImage {
        let renderer = try #require(GPUCanvasRenderer.shared), frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
        return try #require(renderer.context.createCGImage(frame, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space))
    }
    /// The filter open on a photo, or the panel of a Camera Raw layer over it, with everything a slider's first touch needs there.
    private func opened(layer: Bool = false, _ picture: CGImage? = nil, prepare: (EditorSession) throws -> Void = { _ in }) async throws -> (session: EditorSession, edit: FilterEdit) {
        let session = try Made.session(.eight, picture ?? Made.picture(Self.size.width, Self.size.height))
        if layer {
            let id = try Made.addRaw(Made.grades[0].raw, to: session)
            try prepare(session)
            session.adjustmentEditingID = id
            await session.beginAdjustmentEditing(id)
        } else {
            try prepare(session)
            session.beginFilter(.cameraRaw)
        }
        let edit = try #require(session.filterEdit)
        // On a Mac busy with other tests a slider would have rested before one had looked.
        edit.restsAfter = .seconds(600)
        for _ in 0..<2000 where !edit.quick.handles(Made.grades[0].raw, width: 100, height: 100) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(edit.quick.handles(Made.grades[0].raw, width: 100, height: 100))
        try await wait(edit)
        return (session, edit)
    }
    /// Until nothing is on its way.
    private func wait(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(2)) }
    }
    private func rest(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil || edit.preparedIsQuick { try await Task.sleep(for: .milliseconds(2)) }
    }
    /// Typing a curve point's value counts as one press, as a slider's drag does, and a test can do that.
    private func press(_ edit: FilterEdit) { edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true) }
    private func letGo(_ edit: FilterEdit) { edit.curveEditor.isTyping(false) }
    private func change(_ session: EditorSession, _ body: (inout CameraRawSettings) -> Void) throws {
        var settings = try #require(session.filterEdit).settings
        body(&settings.cameraRaw)
        session.updateFilter(settings, preview: true)
    }
    /// What the filter makes of the settings.
    private func exact(_ edit: FilterEdit) throws -> Data {
        try Made.bytes(PixelFilter.run(FilterJob(kind: .cameraRaw, image: edit.original.image, settings: edit.renderSettings(), scale: 1,
                                                 selection: nil, mapping: edit.mapping, seed: edit.seed)))
    }
    private var hasGPU: Bool { MetalCameraRawChain.shared != nil && GPUCanvasRenderer.shared != nil }

    /// Held, a slider shows quick pictures, close to the filter's; let go, the filter's own comes. Nothing reads the quick ones.
    @Test(arguments: [0, 2, 9]) func aHeldSliderShowsQuickPictures(grade: Int) async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(), (canvas, window) = try canvas(session), renderer = try #require(GPUCanvasRenderer.shared)
        defer { _ = window }
        press(edit)
        for exposure in [0.1, 0.2, 0.3] {
            try change(session) { $0 = Made.grades[grade].raw; $0.exposure = exposure }
            try await wait(edit)
            #expect(edit.preparedIsQuick && edit.wholePreview == nil && edit.preparedSettings == edit.renderSettings())
            #expect(edit.cameraRawScope != nil && edit.previewBrightness != nil)
        }
        let quick = try #require(edit.preparedPreview)
        #expect(!renderer.cachedLevels(of: quick).isEmpty, "on the GPU before any frame drew it")
        let held = try shot(canvas)
        renderer.release(quick)
        #expect(try Made.apart(shot(canvas), held).worst == 0, "as from one uploaded for the frame")
        // Read where the pointer is: never the quick picture.
        session.updateCameraRawReadout(at: CGPoint(x: 700, y: 400))
        #expect(edit.cameraRawReadoutSample != nil && edit.cameraRawReadoutSample?.image !== edit.preparedPreview)

        letGo(edit)
        try await rest(edit)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        let apart = try Made.apart(shot(canvas), held)
        print("\(Made.grades[grade].name): held against let go, \(apart)")
        #expect(apart.mean < 1.5)
        session.cancelFilter()
    }

    /// While a quick picture of the whole photo shows, what's under the pointer is read from the last one the filter made: from
    /// the photo, which has none of the grade, a color picked or a tone pressed just after a slider was let go was another one.
    @Test func thePointerReadsTheFiltersLastPicture() async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(), point = CGPoint(x: 700, y: 400)
        // Bent, so the tone a curve is given is found by taking the curve back off the picture.
        var raw = CameraRawSettings()
        (raw.exposure, raw.temperature, raw.optics.distortion, raw.curve.rgb[0].y) = (1.2, 60, 5, 0.1)
        try change(session) { $0 = raw }
        try await rest(edit)
        let page = CameraRawCurvePage.lastUsed
        defer { CameraRawCurvePage.lastUsed = page }
        func pressed() throws -> Double {
            (edit.targetsCameraRawCurve, edit.cameraRawCurvePage) = (true, .point)
            session.beginCameraRawDrag(at: point)
            defer { edit.cameraRawDrag = nil; edit.targetsCameraRawCurve = false }
            return try #require(edit.cameraRawDrag).tone
        }
        func picked() throws -> Double {
            edit.samplesPointColor = true
            session.sampleCameraRawPointColor(at: point)
            return try #require(edit.settings.cameraRaw.mixer.points.last).luminance
        }
        let tone = try pressed(), before = try picked()
        // Without the points those added.
        try change(session) { $0 = raw }
        try await rest(edit)
        let whole = try #require(edit.wholePreview)
        session.updateCameraRawReadout(at: point)
        let read = try #require(edit.cameraRawReadout)
        press(edit)
        for start in [0.3, 0.4] {
            raw.curve.rgb[0].y = start
            try change(session) { $0 = raw }
            try await wait(edit)
        }
        #expect(edit.preparedIsQuick && edit.preparedPreview !== whole)
        session.updateCameraRawReadout(at: CGPoint(x: point.x + 40, y: point.y))
        session.updateCameraRawReadout(at: point)
        #expect(edit.cameraRawReadoutSample?.image === whole)
        #expect(edit.cameraRawReadout.map { [$0.red, $0.green, $0.blue] } == [read.red, read.green, read.blue])
        let again = try pressed()
        #expect(abs(again - tone) < 0.01, "\(again) for \(tone)")
        let pick = try picked()
        // A point color is given what the newest settings make there, not what they made before the slider moved.
        letGo(edit)
        try change(session) { $0 = raw }
        try await rest(edit)
        let rested = try picked()
        #expect(abs(pick - rested) < 0.002 && abs(pick - before) > 0.01, "\(pick) for \(rested), \(before) before")

        // With Preview off the photo shows, and is read.
        session.updateFilter(edit.settings, preview: false)
        session.updateCameraRawReadout(at: point)
        #expect(edit.lastWholePreview == nil && edit.cameraRawReadoutSample?.image === edit.previewSource)
        session.cancelFilter()
    }

    /// A change with nothing held, as a value typed or a preset taken, shows quickly too, and the filter's own picture is made
    /// in the same task: whoever waited for that has it.
    @Test(arguments: [false, true]) func aTypedValueIsQuickAndThenExact(layer: Bool) async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(layer: layer)
        try change(session) { $0.clarity = 40; $0.shadows = 30 }
        let task = try #require(edit.previewTask)
        #expect(edit.isQuickUnderWay)
        var saw = 0
        while edit.settingsUnderWay == nil { await Task.yield() }
        if edit.preparedIsQuick, edit.preparedSettings == edit.renderSettings(), edit.wholePreview == nil { saw += 1 }
        await task.value
        #expect(saw == 1, "the quick one came first")
        #expect(edit.previewTask == nil && !edit.preparedIsQuick)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        session.cancelFilter()
    }

    /// A change made while the filter's own picture is on its way doesn't wait for it: that one is given up. However many,
    /// what comes in the end is the last one's.
    @Test func aChangeGivesUpThePictureUnderWay() async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened()
        for step in 1...6 {
            try change(session) { $0 = Made.grades[9].raw; $0.exposure = Double(step) / 10 }
            #expect(edit.isQuickUnderWay && edit.pending == nil)
            while edit.settingsUnderWay != edit.renderSettings() { await Task.yield() }
            #expect(edit.preparedIsQuick && edit.preparedSettings == edit.renderSettings())
        }
        try await rest(edit)
        #expect(edit.preparedSettings?.cameraRaw.exposure == 0.6)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        session.cancelFilter()
    }

    /// A drag that says the same value again, as it does with every point the pointer moves inside it, has nothing made for it:
    /// not while the quick picture is there, and not once the slider has rested and the filter's own is.
    @Test func theSameValueAgainMakesNothing() async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened()
        press(edit)
        try change(session) { $0.clarity = 30 }
        try change(session) { $0.clarity = 30 }
        #expect(edit.isQuickUnderWay && edit.pending == nil)
        try await wait(edit)
        for isQuick in [true, false] {
            if !isQuick { edit.restsAfter = .zero }
            for _ in 0..<2000 where edit.preparedIsQuick != isQuick { try await Task.sleep(for: .milliseconds(2)) }
            let shown = try #require(edit.preparedPreview)
            #expect(edit.preparedIsQuick == isQuick)
            try change(session) { $0.clarity = 30 }
            #expect(edit.previewTask == nil && edit.pending == nil && edit.preparedPreview === shown)
        }
        edit.restsAfter = .seconds(600)
        try change(session) { $0.clarity = 31 }
        #expect(edit.isQuickUnderWay)
        letGo(edit)
        try await rest(edit)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        session.cancelFilter()
    }

    /// OK, and Apply as Layer, while a slider is held: the filter's own bytes, and nothing of the quick picture.
    @Test func okWhileASliderIsHeldKeepsTheFiltersBytes() async throws {
        guard hasGPU else { return }
        for isLayer in [false, true] {
            let (session, edit) = try await opened()
            press(edit)
            try change(session) { $0 = Made.grades[9].raw; $0.optics = .init() }
            try await wait(edit)
            let quick = try #require(edit.preparedPreview), wanted = try exact(edit)
            #expect(edit.preparedIsQuick)
            if isLayer {
                #expect(session.applyAsLayerProblem == nil)
                session.applyCameraRawAsLayer()
                #expect(session.filterEdit == nil && GPUCanvasRenderer.shared?.cachedLevels(of: quick) == [])
                let shown = try #require(session.document?.layers.last?.id)
                #expect(session.cameraRawPictures.standing(shown) == nil)
                #expect(try Made.bytes(Made.composite(session, .eight)) == wanted)
            } else {
                await session.commitFilter()
                let made = try #require(session.activeLayer?.asset?.image)
                #expect(made !== quick)
                #expect(try Made.bytes(made) == wanted)
            }
        }
    }

    /// In a view that shows all of the photo, a held slider's picture is made from a small copy of it. Sharpening and Grain are as
    /// strong there as in the filter's own picture seen that small: a pixel of the copy is several of the photo's, and each
    /// was drawn as sharp and as grainy as one of those.
    @Test(arguments: [CameraRawQuickPreviews.Size.halved(1), .halved(2), .reduced(0.6)])
    func aSmallCopyIsAsSharpAndGrainyAsThePhotoSeenSmall(size: CameraRawQuickPreviews.Size) async throws {
        guard hasGPU, let renderer = GPUCanvasRenderer.shared else { return }
        let (width, height) = (1600, 1200), context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Strands two and three pixels wide over a soft ground, and in the lower half nothing but the ground, for the grain.
        for y in 0..<height { for x in 0..<width {
            let p = pixels + y * context.bytesPerRow + x * 4, ground = 120 + 20 * sin(Double(x) / 90), slant = Double(x) + 0.4 * Double(y)
            let strand = y < height / 2 ? 14 * sin(slant * 1.3) + 22 * sin(slant * 0.55 + sin(Double(y) / 40)) : 0
            for channel in 0..<3 { p[channel] = UInt8(ground + strand + Double(channel) * 8) }
            p[3] = 255
        } }
        let photo = try #require(context.makeImage()), quick = CameraRawQuickPreviews()
        func job(_ change: (inout CameraRawSettings) -> Void) -> FilterJob {
            var settings = FilterSettings()
            change(&settings.cameraRaw)
            return FilterJob(kind: .cameraRaw, image: photo, settings: settings, scale: 1, selection: nil, mapping: .identity, seed: 7)
        }
        /// How far, by the pixel, the quick picture and the filter's own lie from the photo and from each other, in half of it, all
        /// of them that small.
        func strengths(lower: Bool, _ job: FilterJob) async throws -> (quick: Double, finished: Double, apart: Double) {
            let made = try #require(await Task.detached { () -> CGImage? in
                quick.prepare(job, size, smoothing: renderer)
                return quick.make(job, size, shown: 1, isHeld: true, canvas: renderer)?.image
            }.value)
            let level = if case .halved(let level) = size { level } else { Int?.none }
            func small(_ image: CGImage) throws -> CGImage {
                try #require(renderer.smaller(image, width: made.width, height: made.height, level: level))
            }
            // Without the rows at the edges of the halves and of the picture, where blurs read across.
            let rows = lower ? made.height / 2 + 20..<made.height - 20 : 20..<made.height / 2 - 20
            func apart(_ a: CGImage, _ b: CGImage) throws -> Double {
                let (a, b) = (try BrushRaster.copy(a), try BrushRaster.copy(b))
                let (one, two) = (try #require(a.data).assumingMemoryBound(to: UInt8.self), try #require(b.data).assumingMemoryBound(to: UInt8.self))
                var sum = 0.0
                for y in rows { for x in 0..<made.width { let d = Double(one[y * a.bytesPerRow + x * 4 + 1]) - Double(two[y * b.bytesPerRow + x * 4 + 1]); sum += d * d } }
                return (sum / Double(rows.count * made.width)).squareRoot()
            }
            let plain = try small(photo), finished = try small(PixelFilter.run(job))
            return (try apart(made, plain), try apart(finished, plain), try apart(made, finished))
        }
        for (radius, masking) in [(10.0, 0.0), (30, 50), (60, 0)] {
            let sharp = try await strengths(lower: false, job { $0.detail.sharpenAmount = 100; $0.detail.sharpenRadius = radius; $0.detail.sharpenMasking = masking })
            #expect(sharp.apart < sharp.finished * 0.35, "radius \(radius): \(sharp)")
        }
        for grain in [15.0, 25, 60] {
            let grainy = try await strengths(lower: true, job { $0.grainAmount = 50; $0.grainSize = grain })
            #expect(abs(grainy.quick / grainy.finished - 1) < 0.07, "size \(grain): \(grainy)")
        }
    }

    /// Once a quick picture can't be made, the panel goes on as without a GPU, the next change included, and OK is the same.
    @Test func aFailureEndsQuickPictures() async throws {
        guard hasGPU, let renderer = GPUCanvasRenderer.shared else { return }
        let (session, edit) = try await opened(), (canvas, window) = try canvas(session)
        defer { _ = window }
        press(edit)
        try change(session) { $0.clarity = 20 }
        try await wait(edit)
        #expect(edit.preparedIsQuick)
        // The chain has no picture of an HDR photo.
        let hdr = try #require(DeepLayer.context(width: 64, height: 64, hdr: true).makeImage())
        let quick = edit.quick, job = FilterJob(kind: .cameraRaw, image: hdr, settings: edit.settings, scale: 1, selection: nil, mapping: .identity)
        let made = await Task.detached { quick.make(job, .whole, shown: 1, isHeld: true, canvas: renderer) }.value
        #expect(made == nil && !quick.handles(edit.settings.cameraRaw, width: 100, height: 100))
        for clarity in [25.0, 30] {
            try change(session) { $0.clarity = clarity }
            try await wait(edit)
            #expect(edit.preparedSettings == edit.renderSettings() && edit.previewError == nil)
            try shot(canvas)
        }
        letGo(edit)
        try await rest(edit)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        await session.commitFilter()
        #expect(try Made.bytes(#require(session.activeLayer?.asset?.image)) == exact(edit))
    }

    /// A picked lens and Geometry are worked into the photo before anything else: quick pictures have them too, whichever of
    /// the sliders moves, and the lens isn't worked again for each step of Geometry's.
    @Test func aLensAndGeometryAreInQuickPictures() async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(), (canvas, window) = try canvas(session)
        defer { _ = window }
        var lens = CameraRawLensProfile(maker: "A", model: "B", name: "B", focal: 24, aperture: 4, distance: 0, crop: 1)
        lens.distortion = [0, -0.02, 0.03, -0.05]; lens.red = [1.0002, 0, 0]; lens.blue = [0.9998, 0, 0]; lens.vignetting = [-0.4, 0.1, -0.02]
        press(edit)
        var frames: [CGImage] = []
        for (vertical, clarity) in [(0.0, 20.0), (15, 20), (30, 20), (30, 60)] {
            try change(session) { $0.optics.enableLensProfile = true; $0.optics.lens = lens; $0.geometry.vertical = vertical; $0.clarity = clarity }
            #expect(edit.isQuickUnderWay)
            try await wait(edit)
            #expect(edit.preparedIsQuick)
            frames.append(try shot(canvas))
        }
        for (one, next) in zip(frames, frames.dropFirst()) { #expect(try Made.apart(one, next).mean > 0.3) }
        letGo(edit)
        try await rest(edit)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        let apart = try Made.apart(shot(canvas), #require(frames.last))
        print("a lens and Geometry: held against let go, \(apart)")
        #expect(apart.mean < 1.5)
        session.cancelFilter()
    }

    /// Without the GPU's a layer's slider has small pictures while it's held, as the filter's has, and they are no more the
    /// layer's own than quick ones are.
    @Test func withoutQuickPicturesALayersAreSmall() async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(layer: true, Made.picture(2400, 1600)), id = try #require(session.adjustmentEditingID)
        let (canvas, window) = try canvas(session), pictures = session.cameraRawPictures
        defer { _ = window }
        try shot(canvas)
        edit.quick.close()
        press(edit)
        var last: CGImage?
        for clarity in [20.0, 60, 100] {
            try change(session) { $0.clarity = clarity }
            try await wait(edit)
            let image = try #require(edit.preparedPreview)
            #expect(edit.preparedIsQuick && image.width < 1200 && edit.preparedSettings == edit.renderSettings())
            let frame = try shot(canvas)
            #expect(pictures.standing(id) == nil)
            if let last { #expect(try Made.apart(last, frame).worst > 0) }
            last = frame
        }
        letGo(edit)
        try await rest(edit)
        for _ in 0..<600 where !pictures.isSettled { try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(try Made.bytes(#require(pictures.standing(id)).image) == exact(edit))
        let apart = try Made.apart(shot(canvas), #require(last))
        print("a layer without quick pictures: held against let go, \(apart)")
        // Over the whole canvas, of which the photo is the most.
        #expect(apart.mean < 1.9)
        session.cancelFilter()
    }

    /// However long the drag, no more than a few of its pictures are in memory, and none once the panel closes.
    @Test(arguments: [false, true]) func aLongDragKeepsFewPictures(layer: Bool) async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(layer: layer), (canvas, window) = try canvas(session)
        defer { _ = window }
        final class Seen { weak var image: CGImage?; init(_ image: CGImage) { self.image = image } }
        var seen: [Seen] = [], most = 0
        press(edit)
        for step in 0..<100 {
            try change(session) { $0.clarity = Double(step + 1) }
            try await wait(edit)
            autoreleasepool { if edit.preparedIsQuick, let image = edit.preparedPreview { seen.append(Seen(image)) } }
            if step % 3 == 0 { try autoreleasepool { _ = try shot(canvas) } }
            most = max(most, seen.filter { $0.image != nil }.count)
        }
        print("\(layer ? "layer" : "filter"): at most \(most) of \(seen.count) quick pictures in memory")
        #expect(seen.count == 100 && most <= 4)
        session.cancelFilter()
        for _ in 0..<200 where seen.contains(where: { $0.image != nil && $0.image !== edit.preparedPreview }) { try await Task.sleep(for: .milliseconds(10)); try autoreleasepool { _ = try shot(canvas) } }
        // This test still holds the panel, and that its last one.
        #expect(!seen.contains { $0.image != nil && $0.image !== edit.preparedPreview })
    }

    enum Above: CaseIterable { case nothing, levels, cameraRaw }
    /// A layer's panel shows quick pictures too, and never takes one for the layer's own, which is the export's to the byte
    /// once the slider is let go: with a mask and opacity on it, and with a layer over it that is worked out from what it
    /// shows, and so again with each of them. The Camera Raw layer there goes by colors alone: until its own next picture is
    /// made the canvas only follows what the colors under it do, which leaves a vignette behind, as it always has.
    @Test(arguments: Above.allCases) func aLayersOwnPictureIsNeverAQuickOne(above: Above) async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(layer: true) { session in
            let id = session.activeLayerID
            try Made.change(session, id) { $0.mask = try Made.mask(Self.size.width, Self.size.height); $0.opacity = 0.7 }
            switch above {
            case .nothing: break
            case .levels:
                session.addAdjustment(.levels, opensEditor: false)
                try Made.change(session) { $0.adjustment?.levels.ranges[0].gamma = 1.6 }
            case .cameraRaw:
                var raw = CameraRawSettings()
                (raw.exposure, raw.saturation) = (0.4, -30)
                try Made.addRaw(raw, to: session, seed: 3)
            }
        }
        let id = try #require(session.adjustmentEditingID), pictures = session.cameraRawPictures
        let (canvas, window) = try canvas(session)
        defer { _ = window }
        for _ in 0..<600 where !pictures.isSettled { try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
        press(edit)
        var last: CGImage?
        for clarity in [20.0, 60, 100] {
            try change(session) { $0.clarity = clarity }
            try await wait(edit)
            #expect(edit.preparedIsQuick)
            let frame = try shot(canvas)
            #expect(pictures.standing(id) == nil, "the quick picture isn't its own")
            let near = pictures.nearest(try #require(session.shownSnapshot()).manifest.layers, in: try #require(session.document))
            #expect(near.made.values.allSatisfy { $0.image !== edit.preparedPreview }, "nor good for a stroke")
            if let last { #expect(try Made.apart(last, frame).worst > 0, "each shows as it comes") }
            last = frame
        }
        letGo(edit)
        try await rest(edit)
        for _ in 0..<600 where !pictures.isSettled { try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(pictures.isSettled)
        let export = try Made.composite(try alone(session, id), .eight)
        #expect(try Made.bytes(#require(pictures.standing(id)).image) == Made.bytes(export))
        let apart = try Made.apart(shot(canvas), #require(last))
        print("a layer, over it \(above): held against let go, \(apart)")
        #expect(apart.mean < 1.5, "close to what was shown")

        // Undone in the middle of another drag: back to what it was before that one.
        press(edit)
        try change(session) { $0.clarity = -50 }
        try await wait(edit)
        letGo(edit)
        session.undoFilterChange()
        #expect(edit.settings.cameraRaw.clarity == 100)
        try await rest(edit)
        for _ in 0..<600 where !pictures.isSettled { try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(try Made.bytes(#require(pictures.standing(id)).image) == Made.bytes(export))
        await session.commitFilter()
        for _ in 0..<600 where !pictures.isSettled { try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(try Made.bytes(#require(pictures.standing(id)).image) == Made.bytes(export))
    }
    /// The photo with `id`, its settings as they are in the panel, unmasked and at full strength: the grade by itself.
    private func alone(_ session: EditorSession, _ id: UUID) throws -> EditorSession {
        let other = try Made.session(.eight, Made.picture(Self.size.width, Self.size.height))
        let layer = try #require(session.document?.layers.first { $0.id == id }?.adjustment)
        try Made.addRaw(layer.cameraRaw, to: other, seed: layer.resolvedNoiseSeed)
        return other
    }

    /// OK on a layer's panel in the middle of a drag: the quick picture stays up until the layer's own is there, and a stroke
    /// or an export meanwhile has no use for it.
    @Test func okOnALayerMidDragShowsButDoesNotKeepAQuickPicture() async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened(layer: true), id = try #require(session.adjustmentEditingID), pictures = session.cameraRawPictures
        let (canvas, window) = try canvas(session)
        defer { _ = window }
        try shot(canvas)
        press(edit)
        try change(session) { $0.clarity = 80; $0.exposure = 0.5 }
        try await wait(edit)
        let held = try shot(canvas), quick = try #require(edit.preparedPreview)
        #expect(edit.preparedIsQuick)
        await session.commitFilter()
        #expect(session.filterEdit == nil)
        #expect(try Made.apart(shot(canvas), held).worst <= 1, "it stays up")
        #expect(pictures.standing(id) == nil)
        let near = pictures.nearest(try #require(session.shownSnapshot()).manifest.layers, in: try #require(session.document))
        #expect(near.made.values.allSatisfy { $0.image !== quick })
        let export = try Made.bytes(Made.composite(alone(session, id), .eight))
        #expect(try Made.bytes(Made.composite(session, .eight)) == export)
        for _ in 0..<600 where !pictures.isSettled { try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(try Made.bytes(#require(pictures.standing(id)).image) == export)
        #expect(GPUCanvasRenderer.shared?.cachedLevels(of: quick) == [])
    }

    /// A panel opened before its layer's own picture was made, a slider touched before the panel's first one was, and Preview
    /// turned off at once: the layer's own comes, as nothing stands in for it any more.
    @Test func previewOffShowsTheLayersOwnPicture() async throws {
        guard hasGPU else { return }
        var raw = CameraRawSettings()
        (raw.exposure, raw.clarity) = (-1.2, 80)
        let session = try Made.session(.eight, Made.picture(3000, 2000)), id = try Made.addRaw(raw, to: session), pictures = session.cameraRawPictures
        let (canvas, window) = try canvas(session)
        defer { _ = window }
        try shot(canvas)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        #expect(pictures.standing(id) == nil && edit.preparedPreview == nil)
        edit.restsAfter = .seconds(600)
        press(edit)
        try change(session) { $0.exposure = 0.8 }
        for _ in 0..<2000 where !edit.preparedIsQuick { try shot(canvas); try await Task.sleep(for: .milliseconds(1)) }
        #expect(edit.preparedIsQuick)
        letGo(edit)
        session.updateFilter(edit.settings, preview: false)
        #expect(!edit.showsQuick && edit.preparedPreview == nil)
        for _ in 0..<600 where !pictures.isSettled { try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(pictures.isSettled && pictures.standing(id) != nil)
        session.cancelFilter()
    }

    /// What has no quick picture goes as before: something else shown than the grade, a selection, a photo the filter is
    /// quick enough with. Geometry has one.
    @Test func otherViewsGoByTheFilter() async throws {
        guard hasGPU else { return }
        let (session, edit) = try await opened()
        press(edit)
        for name in ["clipping", "mask", "shadows", "geometry"] {
            edit.cameraRawClipping = name == "clipping" ? .highlights : nil
            edit.cameraRawSharpenMask = name == "mask"
            edit.showsShadowClipping = name == "shadows"
            try change(session) { $0.exposure += 0.1; $0.detail.sharpenAmount = 40; $0.geometry.vertical = name == "geometry" ? 20 : 0 }
            #expect(edit.isQuickUnderWay == (name == "geometry"), "\(name)")
            try await wait(edit)
            #expect(edit.preparedSettings == edit.renderSettings(), "\(name)")
        }
        session.cancelFilter()
        let small = try Made.session(.eight, Made.picture(800, 600))
        small.beginFilter(.cameraRaw)
        try change(small) { $0.exposure = 0.3 }
        #expect(small.filterEdit?.isQuickUnderWay == false)
        small.cancelFilter()
        let chosen = try Made.session(.eight, Made.picture(Self.size.width, Self.size.height))
        chosen.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 900, height: 900), transform: nil))
        chosen.beginFilter(.cameraRaw)
        try await Task.sleep(for: .milliseconds(200))
        try change(chosen) { $0.exposure = 0.3 }
        #expect(chosen.filterEdit?.isQuickUnderWay == false)
        chosen.cancelFilter()
    }
}
