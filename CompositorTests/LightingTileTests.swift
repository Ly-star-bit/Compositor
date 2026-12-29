import CoreGraphics
import CoreImage
import Foundation
import Metal
import Testing
@testable import Compositor

/// Lighting Effects on the GPU canvas at a zoom where the document is drawn larger than its own pixels: Core Image
/// tiles the frame within one command buffer, and the lighting kernel must still light every tile.
@MainActor struct LightingTileTests {
    private func deepImage(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try DeepLayer.context(width: width, height: height)
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.85, 0.15, 0.15), (0.15, 0.75, 0.2), (0.15, 0.25, 0.85), (0.9, 0.8, 0.1)]
        for row in 0..<2 {
            for col in 0..<2 {
                let color = colors[row * 2 + col]
                context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
                context.fill(CGRect(x: col * width / 2, y: row * height / 2, width: width / 2, height: height / 2))
            }
        }
        return try #require(context.makeImage())
    }

    private func cutOut(_ width: Int = 200, _ height: Int = 150) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        let side = CGFloat(min(width, height)) * 0.8
        context.fillEllipse(in: CGRect(x: (CGFloat(width) - side) / 2, y: (CGFloat(height) - side) / 2, width: side, height: side))
        return try #require(context.makeImage())
    }

    private func pixels(_ image: CIImage, bounds: CGRect, commandBuffer: Bool, renderer: GPUCanvasRenderer) throws -> [UInt8] {
        let width = Int(bounds.width), height = Int(bounds.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let upright = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height))
        if commandBuffer {
            let command = try #require(renderer.queue.makeCommandBuffer())
            renderer.context.render(upright, to: texture, commandBuffer: command, bounds: CGRect(origin: .zero, size: bounds.size), colorSpace: renderer.space)
            command.commit()
            command.waitUntilCompleted()
        } else {
            renderer.context.render(upright, to: texture, commandBuffer: nil, bounds: CGRect(origin: .zero, size: bounds.size), colorSpace: renderer.space)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            texture.getBytes(buffer.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        return bytes
    }

    @Test func everyTileIsLitWhenTheDocumentIsDrawnEnlarged() throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let document = CGSize(width: 1400, height: 900), scale: CGFloat = 2
        let full = CGRect(x: 0, y: 0, width: 2800, height: 1800)
        let mapping = CGAffineTransform(scaleX: scale, y: scale)
        let renderer = try #require(GPUCanvasRenderer.shared)
        var adjustment = LayerAdjustment(kind: .lighting)
        adjustment.lighting = LightingLayerSettings(canvas: document)
        adjustment.lighting.relight.position = CGPoint(x: 300, y: 250)
        adjustment.lighting.relight.subjectOnly = false
        adjustment.lighting.relight.catchLights = 0
        adjustment.lighting.analysis = try LightingAnalysis.reading(try cutOut(), settings: adjustment.lighting.relight)
        let placement = GPUPlacement(mapping: mapping, scale: scale, renderer: renderer, shows: full)
        let placed = try #require(placement.place(try deepImage(1400, 900), transform: LayerTransform(origin: .zero, size: document)))
        let lit = try #require(GPUAdjustment.apply(adjustment, to: placed, scale: scale, mapping: mapping, document: document))
        let staged = try #require(renderer.keep(lit, showing: full))
        let frame = try pixels(staged, bounds: full, commandBuffer: true, renderer: renderer)
        let reference = try pixels(lit, bounds: full, commandBuffer: false, renderer: renderer)
        let difference = zip(frame, reference).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(difference <= 2, "a tile of the frame differed from the picture rendered on its own by \(difference)")
    }
}
