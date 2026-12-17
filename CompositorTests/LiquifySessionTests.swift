import AppKit
import Testing
@testable import Compositor

/// Liquify across strokes, through the editor (see `LiquifySession`): what Reconstruct, Restore All, Smooth and the
/// freeze mask do with what earlier strokes moved, and that anything else changing the layer starts the session over.
@MainActor struct LiquifySessionTests {
    /// Checks and stripes, so any move shows.
    private func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: 300, height: 200, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<200 { for x in 0..<300 {
            let i = y * context.bytesPerRow + x * 4
            data[i] = UInt8(x * 255 / 300); data[i + 1] = UInt8(y * 255 / 200)
            data[i + 2] = (x / 8 + y / 8) % 2 == 0 ? 230 : 30; data[i + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: context.bytesPerRow * context.height))
    }

    private func editor(_ image: CGImage) -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.diameter = 120
        session.brushSettings.hardness = 0.3
        session.brushSettings.opacity = 0.8
        return session
    }

    /// One stroke of `mode` through `points`, held still `holds` dabs at the end.
    private func stroke(_ session: EditorSession, _ mode: LiquifyMode, _ points: [CGPoint], holds: Int = 0) {
        session.brushSettings.liquify = mode
        session.beginBrush(at: points[0])
        for point in points.dropFirst() { session.continueBrush(at: point) }
        for _ in 0..<holds { session.warpStroke?.hold() }
        session.finishBrushImmediately()
    }

    private func layer(_ session: EditorSession) throws -> [UInt8] { try bytes(try #require(session.activeLayer?.asset?.image)) }

    private func distance(_ a: [UInt8], _ b: [UInt8]) -> Int { zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) } }

    private let across = stride(from: 60.0, through: 240, by: 4).map { CGPoint(x: $0, y: 100) }

    @Test func reconstructPutsPixelsBack() throws {
        guard MetalWarp.pipelines != nil else { return }
        let image = try photo()
        let session = editor(image)
        stroke(session, .push, across)
        let pushed = try layer(session)
        #expect(distance(pushed, try bytes(image)) > 100_000)
        // Held over the middle of where the push went, Reconstruct brings it back.
        stroke(session, .reconstruct, [CGPoint(x: 150, y: 100)], holds: 120)
        let reconstructed = try layer(session)
        // How far the brush's core, 25 pixels round where it was held, is from the original.
        let original = try bytes(image)
        var core: [Int] = []
        for y in 75...125 { for x in 125...175 where (x - 150) * (x - 150) + (y - 100) * (y - 100) <= 625 { core.append((y * 300 + x) * 4) } }
        func off(_ pixels: [UInt8]) -> Int {
            var total = 0
            for i in core { for channel in 0..<3 { total += abs(Int(pixels[i + channel]) - Int(original[i + channel])) } }
            return total
        }
        let before = off(pushed), after = off(reconstructed)
        #expect(after < before / 20, "the brush's core went from \(before) off the original to \(after)")
    }

    @Test func restoreAllPutsEverythingBackInOneStep() throws {
        guard MetalWarp.pipelines != nil else { return }
        let image = try photo()
        let session = editor(image)
        stroke(session, .push, across)
        stroke(session, .push, stride(from: 40.0, through: 160, by: 4).map { CGPoint(x: 150, y: $0) })
        let pushed = try layer(session)
        #expect(session.canRestoreLiquify)
        session.restoreLiquify()
        #expect(try layer(session) == bytes(image), "the layer is as it was before Liquify")
        #expect(!session.canRestoreLiquify)
        session.undo()
        #expect(try layer(session) == pushed, "one undo brings both strokes back")
    }

    @Test func theFreezeMaskHoldsStillUntilThawed() throws {
        guard MetalWarp.pipelines != nil else { return }
        let image = try photo()
        let session = editor(image)
        session.brushSettings.hardness = 0.9
        session.brushSettings.opacity = 1
        // Paint the right third frozen, well past where the push will reach.
        for y in stride(from: 0.0, through: 200, by: 40) {
            stroke(session, .freezeMask, stride(from: 220.0, through: 300, by: 10).map { CGPoint(x: $0, y: y) }, holds: 4)
        }
        // The frozen part shows in red: on the overlay's right, not its left, every row alike.
        let overlay = try #require(session.currentLiquifySession?.frozenOverlay)
        let red = try bytes(overlay)
        let columns = overlay.width
        func alpha(_ x: Int, _ y: Int) -> UInt8 { red[(y * columns + x) * 4 + 3] }
        #expect(alpha(columns - 3, overlay.height / 4) > 100 && alpha(columns - 3, overlay.height * 3 / 4) > 100)
        #expect(alpha(columns / 4, overlay.height / 2) == 0)
        #expect(try layer(session) == bytes(image), "painting the mask moves nothing")
        session.brushSettings.hardness = 0.3
        session.brushSettings.opacity = 0.8
        stroke(session, .push, stride(from: 120.0, through: 200, by: 4).map { CGPoint(x: $0, y: 100) })
        let pushed = try layer(session), original = try bytes(image)
        var frozen = 0, free = 0
        for y in 0..<200 { for x in 0..<300 where (0..<3).contains(where: { pushed[(y * 300 + x) * 4 + $0] != original[(y * 300 + x) * 4 + $0] }) {
            if x >= 250 { frozen += 1 } else if x < 200 { free += 1 }
        } }
        #expect(frozen == 0, "\(frozen) frozen pixels moved")
        #expect(free > 1000)
        #expect(session.canThawLiquify)
        session.thawLiquify()
        #expect(session.currentLiquifySession?.frozenOverlay == nil)
        stroke(session, .push, stride(from: 200.0, through: 280, by: 4).map { CGPoint(x: $0, y: 100) })
        let thawed = try layer(session)
        let row = (250..<300).map { (100 * 300 + $0) * 4 }
        let movedAgain = row.contains { thawed[$0] != pushed[$0] }
        #expect(movedAgain, "thawed, it moves again")
    }

    /// Undo changes the layer behind the session's back: the next stroke starts a new session from the layer as it is,
    /// so Reconstruct has nothing to put back.
    @Test func anUndoStartsTheSessionOver() throws {
        guard MetalWarp.pipelines != nil else { return }
        let image = try photo()
        let session = editor(image)
        stroke(session, .push, across)
        let first = try #require(session.liquifySession)
        session.undo()
        #expect(session.currentLiquifySession == nil)
        stroke(session, .reconstruct, [CGPoint(x: 150, y: 100)], holds: 30)
        #expect(session.liquifySession !== first)
        #expect(try layer(session) == bytes(image))
    }

    /// The mesh bends where the pixels moved, and nowhere else.
    @Test func theMeshFollowsThePixels() throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = editor(try photo())
        stroke(session, .push, across)
        session.setLiquifyMesh(true)
        let mesh = try #require(session.currentLiquifySession?.mesh)
        // The grid's points lie 6 pixels apart (300 / 48, rounded), the last row and column at the canvas's edge.
        var bent = 0, straight = 0
        for row in 0..<mesh.rows { for column in 0..<mesh.columns {
            let point = mesh.points[row * mesh.columns + column]
            let x = min(Double(column) * 6, 299), y = min(Double(row) * 6, 199)
            let moved = hypot(point.x - x, point.y - y)
            if moved > 2 { bent += 1 }
            if abs(y - 100) > 80 || x < 10 || x > 295, moved < 0.01 { straight += 1 }
        } }
        #expect(bent > 10, "points near the stroke moved: \(bent)")
        #expect(straight > 50, "points far from it stayed: \(straight)")
    }

    /// Smooth evens out a zigzag the pushes left: the mesh's kinks get smaller.
    @Test func smoothEvensOutKinks() throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = editor(try photo())
        session.brushSettings.diameter = 60
        for (index, x) in stride(from: 90.0, through: 210, by: 30).enumerated() {
            let way: Double = index % 2 == 0 ? 1 : -1
            stroke(session, .push, stride(from: 70.0, through: 130, by: 3).map { CGPoint(x: x, y: 100 + way * ($0 - 100)) })
        }
        session.setLiquifyMesh(true)
        func kinks() throws -> Double {
            let mesh = try #require(session.currentLiquifySession?.mesh)
            var total = 0.0
            for row in 0..<mesh.rows { for column in 1..<(mesh.columns - 1) {
                let a = mesh.points[row * mesh.columns + column - 1], b = mesh.points[row * mesh.columns + column]
                let c = mesh.points[row * mesh.columns + column + 1]
                total += hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y)
            } }
            return total
        }
        let before = try kinks()
        session.brushSettings.diameter = 200
        stroke(session, .smooth, [CGPoint(x: 150, y: 100)], holds: 40)
        let after = try kinks()
        #expect(after < before * 0.8, "kinks went from \(before) to \(after)")
    }
}
