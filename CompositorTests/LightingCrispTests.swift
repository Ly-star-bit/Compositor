import AppKit
import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Compositor

/// Lighting Effects in the crisp zoom (200% and above), alone and under another adjustment: panning must not show the
/// checkerboard where the picture is, nor a blur over it soften in at the edges of the screen.
@MainActor struct LightingCrispTests {
    /// The least any place of the frame shows of the red picture: how far its red stands above its green, 0…255.
    private func leastRed(_ canvas: CanvasView, size: CGSize) throws -> Int {
        let renderer = try #require(GPUCanvasRenderer.shared)
        let frame = try #require(canvas.gpuFrame(size: size))
        let made = try #require(renderer.context.createCGImage(frame, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: renderer.space))
        let read = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
        BrushRaster.draw(made, in: CGRect(origin: .zero, size: size), mask: false, context: read)
        let bytes = try #require(read.data).assumingMemoryBound(to: UInt8.self)
        var least = 255
        for y in 0..<read.height {
            for x in 0..<read.width {
                let at = y * read.bytesPerRow + x * 4
                least = min(least, Int(bytes[at]) - Int(bytes[at + 1]))
            }
        }
        return least
    }

    @Test(arguments: [nil, .exposure, .gaussianBlur] as [AdjustmentKind?])
    func panningKeepsEveryVisiblePartLit(under above: AdjustmentKind?) throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let size = CGSize(width: 400, height: 300)
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        try session.addLighting(at: CGPoint(x: 150, y: 100))
        if let above {
            session.addAdjustment(above, opensEditor: false)
            var adjustment = try #require(session.activeLayer?.adjustment)
            if above == .exposure { adjustment.exposure.exposure = 0.3 } else { adjustment.gaussianRadius = 12 }
            session.updateAdjustment(try #require(session.activeLayerID), value: adjustment)
        }
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: size)
        session.viewport.resize(to: size, backingScale: 2, documentSize: size)
        session.zoom(to: 4)
        let frame = CGSize(width: 800, height: 600)
        // Its own red, lit, is at least this far above its green; half of it over the checkerboard isn't.
        #expect(try leastRed(canvas, size: frame) > 90)
        session.viewport.translate(by: CGSize(width: -60, height: -50))
        #expect(try leastRed(canvas, size: frame) > 90)
    }
}
