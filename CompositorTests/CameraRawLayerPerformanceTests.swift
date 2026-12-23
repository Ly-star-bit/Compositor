import AppKit
import CoreImage
import Testing
@testable import Compositor

/// What Camera Raw layers over a 24-megapixel photo cost the main thread, and how long the exact picture takes. Run on its
/// own, in a Release build: `TEST_RUNNER_CAMERA_RAW_LAYER_BENCHMARK=1`, the timings printed; beside them the filter's own
/// panel on the photo itself.
@MainActor struct CameraRawLayerPerformanceTests {
    private static let width = 6000, height = 4000

    private static func megabytes() -> Double {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        return Double(info.ri_phys_footprint) / 1_048_576
    }

    static func picture() throws -> CGImage {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        var seed: UInt64 = 1
        func random() -> CGFloat { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return CGFloat(seed >> 11) / CGFloat(UInt64(1) << 53) }
        for _ in 0..<1500 {
            context.setFillColor(CGColor(srgbRed: random(), green: random(), blue: random(), alpha: 0.7))
            context.fillEllipse(in: CGRect(x: random() * 6000, y: random() * 4000, width: 40 + random() * 900, height: 40 + random() * 900))
        }
        context.setBlendMode(.destinationOver)
        context.setFillColor(CGColor(srgbRed: 0.4, green: 0.38, blue: 0.35, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 6000, height: 4000))
        return try #require(context.makeImage())
    }

    private struct Times {
        var values: [Double] = []
        mutating func measure<T>(_ body: () throws -> T) rethrows -> T {
            let start = CFAbsoluteTimeGetCurrent()
            defer { values.append((CFAbsoluteTimeGetCurrent() - start) * 1000) }
            return try body()
        }
        var text: String {
            let sorted = values.sorted()
            return sorted.isEmpty ? "none" : String(format: "median %.1f, worst %.1f ms (%d)", sorted[sorted.count / 2], sorted.last!, sorted.count)
        }
    }

    static func grade() -> CameraRawSettings {
        var raw = CameraRawSettings()
        raw.exposure = 0.3; raw.contrast = 20; raw.shadows = 30; raw.clarity = 20; raw.vignetteAmount = -20; raw.temperature = 10
        return raw
    }

    @Test(.serialized, arguments: [0, 1, 3], [false, true]) func layersOverALargePhoto(count: Int, sixteenBit: Bool) async throws {
        guard ProcessInfo.processInfo.environment["CAMERA_RAW_LAYER_BENCHMARK"] == "1" else { return }
        if let only = ProcessInfo.processInfo.environment["RAW_ONLY"], only != "\(count) \(sixteenBit ? 16 : 8)" { return }
        let session = EditorSession(), name = "24 MP, \(count == 0 ? "the filter" : "\(count) layer\(count == 1 ? "" : "s")"), \(sixteenBit ? 16 : 8) bits"
        session.createDocument(width: Self.width, height: Self.height)
        let photo = try Self.picture()
        if sixteenBit {
            let deep = try DeepLayer.context(width: Self.width, height: Self.height)
            BrushRaster.draw(photo, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), mask: false, context: deep)
            session.insert(try DeepLayer.asset(try #require(deep.makeImage()), name: "Photo"))
        } else {
            session.insert(ImportedImage(image: photo, thumbnail: try PixelAdjust.thumbnail(of: photo), name: "Photo"))
        }
        let photoID = try #require(session.activeLayerID)
        for _ in 0..<count {
            session.addAdjustment(.cameraRaw, opensEditor: false)
            var value = try #require(session.activeLayer?.adjustment)
            value.cameraRaw = Self.grade()
            session.updateAdjustment(try #require(session.activeLayerID), value: value)
        }
        let top = try #require(session.activeLayerID)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        defer { _ = window }
        session.viewport.resize(to: canvas.bounds.size, backingScale: 2, documentSize: session.document?.size)
        session.viewport.fit(documentSize: session.document!.size)
        canvas.synchronizeDisplay()
        let renderer = try #require(GPUCanvasRenderer.shared), size = CGSize(width: 3200, height: 2000)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 3200, height: 2000, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderWrite, .shaderRead]
        let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
        // What the main thread does for a frame, then the wait for the GPU, as a display would.
        func draw(_ main: inout Times) throws {
            let command = try main.measure {
                let image = try #require(canvas.gpuFrame(size: size)), command = try #require(renderer.queue.makeCommandBuffer())
                renderer.context.render(image, to: target, commandBuffer: command, bounds: CGRect(origin: .zero, size: size), colorSpace: renderer.space)
                command.commit()
                return command
            }
            command.waitUntilCompleted()
            renderer.endFrame()
        }
        // A patch of the frame, to count the steps of a drag that show.
        func patch() -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
            target.getBytes(&bytes, bytesPerRow: 64, from: MTLRegionMake2D(260, 160, 16, 16), mipmapLevel: 0)
            return bytes
        }
        func settle(_ main: inout Times) async throws -> Double {
            let start = CFAbsoluteTimeGetCurrent()
            try draw(&main)
            for _ in 0..<3000 where !canvas.adjustmentsSettled || (count == 0 && session.filterEdit?.previewTask != nil) { try await Task.sleep(for: .milliseconds(10)); try draw(&main) }
            #expect(canvas.adjustmentsSettled)
            return (CFAbsoluteTimeGetCurrent() - start) * 1000
        }
        var main = Times()
        struct Lines { let name: String; func append(_ line: String) { print("\(name), \(line)") } }
        let lines = Lines(name: name)
        let opening = try await settle(&main)
        lines.append(String(format: "opening: exact in %.0f ms, ", opening) + "main thread \(main.text)")
        lines.append(String(format: "in memory: %.0f MB", Self.megabytes()))

        if count > 0 {
            main = Times()
            for _ in 0..<12 { try draw(&main) }
            lines.append("a frame at rest: \(main.text)")

            main = Times()
            var made = session.cameraRawPictures.made
            for step in 0..<12 { session.setActiveLayerOpacityForTest(top, 0.9 - Double(step) / 40); try draw(&main) }
            lines.append("opacity: \(main.text), pictures made \(session.cameraRawPictures.made - made)")

            session.zoom(to: 1); canvas.synchronizeDisplay()
            var warm = Times(); try draw(&warm)
            main = Times()
            for _ in 0..<20 { session.viewport.translate(by: CGSize(width: 9, height: 6)); canvas.synchronizeDisplay(); try draw(&main) }
            lines.append("scrolling at 100 %: \(main.text), pictures made \(session.cameraRawPictures.made - made)")
            session.viewport.fit(documentSize: session.document!.size); canvas.synchronizeDisplay(); try draw(&warm)

            // A stroke on the photo under it.
            session.selectLayer(photoID); session.selectTool(.brush)
            session.brushSettings = BrushSettings(diameter: 120, hardness: 1, red: 0.2, green: 0.5, blue: 0.7)
            session.beginBrush(at: CGPoint(x: 1500, y: 1500))
            main = Times()
            for x in stride(from: 1500, through: 3500, by: 100) {
                main.measure { session.continueBrush(at: CGPoint(x: x, y: 1600)) }
                let before = main.values.removeLast()
                try draw(&main)
                main.values[main.values.count - 1] += before
            }
            lines.append("a stroke under it: \(main.text), pictures made \(session.cameraRawPictures.made - made)")
            await session.finishBrush()
            main = Times(); made = session.cameraRawPictures.made
            let after = try await settle(&main)
            lines.append(String(format: "after the stroke: exact in %.0f ms, ", after) + "main thread \(main.text), pictures made \(session.cameraRawPictures.made - made)")
        }

        // A slider in the panel, moved every 16 ms.
        var start = CFAbsoluteTimeGetCurrent(), warm = Times()
        if count > 0 {
            session.adjustmentEditingID = top
            await session.beginAdjustmentEditing(top)
        } else {
            session.beginFilter(.cameraRaw)
            for _ in 0..<1000 where session.filterEdit == nil { try await Task.sleep(for: .milliseconds(5)) }
            var settings = try #require(session.filterEdit).settings
            settings.cameraRaw = Self.grade()
            session.updateFilter(settings, preview: true)
        }
        let edit = try #require(session.filterEdit)
        lines.append(String(format: "opening the panel: %.0f ms", (CFAbsoluteTimeGetCurrent() - start) * 1000))
        while edit.previewTask != nil { try await Task.sleep(for: .milliseconds(5)); try draw(&warm) }
        for (slider, key) in [("Exposure", \CameraRawSettings.exposure), ("Shadows", \.shadows), ("Clarity", \.clarity), ("Vignette", \.vignetteAmount)] {
            main = Times()
            var shown = 0, last = edit.preparedPreview, seen = 0, look = patch()
            start = CFAbsoluteTimeGetCurrent()
            // One press of the mouse each, as a drag is: typing a curve point's value counts as one, and a test can do that.
            edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
            for step in 0..<60 {
                var settings = edit.settings
                settings.cameraRaw[keyPath: key] = key == \.exposure ? Double(step) / 40 : Double(step)
                main.measure { session.updateFilter(settings, preview: true) }
                let update = main.values.removeLast()
                try draw(&main)
                main.values[main.values.count - 1] += update
                if edit.preparedPreview !== last { shown += 1; last = edit.preparedPreview }
                if patch() != look { seen += 1; look = patch() }
                try await Task.sleep(for: .milliseconds(16))
            }
            let seconds = CFAbsoluteTimeGetCurrent() - start
            start = CFAbsoluteTimeGetCurrent()
            var rest = Times()
            let exact = try await settle(&rest)
            lines.append(String(format: "dragging \(slider): %.0f steps a second show, %.1f full pictures, main thread \(main.text); let go, exact in %.0f ms", Double(seen) / seconds, Double(shown) / seconds, exact))
        }
        await session.commitFilter()
        main = Times()
        _ = try await settle(&main)
        lines.append("after OK: main thread \(main.text)")
        lines.append(String(format: "in memory: %.0f MB", Self.megabytes()))
    }
}

private extension EditorSession {
    func setActiveLayerOpacityForTest(_ id: UUID, _ opacity: Double) {
        guard let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        document?.layers[index].opacity = opacity
    }
}
