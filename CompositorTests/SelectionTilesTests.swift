import AppKit
import Testing
@testable import Compositor

/// A lasso added to or taken from a detailed selection is worked out only in the tiles its outline runs through: the same
/// selection as path arithmetic over all of it, without a trace of the tiles.
@MainActor @Suite(.serialized)
struct SelectionTilesTests {
    private static let width = 620, height = 430
    private static let canvas = CGRect(x: 0, y: 0, width: width, height: height)

    private struct Random {
        var state: UInt64
        mutating func next(_ low: Double, _ high: Double) -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return low + (high - low) * Double((state ^ (state >> 29)) >> 40) / Double(1 << 24)
        }
    }
    /// Ragged patches with holes and islands; or, `whole`, everything but thousands of small holes, so one outline runs all
    /// the way round the canvas.
    private static func outline(seed: UInt64, whole: Bool = false) throws -> CGPath {
        var random = Random(state: seed)
        let (a, b, c) = (random.next(0, 6), random.next(0, 6), random.next(0, 6))
        let mask = (0..<width * height).map { index -> UInt8 in
            let x = Double(index % width), y = Double(index / width), noise = random.next(-1, 1)
            if whole { return noise > 0.97 && x > 0 && y > 0 && index % width < width - 1 && index / width < height - 1 ? 0 : 255 }
            return sin(x / 37 + a) + cos(y / 33 + b) + sin((x + y) / 59 + c) + noise > 0.35 ? 255 : 0
        }
        return try #require(try MagicWand.outline(of: mask, width: width, height: height))
    }
    private static func lasso(at center: CGPoint, radius: Double, _ random: inout Random) -> CGPath {
        let a = random.next(0, 6), b = random.next(0, 6), path = CGMutablePath()
        path.addLines(between: (0..<180).map { index in
            let angle = Double(index) / 90 * .pi
            let reach = radius * (1 + 0.15 * sin(3 * angle + a) + 0.1 * sin(5 * angle + b) + random.next(-0.03, 0.03))
            return CGPoint(x: center.x + reach * cos(angle), y: center.y + reach * sin(angle))
        })
        path.closeSubpath()
        return path
    }
    /// As it was done before, over the whole outline.
    private static func byPaths(_ path: CGPath, _ shape: CGPath, adding: Bool) -> CGPath {
        let clipped = shape.intersection(CGPath(rect: canvas, transform: nil), using: .winding)
        return (adding ? path.union(clipped, using: .winding) : path.subtracting(clipped, using: .winding)).withoutSlivers
    }

    private func coverage(_ path: CGPath) throws -> [UInt8] {
        let image = try DocumentSelection(path: path).coverage(width: Self.width, height: Self.height)
        let context = try #require(CGContext(data: nil, width: Self.width, height: Self.height, bitsPerComponent: 8, bytesPerRow: Self.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: Self.canvas)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: Self.width * Self.height))
    }
    private func corners(_ path: CGPath) -> [CGPoint] {
        var points: [CGPoint] = []
        path.applyWithBlock { if $0.pointee.type != .closeSubpath { points.append($0.pointee.points[0]) } }
        return points
    }
    /// The same coverage, and no corner that neither outline nor their crossings have, as one left where tiles meet would be.
    private func expectSame(_ now: CGPath, _ old: CGPath, from sources: [CGPath], _ what: String) throws {
        let apart = zip(try coverage(now), try coverage(old)).filter { abs(Int($0) - Int($1)) > 1 }.count
        #expect(apart == 0, "\(what): \(apart) pixels differ")
        struct Cell: Hashable { let x: Int, y: Int }
        var known = Set<Cell>()
        let onCanvas = sources.map { $0.intersection(CGPath(rect: Self.canvas, transform: nil), using: .winding) }
        for point in ([old] + sources + onCanvas).flatMap(corners) {
            let x = Int((point.x * 256).rounded()), y = Int((point.y * 256).rounded())
            for dx in -1...1 { for dy in -1...1 { known.insert(Cell(x: x + dx, y: y + dy)) } }
        }
        let stray = corners(now).filter { !known.contains(Cell(x: Int(($0.x * 256).rounded()), y: Int(($0.y * 256).rounded()))) }
        #expect(stray.isEmpty, "\(what): corners of its own at \(stray.prefix(3))")
    }

    @Test(arguments: [1, 2, 3, 4]) func aLassoGivesTheSameSelection(seed: UInt64) throws {
        var random = Random(state: seed &* 77 &+ 5)
        let start = try Self.outline(seed: seed, whole: seed % 2 == 0)
        for (name, center, radius) in [("inside", CGPoint(x: 300, y: 210), 110.0), ("small", CGPoint(x: 205.3, y: 118.6), 9),
                                       ("over the canvas's edge", CGPoint(x: 10, y: 400), 130), ("nearly everything", CGPoint(x: 310, y: 215), 290)] {
            let shape = Self.lasso(at: center, radius: radius, &random)
            for adding in [true, false] {
                let now = try #require(SelectionTiles.combined(start, shape, adding: adding, canvas: Self.canvas), "\(name): left to path arithmetic")
                try expectSame(now, Self.byPaths(start, shape, adding: adding), from: [start, shape], "\(adding ? "add" : "subtract") \(name)")
            }
        }
    }

    /// Once a lasso has been used the selection has slanted edges of its own, and what follows is still done by tiles, boxes
    /// and ellipses too.
    @Test func whatFollowsStaysTheSame() throws {
        var random = Random(state: 31), path = try Self.outline(seed: 5)
        for step in 0..<6 {
            let center = CGPoint(x: random.next(100, 520), y: random.next(80, 350))
            let shape = step == 3 ? CGPath(rect: CGRect(x: 180, y: 90, width: 210, height: 140), transform: nil)
                : Self.lasso(at: center, radius: random.next(30, 150), &random)
            let now = try #require(SelectionTiles.combined(path, shape, adding: step % 2 == 0, canvas: Self.canvas), "step \(step)")
            try expectSame(now, Self.byPaths(path, shape, adding: step % 2 == 0), from: [path, shape], "step \(step)")
            path = now
        }
        let ellipse = CGPath(ellipseIn: CGRect(x: 200, y: 100, width: 240, height: 180), transform: nil)
        #expect(SelectionTiles.combined(path, ellipse, adding: true, canvas: Self.canvas) != nil)
        // Nothing is left of it, not even a hairline along the canvas's edge.
        let all = CGPath(rect: Self.canvas, transform: nil)
        #expect(SelectionTiles.combined(path, all, adding: false, canvas: Self.canvas)?.isEmpty == true)
    }

    /// The edge along the top of the canvas crosses every column of tiles. The lasso leaves it alone, so it stays one edge.
    @Test func aLongEdgeIsNotCutUp() throws {
        var random = Random(state: 8)
        let start = try Self.outline(seed: 6, whole: true), shape = Self.lasso(at: CGPoint(x: 310, y: 60), radius: 50, &random)
        let now = corners(try #require(SelectionTiles.combined(start, shape, adding: false, canvas: Self.canvas)))
        #expect(now.filter { $0.y == 0 }.count == 2 && now.filter { $0.x == 0 }.count == 2)
    }

    @Test func theLassoUsesItAndUndoes() throws {
        var random = Random(state: 12)
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height, emptyLayer: true)
        let start = DocumentSelection(path: try Self.outline(seed: 7), feather: 4)
        session.document?.selection = start
        let shape = Self.lasso(at: CGPoint(x: 300, y: 200), radius: 90, &random)
        session.applySelection(shape, mode: .subtract, name: "Lasso")
        let selection = try #require(session.selection)
        #expect(selection.path == SelectionTiles.combined(start.path, shape, adding: false, canvas: Self.canvas))
        #expect(selection.feather == 0 && selection.antialiased == session.selectionAntialiased && session.history.undoName == "Lasso")
        #expect(!selection.path.contains(CGPoint(x: 300.5, y: 200.5), using: .winding))
        session.undo()
        #expect(session.selection == start)
    }

    /// Taking away everything leaves a selection with nothing in it; a lasso off the canvas changes nothing. Short outlines
    /// are left to path arithmetic.
    @Test func theEnds() throws {
        let start = try Self.outline(seed: 9)
        func box(_ rect: CGRect) -> CGPath { CGPath(rect: rect, transform: nil) }
        let around = CGMutablePath()
        around.addLines(between: [CGPoint(x: -700, y: 200), CGPoint(x: 300, y: -700), CGPoint(x: 1400, y: 210), CGPoint(x: 310, y: 1200)])
        around.closeSubpath()
        #expect(SelectionTiles.combined(start, around, adding: false, canvas: Self.canvas)?.isEmpty == true)
        #expect(SelectionTiles.combined(start, box(CGRect(x: 700, y: 10, width: 50, height: 50)), adding: true, canvas: Self.canvas) == start)
        #expect(SelectionTiles.combined(box(CGRect(x: 10, y: 10, width: 50, height: 50)), around, adding: true, canvas: Self.canvas) == nil)
    }

    /// A warp can fold a selection over, and the outline of the part turned round runs the other way.
    @Test func aPartWhoseOutlineRunsTheOtherWayIsNoDifferent() throws {
        var random = Random(state: 3)
        for top in stride(from: 60.0, through: 300, by: 30) {
            let base = CGMutablePath()
            // A comb with thousands of teeth, and beside it a band, low enough to pass between the corners of the tiles.
            base.move(to: CGPoint(x: 10, y: 10))
            for tooth in 0..<3000 {
                let y = 10 + Double(tooth) * 0.13
                base.addLine(to: CGPoint(x: 200, y: y)); base.addLine(to: CGPoint(x: 204, y: y + 0.06))
            }
            base.addLine(to: CGPoint(x: 10, y: 400))
            base.closeSubpath()
            base.addLines(between: [CGPoint(x: 230.3, y: top), CGPoint(x: 230.3, y: top + 70), CGPoint(x: 600.3, y: top + 70), CGPoint(x: 600.3, y: top)])
            base.closeSubpath()
            for x in [290.0, 380, 470] {
                let shape = Self.lasso(at: CGPoint(x: x, y: top + 60), radius: 25, &random)
                for adding in [true, false] {
                    // It may be left to path arithmetic, but not be wrong.
                    guard let now = SelectionTiles.combined(base, shape, adding: adding, canvas: Self.canvas) else { continue }
                    let apart = zip(try coverage(now), try coverage(Self.byPaths(base, shape, adding: adding))).count { abs(Int($0) - Int($1)) > 8 }
                    #expect(apart == 0, "\(adding ? "add" : "subtract") at \(x), \(top): \(apart) pixels differ")
                }
            }
        }
    }
}
