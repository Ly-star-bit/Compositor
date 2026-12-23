import AppKit
import Testing
@testable import Compositor

/// Select › Color Range: results keep coming while a slider moves, and the last change is the one that stays.
@MainActor @Suite(.serialized)
struct ColorRangeTests {
    private static let width = 480, height = 320

    /// A page of soft noise over a gradient, on which every Fuzziness selects something else.
    private func session() throws -> EditorSession {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var state: UInt64 = 5
        for index in 0..<Self.width * Self.height {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let value = index % Self.width * 200 / Self.width + Int(state >> 59)
            for channel in 0..<3 { pixels[index * 4 + channel] = UInt8(value + channel * 8) }
            pixels[index * 4 + 3] = 255
        }
        let image = try #require(context.makeImage()), session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        session.insert(ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Noise"))
        return session
    }
    private func open(_ session: EditorSession) async throws -> ColorRangeEdit {
        await session.beginColorRange()
        return try #require(session.colorRange)
    }
    private struct Late: Error {}
    /// Gives up after a while, so that nothing coming fails the test rather than holding it.
    private func wait(_ what: String, until done: () -> Bool) async throws {
        let start = ContinuousClock.now
        while !done() {
            guard start.duration(to: .now) < .seconds(10) else { Issue.record("\(what) never came"); throw Late() }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    /// What `fuzziness` selects when nothing else was asked for.
    private func expected(_ fuzziness: Double) async throws -> CGPath {
        let session = try session(), edit = try await open(session)
        edit.fuzziness = fuzziness
        session.sampleColorRange(at: CGPoint(x: 200, y: 100), shift: false, option: false)
        try await wait("the selection") { session.selection != nil }
        return try #require(session.selection).path
    }

    /// Every turn brings another change, as a slider being dragged does, before the one before it can be done.
    @Test func resultsComeWhileTheSliderMoves() async throws {
        let session = try session(), edit = try await open(session)
        session.sampleColorRange(at: CGPoint(x: 200, y: 100), shift: false, option: false)
        var seen: [CGPath] = [], step = 0
        try await wait("a result while dragging") {
            step += 1
            edit.fuzziness = 5 + Double(step % 120)
            session.updateColorRange()
            if let path = session.selection?.path, seen.last !== path { seen.append(path) }
            return seen.count >= 4
        }
        #expect(edit.preview != nil)
        edit.fuzziness = 33
        session.updateColorRange()
        let last = try await expected(33)
        try await wait("the last value's selection") { session.selection?.path == last }
        // And nothing older comes after it.
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.selection?.path == last)
        session.cancelColorRange()
        #expect(session.selection == nil && session.colorRange == nil)
    }

    /// OK while a change is still being worked out keeps that change's selection, as one step.
    @Test func okayWaitsForTheLastChange() async throws {
        let session = try session(), edit = try await open(session), steps = session.history.undoCount
        session.sampleColorRange(at: CGPoint(x: 200, y: 100), shift: false, option: false)
        try await wait("the first selection") { session.selection != nil }
        edit.fuzziness = 80
        session.updateColorRange()
        edit.fuzziness = 21
        session.updateColorRange()
        session.commitColorRange()
        try await wait("the panel's closing") { session.colorRange == nil }
        #expect(session.selection?.path == (try await expected(21)))
        #expect(session.history.undoCount == steps + 1 && session.history.undoName == "Color Range")
        session.undo()
        #expect(session.selection == nil)
    }

    @Test func cancelAndClosingLeaveNothingBehind() async throws {
        let session = try session()
        session.selectAll()
        let before = session.selection, steps = session.history.undoCount
        _ = try await open(session)
        session.sampleColorRange(at: CGPoint(x: 200, y: 100), shift: false, option: false)
        session.cancelColorRange()
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.selection == before && session.history.undoCount == steps && session.colorRange == nil)
        // OK, then Cancel before it has closed.
        _ = try await open(session)
        session.sampleColorRange(at: CGPoint(x: 200, y: 100), shift: false, option: false)
        session.commitColorRange()
        session.cancelColorRange()
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.selection == before && session.history.undoCount == steps)
        // Another document in the meantime.
        _ = try await open(session)
        session.sampleColorRange(at: CGPoint(x: 200, y: 100), shift: false, option: false)
        session.createDocument(width: 90, height: 60)
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.selection == nil)
    }

    /// With the colors gone the selection there was is back, whatever was under way.
    @Test func withoutColorsTheOldSelectionIsBack() async throws {
        let session = try session()
        session.selectAll()
        let before = session.selection, edit = try await open(session)
        session.sampleColorRange(at: CGPoint(x: 200, y: 100), shift: false, option: false)
        edit.fuzziness = 60
        session.updateColorRange()
        edit.include = []
        session.updateColorRange()
        #expect(session.selection == before && edit.preview == nil)
        try await Task.sleep(for: .milliseconds(300))
        #expect(session.selection == before && edit.preview == nil)
        // Picked again, it goes on.
        session.sampleColorRange(at: CGPoint(x: 300, y: 100), shift: false, option: false)
        try await wait("a new selection") { session.selection != before }
        session.commitColorRange()
        try await wait("the panel's closing") { session.colorRange == nil }
        #expect(session.selection != before && session.history.undoName == "Color Range")
    }

    /// The layers are composited away from the main thread, with the project busy; the panel opens on the document it was
    /// asked for or not at all.
    @Test func openingWaitsForThePicture() async throws {
        let session = try session()
        let opening = Task { await session.beginColorRange() }
        await Task.yield()
        #expect(session.isProjectBusy && session.colorRange == nil)
        await opening.value
        #expect(!session.isProjectBusy && session.colorRange?.image.width == Self.width)
        session.cancelColorRange()
        let other = Task { await session.beginColorRange() }
        await Task.yield()
        session.document = nil
        await other.value
        #expect(!session.isProjectBusy && session.colorRange == nil)
    }
}
