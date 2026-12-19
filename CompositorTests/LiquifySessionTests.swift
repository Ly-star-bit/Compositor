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

    /// The mesh reaches the canvas's far edges whatever its size: its last row and column lie on them, though the steps
    /// between the others stop short.
    @Test func theMeshReachesTheFarEdges() throws {
        // 6000 / 48 = 125 to a cell: 32 cells across 4000 leave off at 3875, 124 pixels short.
        let grid = LiquifySession.meshGrid(CGSize(width: 4000, height: 6000))
        #expect(grid.step == 125 && grid.columns == 33 && grid.rows == 49)
        let straight = CanvasView.straightMesh(CGSize(width: 4000, height: 6000))
        #expect(straight.columns == 33 && straight.rows == 49 && straight.points.count == 33 * 49)
        #expect(straight.points.first == .zero && straight.points.last == CGPoint(x: 3999, y: 5999))
        #expect(straight.points[32] == CGPoint(x: 3999, y: 0) && straight.points[31] == CGPoint(x: 3875, y: 0))
        // Cells that come out even end on the edge as they did.
        let even = LiquifySession.meshGrid(CGSize(width: 193, height: 97))
        #expect(even.step == 4 && even.columns == 49 && even.rows == 25)
        guard MetalWarp.pipelines != nil else { return }
        // The session's own, read back from the GPU: 300 × 200 in steps of 6.
        let session = editor(try photo())
        stroke(session, .push, across)
        session.setLiquifyMesh(true)
        let mesh = try #require(session.currentLiquifySession?.mesh)
        #expect(mesh.columns == 51 && mesh.rows == 35 && mesh.points.count == 51 * 35)
        let corner = try #require(mesh.points.last)
        #expect(abs(corner.x - 299) < 0.01 && abs(corner.y - 199) < 0.01, "\(corner)")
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

    /// On a canvas bigger than the overlay (which is at most about 1600 pixels across), the red still lies over what's
    /// frozen: only the top-right corner here, not the bottom-right or top-left.
    @Test func theRedLiesOverWhatIsFrozenOnABigCanvas() throws {
        guard MetalWarp.pipelines != nil else { return }
        let context = try BrushRaster.context(width: 2000, height: 1500, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.4, green: 0.5, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 2000, height: 1500))
        let image = try #require(context.makeImage())
        let session = EditorSession()
        session.createDocument(width: 2000, height: 1500)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Big"))
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.diameter = 300
        session.brushSettings.hardness = 0.9
        session.brushSettings.opacity = 1
        for y in stride(from: 0.0, through: 300, by: 100) {
            stroke(session, .freezeMask, stride(from: 1600.0, through: 2000, by: 50).map { CGPoint(x: $0, y: y) }, holds: 3)
        }
        let liquify = try #require(session.liquifyMaskSession)
        let overlay = try #require(liquify.frozenOverlay)
        let rect = liquify.frozenOverlayRect
        let red = try bytes(overlay)
        /// The overlay's alpha over a document point.
        func alpha(_ x: Double, _ y: Double) -> UInt8 {
            let column = Int((x - rect.minX) / rect.width * Double(overlay.width)), row = Int((y - rect.minY) / rect.height * Double(overlay.height))
            return red[(row * overlay.width + column) * 4 + 3]
        }
        #expect(alpha(1900, 100) > 100, "red over the frozen corner")
        #expect(alpha(1900, 1400) == 0, "none at the bottom right")
        #expect(alpha(100, 100) == 0, "none at the top left")
        #expect(alpha(1300, 100) == 0, "none well left of the painted strokes")
        #expect(abs(rect.width - 2000) <= Double(overlay.width) / 1000 * 2 + 2 && abs(rect.height - 1500) <= 4, "it covers the canvas: \(rect)")
    }

    /// The drawing, in a context whose rows run down as the canvas view's do: a red corner of the document lands on the
    /// same corner of the view, scaled as the view shows the document.
    @Test func theOverlayIsDrawnWhereTheMaskIs() throws {
        // A 40 × 30 overlay over a 400 × 300 document, red in its top-right quarter only.
        var pixels = [UInt8](repeating: 0, count: 40 * 30 * 4)
        for y in 0..<15 { for x in 20..<40 { pixels[(y * 40 + x) * 4] = 128; pixels[(y * 40 + x) * 4 + 3] = 128 } }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let red = try #require(CGImage(width: 40, height: 30, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 160,
                                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        // The view shows the document at half size, 10 points in from its corner.
        let view = try BrushRaster.context(width: 220, height: 170, mask: false)
        CanvasView.drawLiquifyOverlays(in: view, toView: CGAffineTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: 10, ty: 10),
                                         red: (red, CGRect(x: 0, y: 0, width: 400, height: 300)), mesh: nil)
        let drawn = try bytes(try #require(view.makeImage()))
        func alpha(_ x: Int, _ y: Int) -> UInt8 { drawn[(y * 220 + x) * 4 + 3] }
        #expect(alpha(180, 30) > 100, "the document's top right, at the view's top right")
        #expect(alpha(180, 140) == 0 && alpha(40, 30) == 0 && alpha(40, 140) == 0, "and nowhere else")
    }

    /// The freeze mask is in the canvas's grid, not the layer's pixels: an undo, or another tool and back, keeps it red,
    /// and the next stroke still leaves the frozen part alone.
    @Test func theFreezeMaskOutlastsAnUndoAndAnotherTool() throws {
        guard MetalWarp.pipelines != nil else { return }
        let image = try photo()
        let session = editor(image)
        session.brushSettings.hardness = 0.9
        session.brushSettings.opacity = 1
        for y in stride(from: 0.0, through: 200, by: 40) {
            stroke(session, .freezeMask, stride(from: 220.0, through: 300, by: 10).map { CGPoint(x: $0, y: y) }, holds: 4)
        }
        session.brushSettings.hardness = 0.3
        session.brushSettings.opacity = 0.8
        stroke(session, .push, stride(from: 60.0, through: 140, by: 4).map { CGPoint(x: $0, y: 100) })
        session.undo()
        #expect(session.liquifyMaskSession?.frozenOverlay != nil, "still red after the undo")
        #expect(session.canThawLiquify)
        session.selectTool(.brush)
        session.selectTool(.blur)
        session.blurMode = .liquify
        #expect(session.liquifyMaskSession?.frozenOverlay != nil, "still red after another tool")
        stroke(session, .push, stride(from: 120.0, through: 200, by: 4).map { CGPoint(x: $0, y: 100) })
        #expect(session.currentLiquifySession?.frozenOverlay != nil, "the new session took it up")
        let pushed = try layer(session), original = try bytes(image)
        var frozen = 0
        for y in 0..<200 { for x in 250..<300 where (0..<3).contains(where: { pushed[(y * 300 + x) * 4 + $0] != original[(y * 300 + x) * 4 + $0] }) {
            frozen += 1
        } }
        #expect(frozen == 0, "\(frozen) frozen pixels moved")
    }
}
