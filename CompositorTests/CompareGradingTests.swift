import AppKit
import Testing
@testable import Compositor

/// The backslash and Hold to Compare show the picture without its grades as well as its retouch.
@MainActor struct CompareGradingTests {
    typealias Made = CameraRawLayerRenderingTests

    /// A photo, a grade over it, a logo over that, and more grades over all.
    private func graded() throws -> (session: EditorSession, photo: UUID, logo: UUID) {
        let session = try Made.session(.eight)
        let photo = try #require(session.document?.layers.first?.id)
        session.addAdjustment(.curves, opensEditor: false)
        try Made.change(session) { $0.adjustment?.curves.channels[0] = [CurvePoint(x: 0, y: 60), CurvePoint(x: 128, y: 190), CurvePoint(x: 255, y: 255)] }
        session.insert(Made.imported(try Made.picture(90, 60, soft: true), "Logo"))
        let logo = try #require(session.activeLayerID)
        try Made.change(session) { $0.transform.origin = CGPoint(x: 40, y: 30) }
        try Made.addRaw(Made.grades[0].raw, to: session)
        session.addAdjustment(.invert, opensEditor: false)
        return (session, photo, logo)
    }

    @Test(arguments: AdjustmentKind.allCases) func everyAdjustmentLayerIsLeftOut(kind: AdjustmentKind) throws {
        let session = try Made.session(.eight)
        let photo = try #require(session.document?.layers.first?.id)
        #expect(!session.canCompare)
        session.document?.layers.append({
            var layer = ImageLayer(name: kind.title, blankSize: CGSize(width: 400, height: 300))
            layer.adjustment = LayerAdjustment(kind: kind)
            return layer
        }())
        #expect(session.canCompare)
        session.beginCompare()
        #expect(session.isComparing && session.document?.renderLayers.map(\.id) == [photo])
        session.endCompare()
        #expect(session.document?.renderLayers.count == 2)
        // Switched off, there's nothing to compare.
        session.document?.layers[1].isVisible = false
        #expect(!session.canCompare)
    }

    @Test func picturesTextAndShapesStay() throws {
        let (session, photo, logo) = try graded()
        session.selectTool(.shape)
        session.beginShape(at: CGPoint(x: 10, y: 10))
        session.dragShape(to: CGPoint(x: 50, y: 50), square: false, fromCenter: false)
        session.finishShape()
        let shape = try #require(session.activeLayerID)
        session.beginText(at: CGPoint(x: 60, y: 200), newLayer: true)
        session.textDraft?.style.content = "Title"
        #expect(session.finishText())
        let text = try #require(session.activeLayerID)
        session.addBlankLayer()
        let painting = try #require(session.activeLayerID)
        let steps = session.history.undoCount
        session.beginCompare()
        #expect(session.document?.renderLayers.map(\.id) == [photo, logo, shape, text, painting])
        session.endCompare()
        #expect(session.history.undoCount == steps && session.document?.renderLayers.count == 8)
    }

    /// Asked for again while it is held, or with the panel of one of those layers open, it is the same, and leaves the edit alone.
    @Test(arguments: [AdjustmentKind.curves, .levels, .cameraRaw]) func heldTwiceOrWithAPanelOpen(kind: AdjustmentKind) async throws {
        let (session, photo, logo) = try graded()
        await session.stampVisible()
        session.addAdjustment(kind, opensEditor: false)
        let id = try #require(session.activeLayerID)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        #expect(session.openPanelTitle != nil)
        for _ in 0..<2 {
            session.beginCompare()
            #expect(session.document?.renderLayers.map(\.id) == [photo, logo])
        }
        session.endCompare()
        #expect(session.openPanelTitle != nil && !session.isComparing && session.document?.renderLayers.last?.id == id)
        session.finishAdjustmentEditing(commit: false)
        #expect(session.openPanelTitle == nil && session.document?.renderLayers.count == 7)
    }

    /// A stamp holds the grades under it baked in, so it goes with them; one all there is of the photo stays.
    @Test func aStampGoesOnlyWhileThePhotoIsUnderIt() async throws {
        let (session, photo, logo) = try graded()
        await session.stampVisible()
        let stamp = try #require(session.activeLayerID)
        session.addAdjustment(.levels, opensEditor: false)
        session.beginCompare()
        #expect(session.document?.renderLayers.map(\.id) == [photo, logo])
        session.endCompare()
        session.document?.layers.removeAll { $0.id == photo || $0.id == logo }
        session.beginCompare()
        #expect(session.document?.renderLayers.map(\.id) == [stamp])
        session.endCompare()
    }

    /// On the canvas: held, the picture is what it is with those layers gone.
    @Test(arguments: [1, 2]) func theCanvasShowsThePictureUngraded(scale: CGFloat) async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let (session, _, _) = try graded()
        session.selectLayer(nil)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 480, height: 360)
        let window = CanvasWindow(canvas, scale: scale)
        defer { _ = window }
        session.viewport.resize(to: canvas.bounds.size, backingScale: scale, documentSize: session.document?.size)
        func shot() async throws -> CGImage {
            let size = CGSize(width: canvas.bounds.width * scale, height: canvas.bounds.height * scale)
            canvas.synchronizeDisplay()
            var frame = try #require(canvas.gpuFrame(size: size))
            for _ in 0..<400 where !canvas.adjustmentsSettled {
                try await Task.sleep(for: .milliseconds(20))
                frame = try #require(canvas.gpuFrame(size: size))
            }
            #expect(canvas.adjustmentsSettled && window.isFollowed)
            return try #require(renderer.context.createCGImage(frame, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: renderer.space))
        }
        let graded = try await shot()
        session.beginCompare()
        let compared = try await shot()
        session.endCompare()
        #expect(try Made.apart(try await shot(), graded).worst <= 1, "let go, the grades are back")
        session.document?.layers.removeAll { $0.adjustment != nil }
        let plain = try await shot()
        #expect(try Made.apart(compared, plain).worst <= 1)
        #expect(try Made.apart(graded, plain).worst > 60)
    }
}
