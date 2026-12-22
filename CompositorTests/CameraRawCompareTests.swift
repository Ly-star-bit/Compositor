import AppKit
import CoreImage
import Metal
import Testing
@testable import Compositor

/// Camera Raw's before and after on the canvas: what each side shows, the divider under the pointer, and that nothing but
/// the canvas knows of it.
@MainActor struct CameraRawCompareTests {
    static func pattern(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let i = y * context.bytesPerRow + x * 4
            data[i] = UInt8(40 + x * 150 / width); data[i + 1] = UInt8(40 + y * 150 / height)
            data[i + 2] = (x / 16 + y / 16) % 2 == 0 ? 160 : 60; data[i + 3] = 255
        } }
        return context.makeImage()!
    }

    static func deep(_ image: CGImage, hdr: Bool) throws -> ImportedImage {
        if !hdr { return try DeepLayer.asset(try DeepLayer.image(image), name: "Deep") }
        return try DeepLayer.asset(try #require(try DeepLayer.hdr(image).makeImage()), name: "HDR")
    }

    /// A document with one photo, Camera Raw open on it and its preview made: a lot brighter, and bluer.
    static func opened(asset: ImportedImage? = nil, prepare: (EditorSession) throws -> Void = { _ in }) async throws -> (EditorSession, FilterEdit) {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 500, height: 400), backingScale: 2, documentSize: nil)
        session.createDocument(width: 600, height: 440)
        let image = try pattern(480, 360)
        session.insert(asset ?? ImportedImage(image: image, thumbnail: image, name: "Photo"))
        try prepare(session)
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        settings.cameraRaw = CameraRawSettings()
        settings.cameraRaw.exposure = 1.2; settings.cameraRaw.temperature = -40
        session.updateFilter(settings, preview: true)
        try await settle(edit)
        return (session, edit)
    }

    static func settle(_ edit: FilterEdit) async throws {
        for _ in 0..<400 where !(edit.previewTask == nil && edit.preparedPreview != nil) { try await Task.sleep(for: .milliseconds(10)) }
        try #require(edit.preparedPreview != nil)
    }

    struct Frame {
        let pixels: [UInt8], width: Int, height: Int
        /// The largest difference between two frames' colors in a part of them, in screen pixels.
        func difference(_ other: Frame, in rect: CGRect) -> Int {
            var largest = 0
            for y in max(0, Int(rect.minY))..<min(height, Int(rect.maxY)) {
                for x in max(0, Int(rect.minX))..<min(width, Int(rect.maxX)) {
                    for c in 0..<3 { largest = max(largest, abs(Int(pixels[(y * width + x) * 4 + c]) - Int(other.pixels[(y * width + x) * 4 + c]))) }
                }
            }
            return largest
        }
    }

    /// The canvas as each of its two renderers draws it, at 2x.
    static func frame(_ canvas: CanvasView, gpu: Bool) throws -> Frame {
        let width = Int(canvas.bounds.width) * 2, height = Int(canvas.bounds.height) * 2
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        if gpu {
            let renderer = try #require(GPUCanvasRenderer.shared)
            let frame = try #require(canvas.gpuFrame(size: CGSize(width: width, height: height)))
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]; descriptor.storageMode = .shared
            let texture = try #require(renderer.device.makeTexture(descriptor: descriptor)), buffer = try #require(renderer.queue.makeCommandBuffer())
            renderer.context.render(frame, to: texture, commandBuffer: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: renderer.space)
            buffer.commit(); buffer.waitUntilCompleted()
            texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        } else {
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 2, y: -2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            canvas.allowsGPU = false
            canvas.draw(canvas.bounds)
            NSGraphicsContext.restoreGraphicsState()
            memcpy(&pixels, context.data!, pixels.count)
        }
        return Frame(pixels: pixels, width: width, height: height)
    }

    static func canvas(_ session: EditorSession) -> CanvasView {
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: session.viewport.viewSize)
        return canvas
    }

    /// Each side of the divider against the whole canvas before and after, on both of its renderers.
    private func check(_ session: EditorSession, _ edit: FilterEdit, _ name: String, tolerance: Int = 2) throws {
        for gpu in [false, true] {
            let canvas = Self.canvas(session)
            edit.compare = CameraRawCompare()
            let after = try Self.frame(canvas, gpu: gpu)
            edit.compare.showsBefore = true
            let before = try Self.frame(canvas, gpu: gpu)
            edit.compare.showsBefore = false
            let area = try #require(session.cameraRawCompareArea), all = CGRect(x: 0, y: 0, width: after.width, height: after.height)
            let shown = area.applying(CGAffineTransform(scaleX: 2, y: 2))
            #expect(after.difference(before, in: shown) > 40, "\(name): the two are the same picture")
            for split in [CameraRawCompare.Split.vertical, .horizontal] {
                for position in [0.3, 0.75] {
                    edit.compare.split = split; edit.compare.position = position
                    let both = try Self.frame(canvas, gpu: gpu), line = edit.compare.divider(in: area) * 2
                    let (first, second) = all.divided(atDistance: line, from: split == .horizontal ? .minYEdge : .minXEdge)
                    let (one, two) = (both.difference(before, in: first), both.difference(after, in: second))
                    #expect(one <= tolerance && two <= tolerance, "\(name) \(split) \(position), GPU \(gpu): before off by \(one), after by \(two)")
                }
            }
            edit.compare = CameraRawCompare()
            #expect(try Self.frame(canvas, gpu: gpu).difference(after, in: all) == 0, "\(name): off, the canvas isn't what it was")
        }
    }

    @Test(.enabled(if: GPUCanvasRenderer.shared != nil)) func eachSideShowsItsPictureAtAnyZoomAndPlace() async throws {
        let (session, edit) = try await Self.opened()
        try check(session, edit, "fitted")
        session.zoom(to: 1)
        session.viewport.pan = CGSize(width: 70, height: -45)
        try check(session, edit, "zoomed and panned")
        session.zoom(to: 3)
        try check(session, edit, "crisp pixels")
    }

    @Test(.enabled(if: GPUCanvasRenderer.shared != nil)) func aTurnedLayerWithEffectsASelectionAndLayersAroundIt() async throws {
        let (session, edit) = try await Self.opened { session in
            let index = session.document!.layers.count - 1
            session.document!.layers[index].transform.rotation = 25
            session.document!.layers[index].transform.origin = CGPoint(x: 90, y: 20)
            session.document!.layers[index].opacity = 0.8
            session.document!.layers[index].effects = LayerEffects(stroke: StrokeEffect(size: 6))
            session.addAdjustment(.levels, opensEditor: false)
            let levels = session.document!.layers.count - 1
            session.document!.layers[levels].adjustment!.levels.ranges[0].gamma = 1.3
            session.selectLayer(session.document!.layers[index].id)
            session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 330, height: 440), transform: nil))
        }
        // The effects are made in the background, for each side: drawn until they stand.
        for gpu in [false, true] {
            let canvas = Self.canvas(session)
            for split in [CameraRawCompare.Split.off, .vertical] {
                edit.compare.split = split
                for _ in 0..<12 { _ = try Self.frame(canvas, gpu: gpu); try await Task.sleep(for: .milliseconds(30)) }
            }
        }
        try check(session, edit, "turned", tolerance: 3)
    }

    @Test(.enabled(if: GPUCanvasRenderer.shared != nil)) func sixteenBitAndHDRLayers() async throws {
        for hdr in [false, true] {
            let (session, edit) = try await Self.opened(asset: Self.deep(Self.pattern(480, 360), hdr: hdr))
            #expect(session.activeLayer?.asset?.deep != nil)
            try check(session, edit, hdr ? "HDR" : "16-bit")
        }
    }

    /// Before is the picture as it was before the geometry too: not turned.
    @Test(.enabled(if: GPUCanvasRenderer.shared != nil)) func geometryIsOnlyOnTheAfterSide() async throws {
        let (session, edit) = try await Self.opened()
        var settings = edit.settings
        settings.cameraRaw.geometry.rotate = 8
        edit.preparedPreview = nil
        session.updateFilter(settings, preview: true)
        try await Self.settle(edit)
        try check(session, edit, "geometry")
    }

    @Test func theDividerIsPickedUpNearItsLineAndStaysWithinThePicture() {
        let area = CGRect(x: 100, y: 50, width: 400, height: 300)
        var compare = CameraRawCompare(split: .vertical)
        #expect(compare.divider(in: area) == 300 && compare.grip(in: area) == CGPoint(x: 300, y: 200))
        #expect(compare.isHit(CGPoint(x: 304, y: 60), in: area) && !compare.isHit(CGPoint(x: 307, y: 60), in: area))
        #expect(compare.isHit(CGPoint(x: 311, y: 200), in: area) && !compare.isHit(CGPoint(x: 300, y: 40), in: area))
        compare.move(to: CGPoint(x: 200, y: 0), in: area)
        #expect(compare.position == 0.25)
        compare.move(to: CGPoint(x: 900, y: 0), in: area)
        #expect(compare.position == 1 && compare.divider(in: area) == 500)
        compare.split = .horizontal
        compare.move(to: CGPoint(x: 0, y: 125), in: area)
        #expect(compare.position == 0.25 && compare.isHit(CGPoint(x: 480, y: 128), in: area) && !compare.isHit(CGPoint(x: 300, y: 200), in: area))
        let parts = compare.parts(of: CGRect(x: 0, y: 0, width: 600, height: 400), in: area)
        #expect(parts.map(\.isBefore) == [true, false] && parts[0].rect == CGRect(x: 0, y: 0, width: 600, height: 125)
                && parts[1].rect == CGRect(x: 0, y: 125, width: 600, height: 275))
        compare.showsBefore = true
        #expect(!compare.isHit(compare.grip(in: area), in: area) && compare.parts(of: area, in: area).map(\.isBefore) == [true])
    }

    /// The divider crosses what is in view of the picture, so it can be reached however far it's zoomed in.
    @Test func theDividerIsAlwaysInView() async throws {
        let (session, edit) = try await Self.opened()
        edit.compare.split = .vertical
        for (zoom, pan) in [(0.3, 40), (1, -180), (6, 500), (6, -700)] as [(CGFloat, CGFloat)] {
            session.zoom(to: zoom)
            session.viewport.pan = CGSize(width: pan, height: 30)
            let area = try #require(session.cameraRawCompareArea), view = CGRect(origin: .zero, size: session.viewport.viewSize)
            #expect(view.contains(area) && session.hitsCameraRawDivider(at: edit.compare.grip(in: area)), "at \(zoom), \(pan)")
        }
    }

    /// Everything else a press on the picture is for keeps it: the eyedroppers, a line of Guided Upright, the curve and the
    /// mixer worked on the picture.
    @Test func otherToolsKeepTheirPresses() async throws {
        let (session, edit) = try await Self.opened()
        edit.compare.split = .vertical
        let grip = edit.compare.grip(in: try #require(session.cameraRawCompareArea))
        #expect(session.hitsCameraRawDivider(at: grip))
        for tool in [\FilterEdit.samplesWhiteBalance, \.samplesPointColor, \.samplesDefringe, \.drawingCameraRawGeometryGuide,
                     \.targetsCameraRawCurve, \.targetsCameraRawMixer] {
            edit[keyPath: tool] = true
            #expect(!session.hitsCameraRawDivider(at: grip))
            edit[keyPath: tool] = false
        }
        edit.preview = false
        #expect(!session.hitsCameraRawDivider(at: grip) && session.cameraRawCompare == nil)
    }

    /// Dragging moves only the divider: the preview is the very picture it was, and no new one is asked for. What OK makes
    /// is what it makes without the comparison, which goes with the panel.
    @Test func draggingRunsNothingAndTheResultKnowsNothingOfIt() async throws {
        let (plain, _) = try await Self.opened()
        await plain.commitFilter()
        let (session, edit) = try await Self.opened()
        edit.compare.split = .vertical
        let prepared = try #require(edit.preparedPreview), area = try #require(session.cameraRawCompareArea)
        for x in stride(from: area.minX, through: area.maxX, by: 40) {
            session.moveCameraRawDivider(to: CGPoint(x: x, y: area.midY))
            #expect(edit.preparedPreview === prepared && edit.previewTask == nil && edit.pending == nil)
        }
        session.moveCameraRawDivider(to: CGPoint(x: area.midX, y: area.midY))
        #expect(edit.previewImage(for: edit.layerID) === prepared)
        let undo = session.history.undoCount
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.cameraRawCompare == nil && session.history.undoCount == undo + 1)
        let made = try #require(session.activeLayer?.asset?.image), expected = try #require(plain.activeLayer?.asset?.image)
        #expect(made.dataProvider?.data as Data? == expected.dataProvider?.data as Data?)
    }

    /// The canvas's own presses: the divider follows the pointer from where it was picked up, and is let go.
    @Test func thePointerDragsItOnTheCanvas() async throws {
        let (session, edit) = try await Self.opened()
        edit.compare.split = .vertical
        let canvas = Self.canvas(session)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        session.viewport.resize(to: canvas.bounds.size, backingScale: 2, documentSize: session.document?.size)
        canvas.synchronizeDisplay()
        let area = try #require(session.cameraRawCompareArea), line = edit.compare.divider(in: area)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, CGPoint(x: line + 3, y: area.midY + 80)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: line + 63, y: area.midY)))
        #expect(edit.compare.divider(in: area) == line + 60)
        canvas.mouseUp(with: try event(.leftMouseUp, CGPoint(x: line + 63, y: area.midY)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, CGPoint(x: line, y: area.midY)))
        #expect(edit.compare.divider(in: area) == line + 60)
    }

    @Test func theBackslashShowsTheOriginalWhileItsHeld() async throws {
        let (session, edit) = try await Self.opened()
        func key(_ type: NSEvent.EventType, code: UInt16 = 42, flags: NSEvent.ModifierFlags = [], repeated: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                          characters: "\\", charactersIgnoringModifiers: "\\", isARepeat: repeated, keyCode: code))
        }
        #expect(try session.holdsCameraRawBefore(key(.keyDown)) && edit.compare.showsBefore)
        #expect(try session.holdsCameraRawBefore(key(.keyDown, repeated: true)) && session.holdsCameraRawBefore(key(.keyUp)) && !edit.compare.showsBefore)
        // A text field keeps it, as do its shortcuts with a modifier key, and every other key is left alone.
        #expect(try !session.holdsCameraRawBefore(key(.keyDown), typing: true) && !session.holdsCameraRawBefore(key(.keyDown, flags: .command)))
        #expect(try !session.holdsCameraRawBefore(key(.keyDown, code: 12)) && !edit.compare.showsBefore && !session.holdsCameraRawBefore(key(.keyUp)))
        session.cancelFilter()
        #expect(try !session.holdsCameraRawBefore(key(.keyDown)))
    }

    /// The readout under the pointer is of the side it's on.
    @Test func theReadoutIsOfTheSideThePointerIsOn() async throws {
        let (session, edit) = try await Self.opened()
        let point = CGPoint(x: 200, y: 220)
        session.updateCameraRawReadout(at: point)
        let after = try #require(edit.cameraRawReadout)
        edit.compare.split = .vertical; edit.compare.position = 0.9
        session.updateCameraRawReadout(at: point)
        let before = try #require(edit.cameraRawReadout)
        #expect(after.blue > before.blue + 20)
        edit.compare.position = 0.1
        session.updateCameraRawReadout(at: point)
        #expect(edit.cameraRawReadout?.blue == after.blue)
    }

    /// A Camera Raw layer being edited: before is the picture without that layer, at the canvas's own speed.
    @Test func aCameraRawLayerIsComparedWithThePictureWithoutIt() async throws {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 500, height: 400), backingScale: 2, documentSize: nil)
        session.createDocument(width: 600, height: 440)
        let image = try Self.pattern(600, 440)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let id = try #require(session.activeLayerID)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        #expect(session.editsCameraRawLayer)
        var settings = edit.settings
        settings.cameraRaw.exposure = 1.2
        session.updateFilter(settings, preview: true)
        let canvas = Self.canvas(session)
        // The canvas works the layer's exact picture out in the background; compared once it stands.
        let drawsOnGPU = GPUCanvasRenderer.shared != nil && canvas.gpuFrame(size: CGSize(width: 1000, height: 800)) != nil
        for _ in 0..<200 where drawsOnGPU {
            _ = try Self.frame(canvas, gpu: true)
            if canvas.adjustmentsSettled { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let all = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for gpu in drawsOnGPU ? [true, false] : [false] {
            edit.compare = CameraRawCompare()
            let after = try Self.frame(canvas, gpu: gpu)
            edit.compare.split = .vertical; edit.compare.position = 0.4
            let both = try Self.frame(canvas, gpu: gpu), line = edit.compare.divider(in: try #require(session.cameraRawCompareArea)) * 2
            #expect(canvas.adjustmentsSettled || !gpu)
            session.document?.layers.removeAll { $0.id == id }
            edit.compare = CameraRawCompare()
            let without = try Self.frame(canvas, gpu: gpu)
            let (first, second) = all.divided(atDistance: line, from: .minXEdge)
            #expect(after.difference(without, in: all) > 40)
            let (one, two) = (both.difference(without, in: first), both.difference(after, in: second))
            #expect(one <= 2 && two <= 2, "GPU \(gpu): before off by \(one), after by \(two)")
            // Put back for the other renderer.
            var layer = ImageLayer(id: id, asset: nil, name: "Camera Raw", isVisible: true, transform: LayerTransform(origin: .zero, size: CGSize(width: 600, height: 440)))
            layer.adjustment = LayerAdjustment(kind: .cameraRaw)
            layer.adjustment!.cameraRaw = settings.cameraRaw
            session.document?.layers.append(layer)
        }
    }
    /// With a gradient mask's handles on the canvas too: a press on a handle moves that, one on the divider the divider,
    /// and one anywhere else draws the gradient anew.
    @Test func theDividerSharesTheCanvasWithTheMasksHandles() async throws {
        let session = try await CameraRawMaskPanelTests.panel()
        await session.makeCameraRawMask(.linear)
        await session.settleCameraRawMask()
        let edit = try #require(session.filterEdit), size = try #require(session.document?.size)
        let canvas = CanvasView(session: session)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: size)
        session.zoom(to: 2)
        edit.compare.split = .vertical
        canvas.synchronizeDisplay()
        let area = try #require(session.cameraRawCompareArea)
        func press(_ start: CGPoint, by move: CGVector) throws {
            for (type, point) in [(NSEvent.EventType.leftMouseDown, start), (.leftMouseDragged, CGPoint(x: start.x + move.dx, y: start.y + move.dy)),
                                  (.leftMouseUp, CGPoint(x: start.x + move.dx, y: start.y + move.dy))] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                switch type {
                case .leftMouseDown: canvas.mouseDown(with: event)
                case .leftMouseDragged: canvas.mouseDragged(with: event)
                default: canvas.mouseUp(with: event)
                }
            }
        }
        func shape() throws -> CameraRawMaskSource { try #require(session.cameraRawMaskEdit?.recipe.shape) }
        // The gradient runs down the middle, where the divider is.
        let first = try shape(), end = session.viewport.viewPoint(from: first.end, documentSize: size), line = edit.compare.divider(in: area)
        #expect(abs(end.x - line) <= 1 && session.hitsCameraRawMaskHandle(at: end) && !session.hitsCameraRawDivider(at: end))
        try press(end, by: CGVector(dx: 0, dy: 10))
        #expect(try shape().end != first.end && shape().start == first.start && edit.compare.divider(in: area) == line)
        // Below its end.
        let moved = try shape(), low = CGPoint(x: line, y: area.maxY - 4)
        #expect(session.hitsCameraRawDivider(at: low))
        try press(low, by: CGVector(dx: -30, dy: 0))
        #expect(try shape() == moved && edit.compare.divider(in: area) == line - 30)
        try press(CGPoint(x: area.minX + 8, y: area.maxY - 30), by: CGVector(dx: 25, dy: 12))
        #expect(try shape().start != moved.start && edit.compare.divider(in: area) == line - 30)
        // A color being picked takes every press.
        await session.makeCameraRawMask(.color)
        #expect(!session.takesCameraRawDivider)
        window.contentView = nil
        session.cancelFilter()
    }
}
