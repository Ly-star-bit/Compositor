import AppKit
import Observation
import Synchronization
import Testing
@testable import Compositor

/// Camera Raw's quick pictures of a large photo zoomed into, of which only the part on screen is worked: that nothing on the
/// canvas tells it from the whole, wherever it's cut and whatever the layer goes through, and that where it would, the whole
/// is worked.
@MainActor struct CameraRawLivePartTests {
    typealias Made = CameraRawLayerRenderingTests
    static let size = (width: 2000, height: 1300)

    private func shot(_ canvas: CanvasView) throws -> CGImage {
        let renderer = try #require(GPUCanvasRenderer.shared), scale = canvas.session.viewport.backingScale
        let size = CGSize(width: canvas.bounds.width * scale, height: canvas.bounds.height * scale), frame = try #require(canvas.gpuFrame(size: size))
        return try #require(renderer.context.createCGImage(frame, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: renderer.space))
    }
    /// Zoomed to `zoom` around a point left of and above the photo's middle, `across` pixels of the photo from it.
    private func look(_ session: EditorSession, zoom: CGFloat, across: CGFloat = 170.5) {
        session.zoom(to: zoom)
        session.viewport.pan = CGSize(width: across * session.viewport.pointsPerPixel, height: 90 * session.viewport.pointsPerPixel)
    }
    private struct Open {
        let session: EditorSession, edit: FilterEdit, canvas: CanvasView, window: NSWindow
    }
    /// The filter's panel open on a photo, or a Camera Raw layer's over it, once `prepare` has set the document up, with quick
    /// pictures ready and the canvas zoomed in.
    private func opened(layer: Bool = false, zoom: CGFloat = 1, scale: CGFloat = 1, soft: Bool = false, _ prepare: (EditorSession) throws -> Void = { _ in }) async throws -> Open {
        let session = try Made.session(.eight, Made.picture(Self.size.width, Self.size.height, soft: soft))
        if layer { try Made.addRaw(Made.grades[0].raw, to: session) }
        try prepare(session)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 800, height: 520)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        look(session, zoom: zoom)
        canvas.synchronizeDisplay()
        // A Camera Raw layer that isn't the one opened shows a picture of its own once that's made, whenever that is.
        try await settle(canvas)
        if layer {
            let id = try #require(session.activeLayerID)
            session.adjustmentEditingID = id
            await session.beginAdjustmentEditing(id)
        } else {
            session.beginFilter(.cameraRaw)
        }
        let edit = try #require(session.filterEdit)
        edit.quick.worksInPartsAbove = 1_000_000
        // On a Mac busy with other tests a slider would have rested before one had looked.
        edit.restsAfter = .seconds(600)
        for _ in 0..<2000 where !edit.quick.handles(Made.grades[0].raw, width: 100, height: 100) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(edit.quick.handles(Made.grades[0].raw, width: 100, height: 100))
        try await wait(edit)
        _ = try shot(canvas)
        return Open(session: session, edit: edit, canvas: canvas, window: window)
    }
    private func wait(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(2)) }
    }
    private func rest(_ edit: FilterEdit) async throws {
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil || edit.showsQuick { try await Task.sleep(for: .milliseconds(2)) }
    }
    private func settle(_ canvas: CanvasView) async throws {
        _ = try shot(canvas)
        for _ in 0..<600 where !canvas.adjustmentsSettled { try await Task.sleep(for: .milliseconds(10)); _ = try shot(canvas) }
        #expect(canvas.adjustmentsSettled)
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
    /// The frame with a quick picture of all of the photo in place of the part's.
    private func whole(_ open: Open) async throws -> CGImage {
        let above = open.edit.quick.worksInPartsAbove
        defer { open.edit.quick.worksInPartsAbove = above }
        open.edit.quick.worksInPartsAbove = .max
        open.edit.wholeTask?.cancel()
        // The frame finds that the part isn't what's wanted now.
        for _ in 0..<500 where open.edit.livePart != nil { _ = try shot(open.canvas); try await Task.sleep(for: .milliseconds(5)) }
        #expect(open.edit.livePart == nil && open.edit.preparedIsQuick)
        return try shot(open.canvas)
    }
    /// The frame as it is against that one: how far apart they are on average, and the share of pixels further apart than a few
    /// levels, in percent. A color on the brink of what a slider takes in may fall on either side of it: single pixels, and as
    /// many of the screen's as one of the photo's takes.
    private func apartFromTheWhole(_ open: Open) async throws -> (mean: Double, over: Double) {
        let frame = try shot(open.canvas), wanted = try await whole(open), (a, b) = (try BrushRaster.copy(frame), try BrushRaster.copy(wanted))
        var over = 0
        for y in 0..<a.height {
            let p = a.data!.assumingMemoryBound(to: UInt8.self) + y * a.bytesPerRow, q = b.data!.assumingMemoryBound(to: UInt8.self) + y * b.bytesPerRow
            for x in 0..<a.width where (0..<4).contains(where: { abs(Int(p[x * 4 + $0]) - Int(q[x * 4 + $0])) > 3 }) { over += 1 }
        }
        return (try Made.apart(frame, wanted).mean, Double(over) / Double(a.width * a.height) * 100)
    }
    private var hasGPU: Bool { MetalCameraRawChain.shared != nil && GPUCanvasRenderer.shared != nil }

    /// A part cut out of a finished picture and put back into it: the frame is the one without it, whatever way the picture is
    /// placed. In the middle of the screen, where all four of the part's edges show.
    @Test func noSeamShowsAroundAPart() async throws {
        guard hasGPU else { return }
        let ways: [(name: String, place: (inout ImageLayer) -> Void)] = [
            ("upright", { _ in }), ("turned", { $0.transform.rotation = 21 }), ("mirrored", { $0.transform.flipX = true }),
            ("a quarter turn, upside down", { $0.transform.rotation = 90; $0.transform.flipY = true })]
        for (name, place) in ways {
            for soft in [false, true] {
                let open = try await opened(soft: soft) { try Made.change($0, nil, place) }, session = open.session, edit = open.edit
                try change(session) { $0 = Made.grades[2].raw }
                try await rest(edit)
                let picture = try #require(edit.wholePreview), photo = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
                let small = try #require(GPUCanvasRenderer.shared?.smaller(picture, width: 1240, height: 806))
                // Nothing else is made meanwhile.
                edit.committing = true
                for (zoom, scale) in [(0.85, 1), (1, 1), (1, 2), (1.37, 1), (3, 2), (0.3, 1)] as [(CGFloat, CGFloat)] {
                    session.viewport.resize(to: open.canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
                    // Not by half a pixel: which of two shows on the line between them is Core Image's to choose, enlarged to
                    // squares, and it needn't choose the same with a kernel in the frame.
                    look(session, zoom: zoom, across: 170.3)
                    let plain = try shot(open.canvas), across = try #require(edit.onCanvas).applying(edit.previewMapping.inverted()).intersection(photo)
                    let middle = across.insetBy(dx: across.width / 3, dy: across.height / 3).integral
                    edit.livePart = CameraRawLivePart(image: try #require(picture.cropping(to: middle)), around: small, keepsPlaces: true,
                        region: .init(x: Int(middle.minX), y: Int(middle.minY), width: Int(middle.width), height: Int(middle.height)), photo: photo.size, settings: edit.settings)
                    let apart = try Made.apart(shot(open.canvas), plain)
                    // Smaller than half, the part is halved from its own first pixel on, the whole from the photo's: single pixels
                    // of fine detail come out another way.
                    #expect(apart.worst <= (zoom < 0.5 ? 24 : 1) && apart.mean < 0.2, "\(name), \(soft ? "soft" : "opaque") at \(zoom) on \(scale)x: \(apart)")
                    edit.livePart = nil
                }
                edit.committing = false
                session.cancelFilter()
            }
        }
    }

    struct Scene: CustomTestStringConvertible, Sendable {
        let name: String
        var layer = false, zoom: CGFloat = 1, scale: CGFloat = 1, soft = false
        var prepare: @MainActor @Sendable (EditorSession) throws -> Void = { _ in }
        var testDescription: String { name }
    }
    private static let scenes: [Scene] = [
        Scene(name: "at 100%"), Scene(name: "at 85%", zoom: 0.85), Scene(name: "at 150% on a Retina screen", zoom: 1.5, scale: 2), Scene(name: "at 400%", zoom: 4),
        Scene(name: "partly clear", soft: true),
        Scene(name: "turned") { try Made.change($0) { $0.transform.rotation = 33 } },
        Scene(name: "mirrored and stretched") { try Made.change($0) { $0.transform.flipX = true; $0.transform.size.width *= 1.3 } },
        Scene(name: "masked, faded and multiplied over another", soft: true) { session in
            let photo = session.activeLayerID
            session.insert(Made.imported(try Made.picture(900, 800), "Under"))
            let under = session.document!.layers.removeLast()
            session.document?.layers.insert(under, at: 0)
            session.selectLayer(photo)
            try Made.change(session, photo) { $0.mask = try Made.mask(size.width, size.height); $0.opacity = 0.7; $0.blendMode = .multiply }
        },
        Scene(name: "clipped, with a layer clipped over it", soft: true) { session in
            let photo = session.activeLayerID
            session.insert(Made.imported(try Made.picture(1500, 1000, soft: true), "Base"))
            let base = session.document!.layers.removeLast()
            session.document?.layers.insert(base, at: 0)
            try Made.change(session, photo) { $0.maskSourceID = base.id }
            session.insert(Made.imported(try Made.picture(500, 400), "Over"))
            try Made.change(session) { $0.maskSourceID = base.id; $0.blendMode = .screen }
            session.selectLayer(photo)
        },
        Scene(name: "under Levels and Camera Raw") { session in
            let photo = session.activeLayerID
            session.addAdjustment(.levels, opensEditor: false)
            try Made.change(session) { $0.adjustment?.levels.ranges[0].gamma = 1.4 }
            var raw = CameraRawSettings()
            (raw.exposure, raw.saturation) = (0.3, -30)
            try Made.addRaw(raw, to: session, seed: 3)
            session.selectLayer(photo)
        },
        Scene(name: "a layer", layer: true), Scene(name: "a layer at 150% on a Retina screen", layer: true, zoom: 1.5, scale: 2), Scene(name: "a layer at 400%", layer: true, zoom: 4),
        Scene(name: "a layer over a partly clear photo", layer: true, soft: true),
        Scene(name: "a masked, faded layer in a blend mode, under Levels", layer: true) { session in
            let raw = session.activeLayerID
            try Made.change(session, raw) { $0.mask = try Made.mask(size.width, size.height); $0.opacity = 0.7; $0.blendMode = .luminosity }
            session.addAdjustment(.levels, opensEditor: false)
            try Made.change(session) { $0.adjustment?.levels.ranges[0].gamma = 1.4 }
            session.selectLayer(raw)
        },
        Scene(name: "a clipped layer", layer: true, soft: true) { session in
            let photo = session.document?.layers[0].id
            try Made.change(session) { $0.maskSourceID = photo }
        },
    ]

    /// A held slider's frame with only what's on screen worked is the frame with all of the photo worked, whatever the layer
    /// goes through on the canvas. Let go, the filter's own picture comes, and nothing of the part is left.
    @Test(arguments: scenes) func aPartShowsAsTheWholeWould(scene: Scene) async throws {
        guard hasGPU else { return }
        let open = try await opened(layer: scene.layer, zoom: scene.zoom, scale: scene.scale, soft: scene.soft, scene.prepare)
        let session = open.session, edit = open.edit, canvas = open.canvas, id = session.adjustmentEditingID
        if scene.layer { try await settle(open.canvas) }
        for grade in [2, 1, 9] {
            let before = try #require(edit.wholePreview), start = try shot(canvas)
            press(edit)
            // The last has settings of its own ahead of everything that's measured of the whole photo.
            try change(session) { $0 = Made.grades[grade].raw; $0.optics.distortion = 0; $0.exposure = 0.3; $0.detail.noiseLuminance = 0 }
            try await wait(edit)
            let part = try #require(edit.livePart), region = part.region
            #expect(region.width * region.height * 4 < Self.size.width * Self.size.height * 3 && part.image.width == region.width && part.image.height == region.height)
            #expect(edit.preparedPreview === before && !edit.preparedIsQuick && edit.wholePreview == nil, "the last whole one stays under it, and isn't taken for what these settings make")
            let frame = try shot(canvas)
            #expect(edit.livePart?.image === part.image && !edit.isQuickUnderWay, "all that's on screen is in it")
            if let id { #expect(session.cameraRawPictures.standing(id) == nil) }
            #expect(try Made.apart(start, frame).mean > 0.3, "it shows")
            let apart = try await apartFromTheWhole(open)
            print("\(scene.name), \(Made.grades[grade].name): the part against the whole, \(apart)")
            #expect(apart.mean < 0.06 && apart.over < 0.01, "\(Made.grades[grade].name)")
            letGo(edit)
            try await rest(edit)
            if scene.layer { try await settle(open.canvas) }
            let held = try Made.apart(shot(canvas), frame)
            #expect(edit.livePart == nil && held.mean < 0.5, "held against let go, \(held)")
        }
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        session.cancelFilter()
    }

    /// While a part shows, what's under the pointer is read from the last whole picture the filter made: from the photo, which
    /// has none of the grade, a color picked or a tone pressed just after a slider was let go was another one.
    @Test func thePointerReadsTheLastWholePicture() async throws {
        guard hasGPU else { return }
        let open = try await opened(), session = open.session, edit = open.edit, point = CGPoint(x: Self.size.width / 2 - 100, y: Self.size.height / 2 - 60)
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
        raw.curve.rgb[0].y = 0.4
        try change(session) { $0 = raw }
        try await wait(edit)
        #expect(edit.livePart != nil && edit.preparedPreview === whole)
        session.updateCameraRawReadout(at: CGPoint(x: point.x + 40, y: point.y))
        session.updateCameraRawReadout(at: point)
        #expect(edit.cameraRawReadoutSample?.image === whole)
        #expect(edit.cameraRawReadout.map { [$0.red, $0.green, $0.blue] } == [read.red, read.green, read.blue])
        let pick = try picked()
        let again = try pressed()
        #expect(abs(again - tone) < 0.01, "\(again) for \(tone)")
        // A point color is given what the newest settings make there, not what they made before the slider moved.
        letGo(edit)
        try change(session) { $0 = raw }
        try await rest(edit)
        let rested = try picked()
        #expect(abs(pick - rested) < 0.002 && abs(pick - before) > 0.01, "\(pick) for \(rested), \(before) before")
        session.cancelFilter()
    }

    /// The view moved while a slider is held: what comes into it is made at once, with no other step of the slider. Until it's
    /// there the last whole picture shows, never a hole. Closer or farther away, the size changes with it.
    @Test(arguments: [false, true]) func movingTheViewMakesTheNextPart(layer: Bool) async throws {
        guard hasGPU else { return }
        let open = try await opened(layer: layer), session = open.session, edit = open.edit, canvas = open.canvas
        if layer { try await settle(open.canvas) }
        func goesOn(_ until: (FilterEdit) -> Bool) async throws {
            for _ in 0..<500 where !until(edit) { edit.wholeTask?.cancel(); _ = try shot(canvas); try await Task.sleep(for: .milliseconds(3)) }
            edit.wholeTask?.cancel()
            #expect(until(edit))
        }
        press(edit)
        try change(session) { $0 = Made.grades[2].raw }
        try await wait(edit)
        edit.wholeTask?.cancel()
        let first = try #require(edit.livePart)
        _ = try shot(canvas)
        // A little way, and the part that's there still covers all of it.
        session.viewport.translate(by: CGSize(width: -25, height: 20))
        _ = try shot(canvas)
        try await Task.sleep(for: .milliseconds(5))
        #expect(!edit.isQuickUnderWay && edit.livePart?.image === first.image)
        #expect(try await apartFromTheWhole(open).over < 0.01)
        try change(session) { $0.clarity = 59 }
        try await wait(edit)
        edit.wholeTask?.cancel()
        let before = try #require(edit.livePart)
        session.viewport.translate(by: CGSize(width: -310, height: -140))
        let uncovered = try shot(canvas)
        for corner in [(799, 519), (799, 0), (0, 519)] {
            let pixels = try BrushRaster.copy(uncovered), i = corner.1 * pixels.bytesPerRow + corner.0 * 4
            #expect(pixels.data!.assumingMemoryBound(to: UInt8.self)[i + 1] > 0 && uncovered.width == 800, "nothing is cut out at \(corner)")
        }
        try await goesOn { $0.livePart.map { $0.image !== before.image } ?? false }
        let moved = try #require(edit.livePart), seen = try #require(edit.onCanvas).applying(edit.previewMapping.inverted())
        #expect(moved.region.frame.contains(seen) && !before.region.frame.contains(seen) && moved.settings == before.settings)
        #expect(try await apartFromTheWhole(open).over < 0.01)
        // Farther away: small now, and all of it.
        try change(session) { $0.clarity = 40 }
        try await wait(edit)
        edit.wholeTask?.cancel()
        #expect(edit.livePart != nil)
        look(session, zoom: 0.6)
        try await goesOn { $0.livePart == nil && $0.preparedPreview?.width == 1200 }
        let small = try #require(edit.preparedPreview)
        #expect(edit.preparedIsQuick && edit.wholePreview == nil)
        // And back: sharp again.
        look(session, zoom: 1)
        try await goesOn { $0.livePart != nil }
        #expect(edit.preparedPreview === small)
        #expect(try await apartFromTheWhole(open).over < 0.01)
        letGo(edit)
        try change(session) { $0.clarity = 61 }
        try await rest(edit)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        session.cancelFilter()
    }

    /// The farthest any square of 16 × 16 pixels lies from its place in the other frame on average, in levels: what is seen as
    /// a box, where single pixels aren't.
    private func farthestSquare(_ a: CGImage, _ b: CGImage) throws -> Double {
        let (a, b) = (try BrushRaster.copy(a), try BrushRaster.copy(b)), p = a.data!.assumingMemoryBound(to: UInt8.self), q = b.data!.assumingMemoryBound(to: UInt8.self)
        var most = 0
        for top in stride(from: 0, to: a.height - 15, by: 16) {
            for left in stride(from: 0, to: a.width - 15, by: 16) {
                for channel in 0..<3 {
                    var sum = 0
                    for y in top..<top + 16 {
                        for x in left..<left + 16 { sum += Int(p[y * a.bytesPerRow + x * 4 + channel]) - Int(q[y * b.bytesPerRow + x * 4 + channel]) }
                    }
                    most = max(most, abs(sum))
                }
            }
        }
        return Double(most) / 256
    }
    /// The view zoomed out or thrown aside right after a step of the slider: already on the first frame what isn't worked yet has
    /// the new settings' colors, near enough, and the part in the middle doesn't stand out as a box.
    @Test(arguments: [false, true], [false, true]) func noBoxShowsOnceTheViewMoves(layer: Bool, soft: Bool) async throws {
        guard hasGPU else { return }
        let open = try await opened(layer: layer, soft: soft), session = open.session, edit = open.edit, canvas = open.canvas
        if layer { try await settle(canvas) }
        let moves: [(name: String, move: () -> Void)] = [
            ("zoomed out", { self.look(session, zoom: 0.35) }), ("a little", { self.look(session, zoom: 0.7) }),
            ("thrown aside", { session.viewport.translate(by: CGSize(width: -310, height: -140)) })]
        // The last begins with what comes out differently on the small copy the surroundings are changed by.
        var deep = Made.grades[0].raw
        (deep.shadows, deep.grainAmount, deep.grainSize, deep.detail.sharpenAmount) = (100, 60, 10, 100)
        let changes: [(name: String, start: CameraRawSettings, body: (inout CameraRawSettings) -> Void)] = [
            ("light", Made.grades[0].raw, { $0.exposure = -0.9; $0.temperature = 40; $0.clarity = 40 }),
            ("Distortion", Made.grades[0].raw, { $0.exposure = 0.4; $0.optics.distortion = 30 }), ("light over Shadows and Grain", deep, { $0.exposure -= 0.3 })]
        for (change, start, body) in changes {
            for (name, move) in moves {
                look(session, zoom: 1)
                try self.change(session) { $0 = start }
                try await rest(edit)
                if layer { try await settle(canvas) }
                let before = try shot(canvas)
                press(edit)
                try self.change(session, body)
                try await wait(edit)
                edit.wholeTask?.cancel()
                #expect(edit.livePart != nil)
                #expect(try farthestSquare(shot(canvas), before) > 10)
                move()
                let part = edit.livePart?.image, first = try shot(canvas)
                #expect(edit.livePart?.image === part && part != nil, "nothing new is there yet")
                letGo(edit)
                session.updateFilter(edit.settings, preview: true)
                try await rest(edit)
                if layer { try await settle(canvas) }
                let far = try farthestSquare(first, shot(canvas))
                print("\(change), \(name), \(layer ? "layer" : "filter")\(soft ? ", soft" : ""): a square of the first frame is \(far) off at most")
                #expect(far < 6, "\(change), \(name)")
            }
        }
        session.cancelFilter()
    }

    /// A lens picked with both its strengths at zero moves no pixel and is still another lens: the photo on the GPU, ready for that
    /// one, isn't what the settings of before go on from. The part shows without them, and quick pictures go on.
    @Test func aLensThatChangesNothingEndsNoQuickPictures() async throws {
        guard hasGPU else { return }
        let open = try await opened(), session = open.session, edit = open.edit
        try change(session) { $0.optics.enableLensProfile = true; $0.optics.profileDistortion = 0; $0.optics.profileVignetting = 0 }
        try await rest(edit)
        press(edit)
        try change(session) {
            var lens = CameraRawLensProfile(maker: "A", model: "B", name: "B", focal: 24, aperture: 4, distance: 0, crop: 1)
            lens.distortion = [0, -0.02, 0.03, -0.05]
            ($0.optics.lens, $0.exposure) = (lens, 0.4)
        }
        try await wait(edit)
        #expect(edit.livePart != nil && edit.livePart?.before == nil)
        try change(session) { $0.exposure = 0.5 }
        try await wait(edit)
        #expect(edit.livePart?.settings == edit.renderSettings() && edit.quick.handles(edit.settings.cameraRaw, width: 100, height: 100))
        session.cancelFilter()
    }

    /// A frame of the filter's quick pictures reads nothing that a slider's next step changes: AppKit draws a view again when
    /// what it read changes, and that frame, of the picture there is already, would hold up the next picture's. Nor when all of
    /// the photo is in view and the View menu's scopes count it.
    @Test(arguments: [1, 0.6, 0.3]) func aFrameDoesNotReadTheSliders(zoom: CGFloat) async throws {
        guard hasGPU else { return }
        let open = try await opened(zoom: zoom), edit = open.edit, isRead = Mutex(false), scopes = DocumentScopes()
        scopes.follow(open.session)
        defer { scopes.stop() }
        press(edit)
        try change(open.session) { $0.clarity = 40 }
        try await wait(edit)
        #expect(edit.showsQuick && (edit.livePart != nil) == (zoom == 1))
        let frame = withObservationTracking { try? shot(open.canvas) } onChange: { isRead.withLock { $0 = true } }
        #expect(frame != nil)
        try change(open.session) { $0.clarity = 41 }
        #expect(!isRead.withLock { $0 })
        open.session.cancelFilter()
    }

    /// Where what's past the edge of the screen is read as well, or what shows isn't one upright piece of the document, all of
    /// the photo is worked.
    @Test func elsewhereAllOfItIsWorked() async throws {
        guard hasGPU else { return }
        func above(_ kind: AdjustmentKind) -> (EditorSession) throws -> Void {
            { session in
                let photo = session.activeLayerID
                session.addAdjustment(kind, opensEditor: false)
                session.selectLayer(photo)
            }
        }
        let cases: [(name: String, isPart: Bool, prepare: (EditorSession) throws -> Void)] = [
            ("plain", true, { _ in }), ("under Curves", true, above(.curves)), ("under Vignette", true, above(.vignette)),
            ("under Sharpen", false, above(.sharpen)), ("under a blur", false, above(.gaussianBlur)), ("under Tonal Contrast", false, above(.tonalContrast)),
            ("with a stroke around it", false, { try Made.change($0) { $0.effects = LayerEffects(stroke: StrokeEffect(size: 6)) } }),
        ]
        for (name, isPart, prepare) in cases {
            let open = try await opened(prepare), edit = open.edit
            press(edit)
            try change(open.session) { $0.clarity = 40 }
            try await wait(edit)
            #expect((edit.livePart != nil) == isPart && edit.preparedIsQuick != isPart, "\(name)")
            // What was worked out of one quick picture isn't drawn for the next.
            let first = try shot(open.canvas)
            try change(open.session) { $0.clarity = -60 }
            try await wait(edit)
            var next = try shot(open.canvas)
            // Effects are made off the main thread.
            for _ in 0..<500 {
                if try Made.apart(first, next).mean > 0.1 { break }
                try await Task.sleep(for: .milliseconds(3))
                next = try shot(open.canvas)
            }
            #expect(try Made.apart(first, next).mean > 0.1, "\(name)")
            if name == "plain" {
                // Before and after side by side.
                edit.compare.split = .vertical
                for _ in 0..<500 where edit.livePart != nil { _ = try shot(open.canvas); try await Task.sleep(for: .milliseconds(3)) }
                #expect(edit.preparedIsQuick && edit.onCanvas == nil)
                edit.compare = CameraRawCompare()
                // Nor what the Core Graphics canvas draws.
                try change(open.session) { $0.clarity = 41 }
                try await wait(edit)
                #expect(edit.livePart == nil)
                _ = try shot(open.canvas)
                try change(open.session) { $0.clarity = 42 }
                try await wait(edit)
                #expect(edit.livePart != nil)
                open.session.cameraRawCanvasShowed(nil)
                try await Task.sleep(for: .milliseconds(5))
                try await wait(edit)
                #expect(edit.livePart == nil && edit.preparedIsQuick)
            }
            letGo(edit)
            open.session.cancelFilter()
        }
    }

    /// The slider touched before the panel's first picture is made: the part goes into the photo as it was.
    @Test(arguments: [false, true]) func theFirstTouchMayComeBeforeThePanelsOwnPicture(layer: Bool) async throws {
        guard hasGPU else { return }
        let open = try await opened(layer: layer), session = open.session, edit = open.edit
        press(edit)
        try change(session) { $0 = Made.grades[2].raw }
        try await wait(edit)
        // As if it had never come.
        edit.preparedPreview = nil
        #expect(edit.livePart != nil)
        #expect(try await apartFromTheWhole(open).over < 0.01)
        letGo(edit)
        try await rest(edit)
        #expect(try Made.bytes(#require(edit.wholePreview)) == exact(edit))
        session.cancelFilter()
    }

    /// OK, and Apply as Layer, in the middle of a drag: the filter's own bytes, with nothing of the part or of the older picture
    /// around it. On a layer the part stays up until the layer's own picture is there.
    @Test func okWhileAPartShowsKeepsTheFiltersBytes() async throws {
        guard hasGPU, let renderer = GPUCanvasRenderer.shared else { return }
        enum Way: CaseIterable { case filter, asLayer, layer }
        for way in Way.allCases {
            let open = try await opened(layer: way == .layer), session = open.session, edit = open.edit, canvas = open.canvas
            if way == .layer { try await settle(open.canvas) }
            press(edit)
            try change(session) { $0 = Made.grades[9].raw; $0.optics = .init() }
            try await wait(edit)
            let part = try #require(edit.livePart).image, wanted = try exact(edit), held = try shot(canvas)
            #expect(!renderer.cachedLevels(of: part).isEmpty)
            switch way {
            case .filter:
                await session.commitFilter()
                #expect(try Made.bytes(#require(session.activeLayer?.asset?.image)) == wanted)
            case .asLayer:
                session.applyCameraRawAsLayer()
                #expect(try Made.bytes(Made.composite(session, .eight)) == wanted)
            case .layer:
                let id = try #require(session.adjustmentEditingID)
                await session.commitFilter()
                #expect(try Made.apart(shot(canvas), held).worst <= 1, "it stays up")
                #expect(session.cameraRawPictures.standing(id) == nil)
                let near = session.cameraRawPictures.nearest(try #require(session.shownSnapshot()).manifest.layers, in: try #require(session.document))
                #expect(near.made.isEmpty, "nor is it good for a stroke")
                #expect(try Made.bytes(Made.composite(session, .eight)) == wanted)
                for _ in 0..<600 where !session.cameraRawPictures.isSettled { _ = try shot(canvas); try await Task.sleep(for: .milliseconds(10)) }
                #expect(try Made.bytes(#require(session.cameraRawPictures.standing(id)).image) == wanted)
            }
            #expect(session.filterEdit == nil && renderer.cachedLevels(of: part).isEmpty, "\(way)")
        }
    }

    /// The histogram is the whole picture's while only a part of it is worked, near enough; let go, it's exact.
    @Test func theHistogramIsOfTheWholePicture() async throws {
        guard hasGPU else { return }
        let open = try await opened(zoom: 2), edit = open.edit
        press(edit)
        try change(open.session) { $0.exposure = 0.8; $0.clarity = 30 }
        try await wait(edit)
        let held = try #require(edit.cameraRawScope), image = try #require(edit.livePart?.image), part = try #require(CameraRawScope.make(image, step: 1))
        letGo(edit)
        try await rest(edit)
        let exact = try #require(edit.cameraRawScope)
        #expect(try exact == CameraRawScope.make(#require(edit.wholePreview)))
        // How much of the pixels lies elsewhere, once neighbors are taken together: single bins are ragged.
        func apart(_ a: [Double], _ b: [Double]) -> Double {
            func shares(_ bins: [Double]) -> [Double] { stride(from: 0, to: 256, by: 8).map { bins[$0..<$0 + 8].reduce(0, +) / bins.reduce(0, +) } }
            return zip(shares(a), shares(b)).reduce(0) { $0 + abs($1.0 - $1.1) } / 2
        }
        for (name, channel) in [("red", \.red), ("green", \.green), ("blue", \.blue)] as [(String, KeyPath<CameraRawScope, [Double]>)] {
            let whole = apart(held[keyPath: channel], exact[keyPath: channel]), seen = apart(part[keyPath: channel], exact[keyPath: channel])
            print("\(name): held \(whole) from the exact one, the part on screen alone \(seen)")
            // Blue is the same all over the photo, but in a fine pattern that a smaller copy smooths.
            #expect(name == "blue" ? whole < 0.08 : whole < 0.02 && seen > 0.4, "\(name)")
        }
        #expect(abs(held.highlightClipping - exact.highlightClipping) < 0.02)
        open.session.cancelFilter()
    }

    /// However long the drag, no more than a few parts are in memory, and none once the panel closes; the last whole picture stays.
    @Test(arguments: [false, true]) func aLongDragKeepsFewParts(layer: Bool) async throws {
        guard hasGPU else { return }
        let open = try await opened(layer: layer), session = open.session, edit = open.edit
        final class Seen { weak var image: CGImage?; init(_ image: CGImage) { self.image = image } }
        var seen: [Seen] = [], most = 0
        press(edit)
        for step in 0..<100 {
            try change(session) { $0.clarity = Double(step + 1) }
            try await wait(edit)
            autoreleasepool { if let image = edit.livePart?.image { seen.append(Seen(image)) } }
            if step % 3 == 0 { try autoreleasepool { _ = try shot(open.canvas) } }
            most = max(most, seen.filter { $0.image != nil }.count)
        }
        print("\(layer ? "layer" : "filter"): at most \(most) of \(seen.count) parts in memory")
        #expect(seen.count > 90 && most <= 4)
        session.cancelFilter()
        for _ in 0..<200 where seen.contains(where: { $0.image != nil && $0.image !== edit.livePart?.image }) { try await Task.sleep(for: .milliseconds(10)); try autoreleasepool { _ = try shot(open.canvas) } }
        // This test still holds the panel, and that maybe its last one.
        #expect(!seen.contains { $0.image != nil && $0.image !== edit.livePart?.image })
    }
}
