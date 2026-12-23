import AppKit
import Testing
@testable import Compositor

/// Liquify layers: the warp of the picture under them, the layers themselves left as they are.
@MainActor struct LiquifyLayerTests {
    static let width = 600, height = 720
    static var size: CGSize { CGSize(width: width, height: height) }

    static var faceSettings: FaceAdjustments {
        var sliders = FaceAdjustments()
        sliders.eyeSize = 80; sliders.faceWidth = -60; sliders.smile = 70; sliders.chinHeight = 40
        return sliders
    }

    static func photoSession() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let image = try FaceLiquifyTests.photo()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    /// The liquify layer added over the photo, holding a face warp: as if its panel had been run.
    @discardableResult
    static func addFaceLayer(_ session: EditorSession, face: FaceLandmarks? = nil) throws -> UUID {
        let face = face ?? FaceLiquifyTests.face()
        session.addAdjustment(.liquify)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment)
        var settings = try #require(adjustment.liquifySettings)
        let toCells = settings.placement(try #require(session.activeLayer).transform).inverted()
        settings.setFace(FaceWarp(faces: [face.mapped { $0.applying(toCells) }], adjustments: [faceSettings]))
        adjustment.liquifySettings = settings
        session.updateAdjustment(id, value: adjustment)
        return id
    }

    static func export(_ session: EditorSession) async throws -> CGImage {
        try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image
    }

    /// What Face-Aware Liquify makes of `image` with the same sliders.
    static func filtered(_ image: CGImage, face: FaceLandmarks? = nil) throws -> CGImage {
        let face = face ?? FaceLiquifyTests.face()
        var settings = FaceLiquifySettings(faces: 1)
        settings.faces[0] = faceSettings
        return try FaceLiquify.apply(settings, faces: [face], to: image)
    }

    static func flatSession(_ image: CGImage) -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: image.width, height: image.height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    /// The largest and the mean difference of any channel.
    static func difference(_ a: CGImage, _ b: CGImage) throws -> (most: Int, mean: Double) {
        #expect(a.width == b.width && a.height == b.height)
        let first = try FaceLiquifyTests.bytes(a), second = try FaceLiquifyTests.bytes(b)
        var most = 0, total = 0
        let row = first.count / max(1, a.height)
        for start in stride(from: 0, to: min(first.count, second.count), by: max(1, row)) where !same(first, second, start..<start + row) {
            for index in start..<start + row {
                let apart = abs(Int(first[index]) - Int(second[index]))
                most = max(most, apart)
                total += apart
            }
        }
        return (most, Double(total) / Double(max(1, first.count)))
    }

    /// Whether two pictures hold the same bytes in `range`, which most of their rows do: far quicker than looking at each.
    static func same(_ a: [UInt8], _ b: [UInt8], _ range: Range<Int>) -> Bool {
        a.withUnsafeBytes { a in b.withUnsafeBytes { b in memcmp(a.baseAddress! + range.lowerBound, b.baseAddress! + range.lowerBound, range.count) == 0 } }
    }

    @Test func aNewLiquifyLayerChangesNothingAndOpensNoPanel() async throws {
        let session = try Self.photoSession()
        let before = try await Self.export(session)
        session.addAdjustment(.liquify)
        #expect(session.adjustmentEditingID == nil)
        #expect(session.activeLayer?.asset == nil && session.activeLayer?.adjustment?.liquifySettings?.drawn == nil)
        #expect(try Self.difference(try await Self.export(session), before).most == 0)
    }

    @Test func exportsAsTheFilterWouldAndLeavesThePhoto() async throws {
        let session = try Self.photoSession()
        let photo = try #require(session.activeLayer?.asset?.image)
        let plain = try await Self.export(session)
        let id = try Self.addFaceLayer(session)
        let warped = try await Self.export(session)
        let expected = try Self.filtered(plain)
        #expect(try Self.difference(plain, expected).mean > 1, "the sliders should move something")
        #expect(try Self.difference(warped, expected).most <= 1)
        #expect(session.document?.layers.first?.asset?.image === photo)
        // Hidden, the picture is as it was.
        session.toggleLayerVisibility(id)
        #expect(try Self.difference(try await Self.export(session), plain).most == 0)
    }

    @Test func savesAndReopensWithVersion26() async throws {
        let session = try Self.photoSession()
        let id = try Self.addFaceLayer(session)
        // Brush moves of its own, in a file of their own.
        var adjustment = try #require(session.activeLayer?.adjustment)
        var moves = [Float](repeating: 0, count: Self.width * Self.height * 2)
        for y in 100..<200 { for x in 200..<320 { moves[(y * Self.width + x) * 2] = 7.5 } }
        adjustment.liquifySettings?.setBrush(LiquifyField(columns: Self.width, rows: Self.height, values: moves))
        session.updateAdjustment(id, value: adjustment)
        let before = try await Self.export(session)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("liquify.comp")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("images/\(id.uuidString).liquify").path))
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(loaded.manifest.version == 26)
        let settings = try #require(loaded.manifest.layers.first { $0.id == id }?.adjustment?.liquifySettings)
        #expect(settings.brush?.values == moves)
        #expect(settings.face == adjustment.liquifySettings?.face)
        #expect(try Self.difference(try await ImageExporter.shared.render(loaded).image, before).most == 0)
    }

    /// The warp goes with the picture through changes to the whole canvas.
    @Test(arguments: [0, 1, 2])
    func followsTheCanvas(change: Int) async throws {
        let plain = try Self.photoSession(), warped = try Self.photoSession()
        try Self.addFaceLayer(warped)
        let filtered = try Self.filtered(try await Self.export(plain))
        // The same change to the warped picture, made by the filter, and to the picture with the liquify layer over it.
        let flat = EditorSession()
        flat.createDocument(width: Self.width, height: Self.height)
        flat.insert(ImportedImage(image: filtered, thumbnail: filtered, name: "Photo"))
        for session in [flat, warped] {
            switch change {
            case 0: session.rotateCanvas(clockwise: true)
            case 1: session.flipCanvas(horizontally: true)
            default:
                // Keeping all the warp reaches: past the canvas's edge a liquify layer has nothing to pull in.
                session.cropRect = CGRect(x: 30, y: 40, width: 540, height: 650)
                await session.commitCrop()
            }
        }
        let expected = try await Self.export(flat), result = try await Self.export(warped)
        let apart = try Self.difference(result, expected)
        #expect(apart.mean < 0.2 && apart.most <= 3, "most \(apart.most), mean \(apart.mean)")
    }

    @Test func imageSizeScalesTheWarpWithThePicture() async throws {
        let plain = try Self.photoSession(), warped = try Self.photoSession()
        try Self.addFaceLayer(warped)
        let filtered = try Self.filtered(try await Self.export(plain))
        let flat = EditorSession()
        flat.createDocument(width: Self.width, height: Self.height)
        flat.insert(ImportedImage(image: filtered, thumbnail: filtered, name: "Photo"))
        for session in [plain, flat, warped] {
            session.applyImageSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()),
                to: ImageSizeOptions(width: Self.width / 2, height: Self.height / 2, resolution: 72)))
        }
        let result = try await Self.export(warped)
        let apart = try Self.difference(result, try await Self.export(flat)), moved = try Self.difference(result, try await Self.export(plain))
        // Shrunk after warping or warped after shrinking, the same picture but for resampling.
        #expect(apart.mean < moved.mean / 4 && apart.mean < 1, "apart \(apart.mean), most \(apart.most), moved \(moved.mean)")
    }

    @Test func perspectiveCropKeepsTheWarpOnThePicture() async throws {
        let corners = [CGPoint(x: 40, y: 30), CGPoint(x: 560, y: 70), CGPoint(x: 540, y: 690), CGPoint(x: 70, y: 660)]
        let plain = try Self.photoSession(), warped = try Self.photoSession()
        try Self.addFaceLayer(warped)
        let filtered = try Self.filtered(try await Self.export(plain))
        let flat = EditorSession()
        flat.createDocument(width: Self.width, height: Self.height)
        flat.insert(ImportedImage(image: filtered, thumbnail: filtered, name: "Photo"))
        let expected = try await ImageExporter.shared.render(PerspectiveCrop.crop(try #require(flat.projectSnapshot()), corners: corners)).image
        let result = try await ImageExporter.shared.render(PerspectiveCrop.crop(try #require(warped.projectSnapshot()), corners: corners)).image
        let unwarped = try await ImageExporter.shared.render(PerspectiveCrop.crop(try #require(plain.projectSnapshot()), corners: corners)).image
        let apart = try Self.difference(result, expected), dropped = try Self.difference(unwarped, expected)
        // Warped before the perspective on one side and after it on the other: the same picture, resampled once more, and
        // nothing like the one without the warp.
        #expect(apart.mean < dropped.mean / 4, "mean \(apart.mean), without the warp \(dropped.mean)")
    }

    /// The canvas's GPU drawing of `session`, a document pixel to a pixel.
    static func canvasBytes(_ session: EditorSession, _ renderer: GPUCanvasRenderer, zoom: CGFloat = 1) throws -> [UInt8] {
        let document = try #require(session.document)
        let width = Int(CGFloat(document.width) * zoom), height = Int(CGFloat(document.height) * zoom)
        let size = CGSize(width: width, height: height)
        session.viewport.resize(to: size, backingScale: 1, documentSize: nil)
        session.selectLayer(nil)
        session.zoom(to: zoom)
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(origin: .zero, size: size)
        let frame = try #require(canvas.gpuFrame(size: size))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
        let buffer = try #require(renderer.queue.makeCommandBuffer())
        renderer.context.render(frame, to: texture, commandBuffer: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: renderer.space)
        buffer.commit(); buffer.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return pixels
    }

    @Test func gpuCanvasShowsWhatTheFilterWould() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let warped = try Self.photoSession()
        let plain = try await Self.export(warped)
        try Self.addFaceLayer(warped)
        // The filtered photo drawn by the same canvas, so only the warp is compared.
        let filtered = try Self.filtered(plain)
        let flat = EditorSession()
        flat.createDocument(width: Self.width, height: Self.height)
        flat.insert(ImportedImage(image: filtered, thumbnail: filtered, name: "Photo"))
        let expected = try Self.canvasBytes(flat, renderer), result = try Self.canvasBytes(warped, renderer)
        var most = 0, total = 0
        for (x, y) in zip(expected, result) {
            let apart = abs(Int(x) - Int(y))
            most = max(most, apart)
            total += apart
        }
        let mean = Double(total) / Double(expected.count)
        #expect(mean < 0.2 && most <= 3, "most \(most), mean \(mean)")
    }

    static func apart(_ a: [UInt8], _ b: [UInt8]) -> (most: Int, mean: Double) {
        var most = 0, total = 0
        for (x, y) in zip(a, b) {
            let apart = abs(Int(x) - Int(y))
            most = max(most, apart)
            total += apart
        }
        return (most, Double(total) / Double(max(1, a.count)))
    }

    /// Past 2048 on its long side the field is coarser than the picture: still the filter's picture.
    @Test func aLargeCanvasWarpsAsTheFilterWouldThroughACoarserField() async throws {
        let width = 3000, height = 3600
        let photo = try FaceLiquifyTests.photo(width: width, height: height), face = FaceLiquifyTests.face().scaled(by: 5)
        let warped = Self.flatSession(photo), filtered = try Self.filtered(photo, face: face)
        try Self.addFaceLayer(warped, face: face)
        let settings = try #require(warped.activeLayer?.adjustment?.liquifySettings)
        #expect(settings.columns == 1707 && settings.rows == 2048)
        let apartExport = try Self.difference(try await Self.export(warped), filtered)
        let unwarped = try Self.difference(photo, filtered)
        #expect(apartExport.mean < 0.3 && apartExport.mean < unwarped.mean / 10 && apartExport.most <= 8,
                "most \(apartExport.most), mean \(apartExport.mean), without the warp \(unwarped.mean)")
        // Zoomed out on the canvas, too.
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let flat = Self.flatSession(filtered), plain = Self.flatSession(photo)
        let expected = try Self.canvasBytes(flat, renderer, zoom: 0.25)
        let shown = Self.apart(try Self.canvasBytes(warped, renderer, zoom: 0.25), expected)
        let without = Self.apart(try Self.canvasBytes(plain, renderer, zoom: 0.25), expected)
        #expect(shown.mean < 0.5 && shown.mean < without.mean / 5 && shown.most <= 16,
                "most \(shown.most), mean \(shown.mean), without the warp \(without.mean)")
    }

    @Test func faceSlidersReopenFromTheLayerAndCancelRestoresThem() async throws {
        let session = try Self.photoSession()
        let id = try Self.addFaceLayer(session)
        let saved = try #require(session.activeLayer?.adjustment)
        // Double-clicked, the layer opens what it holds.
        #expect(saved.opensEditor)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        #expect(edit.kind == .faceLiquify && edit.faces.count == 1)
        #expect(edit.settings.faceLiquify.faces == [Self.faceSettings])
        var settings = edit.settings
        settings.faceLiquify.faces[0].eyeSize = -50
        session.updateFilter(settings, preview: true)
        #expect(session.activeLayer?.adjustment?.liquifySettings?.face?.adjustments[0].eyeSize == -50)
        #expect(session.activeLayer?.adjustment?.liquifySettings?.face?.faces == saved.liquifySettings?.face?.faces)
        session.cancelFilter()
        #expect(session.activeLayer?.adjustment == saved)
        #expect(session.adjustmentEditingID == nil && session.filterEdit == nil)

        // From the Filter menu, and kept.
        #expect(session.canBeginFilter(.faceLiquify))
        session.beginFilter(.faceLiquify)
        #expect(session.adjustmentEditingID == id)
        await session.beginAdjustmentEditing(id)
        settings = try #require(session.filterEdit).settings
        settings.faceLiquify.faces[0].smile = -30
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        #expect(session.activeLayer?.adjustment?.liquifySettings?.face?.adjustments[0].smile == -30)
        session.undo()
        #expect(session.activeLayer?.adjustment == saved)
        session.redo()
        #expect(session.activeLayer?.adjustment?.liquifySettings?.face?.adjustments[0].smile == -30)

        // All back at 0, the layer holds no face warp.
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        settings = try #require(session.filterEdit).settings
        settings.faceLiquify.faces[0] = FaceAdjustments()
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        let cleared = try #require(session.activeLayer?.adjustment)
        #expect(cleared.liquifySettings?.face == nil && cleared.liquifySettings?.drawn == nil && !cleared.opensEditor)
    }

    @Test func bodySlidersAreKeptOnTheLayerWithTheFaces() async throws {
        let session = try Self.photoSession()
        let id = try Self.addFaceLayer(session)
        var adjustment = try #require(session.activeLayer?.adjustment)
        let body = BodyPose(joints: [.neck: CGPoint(x: 300, y: 420), .leftShoulder: CGPoint(x: 200, y: 450),
                                     .rightShoulder: CGPoint(x: 400, y: 450), .leftHip: CGPoint(x: 240, y: 680),
                                     .rightHip: CGPoint(x: 360, y: 680), .nose: CGPoint(x: 300, y: 320)])
        var sliders = BodyAdjustments()
        sliders.waist = 70; sliders.shoulders = 40
        adjustment.liquifySettings?.setBody(BodyWarp(bodies: [body], adjustments: sliders))
        session.updateAdjustment(id, value: adjustment)
        // Faces first, then the body over them.
        let plain = try Self.photoSession()
        let expected = try BodyLiquify.apply(sliders, bodies: [body], to: try Self.filtered(try await Self.export(plain)))
        let result = try await Self.export(session)
        let apart = try Self.difference(result, expected)
        let faceOnly = try Self.difference(try Self.filtered(try await Self.export(plain)), expected)
        #expect(apart.mean < 0.5 && apart.mean < faceOnly.mean / 4, "most \(apart.most), mean \(apart.mean), face only \(faceOnly.mean)")

        session.beginFilter(.bodyLiquify)
        await session.beginAdjustmentEditing(id)
        var settings = try #require(session.filterEdit).settings
        #expect(settings.bodyLiquify == sliders)
        settings.bodyLiquify.waist = 20
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        let kept = try #require(session.activeLayer?.adjustment?.liquifySettings)
        #expect(kept.body?.adjustments.waist == 20 && kept.face == adjustment.liquifySettings?.face)
    }
}
