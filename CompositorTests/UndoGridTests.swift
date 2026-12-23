import AppKit
import CoreImage
import ImageIO
import os
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// The whole grid a tool or an export lays out of a painted layer goes once only undo steps hold that layer, and never while
/// something is reading it.
@MainActor @Suite(.serialized)
struct UndoGridTests {
    nonisolated private static func bytes(_ image: CGImage) throws -> Data {
        // Drawn, not read through `BrushRaster.copy`: as the canvas and the exports see it.
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        return Data(bytes: try #require(context.data), count: context.bytesPerRow * context.height)
    }

    private static func photo(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * context.bytesPerRow + x * 4
                pixels[p] = UInt8((x * 7 + y * 3) & 255); pixels[p + 1] = UInt8((x ^ y) & 255); pixels[p + 2] = UInt8((x * y / 50) & 255); pixels[p + 3] = 255
            }
        }
        return try #require(context.makeImage())
    }

    private static func session(_ width: Int, _ height: Int) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let image = try photo(width, height)
        session.insert(ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Photo"))
        session.history.reset()
        return session
    }

    private static func rasters(_ documents: [CanvasDocument?]) -> [RasterSnapshot] {
        documents.flatMap { $0?.layers ?? [] }.flatMap { [$0.asset?.raster, $0.mask?.asset.raster].compactMap { $0 } }
    }

    /// Each of these reads the layer it starts from whole. A step of theirs costs the tiles it touched, as a brush stroke's
    /// does, and going back and forth through them shows every picture there was to the byte.
    @Test(arguments: ["Clone Stamp", "Blur", "Smudge", "Liquify", "Blur Mask"]) func aStrokeCostsItsTilesAndUndoesToTheByte(_ tool: String) async throws {
        guard tool != "Liquify" || MetalWarp.pipelines != nil else { return }
        let width = 1500, height = 1000, session = try Self.session(width, height), mask = tool == "Blur Mask"
        if mask {
            session.addLayerMask()
            session.selectTool(.brush)
            session.isMaskSelected = true
            session.brushSettings.diameter = 200
            session.beginBrush(at: CGPoint(x: 200, y: 500))
            session.continueBrush(at: CGPoint(x: 1300, y: 500))
            await session.finishBrush()
            session.history.reset()
        }
        session.selectTool(tool == "Clone Stamp" ? .cloneStamp : .blur)
        session.blurMode = tool == "Smudge" ? .smudge : tool == "Liquify" ? .liquify : .blur
        session.brushSettings.diameter = 60
        if tool == "Clone Stamp" { session.setCloneSource(CGPoint(x: 1200, y: 800)) }
        func picture() throws -> Data {
            let layer = try #require(session.activeLayer)
            return try Self.bytes(try #require(mask ? layer.mask?.asset.image : layer.asset?.image))
        }
        var pictures = [try picture()]
        for n in 0..<6 {
            // On the painted mask's edge, where there is something to soften.
            session.beginBrush(at: CGPoint(x: 200 + n * 40, y: 380 + n * 6))
            session.continueBrush(at: CGPoint(x: 260 + n * 40, y: 420 + n * 6))
            await session.finishBrush()
            #expect(session.brushError == nil)
            // Read whole, as a save's preview does: the layer's own grid stays for as long as it's the document's.
            pictures.append(try picture())
        }
        #expect(session.history.undoCount == 6 && Set(pictures).count == 7)
        let whole = width * height * (mask ? 1 : 4), kept = session.history.retainedBytes(current: session.document)
        #expect(kept < whole, "\(kept) for six strokes, \(whole) for one grid")
        func checkGrids() {
            let live = Self.rasters([session.document])
            for raster in Self.rasters(session.history.keptDocuments) where !live.contains(where: { $0 === raster }) {
                #expect(!raster.hasMaterializedPixels && raster.gridReaders == 0)
            }
        }
        checkGrids()
        for index in (0..<6).reversed() {
            session.undo()
            #expect(try picture() == pictures[index], "undone to \(index)")
            checkGrids()
        }
        for index in 1...6 {
            session.redo()
            #expect(try picture() == pictures[index], "redone to \(index)")
            checkGrids()
        }
        #expect(session.history.retainedBytes(current: session.document) < whole)
    }

    private static func raster(_ width: Int, _ height: Int, mask: Bool = false) throws -> RasterSnapshot {
        let photo = try photo(width, height)
        let base = mask ? try #require(GPUCanvasRenderer.grayCopy(photo).makeImage()) : photo
        let context = try BrushRaster.context(width: 96, height: 64, mask: mask)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
        return RasterSnapshot(width: width, height: height, base: base, baseRect: CGRect(x: 0, y: 0, width: width, height: height),
                              patches: [BrushPatch(rect: CGRect(x: 40, y: 30, width: 96, height: 64), image: try #require(context.makeImage()))], isMask: mask)
    }

    /// Whoever has the grid's memory keeps it, let go of or not, and what reads it next finds the same pixels.
    @Test func aGridBeingReadStaysUntilItsReaderIsDone() throws {
        let raster = try Self.raster(640, 480), image = try raster.makeImage()
        #expect(!raster.hasMaterializedPixels)
        var held = image.dataProvider?.data
        let before = Data(try #require(held) as Data)
        #expect(raster.hasMaterializedPixels && raster.gridReaders == 1)
        raster.releaseGrid()
        #expect(!raster.hasMaterializedPixels && raster.gridReaders == 1, "nothing counts it any more, but it's still being read")
        #expect(try #require(held) as Data == before)
        // Read again meanwhile, it's the same memory rather than a second grid.
        var again = image.dataProvider?.data
        #expect(CFDataGetBytePtr(try #require(again)) == CFDataGetBytePtr(try #require(held)))
        #expect(raster.gridReaders >= 1)
        raster.releaseGrid()
        held = nil
        #expect(try #require(again) as Data == before && raster.gridReaders == 1)
        again = nil
        #expect(raster.gridReaders == 0 && !raster.hasMaterializedPixels)
        #expect(try Data(#require(image.dataProvider?.data) as Data) == before)
    }

    /// Everything in the app that reads a picture gives its memory back when it's done with it, or no grid would ever go.
    @Test(arguments: [false, true]) func everyReaderGivesTheGridBack(mask: Bool) throws {
        let width = 640, height = 480, area = CGRect(x: 0, y: 0, width: width, height: height)
        func check(_ name: String, _ read: (CGImage) throws -> Void) throws {
            let raster = try Self.raster(width, height, mask: mask), image = try raster.makeImage()
            try autoreleasepool { try read(image) }
            #expect(raster.hasMaterializedPixels && raster.gridReaders == 0, "\(name)")
            raster.releaseGrid()
            #expect(!raster.hasMaterializedPixels && raster.gridReaders == 0, "\(name)")
        }
        let target = try BrushRaster.context(width: width, height: height, mask: mask)
        try check("drawn") { target.draw($0, in: area) }
        try check("a part drawn") { target.draw(try #require($0.cropping(to: CGRect(x: 20, y: 20, width: 90, height: 50))), in: area) }
        try check("drawn smaller") { target.interpolationQuality = .high; target.draw($0, in: CGRect(x: 0, y: 0, width: 90, height: 50)) }
        if mask {
            try check("clipped to") { target.saveGState(); target.clip(to: area, mask: $0); target.fill(area); target.restoreGState() }
            try check("its extent") { _ = MaskExtent.extent(of: $0) }
        } else {
            try check("copied") { _ = try BrushRaster.copy($0) }
            try check("its scopes") { _ = CameraRawScope.make($0) }
        }
        for type in [UTType.png, .jpeg, .tiff] {
            try check("written as \(type.identifier)") { image in
                let data = NSMutableData(), file = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(file, image, nil)
                #expect(CGImageDestinationFinalize(file))
            }
        }
        try check("through Core Image") { image in
            let picture = CIImage(cgImage: image)
            #expect(PixelAdjust.ciContext.createCGImage(picture.applyingGaussianBlur(sigma: 2).cropped(to: picture.extent), from: picture.extent) != nil)
        }
        if let renderer = GPUCanvasRenderer.shared {
            try check("put on the canvas") { #expect(renderer.image($0, mask: mask) != nil); renderer.release($0) }
        }
    }

    /// Read on several threads, drawn, encoded and through Core Image, while the grid is let go of over and over: each finds
    /// the picture as it is. Freed under a reader it would be a crash, or another picture's memory.
    @Test func readingWhileItIsLetGoOfNeverShowsAnythingElse() async throws {
        let raster = try Self.raster(1200, 800), image = try raster.makeImage(), expected = try Self.bytes(image)
        let small = try #require(PixelAdjust.ciContext.createCGImage(CIImage(cgImage: image), from: CGRect(x: 0, y: 0, width: 300, height: 200)))
        let part = try Self.bytes(small)
        nonisolated struct Shared: @unchecked Sendable { let image: CGImage, raster: RasterSnapshot }
        let shared = Shared(image: image, raster: raster)
        let done = OSAllocatedUnfairLock(initialState: false)
        let letting = Task.detached { () -> Int in
            var times = 0
            while !done.withLock({ $0 }) { shared.raster.releaseGrid(); times += 1; if times % 64 == 0 { await Task.yield() } }
            return times
        }
        let wrong = try await withThrowingTaskGroup(of: Int.self) { group in
            for reader in 0..<4 {
                group.addTask {
                    var wrong = 0
                    for _ in 0..<30 {
                        try autoreleasepool {
                            switch reader {
                            case 0: if try Self.bytes(shared.image) != expected { wrong += 1 }
                            case 1:
                                let copy = try BrushRaster.copy(shared.image)
                                if try Self.bytes(#require(copy.makeImage())) != expected { wrong += 1 }
                            case 2:
                                let rendered = PixelAdjust.ciContext.createCGImage(CIImage(cgImage: shared.image), from: CGRect(x: 0, y: 0, width: 300, height: 200))
                                if try Self.bytes(#require(rendered)) != part { wrong += 1 }
                            default:
                                let data = try #require(shared.image.dataProvider?.data)
                                if data as Data != expected { wrong += 1 }
                            }
                        }
                    }
                    return wrong
                }
            }
            return try await group.reduce(0, +)
        }
        done.withLock { $0 = true }
        let times = await letting.value
        #expect(wrong == 0 && times > 100)
        raster.releaseGrid()
        #expect(raster.gridReaders == 0)
    }
}
