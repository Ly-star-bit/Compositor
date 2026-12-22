import AppKit
import Testing
@testable import Compositor

/// Camera Raw's Apply as Layer: what OK makes of a layer, as a Camera Raw layer above it instead.
@MainActor struct CameraRawAsLayerTests {
    typealias Made = CameraRawLayerRenderingTests

    /// What each document is, how the photo in it lies, and how near the layer comes to the filter: (worst, mean) levels.
    private struct Case {
        let name: String
        var depth = Made.Depth.eight
        var isClipped = true
        var limit: (worst: Int, mean: Double) = (2, 0.3)
        var raw = Made.grades[4].raw
        let build: (EditorSession) throws -> Void
    }

    private static func place(_ session: EditorSession, _ width: Int, _ height: Int, soft: Bool = false, _ change: (inout ImageLayer) throws -> Void) throws {
        session.insert(Made.imported(try Made.picture(width, height, soft: soft), "Photo"))
        try Made.change(session, nil, change)
    }

    private static var cases: [Case] {
        var all = CameraRawSettings()
        all.exposure = 0.4; all.contrast = 30; all.shadows = 40; all.clarity = 30; all.vignetteAmount = -40; all.temperature = 20
        all.detail.sharpenAmount = 60; all.grainAmount = 25; all.glow = 20
        // Grain lies along the canvas, not along the layer, and Vignette frames the upright box around it.
        var smooth = all
        smooth.grainAmount = 0
        var level = smooth
        level.vignetteAmount = 0
        var result = Made.Depth.allCases.map { Case(name: "the whole canvas, \($0.rawValue)", depth: $0, isClipped: false, limit: $0 == .eight ? (0, 0) : (2, 0.3), raw: all) { _ in } }
        result += [
            Case(name: "part of the canvas, soft edges", raw: all) { try place($0, 260, 200, soft: true) { $0.transform.origin = CGPoint(x: 100, y: 40) } },
            Case(name: "past the canvas's edges", raw: all) { try place($0, 300, 260) { $0.transform.origin = CGPoint(x: -120, y: 110) } },
            // Graded at the document's depth, where the filter has the layer's 8 bits.
            Case(name: "part of the canvas, HDR document", depth: .hdr, limit: (6, 0.3), raw: all) { try place($0, 260, 200, soft: true) { $0.transform.origin = CGPoint(x: 100, y: 40) } },
            Case(name: "see-through and multiplied", raw: all) { try place($0, 260, 200) { $0.opacity = 0.6; $0.blendMode = .multiply; $0.transform.origin = CGPoint(x: 40, y: 40) } },
            Case(name: "masked", raw: all) { try place($0, Made.width, Made.height) { $0.mask = try Made.mask(Made.width, Made.height) } },
            Case(name: "in a folder with a mask", raw: all) { session in
                try place(session, Made.width, Made.height) { _ in }
                let photo = try #require(session.activeLayerID)
                session.groupSelectedLayers()
                try Made.change(session, #require(session.document?.layers.first { $0.isGroup }?.id)) { $0.mask = try Made.mask(Made.width, Made.height) }
                session.selectLayer(photo)
            },
            Case(name: "turned by 20°, no vignette", limit: (60, 1), raw: level) { try place($0, 260, 200) { $0.transform.origin = CGPoint(x: 80, y: 50); $0.transform.rotation = 20 } },
            Case(name: "turned by 90°", limit: (2, 0.5), raw: smooth) { try place($0, 260, 200) { $0.transform.origin = CGPoint(x: 80, y: 50); $0.transform.rotation = 90 } },
            Case(name: "mirrored", limit: (2, 0.5), raw: smooth) { try place($0, 260, 200) { $0.transform.origin = CGPoint(x: 80, y: 50); $0.transform.flipX = true } },
            Case(name: "with a layer clipped to it", raw: all) { session in
                try place(session, Made.width, Made.height) { _ in }
                let photo = try #require(session.activeLayerID)
                try place(session, 90, 90) { $0.opacity = 0.7; $0.transform.origin = CGPoint(x: 200, y: 100); $0.maskSourceID = photo }
                session.selectLayer(photo)
            },
            Case(name: "with others above", isClipped: false, raw: all) { session in
                let photo = try #require(session.activeLayerID)
                try place(session, 90, 90) { $0.blendMode = .screen; $0.transform.origin = CGPoint(x: 200, y: 100) }
                session.selectLayer(photo)
            },
            // One resampled and then graded, the other graded and then resampled.
            Case(name: "shown at half its size", limit: (60, 1), raw: all) { try place($0, 500, 400) { $0.transform.size = CGSize(width: 250, height: 200) } },
        ]
        return result
    }

    @Test func itLooksAsTheFilterDoes() async throws {
        for test in Self.cases {
            for selects in [false, true] {
                func open() async throws -> EditorSession {
                    let session = try Made.session(test.depth)
                    try test.build(session)
                    if selects { session.setSelection(DocumentSelection(path: CGPath(ellipseIn: CGRect(x: 60, y: 50, width: 220, height: 170), transform: nil), feather: 6), name: "Select") }
                    session.beginFilter(.cameraRaw)
                    let edit = try #require(session.filterEdit, "\(test.name)")
                    edit.seed = 9
                    var settings = edit.settings
                    settings.cameraRaw = test.raw
                    session.updateFilter(settings, preview: true)
                    for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
                    return session
                }
                let filtered = try await open()
                await filtered.commitFilter()
                let layered = try await open(), before = try #require(layered.document), selection = layered.selection
                let photo = try #require(layered.activeLayer)
                #expect(layered.applyAsLayerProblem == nil)
                layered.applyCameraRawAsLayer()
                #expect(layered.filterEdit == nil && !layered.isProjectBusy && layered.canEditLayers)
                let layer = try #require(layered.activeLayer), layers = try #require(layered.document).layers
                #expect(layer.adjustment?.kind == .cameraRaw && layer.adjustment?.isValid == true && layer.parentID == photo.parentID)
                #expect(layers.firstIndex(of: layer) == layers.firstIndex(of: photo).map { $0 + 1 } && layers.count == before.layers.count + 1, "right above, and the photo as it was")
                #expect((layer.maskSourceID == photo.id) == test.isClipped, "\(test.name)")
                #expect((layer.mask != nil) == selects && layered.selection == nil)
                let apart = try Made.apart(try Made.composite(layered, test.depth), try Made.composite(filtered, test.depth))
                print("as layer against as filter, \(test.name)\(selects ? ", selected" : ""): \(apart)")
                // Through a selection the filter blends on the layer, the mask over it.
                #expect(apart.worst <= test.limit.worst + (selects ? 2 : 0) && apart.mean <= test.limit.mean + (selects ? 0.2 : 0), "\(test.name), \(selects): \(apart)")
                let after = try #require(layered.document)
                layered.undo()
                #expect(layered.document?.layers == before.layers && layered.selection == selection, "one step")
                layered.redo()
                #expect(layered.document?.layers == after.layers)
            }
        }
    }

    /// Off, and why: Geometry in use, a layer clipped to another. An eye closed on Geometry leaves it out, as OK does.
    @Test func itSaysWhyItCant() throws {
        let session = try Made.session()
        #expect(session.applyAsLayerProblem != nil, "no panel")
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        #expect(session.applyAsLayerProblem == nil)
        var settings = edit.settings
        settings.cameraRaw.geometry.rotate = 5; settings.cameraRaw.exposure = 1
        session.updateFilter(settings, preview: true)
        #expect(session.applyAsLayerProblem?.isEmpty == false)
        let count = session.document?.layers.count
        session.applyCameraRawAsLayer()
        #expect(session.filterEdit === edit && session.document?.layers.count == count)
        edit.showsCameraRawGeometry = false
        #expect(session.applyAsLayerProblem == nil)
        session.applyCameraRawAsLayer()
        #expect(session.activeLayer?.adjustment?.cameraRaw.exposure == 1 && session.activeLayer?.adjustment?.cameraRaw.adjustsGeometry == false)

        let other = try Made.session(), base = try #require(other.activeLayerID)
        try Self.place(other, 100, 100) { $0.maskSourceID = base }
        other.beginFilter(.cameraRaw)
        #expect(other.filterEdit != nil && other.applyAsLayerProblem?.isEmpty == false)

        // Where a layer would look unlike the filter.
        let changes: [(EditorSession) throws -> Void] = [
            { try Self.place($0, 200, 150) { $0.effects = LayerEffects(shadow: ShadowEffect()) } },
            { try Self.place($0, 200, 150) { $0.transform.rotation = 20 } },
            { session in
                let photo = try #require(session.activeLayerID)
                session.groupSelectedLayers()
                try Made.change(session, #require(session.document?.layers.first { $0.isGroup }?.id)) { $0.opacity = 0.5 }
                session.selectLayer(photo)
            },
        ]
        var problems: Set<String> = []
        for change in changes {
            let session = try Made.session()
            try change(session)
            session.beginFilter(.cameraRaw)
            var settings = try #require(session.filterEdit).settings
            settings.cameraRaw.vignetteAmount = -40
            session.updateFilter(settings, preview: true)
            let problem = try #require(session.applyAsLayerProblem)
            #expect(!problem.isEmpty)
            problems.insert(problem)
        }
        #expect(problems.count == changes.count)
    }

    /// Off a photo in the open filter, the canvas shows no other picture between the panel's and the layer's.
    @Test func thePanelsPictureStaysUp() async throws {
        let session = try Made.session()
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: Made.width, height: Made.height)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.zoom(to: 1)
        // Not the Move tool, whose box would go with the layer.
        session.selectTool(.brush)
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        settings.cameraRaw = Made.grades[4].raw
        session.updateFilter(settings, preview: true)
        for _ in 0..<500 where edit.previewTask != nil || edit.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
        let renderer = try #require(GPUCanvasRenderer.shared), area = CGRect(origin: .zero, size: canvas.bounds.size)
        func shot() throws -> CGImage {
            let frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
            return try #require(renderer.context.createCGImage(frame, from: area.insetBy(dx: 2, dy: 2), format: .RGBA8, colorSpace: renderer.space))
        }
        let panel = try shot()
        session.applyCameraRawAsLayer()
        session.selectLayer(nil)
        #expect(try Made.apart(shot(), panel).worst <= 1)
        for _ in 0..<300 where !canvas.adjustmentsSettled { _ = try shot(); try await Task.sleep(for: .milliseconds(20)) }
        #expect(canvas.adjustmentsSettled && session.cameraRawPictures.made == 1)
        let settled = try Made.apart(shot(), panel)
        #expect(settled.worst <= 1, "\(settled)")
    }
}
