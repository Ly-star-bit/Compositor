import AppKit
import Testing
@testable import Compositor

/// Liquify's brush on a liquify layer: the same push as on the photo itself, kept in the layer and never put into the
/// photo.
@MainActor struct LiquifyLayerBrushTests {
    private func photo(_ width: Int = 600, _ height: Int = 720, liquify: Bool) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let image = try FaceLiquifyTests.photo(width: width, height: height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        if liquify { session.addAdjustment(.liquify) }
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.diameter = CGFloat(width) / 3
        session.brushSettings.hardness = 0.3
        session.brushSettings.opacity = 1
        return session
    }

    private func stroke(_ session: EditorSession, _ mode: LiquifyMode = .push, from: CGPoint, to: CGPoint) {
        session.brushSettings.liquify = mode
        session.beginBrush(at: from)
        session.continueBrush(at: to)
        session.finishBrushImmediately()
    }

    private func export(_ session: EditorSession) async throws -> CGImage { try await LiquifyLayerTests.export(session) }

    private func brush(_ session: EditorSession) -> LiquifyField? { session.activeLayer?.adjustment?.liquifySettings?.brush }

    @Test func aStrokeMovesAsOnThePhotoAndLeavesThePhoto() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let direct = try photo(liquify: false), layered = try photo(liquify: true)
        let original = try #require(layered.document?.layers.first?.asset?.image)
        let plain = try await export(layered)
        for session in [direct, layered] {
            stroke(session, from: CGPoint(x: 250, y: 300), to: CGPoint(x: 330, y: 320))
            #expect(session.brushError == nil)
        }
        let once = try await export(layered)
        let moved = try LiquifyLayerTests.difference(try await export(direct), plain)
        var apart = try LiquifyLayerTests.difference(once, try await export(direct))
        #expect(moved.mean > 0.5 && apart.most <= 2 && apart.mean < 0.05, "most \(apart.most), mean \(apart.mean), moved \(moved.mean)")
        #expect(layered.document?.layers.first?.asset?.image === original)
        let first = try #require(brush(layered))

        // A second stroke goes on from the first.
        for session in [direct, layered] { stroke(session, from: CGPoint(x: 300, y: 340), to: CGPoint(x: 300, y: 260)) }
        apart = try LiquifyLayerTests.difference(try await export(layered), try await export(direct))
        #expect(apart.most <= 4 && apart.mean < 0.1, "most \(apart.most), mean \(apart.mean)")

        layered.undo()
        #expect(brush(layered) === first)
        #expect(try LiquifyLayerTests.difference(try await export(layered), once).most == 0)
        // After an undo the next stroke starts from what the layer holds now.
        direct.undo()
        for session in [direct, layered] { stroke(session, from: CGPoint(x: 200, y: 420), to: CGPoint(x: 260, y: 420)) }
        apart = try LiquifyLayerTests.difference(try await export(layered), try await export(direct))
        #expect(apart.most <= 4 && apart.mean < 0.1, "most \(apart.most), mean \(apart.mean)")

        #expect(layered.canRestoreLiquify)
        layered.restoreLiquify()
        #expect(brush(layered) == nil && !layered.canRestoreLiquify)
        #expect(try LiquifyLayerTests.difference(try await export(layered), plain).most == 0)
        layered.undo()
        #expect(brush(layered) != nil)
    }

    @Test func reconstructTakesTheBrushBack() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        let plain = try await export(session)
        stroke(session, from: CGPoint(x: 280, y: 300), to: CGPoint(x: 320, y: 300))
        let pushed = try LiquifyLayerTests.difference(try await export(session), plain).mean
        session.brushSettings.diameter = 500
        session.brushSettings.hardness = 0.9
        for _ in 0..<12 { stroke(session, .reconstruct, from: CGPoint(x: 260, y: 300), to: CGPoint(x: 340, y: 300)) }
        let left = try LiquifyLayerTests.difference(try await export(session), plain).mean
        #expect(pushed > 0.3 && left < pushed / 5, "pushed \(pushed), left \(left)")
    }

    /// The brush goes over the face warp the layer already holds, as it would over the filtered photo.
    @Test func theBrushWorksOverTheFaceWarp() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: false)
        let filtered = try LiquifyLayerTests.filtered(try await export(session))
        let direct = LiquifyLayerTests.flatSession(filtered)
        direct.selectTool(.blur)
        direct.blurMode = .liquify
        direct.brushSettings = session.brushSettings
        try LiquifyLayerTests.addFaceLayer(session)
        let face = try #require(session.activeLayer?.adjustment?.liquifySettings?.face)
        for session in [direct, session] { stroke(session, from: CGPoint(x: 250, y: 300), to: CGPoint(x: 310, y: 330)) }
        let result = try await export(session)
        let apart = try LiquifyLayerTests.difference(result, try await export(direct))
        // Warped once through the field rather than twice over: a level or so apart where the two warps meet.
        #expect(apart.mean < 0.3 && apart.most <= 12, "most \(apart.most), mean \(apart.mean)")
        #expect(session.activeLayer?.adjustment?.liquifySettings?.face == face && brush(session) != nil)
    }

    @Test func aLargeCanvasKeepsTheStroke() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let direct = try photo(3000, 3600, liquify: false), layered = try photo(3000, 3600, liquify: true)
        let plain = try await export(layered)
        for session in [direct, layered] { stroke(session, from: CGPoint(x: 1200, y: 1500), to: CGPoint(x: 1600, y: 1600)) }
        let expected = try await export(direct), result = try await export(layered)
        let apart = try LiquifyLayerTests.difference(result, expected), moved = try LiquifyLayerTests.difference(expected, plain)
        #expect(apart.mean < 0.3 && apart.mean < moved.mean / 10, "most \(apart.most), mean \(apart.mean), moved \(moved.mean)")
    }

    /// Moved off part of the canvas, the layer is laid over it again, so a stroke lands anywhere.
    @Test func aStrokeOutsideAMovedLayerStillLands() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        let id = try #require(session.activeLayerID)
        let index = try #require(session.document?.layers.firstIndex { $0.id == id })
        session.document?.layers[index].transform.origin = CGPoint(x: 300, y: 360)
        let plain = try await export(session)
        stroke(session, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 160, y: 110))
        #expect(session.document?.layers[index].transform == LayerTransform(origin: .zero, size: CGSize(width: 600, height: 720)))
        let moved = try LiquifyLayerTests.difference(try await export(session), plain)
        #expect(moved.mean > 0.3, "mean \(moved.mean)")
    }

    /// What's painted on the photo under the layer afterwards is warped too.
    @Test func aChangeBelowIsSeenByTheNextStroke() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        let liquify = try #require(session.activeLayerID), photoID = try #require(session.document?.layers.first?.id)
        stroke(session, from: CGPoint(x: 250, y: 300), to: CGPoint(x: 320, y: 300))
        session.selectLayer(photoID)
        session.toggleLayerVisibility(photoID)
        let flat = try FaceLiquifyTests.photo(width: 600, height: 720)
        session.toggleLayerVisibility(photoID)
        session.insert(ImportedImage(image: flat, thumbnail: flat, name: "Another"))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].transform.origin = CGPoint(x: 0, y: 200)
        if let position = session.document?.layers.firstIndex(where: { $0.id == liquify }),
           let layer = session.document?.layers.remove(at: position) { session.document?.layers.append(layer) }
        session.selectLayer(liquify)
        stroke(session, from: CGPoint(x: 250, y: 500), to: CGPoint(x: 320, y: 500))
        let session2 = try #require(session.liquifySession)
        #expect(session2.under?.manifest.layers.count == 2)
    }

    /// While the button is down both canvases show the warp as the finished stroke leaves it.
    @Test func bothCanvasesShowTheStrokeAsItGoes() async throws {
        guard let renderer = GPUCanvasRenderer.shared, MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        let id = try #require(session.activeLayerID)
        session.viewport.resize(to: LiquifyLayerTests.size, backingScale: 1, documentSize: nil)
        session.zoom(to: 1)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: LiquifyLayerTests.size)
        session.brushSettings.liquify = .push
        session.beginBrush(at: CGPoint(x: 250, y: 300))
        session.continueBrush(at: CGPoint(x: 330, y: 320))
        #expect(session.warpStroke != nil)
        let during = try shot(canvas, renderer), duringCPU = try core(canvas)
        session.finishBrushImmediately()
        #expect(session.activeLayerID == id && session.warpStroke == nil)
        let after = try shot(canvas, renderer), afterCPU = try core(canvas)
        let gpu = LiquifyLayerTests.apart(during, after), cpu = LiquifyLayerTests.apart(duringCPU, afterCPU)
        #expect(gpu.mean < 0.1 && gpu.most <= 6, "GPU most \(gpu.most), mean \(gpu.mean)")
        #expect(cpu.mean < 0.1 && cpu.most <= 6, "CPU most \(cpu.most), mean \(cpu.mean)")
    }

    private func shot(_ canvas: CanvasView, _ renderer: GPUCanvasRenderer) throws -> [UInt8] {
        let width = 600, height = 720
        let frame = try #require(canvas.gpuFrame(size: LiquifyLayerTests.size))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let buffer = try #require(renderer.queue.makeCommandBuffer())
        renderer.context.render(frame, to: texture, commandBuffer: buffer, bounds: CGRect(origin: .zero, size: LiquifyLayerTests.size),
                                colorSpace: renderer.space)
        buffer.commit(); buffer.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return pixels
    }

    /// The Core Graphics canvas.
    private func core(_ canvas: CanvasView) throws -> [UInt8] {
        let width = 600, height = 720
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        canvas.allowsGPU = false
        canvas.draw(canvas.bounds)
        canvas.allowsGPU = true
        NSGraphicsContext.restoreGraphicsState()
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }
}
