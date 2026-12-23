import AppKit
import CoreImage
import Testing
@testable import Compositor

/// The picture kept for a Reduce Noise or Lens Effects layer (`CanvasView.makeExact`), composited and worked out off the
/// main thread: the canvas stays free meanwhile, and what it comes to show is what the document is by then.
@MainActor
struct ExactPictureTests {
    private static let width = 240, height = 160

    private func picture(_ red: Int, _ green: Int, _ blue: Int, width: Int = Self.width, height: Int = Self.height) throws -> CGContext {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * context.bytesPerRow + x * 4
            bytes[at] = UInt8((x * red + y * 3) % 256); bytes[at + 1] = UInt8((x + y * green) % 256); bytes[at + 2] = UInt8((x * y + blue) % 256)
            bytes[at + 3] = 255
        } }
        return context
    }

    /// A photo, a patch over it and a Lens Effects layer on top, on a canvas showing a document pixel to a frame's.
    private func canvas() throws -> (CanvasView, NSWindow) {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let photo = try #require(try picture(5, 2, 40).makeImage()), patch = try #require(try picture(9, 7, 90, width: 90, height: 70).makeImage())
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        session.insert(ImportedImage(image: patch, thumbnail: patch, name: "Patch"))
        session.addAdjustment(.lensEffects, opensEditor: false)
        session.selectLayer(nil)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.zoom(to: 1)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * context.height))
    }

    private func frame(_ canvas: CanvasView) throws -> [UInt8] {
        let renderer = try #require(GPUCanvasRenderer.shared), shot = try #require(canvas.gpuFrame(size: canvas.bounds.size))
        let upright = shot.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.bounds.height))
        return try bytes(try #require(renderer.context.createCGImage(upright, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space)))
    }

    private func settle(_ canvas: CanvasView) async throws {
        _ = canvas.gpuFrame(size: canvas.bounds.size)
        for _ in 0..<200 where !canvas.adjustmentsSettled { try await Task.sleep(for: .milliseconds(50)); _ = canvas.gpuFrame(size: canvas.bounds.size) }
        #expect(canvas.adjustmentsSettled)
        #expect((canvas.window as? CanvasWindow)?.isFollowed == true, "the canvas took another screen's scale")
    }

    /// What the canvas should show: the layers as `drawLiveComposite` draws them, the lens layer among them.
    private func expected(_ session: EditorSession) throws -> [UInt8] {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        session.drawLiveComposite(try #require(session.document), in: context)
        return try bytes(try #require(context.makeImage()))
    }

    private func worst(_ a: [UInt8], _ b: [UInt8]) -> Int {
        guard a.count == b.count else { return 999 }
        // The page's outermost pixels have the canvas's line over them.
        return a.indices.map { index in
            let x = index / 4 % Self.width, y = index / 4 / Self.width
            return x < 2 || y < 2 || x >= Self.width - 2 || y >= Self.height - 2 ? 0 : abs(Int(a[index]) - Int(b[index]))
        }.max() ?? 0
    }

    /// While a layer's pixels can't be read the picture can't be made, and the main thread goes on without it.
    @Test func theMainThreadIsFreeMeanwhile() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        for _ in 0..<5 { if try await goesOnMeanwhile(renderer) { return } }
        Issue.record("the canvases of other tests took the photo's texture each time")
    }

    /// False when the photo's texture went meanwhile: the renderer is every canvas's, and lets go of one after 90 frames
    /// without it. The next frame would wait for the pixels itself, and all that runs beside this on the main thread with it.
    private func goesOnMeanwhile(_ renderer: GPUCanvasRenderer) async throws -> Bool {
        let (canvas, window) = try canvas()
        defer { _ = window }
        try await settle(canvas)
        let held = try HeldImage(try picture(3, 5, 10))
        defer { held.letGo() }
        canvas.session.document?.layers[0].asset = ImportedImage(image: held.image, thumbnail: held.image, name: "Photo")
        // The frame reads the pixels, and keeps them; from then on only the exact picture does.
        held.letGo()
        _ = try frame(canvas)
        held.holdAgain()
        /// Waits with the texture in use; false when it's gone.
        func wait(_ time: Duration, until ready: () -> Bool = { false }) async throws -> Bool {
            let end = ContinuousClock.now + time
            while ContinuousClock.now < end, !ready() {
                try await Task.sleep(for: .milliseconds(5))
                guard renderer.holds(held.image, level: 0) else { return false }
                _ = renderer.image(held.image)
            }
            return true
        }
        func draw() {
            // Let go by itself in the end, for a main thread that does wait to come back and say so.
            let release = Task.detached { try await Task.sleep(for: .seconds(10)); held.letGo() }, start = ContinuousClock.now
            _ = canvas.gpuFrame(size: canvas.bounds.size)
            release.cancel()
            #expect(ContinuousClock.now - start < .seconds(9), "the main thread waited for the picture")
        }
        guard try await wait(.seconds(60), until: { held.isAwaited }) else { return false }
        #expect(held.isAwaited, "it is being made")
        draw()
        #expect(!canvas.adjustmentsSettled, "still being made")
        // Changed and changed back while it is made: what is shown in the end is what the document is then.
        canvas.session.document?.layers[1].opacity = 0.4
        draw()
        guard try await wait(.milliseconds(300)) else { return false }
        canvas.session.document?.layers[1].opacity = 0.7
        draw()
        guard try await wait(.milliseconds(300)) else { return false }
        held.letGo()
        try await settle(canvas)
        #expect(worst(try frame(canvas), try expected(canvas.session)) <= 1)
        return true
    }

    /// Whatever is only being shown is in it: a blend mode tried, layers held back, a move not yet committed.
    @Test func itHoldsWhatTheCanvasShows() async throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let (canvas, window) = try canvas()
        defer { _ = window }
        let session = canvas.session, patch = try #require(session.document?.layers[1].id)
        try await settle(canvas)
        let plain = try frame(canvas)
        #expect(worst(plain, try expected(session)) <= 1)

        session.selectLayer(patch)
        session.previewBlendMode(.difference, for: patch)
        try await settle(canvas)
        let blended = try frame(canvas)
        #expect(worst(blended, try expected(session)) <= 1 && worst(blended, plain) > 20)
        session.previewBlendMode(nil, for: patch)

        session.document?.compareHidden = [patch]
        try await settle(canvas)
        let compared = try frame(canvas)
        #expect(worst(compared, try expected(session)) <= 1 && worst(compared, plain) > 20)
        session.document?.compareHidden = []

        session.beginTransform()
        var draft = try #require(session.transformEdit?.draft)
        draft.origin.x += 40
        session.previewTransform(draft)
        try await settle(canvas)
        let moved = try frame(canvas)
        #expect(worst(moved, try expected(session)) <= 1 && worst(moved, plain) > 20)
    }
}
