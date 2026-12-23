import AppKit
import CoreImage
import Metal
import Testing
@testable import Compositor

/// Coming back to a document's tab: what its canvas last drew from is still there, within a limit, unless memory ran short.
@MainActor @Suite(.serialized)
struct CanvasReturnTests {
    private static func photo(_ width: Int, _ height: Int, seed: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false), pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * context.bytesPerRow + x * 4, alpha = seed % 3 == 0 ? 255 : (x / 9 * 40) & 255
                for c in 0..<3 { pixels[p + c] = UInt8(((x * (seed + c) + y * 5) & 255) * alpha / 255) }
                pixels[p + 3] = UInt8(alpha)
            }
        }
        return try #require(context.makeImage())
    }

    private static func session(layers: Int) async throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 900, height: 600)
        for index in 0..<layers {
            let image = try photo(900 - index * 20, 600 - index * 10, seed: index + 1)
            session.insert(ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Layer \(index)"))
        }
        // One painted, with a mask, and one at 16 bits.
        session.selectTool(.brush)
        session.brushSettings.diameter = 80
        session.beginBrush(at: CGPoint(x: 200, y: 200))
        session.continueBrush(at: CGPoint(x: 500, y: 350))
        await session.finishBrush()
        session.addLayerMask()
        session.selectLayer(try #require(session.document?.layers.first?.id))
        session.convertLayers(toSixteenBit: true)
        return session
    }

    /// A new canvas in a window, as showing a tab makes one, with its first frame drawn.
    private static func show(_ session: EditorSession, zoom: CGFloat = 0.4) throws -> (canvas: CanvasView, window: NSWindow, pixels: Data) {
        let canvas = CanvasView(session: session), size = CGSize(width: 500, height: 400), scale: CGFloat = 1
        canvas.frame = CGRect(origin: .zero, size: size)
        let window = CanvasWindow(canvas, scale: scale)
        session.viewport.resize(to: size, backingScale: scale, documentSize: session.document?.size)
        session.zoom(to: zoom)
        canvas.synchronizeDisplay()
        return (canvas, window, try frame(canvas, size))
    }

    private static func frame(_ canvas: CanvasView, _ size: CGSize = CGSize(width: 500, height: 400)) throws -> Data {
        let renderer = try #require(GPUCanvasRenderer.shared), image = try #require(canvas.gpuFrame(size: size))
        let drawn = try #require(renderer.context.createCGImage(image, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: renderer.space))
        renderer.endFrame()
        return try #require(drawn.dataProvider?.data) as Data
    }

    /// Another tab shown for long enough that nothing unused is kept.
    private static func elsewhere() throws {
        let other = EditorSession()
        other.createDocument(width: 300, height: 200)
        let shown = try show(other)
        for _ in 0..<100 { GPUCanvasRenderer.shared?.endFrame() }
        shown.canvas.removeFromSuperview()
    }

    @Test func comingBackPutsNothingIntoTexturesAgain() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try await Self.session(layers: 12)
        // What other suites' canvases left behind.
        renderer.releaseUnderPressure(critical: true)
        let first = try Self.show(session)
        #expect(renderer.uploads > 0)
        first.canvas.removeFromSuperview()
        #expect(renderer.restingBytes > 0)
        try Self.elsewhere()
        let uploads = renderer.uploads, second = try Self.show(session)
        #expect(renderer.uploads == uploads, "\(renderer.uploads - uploads) put up again")
        #expect(second.pixels == first.pixels)
        // Shown again, they're the canvas's own and no longer rest.
        #expect(renderer.restingBytes == 0)
        second.canvas.removeFromSuperview()

        // Short of memory, they go; the next frame makes them anew, and looks the same.
        #expect(renderer.restingBytes > 0)
        renderer.releaseUnderPressure(critical: false)
        #expect(renderer.restingBytes == 0)
        try Self.elsewhere()
        let third = try Self.show(session)
        #expect(renderer.uploads > uploads && third.pixels == first.pixels)
        third.canvas.removeFromSuperview()
        renderer.releaseUnderPressure(critical: true)
    }

    /// More than may rest: that much is kept, and all of it for a while, so coming back at once is as quick as ever.
    @Test func pastTheLimitOnlyThatMuchRests() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        renderer.releaseUnderPressure(critical: true)
        let limit = renderer.restingLimit
        defer { renderer.restingLimit = limit }
        let session = try await Self.session(layers: 12), first = try Self.show(session), all = renderer.uploads
        renderer.restingLimit = 5_000_000
        first.canvas.removeFromSuperview()
        let rested = renderer.restingBytes
        #expect(rested > 0 && rested <= renderer.restingLimit)
        var uploads = renderer.uploads
        let atOnce = try Self.show(session)
        #expect(renderer.uploads == uploads && atOnce.pixels == first.pixels)
        atOnce.canvas.removeFromSuperview()
        try Self.elsewhere()
        uploads = renderer.uploads
        let later = try Self.show(session)
        #expect(later.pixels == first.pixels)
        #expect(renderer.uploads > uploads && renderer.uploads - uploads < all, "some of them were kept")
        later.canvas.removeFromSuperview()
        renderer.releaseUnderPressure(critical: true)
    }

    /// A picture changed while its tab was away is drawn as it is now, and one that's gone isn't kept from going.
    @Test func whatRestsIsForThatPictureAlone() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        renderer.releaseUnderPressure(critical: true)
        let session = try await Self.session(layers: 3)
        let first = try Self.show(session)
        first.canvas.removeFromSuperview()
        session.document?.layers[1].asset = try { let image = try Self.photo(880, 590, seed: 9); return ImportedImage(image: image, thumbnail: image, name: "Other") }()
        let second = try Self.show(session)
        #expect(second.pixels != first.pixels)
        second.canvas.removeFromSuperview()
        renderer.releaseUnderPressure(critical: true)
        let anew = try Self.show(session)
        #expect(anew.pixels == second.pixels)
        anew.canvas.removeFromSuperview()
        renderer.releaseUnderPressure(critical: true)

        weak var picture: CGImage?
        try autoreleasepool {
            let image = try Self.photo(400, 300, seed: 4)
            picture = image
            #expect(renderer.image(image, level: 1) != nil)
            renderer.rest(from: renderer.currentFrame)
            // The full size, there only to make it smaller, goes with the frame.
            renderer.endFrame()
            #expect(renderer.holds(image, level: 1) && !renderer.holds(image, level: 0))
        }
        #expect(picture == nil && renderer.restingBytes > 0)
        renderer.rest(from: -1)
        #expect(renderer.restingBytes == 0, "its texture goes with it")
    }

    /// A canvas that goes while another has a picture ready for the same frame takes nothing from it.
    @Test func anothersPictureStaysReady() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let image = try Self.photo(800, 600, seed: 2)
        await renderer.send(image, level: 1)
        let sent = renderer.cachedLevels(of: image), uploads = renderer.uploads
        #expect(sent == [1])
        renderer.rest(from: renderer.currentFrame)
        #expect(renderer.holds(image, level: 1) && renderer.cachedLevels(of: image) == sent)
        #expect(renderer.image(image, level: 1) != nil && renderer.uploads == uploads && renderer.cachedLevels(of: image) == sent)
        renderer.release(image)
        #expect(renderer.cachedLevels(of: image).isEmpty)
    }

    /// Bytes that go straight into a texture are the ones a copy of the picture would have put there.
    @Test func aPictureGoesUpAsItsCopyWould() throws {
        for (width, height, seed) in [(1, 1, 3), (37, 21, 1), (333, 210, 2), (640, 480, 3)] {
            let image = try Self.photo(width, height, seed: seed), part = try #require(Self.photo(width + 40, height + 9, seed: seed).cropping(to: CGRect(x: 11, y: 4, width: width, height: height)))
            #expect(GPUCanvasRenderer.plainPixels(of: image) != nil)
            // A part of a larger picture may not give its bytes; it's copied then.
            for picture in [image, part] {
                guard let data = GPUCanvasRenderer.plainPixels(of: picture) as Data? else { continue }
                let copy = try BrushRaster.copy(picture), start = try #require(copy.data)
                for y in 0..<height {
                    let row = data[data.startIndex + y * picture.bytesPerRow..<data.startIndex + y * picture.bytesPerRow + width * 4]
                    #expect(row == Data(bytes: start + y * copy.bytesPerRow, count: width * 4))
                }
            }
        }
        let gray = try #require(BrushRaster.context(width: 20, height: 20, mask: true).makeImage()), deep = try #require(DeepLayer.context(width: 20, height: 20).makeImage())
        #expect(GPUCanvasRenderer.plainPixels(of: gray) == nil && GPUCanvasRenderer.plainPixels(of: deep) == nil)
        let other = CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        let wide = try #require(other?.makeImage())
        #expect(GPUCanvasRenderer.plainPixels(of: wide) == nil)
    }
}
