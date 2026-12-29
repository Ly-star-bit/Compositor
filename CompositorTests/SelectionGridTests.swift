import AppKit
import Testing
@testable import Compositor

/// Outlines along pixel edges (Magic Wand, Color Range) are grown, shrunk, inverted and combined as pixels: the same
/// pixels as path arithmetic gives, without the seconds it took.
@MainActor @Suite(.serialized)
struct SelectionGridTests {
    private static let width = 240, height = 160
    private static let canvas = CGRect(x: 0, y: 0, width: width, height: height)

    /// Patches with ragged edges, holes, islands, single pixels, corners that only touch, and pixels along the canvas's edge.
    private static func mask(seed: UInt64) -> [UInt8] {
        var state = seed
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state ^ (state >> 29)) >> 40) / Double(1 << 24)
        }
        let (a, b, c) = (next() * 6, next() * 6, next() * 6)
        return (0..<width * height).map { index in
            let x = Double(index % width), y = Double(index / width)
            let patch = sin(x / 17 + a) + cos(y / 13 + b) + sin((x + y) / 29 + c)
            return patch + (next() - 0.5) * 2.4 > 0.35 ? 255 : 0
        }
    }
    private func selection(seed: UInt64) throws -> DocumentSelection {
        DocumentSelection(path: try #require(try MagicWand.outline(of: Self.mask(seed: seed), width: Self.width, height: Self.height)))
    }
    private func session(_ selection: DocumentSelection?) -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height, emptyLayer: true)
        session.document?.selection = selection
        return session
    }

    /// As it was done before, with paths alone.
    private enum ByPaths {
        static func resized(_ path: CGPath, by delta: CGFloat) -> CGPath {
            let band = path.copy(strokingWithWidth: abs(delta) * 2, lineCap: .butt, lineJoin: .miter, miterLimit: 3)
            return (delta > 0 ? path.union(band, using: .winding).intersection(CGPath(rect: canvas, transform: nil), using: .winding)
                : path.subtracting(band, using: .winding)).withoutSlivers
        }
        static func inverted(_ path: CGPath) -> CGPath { CGPath(rect: canvas, transform: nil).subtracting(path, using: .winding).withoutSlivers }
        static func combined(_ path: CGPath, _ shape: CGPath, _ mode: SelectionMode) -> CGPath {
            let clipped = shape.intersection(CGPath(rect: canvas, transform: nil), using: .winding)
            return (mode == .add ? path.union(clipped, using: .winding) : path.subtracting(clipped, using: .winding)).withoutSlivers
        }
    }

    /// What a selection covers, 60 pixels past the canvas on every side too.
    private func coverage(_ path: CGPath, antialiased: Bool = true, feather: CGFloat = 0) throws -> [UInt8] {
        var shift = CGAffineTransform(translationX: 60, y: 60)
        let moved = DocumentSelection(path: try #require(path.copy(using: &shift)), antialiased: antialiased, feather: feather)
        let width = Self.width + 120, height = Self.height + 120
        let image = try moved.coverage(width: width, height: height)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: width * height))
    }
    private func expectSame(_ session: EditorSession, _ old: CGPath, _ what: String) throws {
        let now = try #require(session.selection, "\(what): no selection").path
        for (antialiased, feather) in [(true, 0), (false, 0), (true, 3)] as [(Bool, CGFloat)] {
            let a = try coverage(now, antialiased: antialiased, feather: feather), b = try coverage(old, antialiased: antialiased, feather: feather)
            let apart = zip(a, b).filter { $0 != $1 }.count
            #expect(apart == 0, "\(what), antialiased \(antialiased), feather \(feather): \(apart) pixels differ")
        }
        // Worked on as pixels and traced again, not by path arithmetic, which joins the same corners in another order.
        let pixels = try coverage(now, antialiased: false)
        var back = CGAffineTransform(translationX: -60, y: -60)
        let traced = try MagicWand.outline(of: pixels, width: Self.width + 120, height: Self.height + 120)?.copy(using: &back)
        #expect(now == traced ?? CGMutablePath(), "\(what): not traced from its pixels")
    }

    @Test(arguments: [1, 7]) func growingAndShrinkingGiveTheSamePixels(seed: UInt64) throws {
        let start = try selection(seed: seed)
        for amount in [1, 2, 5, 20, 500] {
            let grown = session(start)
            grown.expandSelection(by: amount)
            #expect(grown.brushError == nil && grown.history.undoName == "Expand Selection")
            try expectSame(grown, ByPaths.resized(start.path, by: CGFloat(amount)), "Expand \(amount)")
            let shrunk = session(start)
            shrunk.contractSelection(by: amount)
            #expect(shrunk.history.undoName == "Contract Selection")
            try expectSame(shrunk, ByPaths.resized(start.path, by: -CGFloat(amount)), "Contract \(amount)")
        }
    }

    /// Contracted past its middle, a selection is still one, with nothing in it.
    @Test func shrinkingToNothingLeavesAnEmptySelection() throws {
        let session = session(try selection(seed: 3))
        session.contractSelection(by: 60)
        #expect(session.selection?.isEmpty == true && session.history.undoName == "Contract Selection")
        session.undo()
        #expect(session.selection?.isEmpty == false)
    }

    @Test(arguments: [2, 9]) func inverseAddAndSubtractGiveTheSamePixels(seed: UInt64) throws {
        let start = try selection(seed: seed)
        let inverse = session(start)
        inverse.invertSelection()
        #expect(inverse.history.undoName == "Inverse")
        try expectSame(inverse, ByPaths.inverted(start.path), "Inverse")
        let shapes = [("a box", CGPath(rect: CGRect(x: 40, y: 30, width: 90, height: 70), transform: nil)),
                      ("a box past the canvas", CGPath(rect: CGRect(x: -50, y: 90, width: 170, height: 400), transform: nil)),
                      ("a box off the canvas", CGPath(rect: CGRect(x: 300, y: 10, width: 40, height: 40), transform: nil)),
                      ("another wand's", try selection(seed: seed + 20).path)]
        for (name, shape) in shapes {
            for mode in [SelectionMode.add, .subtract] {
                let session = session(start)
                session.applySelection(shape, mode: mode, name: "Rectangular Marquee")
                try expectSame(session, ByPaths.combined(start.path, shape, mode), "\(mode.rawValue) \(name)")
            }
            // The other way round: a detailed outline onto a simple one.
            let box = CGPath(rect: CGRect(x: 100, y: 20, width: 120, height: 100), transform: nil)
            if name == "another wand's" {
                for mode in [SelectionMode.add, .subtract] {
                    let session = session(DocumentSelection(path: box))
                    session.applySelection(shape, mode: mode, name: "Magic Wand")
                    try expectSame(session, ByPaths.combined(box, shape, mode), "\(mode.rawValue) \(name) to a box")
                }
            }
        }
    }

    /// A selection moved partly off the canvas keeps what lies there, as it does with paths.
    @Test func whatLiesPastTheCanvasIsKept() throws {
        let session = session(try selection(seed: 5))
        #expect(session.beginSelectionMove())
        session.moveSelection(by: CGSize(width: -45, height: 38))
        session.endSelectionMove()
        let moved = try #require(session.selection), box = CGPath(rect: CGRect(x: 30, y: 60, width: 90, height: 60), transform: nil)
        func check(_ what: String, _ old: CGPath, _ act: () -> Void) throws {
            session.document?.selection = moved
            act()
            try expectSame(session, old, what)
        }
        try check("Contract", ByPaths.resized(moved.path, by: -1)) { session.contractSelection(by: 1) }
        try check("Expand", ByPaths.resized(moved.path, by: 3)) { session.expandSelection(by: 3) }
        try check("Inverse", ByPaths.inverted(moved.path)) { session.invertSelection() }
        try check("Add", ByPaths.combined(moved.path, box, .add)) { session.applySelection(box, mode: .add, name: "Add") }
        try check("Subtract", ByPaths.combined(moved.path, box, .subtract)) { session.applySelection(box, mode: .subtract, name: "Subtract") }
    }

    /// Expand, Contract and Inverse keep the edge's feather and smoothing; adding and taking away start with a hard edge.
    @Test func edgeSettingsStayAsTheyWere() throws {
        var start = try selection(seed: 4)
        start.feather = 6
        start.antialiased = false
        let box = CGPath(rect: CGRect(x: 40, y: 30, width: 90, height: 70), transform: nil)
        for (name, act) in [("Expand", { $0.expandSelection(by: 2) }), ("Contract", { $0.contractSelection(by: 1) }),
                            ("Inverse", { $0.invertSelection() })] as [(String, (EditorSession) -> Void)] {
            let session = session(start)
            act(session)
            #expect(session.selection?.feather == 6 && session.selection?.antialiased == false, "\(name)")
        }
        let session = session(start)
        session.applySelection(box, mode: .add, name: "Add")
        #expect(session.selection?.feather == 0 && session.selection?.antialiased == session.selectionAntialiased)
    }

    /// A lasso or an ellipse keeps its own smooth edge, whatever it's added to: pixels would make steps of it.
    @Test func aCurvedOutlineStaysSmooth() throws {
        let start = try selection(seed: 6)
        let ellipse = CGPath(ellipseIn: CGRect(x: 50.5, y: 30.25, width: 100, height: 80), transform: nil)
        let slanted = CGMutablePath()
        slanted.addLines(between: [CGPoint(x: 20, y: 20), CGPoint(x: 200, y: 47), CGPoint(x: 90, y: 140)])
        slanted.closeSubpath()
        for shape in [ellipse, slanted] {
            for mode in [SelectionMode.add, .subtract] {
                #expect(SelectionGrid.combined(start.path, shape, adding: mode == .add, canvas: Self.canvas) == nil)
                let session = session(start)
                session.applySelection(shape, mode: mode, name: "Lasso")
                // SelectionTiles combines them; only the shape's edge can differ, by how the curve is drawn.
                let now = try coverage(#require(session.selection).path), old = try coverage(ByPaths.combined(start.path, shape, mode))
                #expect(now.contains { $0 > 0 && $0 < 255 }, "\(mode.rawValue): the edge has steps")
                let apart = zip(now, old).map { abs(Int($0) - Int($1)) }.max() ?? 0
                #expect(apart <= (shape === ellipse ? 80 : 1), "\(mode.rawValue): \(apart) levels apart")
            }
        }
    }
}
