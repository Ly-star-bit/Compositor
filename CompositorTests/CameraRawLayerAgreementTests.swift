import AppKit
import Testing
@testable import Compositor

/// A Camera Raw layer shows what the filter makes of the picture under it, whatever part of it is drawn: on both canvases,
/// in an export, for the eyedropper, and with a Liquify layer over or under it.
@MainActor struct CameraRawLayerAgreementTests {
    private static let width = 600, height = 720
    private static let view = CGSize(width: 600, height: 720)

    /// Corners far apart in brightness, so a vignette, a tone slider or a lens read from part of the picture shows.
    private static func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        for y in stride(from: 0, to: height, by: 24) {
            for x in stride(from: 0, to: width, by: 24) {
                let level = 0.05 + 0.9 * Double(x + y) / Double(width + height)
                let checker = (x / 24 + y / 24) % 2 == 0 ? 0.08 : 0.0
                context.setFillColor(red: level, green: min(1, level * 0.85 + checker), blue: max(0, level * 0.7 - checker), alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 24, height: 24))
            }
        }
        return try #require(context.makeImage())
    }

    private static var sliders: CameraRawSettings {
        var value = CameraRawSettings()
        value.exposure = 0.3
        value.contrast = 35
        value.highlights = -40
        value.shadows = 30
        value.temperature = 15
        value.clarity = 30
        value.vignetteAmount = -60
        value.grainAmount = 30
        return value
    }

    private func photoSession() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let image = try Self.photo()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    @discardableResult
    private func addLayer(_ session: EditorSession, _ settings: CameraRawSettings? = nil) throws -> UUID {
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment)
        adjustment.cameraRaw = settings ?? Self.sliders
        adjustment.noiseSeed = 7
        session.updateAdjustment(id, value: adjustment)
        #expect(session.activeLayer?.adjustment?.cameraRaw == (settings ?? Self.sliders).asLayer)
        return id
    }

    private func export(_ session: EditorSession) async throws -> CGImage { try await LiquifyLayerTests.export(session) }

    private func filtered(_ image: CGImage, _ settings: CameraRawSettings? = nil, seed: UInt32 = 7) throws -> CGImage {
        try (settings ?? Self.sliders).apply(image, seed: seed, usesGPU: image.width * image.height >= MetalCameraRawLookup.minimumPixels)
    }

    private func difference(_ a: CGImage, _ b: CGImage) throws -> (most: Int, mean: Double) { try LiquifyLayerTests.difference(a, b) }

    @Test func theLayerIsTheFilterOnWhatIsUnderIt() async throws {
        let session = try photoSession()
        let plain = try await export(session)
        try addLayer(session)
        let result = try await export(session)
        let apart = try difference(result, try filtered(plain)), moved = try difference(result, plain)
        #expect(apart.most <= 1 && moved.mean > 5, "most \(apart.most), moved \(moved.mean)")
        // A part asked for on its own is the same part of the whole.
        let snapshot = try #require(session.projectSnapshot())
        let corner = CGRect(x: 380, y: 500, width: 200, height: 200)
        let part = try SnapshotCompositor.composite(snapshot, region: corner)
        #expect(try difference(part, try #require(result.cropping(to: corner))).most == 0)
        // Rotated and cropped, it is the filter on the picture as it is then.
        session.rotateCanvas(clockwise: true)
        session.cropRect = CGRect(x: 100, y: 60, width: 420, height: 400)
        await session.commitCrop()
        let id = try #require(session.activeLayerID)
        session.toggleLayerVisibility(id)
        let under = try await export(session)
        session.toggleLayerVisibility(id)
        #expect(try difference(try await export(session), try filtered(under)).most <= 1)
    }

    @Test(arguments: [1.0, 2.0])
    func bothCanvasesShowTheWholePicturesResult(zoom: CGFloat) async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try photoSession()
        try addLayer(session)
        let canvas = canvas(session, zoom: zoom)
        // Zoomed in, on a corner: what's off screen still counts.
        if zoom > 1 { session.viewport.pan = CGSize(width: -250, height: -300) }
        try await settle(canvas)
        let gpu = try shot(canvas, renderer), cpu = try core(canvas)
        let apart = LiquifyLayerTests.apart(gpu, cpu)
        #expect(apart.mean < 1 && apart.most <= 24, "most \(apart.most), mean \(apart.mean)")
        // The stand-in shown meanwhile is not this: the vignette and clarity make a difference the test can see.
        let index = try #require(session.document?.layers.count) - 1
        var colors = try #require(session.document?.layers[index].adjustment)
        colors.cameraRaw = colors.cameraRaw.applying(showsLight: true, showsColor: true, showsEffects: false, showsDetail: false,
                                                     showsOptics: false, showsGeometry: false)
        session.document?.layers[index].adjustment = colors
        try await settle(canvas)
        let without = LiquifyLayerTests.apart(gpu, try shot(canvas, renderer))
        #expect(without.mean > 3, "mean \(without.mean)")
    }

    /// Zoomed in on a corner, the canvas shows that corner of the exported picture: as it shows a photo holding it.
    @Test func zoomedInTheCanvasesShowThatPartOfTheExport() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try photoSession()
        try addLayer(session)
        let result = try await export(session)
        let flat = EditorSession()
        flat.createDocument(width: Self.width, height: Self.height)
        flat.insert(ImportedImage(image: result, thumbnail: result, name: "Photo"))
        var shots: [(gpu: [UInt8], cpu: [UInt8])] = []
        for session in [session, flat] {
            let canvas = canvas(session, zoom: 2)
            session.viewport.pan = CGSize(width: -250, height: -300)
            try await settle(canvas)
            shots.append((try shot(canvas, renderer), try core(canvas)))
        }
        let gpu = LiquifyLayerTests.apart(shots[0].gpu, shots[1].gpu), cpu = LiquifyLayerTests.apart(shots[0].cpu, shots[1].cpu)
        #expect(gpu.mean < 0.6 && gpu.most <= 6, "GPU: most \(gpu.most), mean \(gpu.mean)")
        #expect(cpu.mean < 0.6 && cpu.most <= 6, "CPU: most \(cpu.most), mean \(cpu.mean)")
    }

    /// Painting under the layer: once the stroke is done the canvas is as a fresh one draws it.
    @Test func paintingUnderItBringsItUpToDate() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try photoSession()
        let photoID = try #require(session.activeLayerID)
        try addLayer(session)
        let canvas = canvas(session, zoom: 1)
        try await settle(canvas)
        let before = try shot(canvas, renderer)
        session.selectLayer(photoID)
        session.selectTool(.brush)
        session.brushSettings.diameter = 160
        session.brushSettings.hardness = 1
        session.foregroundColor = .white
        session.beginBrush(at: CGPoint(x: 60, y: 80))
        session.continueBrush(at: CGPoint(x: 160, y: 100))
        _ = canvas.gpuFrame(size: canvas.bounds.size)
        await session.finishBrush()
        try await settle(canvas)
        let after = try shot(canvas, renderer)
        #expect(LiquifyLayerTests.apart(before, after).mean > 1)
        let fresh = self.canvas(session, zoom: 1)
        try await settle(fresh)
        let apart = LiquifyLayerTests.apart(after, try shot(fresh, renderer))
        #expect(apart.mean < 0.1 && apart.most <= 4, "most \(apart.most), mean \(apart.mean)")
    }

    @Test func thePanelPreviewsOnTheCanvasAndItsChoiceIsKept() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try photoSession()
        let plain = try await export(session)
        session.addAdjustment(.cameraRaw)
        let id = try #require(session.adjustmentEditingID)
        let canvas = canvas(session, zoom: 1)
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        #expect(edit.kind == .cameraRaw && edit.seed == session.activeLayer?.adjustment?.resolvedNoiseSeed)
        let untouched = try shot(canvas, renderer)
        var settings = edit.settings
        settings.cameraRaw = Self.sliders
        // A slider of Geometry's, which a layer keeps none of.
        settings.cameraRaw.geometry.rotate = 10
        session.updateFilter(settings, preview: true)
        while edit.preparing || edit.previewTask != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(edit.preparedPreview != nil && edit.cameraRawScope != nil)
        let previewed = try shot(canvas, renderer)
        #expect(LiquifyLayerTests.apart(untouched, previewed).mean > 3)
        // Preview off shows the layer as it was; on again, the new sliders.
        session.updateFilter(edit.settings, preview: false)
        #expect(LiquifyLayerTests.apart(untouched, try shot(canvas, renderer)).mean < 0.1)
        session.updateFilter(edit.settings, preview: true)
        while edit.preparing || edit.previewTask != nil { try await Task.sleep(for: .milliseconds(20)) }
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.adjustmentEditingID == nil)
        // No flash of anything else while the exact picture is made.
        let committed = LiquifyLayerTests.apart(previewed, try shot(canvas, renderer))
        #expect(committed.mean < 1, "mean \(committed.mean)")
        try await settle(canvas)
        let settled = LiquifyLayerTests.apart(previewed, try shot(canvas, renderer))
        #expect(settled.mean < 1, "mean \(settled.mean)")
        let seed = try #require(session.activeLayer?.adjustment?.resolvedNoiseSeed)
        #expect(try difference(try await export(session), try filtered(plain, settings.cameraRaw.asLayer, seed: seed)).most <= 1)

        // Cancel keeps what was there; undo takes the whole change back.
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let kept = try #require(session.activeLayer?.adjustment)
        #expect(session.filterEdit?.settings.cameraRaw == kept.cameraRaw)
        var other = try #require(session.filterEdit).settings
        other.cameraRaw.exposure = -2
        session.updateFilter(other, preview: true)
        session.cancelFilter()
        #expect(session.activeLayer?.adjustment == kept)
        session.undo()
        #expect(session.activeLayer?.adjustment?.cameraRaw.isIdentity == true)
    }

    /// Preview off shows a graded layer as it was before its panel opened, at once and not when it's worked out again.
    @Test func previewOffShowsTheGradeThereWas() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try photoSession()
        let id = try addLayer(session)
        let canvas = canvas(session, zoom: 1)
        try await settle(canvas)
        let before = try shot(canvas, renderer)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        settings.cameraRaw.exposure = -1.5
        settings.cameraRaw.vignetteAmount = 80
        session.updateFilter(settings, preview: true)
        while edit.preparing || edit.previewTask != nil { try await Task.sleep(for: .milliseconds(20)) }
        try await settle(canvas)
        #expect(LiquifyLayerTests.apart(before, try shot(canvas, renderer)).mean > 10)
        session.updateFilter(edit.settings, preview: false)
        let off = LiquifyLayerTests.apart(before, try shot(canvas, renderer))
        #expect(off.most <= 1, "most \(off.most), mean \(off.mean)")
        session.cancelFilter()
    }

    /// Clipped to a patch, it changes the patch alone, and the canvas shows what's exported.
    @Test func clippedToALayerItChangesThatLayerAlone() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try photoSession()
        let context = try BrushRaster.context(width: 200, height: 200, mask: false)
        context.setFillColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 200))
        let patch = try #require(context.makeImage())
        session.insert(ImportedImage(image: patch, thumbnail: patch, name: "Patch"))
        let base = try #require(session.activeLayerID)
        let plain = try await export(session)
        let id = try addLayer(session)
        #expect(session.linkMask(source: base, target: id))
        let result = try await export(session)
        let bytes = try FaceLiquifyTests.bytes(result), before = try FaceLiquifyTests.bytes(plain)
        let origin = try #require(session.document?.layers.first { $0.id == base }?.transform.origin)
        var outside = 0, inside = 0
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let index = (y * Self.width + x) * 4
                let apart = abs(Int(bytes[index + 2]) - Int(before[index + 2]))
                let within = CGRect(origin: origin, size: CGSize(width: 200, height: 200)).contains(CGPoint(x: x, y: y))
                if within { inside += apart } else { outside = max(outside, apart) }
            }
        }
        #expect(outside == 0 && inside > 200 * 200 * 3, "outside \(outside), inside \(inside)")
        let canvas = canvas(session, zoom: 1)
        try await settle(canvas)
        let apart = LiquifyLayerTests.apart(try shot(canvas, renderer), try core(canvas))
        #expect(apart.mean < 1 && apart.most <= 24, "most \(apart.most), mean \(apart.mean)")
    }

    @Test func savedAtVersion28AndOpenedAgain() async throws {
        let session = try photoSession()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("raw.comp")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        #expect(try await ProjectStore.shared.load(from: url).manifest.version == 24)
        var sliders = Self.sliders
        sliders.curve.rgb = CameraRawCurveSettings.mediumContrast
        sliders.mixer.points = [CameraRawPointColor()]
        sliders.detail.sharpenAmount = 40
        let id = try addLayer(session, sliders)
        let before = try await export(session)
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(loaded.manifest.version == 28)
        let kept = try #require(loaded.manifest.layers.first { $0.id == id }?.adjustment)
        #expect(kept == session.activeLayer?.adjustment)
        #expect(try difference(try await ImageExporter.shared.render(loaded).image, before).most == 0)

        // Sliders a file leaves out, as one saved before they existed would, take their defaults.
        let short = #"{"kind":"Camera Raw","noiseSeed":3,"cameraRawSettings":{"exposure":1,"detail":{"sharpenAmount":20}}}"#
        var written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(LayerAdjustment(kind: .cameraRaw))) as! [String: Any]
        written.merge(try JSONSerialization.jsonObject(with: Data(short.utf8)) as! [String: Any]) { $1 }
        let read = try JSONDecoder().decode(LayerAdjustment.self, from: JSONSerialization.data(withJSONObject: written))
        var expected = CameraRawSettings()
        expected.exposure = 1
        expected.detail.sharpenAmount = 20
        #expect(read.cameraRaw == expected && read.resolvedNoiseSeed == 3 && read.isValid)
    }

    /// The exported picture in the bytes the canvases are read in.
    private func exported(_ session: EditorSession) async throws -> [UInt8] {
        let image = try await export(session)
        let context = try #require(CGContext(data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8,
            bytesPerRow: Self.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: Self.width * Self.height * 4))
    }

    /// Both canvases against what's exported, at full size.
    private func expectCanvases(of session: EditorSession, _ name: String, most: Int = 6) async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let canvas = canvas(session, zoom: 1)
        try await settle(canvas)
        let file = try await exported(session)
        // The canvas outlines the document, one pixel wide: that ring isn't compared.
        func inside(_ bytes: [UInt8]) -> [UInt8] {
            (1..<Self.height - 1).flatMap { y in bytes[(y * Self.width + 1) * 4..<(y * Self.width + Self.width - 1) * 4] }
        }
        let gpu = LiquifyLayerTests.apart(inside(try shot(canvas, renderer)), inside(file))
        let cpu = LiquifyLayerTests.apart(inside(try core(canvas)), inside(file))
        #expect(gpu.mean < 0.6 && gpu.most <= most, "\(name), GPU: most \(gpu.most), mean \(gpu.mean)")
        #expect(cpu.mean < 0.6 && cpu.most <= most, "\(name), CPU: most \(cpu.most), mean \(cpu.mean)")
    }

    @Test func theCanvasesShowTheExport() async throws {
        let session = try photoSession()
        try addLayer(session)
        try await expectCanvases(of: session, "plain")
    }

    /// A clipping base with soft, half-clear edges: the colors there are the base's own, not darkened by its alpha.
    @Test func clippedToASoftEdgedLayerTheCanvasesShowTheExport() async throws {
        let session = try photoSession()
        let context = try BrushRaster.context(width: 320, height: 320, mask: false)
        let gradient = try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [CGColor(srgbRed: 0.8, green: 0.6, blue: 0.4, alpha: 1), CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 0)] as CFArray,
            locations: [0.3, 1]))
        context.drawRadialGradient(gradient, startCenter: CGPoint(x: 160, y: 160), startRadius: 0,
                                   endCenter: CGPoint(x: 160, y: 160), endRadius: 160, options: [])
        let patch = try #require(context.makeImage())
        session.insert(ImportedImage(image: patch, thumbnail: patch, name: "Patch"))
        let base = try #require(session.activeLayerID)
        let id = try addLayer(session)
        #expect(session.linkMask(source: base, target: id))
        try await expectCanvases(of: session, "soft base", most: 10)
        // At half opacity too.
        let index = try #require(session.document?.layers.firstIndex { $0.id == base })
        session.document?.layers[index].opacity = 0.5
        try await expectCanvases(of: session, "faded base", most: 10)
    }

    /// Behind its own mask, and in a folder with one: the filtered picture shows where both let it through.
    @Test func masksLimitIt() async throws {
        let session = try photoSession()
        let plain = try await export(session)
        let id = try addLayer(session)
        let whole = try await export(session)
        func mask(_ lit: CGRect) throws -> LayerMask {
            let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: true)
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(lit)
            return LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
        }
        var layers = try #require(session.document?.layers)
        let index = try #require(layers.firstIndex { $0.id == id })
        // The left half, and in the folder the top half of that.
        layers[index].mask = try mask(CGRect(x: 0, y: 0, width: Self.width / 2, height: Self.height))
        var folder = ImageLayer(name: "Folder", blankSize: CGSize(width: Self.width, height: Self.height))
        folder.isGroup = true
        folder.mask = try mask(CGRect(x: 0, y: 0, width: Self.width, height: Self.height / 2))
        layers[index].parentID = folder.id
        layers.insert(folder, at: index)
        session.document?.layers = layers
        let result = try FaceLiquifyTests.bytes(try await export(session))
        let filtered = try FaceLiquifyTests.bytes(whole), untouched = try FaceLiquifyTests.bytes(plain)
        // A mask's rows are its image's, so which half is "top" is read from the picture itself.
        func level(_ x: Int, _ y: Int, _ bytes: [UInt8]) -> [UInt8] { let i = (y * Self.width + x) * 4; return Array(bytes[i..<i + 4]) }
        var shown = [Int](), hidden = [Int]()
        for (quadrant, point) in [(0, (150, 180)), (1, (450, 180)), (2, (150, 540)), (3, (450, 540))] {
            if level(point.0, point.1, result) == level(point.0, point.1, filtered) { shown.append(quadrant) }
            if level(point.0, point.1, result) == level(point.0, point.1, untouched) { hidden.append(quadrant) }
        }
        #expect(shown.count == 1 && shown.first.map { $0 % 2 == 0 } == true && hidden.count == 3, "shown \(shown), hidden \(hidden)")
        try await expectCanvases(of: session, "masked", most: 10)
        // Faded and blended, as well.
        let layer = try #require(session.document?.layers.firstIndex { $0.id == id })
        session.document?.layers[layer].opacity = 0.5
        session.document?.layers[layer].blendMode = .multiply
        try await expectCanvases(of: session, "faded and multiplied", most: 10)
    }

    @Test func sixteenBitsAreFilteredAsSuch() async throws {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let context = try DeepLayer.context(width: Self.width, height: Self.height)
        let words = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let i = y * context.bytesPerRow / 2 + x * 4
                let level = 3000 + 59_000 * (x + y) / (Self.width + Self.height)
                words[i] = UInt16(level); words[i + 1] = UInt16(level * 9 / 10); words[i + 2] = UInt16(level * 7 / 10); words[i + 3] = 65535
            }
        }
        session.insert(try DeepLayer.asset(try #require(context.makeImage()), name: "Deep"))
        let snapshot = try #require(session.projectSnapshot())
        let plain = try await ImageExporter.shared.render(snapshot, sixteenBit: true).image
        try addLayer(session)
        let result = try await ImageExporter.shared.render(try #require(session.projectSnapshot()), sixteenBit: true).image
        #expect(result.bitsPerComponent == 16)
        let expected = try DeepLayer.canonical(try Self.sliders.apply(plain, seed: 7, sixteenBit: true))
        let actual = try DeepLayer.canonical(result)
        let a = try #require(expected.data).assumingMemoryBound(to: UInt16.self)
        let b = try #require(actual.data).assumingMemoryBound(to: UInt16.self)
        var most = 0
        for y in 0..<Self.height {
            for x in 0..<Self.width * 4 { most = max(most, abs(Int(a[y * expected.bytesPerRow / 2 + x]) - Int(b[y * actual.bytesPerRow / 2 + x]))) }
        }
        // Within one 8-bit level of the filter's own 16-bit result.
        #expect(most <= 257, "most \(most)")
        withExtendedLifetime((expected, actual)) {}
        try await expectCanvases(of: session, "16-bit", most: 10)
    }

    /// With an HDR layer too, the canvas ends on the whole picture's result, as an 8-bit export has it.
    @Test func inAnHDRDocumentTheCanvasShowsTheWholePicturesResult() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let context = try DeepLayer.context(width: Self.width, height: Self.height, hdr: true)
        for step in 0..<30 {
            let level = CGFloat(step) / 29 * 0.9 + 0.05
            context.setFillColor(try #require(CGColor(colorSpace: DeepLayer.hdrSpace, components: [level, level * 0.85, level * 0.7, 1])))
            context.fill(CGRect(x: 0, y: step * 24, width: Self.width, height: 24))
        }
        context.setFillColor(try #require(CGColor(colorSpace: DeepLayer.hdrSpace, components: [2.5, 2.2, 2, 1])))
        context.fill(CGRect(x: 400, y: 200, width: 100, height: 100))
        session.insert(try DeepLayer.asset(try #require(context.makeImage()), name: "Bright"))
        #expect(session.document?.layers.contains { $0.asset?.isHDR == true } == true)
        try addLayer(session)
        let canvas = canvas(session, zoom: 1)
        try await settle(canvas)
        let file = try await exported(session), gpu = try shot(canvas, renderer)
        // Away from the bright square, where showing and exporting clip in their own ways.
        var total = 0, count = 0
        for y in 420..<700 {
            for x in 20..<580 {
                let index = (y * Self.width + x) * 4
                for channel in 0..<3 { total += abs(Int(gpu[index + channel]) - Int(file[index + channel])); count += 1 }
            }
        }
        #expect(Double(total) / Double(count) < 2, "mean \(Double(total) / Double(count))")
    }

    /// Over a Liquify layer it grades the picture as that one leaves it, and under one it is warped with the rest.
    @Test(arguments: [true, false]) func withALiquifyLayerTheCanvasesShowTheExport(isOver: Bool) async throws {
        let session = try LiquifyLayerTests.photoSession()
        let plain = try await export(session)
        if isOver { try LiquifyLayerTests.addFaceLayer(session) }
        try addLayer(session)
        if !isOver { try LiquifyLayerTests.addFaceLayer(session) }
        let expected = isOver ? try filtered(LiquifyLayerTests.filtered(plain)) : try LiquifyLayerTests.filtered(filtered(plain))
        let apart = try difference(try await export(session), expected)
        #expect(apart.most <= 2, "most \(apart.most), mean \(apart.mean)")
        try await expectCanvases(of: session, isOver ? "over" : "under", most: 12)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("both.comp")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(loaded.manifest.version == 28)
        #expect(try difference(try await ImageExporter.shared.render(loaded).image, try await export(session)).most == 0)
    }

    /// A brush stroke on a Liquify layer under it: the canvas ends as a fresh one draws it.
    @Test func liquifyingUnderItBringsItUpToDate() async throws {
        guard let renderer = GPUCanvasRenderer.shared, MetalWarp.pipelines != nil else { return }
        let session = try photoSession()
        session.addAdjustment(.liquify)
        let liquify = try #require(session.activeLayerID)
        try addLayer(session)
        let canvas = canvas(session, zoom: 1)
        try await settle(canvas)
        let before = try shot(canvas, renderer)
        session.selectLayer(liquify)
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.liquify = .push
        session.brushSettings.diameter = 200
        session.brushSettings.hardness = 0.3
        session.brushSettings.opacity = 1
        session.beginBrush(at: CGPoint(x: 250, y: 300))
        session.continueBrush(at: CGPoint(x: 330, y: 340))
        let during = try shot(canvas, renderer)
        session.finishBrushImmediately()
        #expect(session.brushError == nil && session.activeLayer?.adjustment?.liquifySettings?.brush != nil)
        try await settle(canvas)
        let after = try shot(canvas, renderer)
        let moved = LiquifyLayerTests.apart(before, after)
        #expect(moved.most > 20, "most \(moved.most)")
        #expect(LiquifyLayerTests.apart(before, during).most > 20, "the stroke shows while it's drawn")
        try await expectCanvases(of: session, "liquified", most: 12)
    }

    /// A magnified part, as the Clone Stamp's cursor shows it: that part of the export.
    @Test func aMagnifiedPartIsThatPartOfTheExport() async throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let session = try photoSession()
        try addLayer(session)
        try await settle(canvas(session, zoom: 1))
        func part(_ draw: (CGContext) -> Void) throws -> [UInt8] {
            let context = try BrushRaster.context(width: 80, height: 80, mask: false)
            context.scaleBy(x: 4, y: 4)
            context.translateBy(x: -300, y: -360)
            draw(context)
            return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                             count: context.bytesPerRow * context.height))
        }
        // As it shows a photo of what's exported.
        let flat = LiquifyLayerTests.flatSession(try await export(session)), document = try #require(session.document)
        let expected = try part { flat.drawLiveComposite(flat.document!, in: $0) }
        let shown = try part { session.drawLiveComposite(document, in: $0, made: { session.cameraRawPictures.standing($0) }) }
        let apart = LiquifyLayerTests.apart(shown, expected)
        #expect(apart.most <= 1, "most \(apart.most), mean \(apart.mean)")
    }

    /// One pixel asked for, as the eyedropper does, is the pixel of the whole.
    @Test func theEyedropperReadsTheWholePicturesResult() async throws {
        let session = try photoSession()
        try addLayer(session)
        let file = try await exported(session)
        for point in [CGPoint(x: 5, y: 5), CGPoint(x: 300, y: 360), CGPoint(x: 590, y: 700)] {
            let color = try #require(session.sampleCompositeColor(at: point))
            let index = (Int(point.y) * Self.width + Int(point.x)) * 4
            let read = [color.red, color.green, color.blue].map { Int(($0 * 255).rounded()) }
            for channel in 0..<3 { #expect(abs(read[channel] - Int(file[index + channel])) <= 1, "\(point) \(read)") }
        }
        // Read again it is the same picture; after a change, the new one.
        let whole = try #require(session.sampledWhole?.image), point = CGPoint(x: 300, y: 360)
        let before = try #require(session.sampleCompositeColor(at: point))
        #expect(session.sampledWhole?.image === whole)
        let index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].adjustment?.cameraRaw.exposure = 2
        let after = try #require(session.sampleCompositeColor(at: point))
        #expect(session.sampledWhole?.image !== whole && after.red > before.red + 0.05, "\(before.red) to \(after.red)")
        let changed = try await exported(session), at = (Int(point.y) * Self.width + Int(point.x)) * 4
        for (channel, value) in [after.red, after.green, after.blue].enumerated() {
            #expect(abs(Int((value * 255).rounded()) - Int(changed[at + channel])) <= 1)
        }
        // Once the canvas has it, none is kept beside it.
        try await settle(canvas(session, zoom: 1))
        let shown = try #require(session.sampleCompositeColor(at: point))
        #expect(session.sampledWhole == nil && abs(shown.red - after.red) < 0.02)
    }

    private func canvas(_ session: EditorSession, zoom: CGFloat) -> CanvasView {
        session.viewport.resize(to: Self.view, backingScale: 1, documentSize: nil)
        session.zoom(to: zoom)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: Self.view)
        return canvas
    }

    private func settle(_ canvas: CanvasView) async throws {
        _ = canvas.gpuFrame(size: canvas.bounds.size)
        for _ in 0..<400 where !canvas.adjustmentsSettled {
            try await Task.sleep(for: .milliseconds(50))
            _ = canvas.gpuFrame(size: canvas.bounds.size)
        }
        #expect(canvas.adjustmentsSettled)
    }

    private func shot(_ canvas: CanvasView, _ renderer: GPUCanvasRenderer) throws -> [UInt8] {
        let width = Self.width, height = Self.height
        let frame = try #require(canvas.gpuFrame(size: Self.view))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let buffer = try #require(renderer.queue.makeCommandBuffer())
        renderer.context.render(frame, to: texture, commandBuffer: buffer, bounds: CGRect(origin: .zero, size: Self.view),
                                colorSpace: renderer.space)
        buffer.commit(); buffer.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return pixels
    }

    /// The Core Graphics canvas.
    private func core(_ canvas: CanvasView) throws -> [UInt8] {
        let width = Self.width, height = Self.height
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
