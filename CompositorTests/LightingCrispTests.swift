import AppKit
import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Compositor

/// Lighting Effects on the GPU canvas in the crisp zoom (200% and above): the result is kept for what's on screen, so
/// panning must not show an older visible part with transparent checkerboard around it.
@MainActor struct LightingCrispTests {
    private func filled(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func cutOut() throws -> CGImage {
        let context = try BrushRaster.context(width: 200, height: 150, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fillEllipse(in: CGRect(x: 20, y: 15, width: 160, height: 120))
        return try #require(context.makeImage())
    }

    /// How much of the frame shows the red picture rather than the checkerboard.
    private func redShare(_ canvas: CanvasView, frameSize: CGSize, renderer: GPUCanvasRenderer) throws -> Double {
        let frame = try #require(canvas.gpuFrame(size: frameSize))
        let made = try #require(renderer.context.createCGImage(frame, from: CGRect(origin: .zero, size: frameSize), format: .RGBA8, colorSpace: renderer.space))
        let width = Int(frameSize.width), height = Int(frameSize.height)
        let read = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(made, in: CGRect(origin: .zero, size: frameSize), mask: false, context: read)
        let bytes = try #require(read.data).assumingMemoryBound(to: UInt8.self)
        var red = 0, total = 0
        for y in stride(from: 0, to: height, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                let i = y * read.bytesPerRow + x * 4
                total += 1
                if Int(bytes[i]) > Int(bytes[i + 1]) + 40 { red += 1 }
            }
        }
        return Double(red) / Double(total)
    }

    @Test func panningKeepsEveryVisiblePartLit() throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let size = CGSize(width: 400, height: 300)
        let session = EditorSession()
        session.createDocument(width: Int(size.width), height: Int(size.height))
        let image = try filled(400, 300)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        session.addAdjustment(.lighting, opensEditor: false)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment)
        adjustment.lighting = LightingLayerSettings(canvas: size)
        adjustment.lighting.relight.position = CGPoint(x: 150, y: 100)
        adjustment.lighting.relight.subjectOnly = false
        adjustment.lighting.relight.catchLights = 0
        adjustment.lighting.analysis = try LightingAnalysis.reading(try cutOut(), settings: adjustment.lighting.relight)
        session.updateAdjustment(id, value: adjustment)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        defer { _ = window }
        session.viewport.resize(to: canvas.bounds.size, backingScale: 2, documentSize: size)
        session.zoom(to: 4)
        canvas.synchronizeDisplay()
        let frameSize = CGSize(width: size.width * 2, height: size.height * 2)
        let renderer = try #require(GPUCanvasRenderer.shared)
        #expect(try redShare(canvas, frameSize: frameSize, renderer: renderer) > 0.98)

        session.viewport.translate(by: CGSize(width: -37, height: -53))
        canvas.synchronizeDisplay()
        #expect(try redShare(canvas, frameSize: frameSize, renderer: renderer) > 0.98)
    }
}
