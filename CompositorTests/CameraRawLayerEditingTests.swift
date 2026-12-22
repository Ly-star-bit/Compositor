import AppKit
import Testing
@testable import Compositor

/// The Camera Raw panel open on a Camera Raw layer.
@MainActor struct CameraRawLayerEditingTests {
    typealias Made = CameraRawLayerRenderingTests

    private func open(_ session: EditorSession, _ id: UUID) async throws -> FilterEdit {
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        try await settle(edit)
        return edit
    }
    private func settle(_ edit: FilterEdit) async throws {
        for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(edit.previewTask == nil && edit.previewError == nil)
    }
    private func change(_ session: EditorSession, _ change: (inout CameraRawSettings) -> Void) throws {
        var settings = try #require(session.filterEdit).settings
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: true)
    }
    private func layer(_ session: EditorSession, _ id: UUID) throws -> CameraRawSettings {
        try #require(session.document?.layers.first { $0.id == id }?.adjustment).cameraRaw
    }

    /// It opens on the layer's settings and the picture under it; what it previews is what the layer exports; OK is one
    /// step to undo, and Cancel leaves the layer as it was.
    @Test(arguments: Made.Depth.allCases, [false, true]) func itWorksOnWhatIsUnderneath(_ depth: Made.Depth, clipped: Bool) async throws {
        let session = try Made.session(depth)
        if clipped {
            session.insert(Made.imported(try Made.picture(200, 160, soft: true), "Base"))
            try Made.change(session) { $0.transform.origin = CGPoint(x: -30, y: 80) }
        }
        let id = try Made.addRaw(Made.grades[2].raw, to: session, seed: 77)
        if clipped { session.toggleClippingMask(id) }
        // Above it: not part of what it works on.
        session.selectLayer(id)
        session.insert(Made.imported(try Made.picture(60, 60), "Above"))
        let before = try #require(session.document).layers, undone = session.canUndo
        let edit = try await open(session, id)
        #expect(session.editsCameraRawLayer && edit.settings.cameraRaw == Made.grades[2].raw && edit.seed == 77)
        #expect(edit.transform.origin == (clipped ? CGPoint(x: -30, y: 80) : .zero))
        #expect(edit.original.image.width == (clipped ? 200 : Made.width) && edit.original.isHDR == (depth == .hdr && !clipped) && (edit.original.deep != nil) == (depth != .eight))
        #expect((edit.cameraRawScope?.peak ?? 0) > 0)

        try change(session) { $0.exposure = 0.7; $0.vignetteAmount = -40; $0.grainAmount = 20 }
        try await settle(edit)
        let wanted = edit.settings.cameraRaw
        #expect(try layer(session, id) == wanted)
        // The panel's preview is the filter's, at 8 bits a channel in a 16-bit document as there; the canvas goes on to the
        // picture at the document's depth once the sliders rest.
        if !clipped {
            var alone = try #require(session.document)
            alone.layers.removeLast()
            let other = EditorSession()
            other.document = alone
            let apart = try Made.apart(try #require(edit.preparedPreview), try Made.composite(other, depth))
            print("panel's preview against the export, \(depth.rawValue): \(apart)")
            #expect(depth == .eight ? apart.worst == 0 : apart.mean < 0.5)
        }
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.adjustmentEditingID == nil && session.adjustmentOriginal == nil && !session.isProjectBusy)
        #expect(try layer(session, id) == wanted)
        session.undo()
        #expect(session.document?.layers == before && session.canUndo == undone)
        session.redo()
        #expect(try layer(session, id) == wanted)
        session.undo()

        _ = try await open(session, id)
        try change(session) { $0.exposure = -2 }
        #expect(try layer(session, id).exposure == -2)
        session.cancelFilter()
        #expect(session.document?.layers == before && session.canUndo == undone && session.filterEdit == nil)
        // Opened and closed with OK, nothing to undo either.
        _ = try await open(session, id)
        await session.commitFilter()
        #expect(session.document?.layers == before && session.canUndo == undone)
    }

    /// The panel's eyes, undo, readout, clipping display and the tools used on the picture.
    @Test func thePanelsToolsWorkOnALayer() async throws {
        let session = try Made.session()
        var raw = CameraRawSettings()
        raw.exposure = 1.5; raw.saturation = 40
        let id = try Made.addRaw(raw, to: session)
        let edit = try await open(session, id)
        // An eye closed leaves its section out of the layer, as out of the filter; open again, it is back.
        edit.showsCameraRawLight = false
        session.updateFilter(edit.settings, preview: true)
        #expect(try layer(session, id).exposure == 0 && layer(session, id).saturation == 40)
        edit.showsCameraRawLight = true
        session.updateFilter(edit.settings, preview: true)
        #expect(try layer(session, id) == raw)
        try change(session) { $0.contrast = 25 }
        session.undoFilterChange()
        #expect(try layer(session, id) == raw)
        session.redoFilterChange()
        #expect(try layer(session, id).contrast == 25)
        try await settle(edit)

        // The readout is of the graded picture.
        let shown = try BrushRaster.copy(try Made.composite(session, .eight))
        session.updateCameraRawReadout(at: CGPoint(x: 100.5, y: 40.5))
        let pixel = shown.data!.assumingMemoryBound(to: UInt8.self) + 40 * shown.bytesPerRow + 100 * 4
        #expect(edit.cameraRawReadout.map { [$0.red, $0.green, $0.blue] } == [Int(pixel[0]), Int(pixel[1]), Int(pixel[2])])

        // What's clipped is painted on the preview, never on the layer.
        edit.showsHighlightClipping = true
        session.updateFilter(edit.settings, preview: true)
        try await settle(edit)
        #expect(!edit.preparedIsGrade)
        #expect(try Made.apart(try #require(edit.preparedPreview), try Made.composite(session, .eight)).worst > 50)
        edit.showsHighlightClipping = false
        session.updateFilter(edit.settings, preview: true)
        try await settle(edit)

        // White balance off a pixel of what's underneath, and Auto.
        edit.samplesWhiteBalance = true
        session.sampleCameraRawWhiteBalance(at: CGPoint(x: 100, y: 40))
        #expect(try layer(session, id).temperature != 0 && layer(session, id) == edit.settings.cameraRaw)
        await session.applyCameraRawAutoWhiteBalance()
        #expect(try layer(session, id).whiteBalance == .auto)
        // Dragging on the picture for the curve and the mixer.
        edit.targetsCameraRawCurve = true
        session.beginCameraRawDrag(at: CGPoint(x: 100, y: 100))
        session.dragCameraRaw(to: CGPoint(x: 100, y: 40))
        #expect(try layer(session, id).curve != raw.curve)
        edit.samplesPointColor = true
        session.sampleCameraRawPointColor(at: CGPoint(x: 200, y: 100))
        edit.settings.cameraRaw.mixer.points[0].visualize = true
        session.updateFilter(edit.settings, preview: true)
        #expect(try layer(session, id).mixer.points.count == 1 && !layer(session, id).mixer.points[0].visualize)
        // Geometry has nothing to move there.
        edit.settings.cameraRaw.geometry.rotate = 10
        session.updateFilter(edit.settings, preview: true)
        #expect(try !layer(session, id).adjustsGeometry)
        session.cancelFilter()
        #expect(try layer(session, id) == raw)
    }

    /// Hidden, it still opens on what's underneath.
    @Test func aHiddenLayerOpensToo() async throws {
        let session = try Made.session(), id = try Made.addRaw(Made.grades[0].raw, to: session)
        try Made.change(session) { $0.isVisible = false }
        let edit = try await open(session, id)
        #expect(try Made.apart(edit.original.image, Made.picture()).worst == 0)
        session.cancelFilter()
    }

    /// Image Size takes the sliders that reach a number of pixels along; the ones that go by the picture stay.
    @Test func imageSizeScalesWhatReachesInPixels() async throws {
        let session = try Made.session()
        var raw = CameraRawSettings()
        raw.detail.sharpenAmount = 80; raw.detail.sharpenRadius = 20; raw.grainAmount = 40; raw.grainSize = 20; raw.clarity = 30; raw.vignetteAmount = -30
        let id = try Made.addRaw(raw, to: session)
        session.applyImageSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()),
            to: ImageSizeOptions(width: Made.width * 2, height: Made.height * 2, resolution: 72)))
        let after = try layer(session, id)
        // Radius: 0.5 to 3 pixels, 1 at 20. Size: 0.5 to 20, 4.4 at 20.
        #expect(abs(after.detail.sharpenRadius - 60) < 1e-6 && abs(after.grainSize - (8.8 - 0.5) / 19.5 * 100) < 1e-6, "\(after.detail.sharpenRadius), \(after.grainSize)")
        #expect(after.clarity == 30 && after.vignetteAmount == -30)
        #expect(session.document?.layers.first { $0.id == id }?.adjustment?.isValid == true)
        session.undo()
        #expect(try layer(session, id) == raw)
    }

    /// The Eyedropper reads the color the canvas shows, not only what the settings make of that color alone.
    @Test func theEyedropperReadsWhatShows() async throws {
        let session = try Made.session()
        try Made.addRaw(Made.grades[4].raw, to: session)
        session.selectLayer(nil)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: Made.width, height: Made.height)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        for _ in 0..<300 {
            _ = canvas.gpuFrame(size: canvas.bounds.size)
            if canvas.adjustmentsSettled { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let shown = try BrushRaster.copy(try Made.composite(session, .eight))
        for (x, y) in [(3, 4), (200, 150), (410, 290)] {
            let pixel = shown.data!.assumingMemoryBound(to: UInt8.self) + y * shown.bytesPerRow + x * 4
            let color = try #require(session.sampleCompositeColor(at: CGPoint(x: x, y: y)))
            let read = [color.red, color.green, color.blue].map { Int(($0 * 255).rounded()) }
            #expect(read == [Int(pixel[0]), Int(pixel[1]), Int(pixel[2])], "at \(x), \(y)")
        }
    }
}
