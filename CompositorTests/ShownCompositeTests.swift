import AppKit
import Testing
@testable import Compositor

/// The picture of all layers Clone Stamp copies from (`ShownComposite`), and the one an AI request sends: made off the main
/// thread, once for a document as it stands, and never used for another.
@MainActor
struct ShownCompositeTests {
    private static let width = 160, height = 100

    private func picture(_ red: Int, _ green: Int, _ blue: Int, width: Int = Self.width, height: Int = Self.height) throws -> CGContext {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * context.bytesPerRow + x * 4
            bytes[at] = UInt8((x * red + y * 3) % 256); bytes[at + 1] = UInt8((x + y * green) % 256); bytes[at + 2] = UInt8((x * y + blue) % 256)
            bytes[at + 3] = 255
        } }
        return context
    }

    /// A photo, an Invert layer and a patch, with an empty layer active above them and Clone Stamp set to copy them all
    /// from (40, 30).
    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let photo = try #require(try picture(5, 2, 40).makeImage()), patch = try #require(try picture(9, 7, 90, width: 90, height: 70).makeImage())
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        session.addAdjustment(.invert, opensEditor: false)
        session.insert(ImportedImage(image: patch, thumbnail: patch, name: "Patch"))
        session.document?.layers[2].opacity = 0.6
        session.addBlankLayer()
        session.selectTool(.cloneStamp)
        session.cloneSettings.sampleAllLayers = true
        session.cloneSettings.aligned = false
        session.brushSettings = BrushSettings(diameter: 10, hardness: 1, red: 0, green: 0, blue: 0)
        session.setCloneSource(CGPoint(x: 40, y: 30))
        return session
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * context.height))
    }

    /// The canvas as its own drawing shows it now.
    private func shown(_ session: EditorSession) throws -> [UInt8] {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        session.drawLiveComposite(try #require(session.document), in: context)
        return try bytes(try #require(context.makeImage()))
    }

    private func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [Int] { (0..<4).map { Int(bytes[(y * Self.width + x) * 4 + $0]) } }

    /// A click at `point`, and whether it left there what showed at the source before it.
    private func stamp(_ session: EditorSession, at point: CGPoint) async throws -> Bool {
        let before = try shown(session)
        session.beginBrush(at: point)
        await session.finishBrush()
        #expect(session.brushError == nil)
        let after = try shown(session)
        return (-3...3).allSatisfy { d in
            zip(pixel(after, Int(point.x) + d, Int(point.y)), pixel(before, 40 + d, 30)).allSatisfy { abs($0 - $1) <= 1 }
        }
    }

    @Test func aPressCopiesWhatShowsWhenItIsMade() async throws {
        let session = try session()
        // Before anything was prepared.
        #expect(try await stamp(session, at: CGPoint(x: 100, y: 60)))
        // Prepared, and used.
        let first = try #require(session.shownSnapshot())
        for _ in 0..<200 where session.shownComposite.picture(of: first) == nil { try await Task.sleep(for: .milliseconds(10)) }
        let kept = try #require(session.shownComposite.picture(of: first)), state = session.shownComposite.state
        #expect(try bytes(kept) == shown(session))
        #expect(session.shownComposite.pictureNow(of: try #require(session.shownSnapshot())) === kept && session.shownComposite.state == state)
        // Undone and changed another way, there are as many steps to undo as before, and another picture.
        session.selectLayer(session.document?.layers[2].id)
        session.setSelectedLayersOpacity(0.3)
        let count = session.history.undoCount
        _ = session.shownComposite.pictureNow(of: try #require(session.shownSnapshot()))
        session.undo()
        session.setSelectedLayersOpacity(0.9)
        #expect(session.history.undoCount == count)
        session.selectLayer(session.document?.layers[3].id)
        #expect(try await stamp(session, at: CGPoint(x: 120, y: 80)))
        // A blend mode only being tried is what shows.
        let patch = try #require(session.document?.layers[2].id)
        session.selectLayer(patch)
        let plain = session.shownComposite.pictureNow(of: try #require(session.shownSnapshot()))
        session.previewBlendMode(.difference, for: patch)
        let tried = session.shownComposite.pictureNow(of: try #require(session.shownSnapshot()))
        #expect(tried !== plain)
        #expect(try bytes(try #require(tried)) == shown(session))
    }

    /// The pointer over the canvas has the picture made, off the main thread; a press before it is there waits for it.
    @Test func hoveringMakesItInTheBackground() async throws {
        let session = try session()
        session.setCloneSource(CGPoint(x: 40, y: 30))
        let asset = try #require(session.document?.layers[0].asset), held = try HeldImage(try BrushRaster.copy(asset.image))
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = canvas
        defer { NSCursor.setHiddenUntilMouseMoves(false); NSCursor.arrow.set() }
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.zoom(to: 1)
        canvas.synchronizeDisplay()
        #expect(session.shownComposite.state == 0)
        func hover(_ x: CGFloat, _ y: CGFloat) throws {
            canvas.mouseMoved(with: try #require(NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }
        // Without a source there is nothing to preview, and what a press will copy is made all the same.
        session.cloneSource = nil
        let before = try shown(session)
        session.document?.layers[0].asset = ImportedImage(image: held.image, thumbnail: asset.thumbnail, name: asset.name)
        let release = Task.detached { try await Task.sleep(for: .seconds(6)); held.letGo() }
        let start = ContinuousClock.now
        for x in 0..<12 { try hover(20 + CGFloat(x) * 5, 50) }
        #expect(ContinuousClock.now - start < .seconds(4), "the main thread waited for the picture")
        #expect(session.shownComposite.state == 1, "one picture, however far the pointer moves")
        #expect(session.shownComposite.picture(of: try #require(session.shownSnapshot())) == nil, "still being made")
        // Pressed now, the stroke waits for it.
        Task.detached { try? await Task.sleep(for: .milliseconds(200)); held.letGo() }
        session.setCloneSource(CGPoint(x: 40, y: 30))
        session.beginBrush(at: CGPoint(x: 100, y: 60))
        release.cancel()
        #expect(session.shownComposite.state == 1)
        await session.finishBrush()
        #expect(zip(pixel(try shown(session), 100, 60), pixel(before, 40, 30)).allSatisfy { abs($0 - $1) <= 1 })
        // Another tool doesn't need it kept.
        session.selectTool(.brush)
        canvas.synchronizeDisplay()
        try hover(30, 30)
        #expect(!session.shownComposite.isKept)
    }

    /// An AI request takes the layers as they are when it is asked for, and composites them away from the main thread.
    @Test func anAIRequestIsCompositedInTheBackground() async throws {
        let session = try session()
        session.selectLayer(session.document?.layers[1].id)
        let asset = try #require(session.document?.layers[0].asset), held = try HeldImage(try BrushRaster.copy(asset.image))
        // Under the active layer: the patch above it stays out.
        let document = try #require(session.document)
        var below = document
        below.layers.removeLast(2)
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        session.drawLiveComposite(below, in: context)
        let expected = try bytes(try #require(context.makeImage()))

        session.document?.layers[0].asset = ImportedImage(image: held.image, thumbnail: asset.thumbnail, name: asset.name)
        let release = Task.detached { try await Task.sleep(for: .seconds(6)); held.letGo() }
        let start = ContinuousClock.now
        let prepared = try AIGeneration.shared.prepare(.expand, prompt: "", expansion: AIEdges(top: 0, left: 0, bottom: 0, right: 40),
                                                       session: session, document: try #require(session.document))
        let fill = try AIGeneration.shared.prepare(.background, prompt: "Sky", expansion: AIEdges(top: 0, left: 0, bottom: 0, right: 0),
                                                   session: session, document: try #require(session.document))
        #expect(ContinuousClock.now - start < .seconds(4), "the main thread waited for the picture")
        release.cancel()
        held.letGo()
        #expect(prepared.region == CGRect(x: 0, y: 0, width: Self.width + 40, height: Self.height))
        let sent = try await Task.detached { try SnapshotCompositor.composite(fill.layers) }.value
        #expect(try bytes(sent) == expected)
    }
}
