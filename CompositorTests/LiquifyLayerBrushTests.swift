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

    /// A layer put under the liquify layer afterwards is what the next stroke works on, not the picture as it was.
    @Test func aChangeBelowIsSeenByTheNextStroke() async throws {
        guard let renderer = GPUCanvasRenderer.shared, MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        let liquify = try #require(session.activeLayerID)
        stroke(session, from: CGPoint(x: 250, y: 300), to: CGPoint(x: 320, y: 300))
        let canvas = canvas(session, zoom: 1)
        _ = try insert(session, patch(red: 1, green: 0.2, blue: 0.1), at: CGPoint(x: 220, y: 420), in: nil)
        #expect(session.placeLayer(liquify, in: nil))
        session.selectLayer(liquify)
        session.brushSettings.liquify = .push
        session.beginBrush(at: CGPoint(x: 250, y: 480))
        session.continueBrush(at: CGPoint(x: 320, y: 500))
        let during = try shot(canvas, renderer)
        session.finishBrushImmediately()
        let apart = LiquifyLayerTests.apart(during, try shot(canvas, renderer))
        #expect(session.brushError == nil && apart.mean < 0.1 && apart.most <= 6, "most \(apart.most), mean \(apart.mean)")
        #expect(session.liquifySession?.under?.manifest.layers.count == 2)
    }

    /// Brushed layers go into the project and the recovery copy, a duplicate with a file of its own.
    @Test func brushMovesAreSavedAndRecovered() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        stroke(session, from: CGPoint(x: 250, y: 300), to: CGPoint(x: 330, y: 320))
        let first = try #require(session.activeLayerID)
        session.duplicateActiveLayer()
        let second = try #require(session.activeLayerID)
        #expect(first != second)
        stroke(session, from: CGPoint(x: 300, y: 420), to: CGPoint(x: 240, y: 420))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("brush.comp"), recovery = folder.appendingPathComponent("recovery")
        let before = try await export(session)
        let snapshot = try #require(session.projectSnapshot())
        try await ProjectStore.shared.save(snapshot, to: url)
        func file(_ id: UUID) -> URL { url.appendingPathComponent("images/\(id.uuidString).liquify") }
        #expect([first, second].allSatisfy { FileManager.default.fileExists(atPath: file($0).path) })
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(try LiquifyLayerTests.difference(try await ImageExporter.shared.render(loaded).image, before).most == 0)

        // Two recovery copies, the second after one more stroke: what didn't change is shared with the first.
        let tab = UUID()
        var last = before
        do {
            let store = RecoveryStore(folder: recovery)
            try await store.write(snapshot, RecoveryRecord(name: "Brushed"), for: tab)
            stroke(session, from: CGPoint(x: 200, y: 200), to: CGPoint(x: 260, y: 230))
            last = try await export(session)
            try await store.write(try #require(session.projectSnapshot()), RecoveryRecord(name: "Brushed"), for: tab)
        }
        let store = RecoveryStore(folder: recovery)
        let found = await store.leftBehind()
        let recovered = try await store.load(try #require(found.first))
        #expect(try LiquifyLayerTests.difference(try await ImageExporter.shared.render(recovered).image, last).most == 0)
        #expect(try LiquifyLayerTests.difference(last, before).most > 20)

        // A field that isn't the size of its layer's grid doesn't load.
        try LiquifyField(columns: 10, rows: 10, values: [Float](repeating: 1, count: 200)).fileData().write(to: file(first))
        await #expect(throws: (any Error).self) { _ = try await ProjectStore.shared.load(from: url) }
    }

    /// The mouse on the Liquify window's canvas, not the session's methods.
    @Test func draggingOnTheCanvasBrushesTheLayer() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        let plain = try await export(session)
        let view = CanvasView(session: session, allowsLiquifyLayerBrush: true)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 800), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = view
        let size = try #require(session.document?.size)
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: size)
        func event(_ type: NSEvent.EventType, _ pixel: CGPoint) throws -> NSEvent {
            let p = session.viewport.viewPoint(from: pixel, documentSize: size)
            return try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: view.bounds.height - p.y),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, CGPoint(x: 250, y: 300)))
        #expect(session.warpStroke != nil)
        for x in stride(from: 260, through: 330, by: 10) {
            view.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: CGFloat(x), y: 310)))
        }
        view.mouseUp(with: try event(.leftMouseUp, CGPoint(x: 330, y: 310)))
        #expect(session.warpStroke == nil && session.brushError == nil && brush(session) != nil)
        #expect(try LiquifyLayerTests.difference(try await export(session), plain).mean > 0.3)
    }

    /// The photo in one folder, the masked liquify layer in another, a layer between them and one above: the brush works
    /// on what's under it, wherever that sits, and leaves what's above. A folder doesn't keep the warp to itself.
    @Test func theBrushWorksAcrossFolders() async throws {
        guard let renderer = GPUCanvasRenderer.shared, MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: false)
        let photoID = try #require(session.activeLayerID)
        session.addGroup()
        let lower = try #require(session.activeLayerID)
        #expect(session.placeLayer(photoID, in: lower))
        let between = try insert(session, patch(red: 0.1, green: 0.8, blue: 0.3), at: CGPoint(x: 210, y: 250), in: nil)
        let flat = LiquifyLayerTests.flatSession(try await export(session))
        let under = try await export(flat)
        session.selectLayer(between)
        session.addGroup()
        let upper = try #require(session.activeLayerID)
        #expect(session.placeLayer(upper, in: nil))
        session.selectLayer(upper)
        session.addAdjustment(.liquify)
        let liquify = try #require(session.activeLayerID)
        #expect(session.activeLayer?.parentID == upper)
        // The mask lets the warp through on the left half only.
        let mask = try BrushRaster.context(width: 600, height: 720, mask: true)
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: 300, height: 720))
        let index = try #require(session.document?.layers.firstIndex { $0.id == liquify })
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try #require(mask.makeImage())))
        _ = try insert(session, patch(red: 0.2, green: 0.3, blue: 0.9), at: CGPoint(x: 40, y: 40), in: nil)
        session.selectLayer(liquify)
        session.blurMode = .liquify
        session.selectTool(.blur)
        session.brushSettings.liquify = .push

        let canvas = canvas(session, zoom: 1)
        session.beginBrush(at: CGPoint(x: 250, y: 300))
        session.continueBrush(at: CGPoint(x: 350, y: 320))
        let during = try shot(canvas, renderer), duringCPU = try core(canvas)
        session.finishBrushImmediately()
        #expect(session.brushError == nil)
        let gpu = LiquifyLayerTests.apart(during, try shot(canvas, renderer))
        let cpu = LiquifyLayerTests.apart(duringCPU, try core(canvas))
        #expect(gpu.mean < 0.1 && gpu.most <= 6, "GPU most \(gpu.most), mean \(gpu.mean)")
        #expect(cpu.mean < 0.1 && cpu.most <= 6, "CPU most \(cpu.most), mean \(cpu.mean)")

        flat.selectTool(.blur)
        flat.blurMode = .liquify
        flat.brushSettings = session.brushSettings
        stroke(flat, from: CGPoint(x: 250, y: 300), to: CGPoint(x: 350, y: 320))
        let pushed = try FaceLiquifyTests.bytes(try await export(flat)), still = try FaceLiquifyTests.bytes(under)
        let result = try FaceLiquifyTests.bytes(try await export(session))
        var most = 0, total = 0, moved = 0
        for y in 0..<720 {
            for x in 0..<600 where !(40..<120).contains(x) || !(40..<120).contains(y) {
                for byte in (y * 600 + x) * 4..<(y * 600 + x) * 4 + 4 {
                    let apart = abs(Int(result[byte]) - Int(x < 300 ? pushed[byte] : still[byte]))
                    most = max(most, apart)
                    total += apart
                    if x < 300 { moved += abs(Int(pushed[byte]) - Int(still[byte])) }
                }
            }
        }
        #expect(most <= 4 && total < moved / 20 && moved > 100_000, "most \(most), total \(total), moved \(moved)")
    }

    private func patch(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        let context = try BrushRaster.context(width: 80, height: 80, mask: false)
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
        context.setFillColor(red: blue, green: red, blue: green, alpha: 1)
        context.fillEllipse(in: CGRect(x: 15, y: 15, width: 50, height: 50))
        return try #require(context.makeImage())
    }

    /// `image` as a layer at the top of `folder` (nil: the document), its top-left corner at `origin`.
    private func insert(_ session: EditorSession, _ image: CGImage, at origin: CGPoint, in folder: UUID?) throws -> UUID {
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Patch"))
        let id = try #require(session.activeLayerID)
        #expect(session.placeLayer(id, in: folder))
        let index = try #require(session.document?.layers.firstIndex { $0.id == id })
        session.document?.layers[index].transform.origin = origin
        return id
    }

    /// While the button is down both canvases show the warp as the finished stroke leaves it, the whole document in view
    /// or a part of it.
    @Test(arguments: [1.0, 2.0])
    func bothCanvasesShowTheStrokeAsItGoes(zoom: CGFloat) async throws {
        guard let renderer = GPUCanvasRenderer.shared, MetalWarp.pipelines != nil else { return }
        let session = try photo(liquify: true)
        let id = try #require(session.activeLayerID)
        let canvas = canvas(session, zoom: zoom)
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

    private func canvas(_ session: EditorSession, zoom: CGFloat) -> CanvasView {
        session.viewport.resize(to: LiquifyLayerTests.size, backingScale: 1, documentSize: nil)
        session.zoom(to: zoom)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: LiquifyLayerTests.size)
        return canvas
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
