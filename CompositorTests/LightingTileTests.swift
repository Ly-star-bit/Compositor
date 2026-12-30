import AppKit
import CoreGraphics
import CoreImage
import Foundation
import Metal
import QuartzCore
import Testing
@testable import Compositor

/// Lighting Effects in a frame large enough for Core Image to work it in tiles: every tile shows its own part, lit.
@MainActor struct LightingTileTests {
    /// Red and green over blue and yellow.
    private static let colors: [[Int]] = [[217, 38, 38], [38, 191, 51], [38, 64, 217], [230, 204, 26]]

    private func quarters(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        for (index, color) in Self.colors.enumerated() {
            context.setFillColor(CGColor(srgbRed: CGFloat(color[0]) / 255, green: CGFloat(color[1]) / 255, blue: CGFloat(color[2]) / 255, alpha: 1))
            context.fill(CGRect(x: index % 2 * width / 2, y: index / 2 * height / 2, width: width / 2, height: height / 2))
        }
        return try #require(context.makeImage())
    }

    /// The frame a canvas `view` points across draws of a lit `document` at 190%.
    private func frame(document size: CGSize, view: CGSize, clipped: Bool) throws -> (image: CIImage, size: CGSize) {
        let session = EditorSession()
        session.createDocument(width: Int(size.width), height: Int(size.height))
        let picture = try quarters(Int(size.width), Int(size.height))
        session.insert(ImportedImage(image: picture, thumbnail: picture, name: "Picture"))
        let base = try #require(session.activeLayerID)
        try session.addLighting(at: CGPoint(x: size.width * 0.25, y: size.height * 0.3))
        if clipped {
            let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
            session.document?.layers[index].maskSourceID = base
        }
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: view)
        session.viewport.resize(to: view, backingScale: 2, documentSize: size)
        session.zoom(to: 1.9)
        let pixels = CGSize(width: view.width * 2, height: view.height * 2)
        return (try #require(canvas.gpuFrame(size: pixels)), pixels)
    }

    /// How much of `texture` shows another quarter's color than its own: light changes how bright a color is, not which it is.
    private func misplaced(_ texture: MTLTexture, renderer: GPUCanvasRenderer) throws -> Double {
        let width = texture.width, height = texture.height
        let buffer = try #require(renderer.device.makeBuffer(length: width * height * 4, options: .storageModeShared))
        let command = try #require(renderer.queue.makeCommandBuffer()), blit = try #require(command.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: width * height * 4)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        let bytes = buffer.contents().assumingMemoryBound(to: UInt8.self)
        var wrong = 0, total = 0
        for y in stride(from: 8, to: height, by: 16) {
            for x in stride(from: 8, to: width, by: 16) {
                let at = (y * width + x) * 4, shown = [Int(bytes[at + 2]), Int(bytes[at + 1]), Int(bytes[at])]
                let color = Self.colors[(y < height / 2 ? 0 : 2) + (x < width / 2 ? 0 : 1)]
                // Its strong channels stand well above its weak ones.
                let strong = zip(shown, color).filter { $0.1 > 127 }.map(\.0).min()!, weak = zip(shown, color).filter { $0.1 <= 127 }.map(\.0).max()!
                total += 1
                if strong < weak + 40 { wrong += 1 }
            }
        }
        return Double(wrong) / Double(total)
    }

    /// Larger than an adjustment's result can be kept at, clipped to a layer (never kept), and on a 6K screen.
    @Test(arguments: [(CGSize(width: 4000, height: 3000), CGSize(width: 1400, height: 900), false),
                      (CGSize(width: 1600, height: 1000), CGSize(width: 1400, height: 900), true),
                      (CGSize(width: 3400, height: 1900), CGSize(width: 3008, height: 1692), false)])
    func everyTileShowsItsOwnPart(_ document: CGSize, _ view: CGSize, _ clipped: Bool) throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let renderer = try #require(GPUCanvasRenderer.shared)
        let frame = try frame(document: document, view: view, clipped: clipped)
        // The canvas's own surface, in no window.
        let layer = try #require(MetalCanvasView(frame: CGRect(origin: .zero, size: view)).makeBackingLayer() as? CAMetalLayer)
        layer.drawableSize = frame.size
        let drawable = try #require(layer.nextDrawable())
        renderer.draw(frame.image, into: drawable.texture)
        let share = try misplaced(drawable.texture, renderer: renderer)
        #expect(share < 0.01, "\(share) of the frame shows another part's colors")
    }
}

extension EditorSession {
    /// A lighting layer on top, its light at `position`, read from a subject in the middle rather than by the models.
    func addLighting(at position: CGPoint) throws {
        addAdjustment(.lighting, opensEditor: false)
        let id = try #require(activeLayerID), size = try #require(document?.size)
        var adjustment = try #require(activeLayer?.adjustment)
        adjustment.lighting = LightingLayerSettings(canvas: size)
        adjustment.lighting.relight.position = position
        adjustment.lighting.relight.subjectOnly = false
        adjustment.lighting.relight.catchLights = 0
        let context = try BrushRaster.context(width: 200, height: 150, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fillEllipse(in: CGRect(x: 20, y: 15, width: 160, height: 120))
        adjustment.lighting.analysis = try LightingAnalysis.reading(try #require(context.makeImage()), settings: adjustment.lighting.relight)
        updateAdjustment(id, value: adjustment)
    }
}
