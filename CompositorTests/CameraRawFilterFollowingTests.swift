import AppKit
import Testing
@testable import Compositor

/// The Camera Raw filter's preview on the canvas, following a slider before the next preview is made.
@MainActor struct CameraRawFilterFollowingTests {
    @Test func zoomedInTheCanvasFollowsASliderBeforeItsPreviewIsMade() async throws {
        // Large enough that a preview takes a while to make, so it's worth following.
        let context = try BrushRaster.context(width: 2000, height: 1400, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.35, green: 0.3, blue: 0.25, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1400))
        let session = try CameraRawLayerRenderingTests.session(.eight, try #require(context.makeImage()))
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        let window = CanvasWindow(canvas)
        defer { _ = window }
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: try #require(session.document).size)
        session.zoom(to: 1)
        canvas.synchronizeDisplay()
        let renderer = try #require(GPUCanvasRenderer.shared)
        func middle() throws -> [UInt8] {
            let frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
            var bytes = [UInt8](repeating: 0, count: 4)
            renderer.context.render(frame, toBitmap: &bytes, rowBytes: 4, bounds: CGRect(x: 200, y: 150, width: 1, height: 1),
                                    format: .RGBA8, colorSpace: renderer.space)
            return bytes
        }
        _ = try middle()
        session.beginFilter(.cameraRaw)
        for _ in 0..<500 where session.filterEdit == nil { try await Task.sleep(for: .milliseconds(10)) }
        let edit = try #require(session.filterEdit)
        func settle() async throws {
            for _ in 0..<1000 where edit.previewTask != nil || edit.pending != nil || edit.preparedPreview == nil {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        func set(_ exposure: Double) {
            var settings = edit.settings
            settings.cameraRaw.exposure = exposure
            session.updateFilter(settings, preview: true)
        }
        try await settle()
        // The second preview brings the table to follow from: the first one measures how bright the picture is.
        set(0.2)
        try await settle()
        let before = try middle()
        // Stands for a preview that's still being made.
        let busy = Task<Void, Never> { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) } }
        edit.previewTask = busy
        set(1.2)
        var followed = before
        for _ in 0..<500 where followed == before {
            try await Task.sleep(for: .milliseconds(10))
            followed = try middle()
        }
        #expect(followed != before)
        busy.cancel()
        edit.previewTask = nil
        set(1.2)
        try await settle()
        let made = try middle()
        #expect(made != before)
        for channel in 0..<3 { #expect(abs(Int(followed[channel]) - Int(made[channel])) <= 3) }
        session.cancelFilter()
    }
}
