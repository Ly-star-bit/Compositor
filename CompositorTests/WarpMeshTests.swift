import AppKit
import Testing
@testable import Compositor

@MainActor
struct WarpMeshTests {
    let transform = LayerTransform(origin: .zero, size: CGSize(width: 90, height: 90))

    private func close(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 1e-6) -> Bool { hypot(a.x - b.x, a.y - b.y) <= tolerance }

    /// The grid as it starts: straight lines through sixteen anchors, each handle a third of the way to the next.
    @Test func theGridStartsAsStraightLinesThroughSixteenAnchors() {
        let mesh = WarpMesh()
        #expect(!mesh.changed)
        let grid = mesh.grid(transform, divisions: 3)
        for i in 0..<16 {
            #expect(close(grid[i], transform.point(CGPoint(x: Double(i % 4) / 3, y: Double(i / 4) / 3))))
        }
        let controls = mesh.controls(transform)
        #expect(controls.count == 80)
        // Anchor 5's four handles: left, right, up and down, ten pixels out (a third of the thirty between anchors).
        #expect(close(controls[WarpMesh.handle(5, 0)], CGPoint(x: 20, y: 30)))
        #expect(close(controls[WarpMesh.handle(5, 1)], CGPoint(x: 40, y: 30)))
        #expect(close(controls[WarpMesh.handle(5, 2)], CGPoint(x: 30, y: 20)))
        #expect(close(controls[WarpMesh.handle(5, 3)], CGPoint(x: 30, y: 40)))
        // A corner has no line beyond it: its outward handles are not there to take.
        #expect(!WarpMesh.exists(WarpMesh.handle(0, 0)) && !WarpMesh.exists(WarpMesh.handle(0, 2)))
        #expect(WarpMesh.exists(WarpMesh.handle(0, 1)) && WarpMesh.exists(WarpMesh.handle(0, 3)))
        #expect(WarpMesh.opposite(WarpMesh.handle(5, 1)) == WarpMesh.handle(5, 0))
        #expect(WarpMesh.opposite(WarpMesh.handle(5, 2)) == WarpMesh.handle(5, 3))
        #expect(WarpMesh.opposite(WarpMesh.handle(0, 1)) == nil)
    }

    /// A handle bends the line through its anchor; the handle opposite turns with it, so the line stays smooth there.
    @Test func aHandleBendsTheLineThroughItsAnchorAndItsOppositeFollows() {
        let mesh = WarpMesh().moved(WarpMesh.handle(5, 1), by: .init(0, -20), in: transform)
        #expect(mesh.changed)
        let grid = mesh.grid(transform, divisions: 48)
        // The anchors hold their places.
        #expect(close(grid[16 * 49 + 16], CGPoint(x: 30, y: 30)))
        #expect(close(grid[16 * 49 + 32], CGPoint(x: 60, y: 30)))
        // The stretch toward anchor 6 arches up by 7.5: a cubic Bézier carries three eighths of its controls' move
        // to the middle of the stretch.
        #expect(abs(grid[16 * 49 + 24].y - 22.5) < 0.001)
        // Unified: the opposite handle turned with it, so the stretch toward anchor 4 arches down as much.
        #expect(abs(grid[16 * 49 + 8].y - 37.5) < 0.001)
        let controls = mesh.controls(transform)
        #expect(close(controls[WarpMesh.handle(5, 1)], CGPoint(x: 40, y: 10)))
        #expect(close(controls[WarpMesh.handle(5, 0)], CGPoint(x: 20, y: 50)))
        // The cells above and below follow the bent line, half as far at their own middles; the next line holds.
        #expect(abs(grid[8 * 49 + 24].y - 11.25) < 0.001)
        #expect(abs(grid[24 * 49 + 24].y - 41.25) < 0.001)
        #expect(abs(grid[32 * 49 + 24].y - 60) < 0.001)
        // Option-drag: one side alone, and the opposite handle stays where it was.
        let alone = WarpMesh().moved(WarpMesh.handle(5, 1), by: .init(0, -20), in: transform, unified: false)
        let single = alone.grid(transform, divisions: 48)
        #expect(abs(single[16 * 49 + 24].y - 22.5) < 0.001)
        #expect(abs(single[16 * 49 + 8].y - 30) < 0.001)
        #expect(close(alone.controls(transform)[WarpMesh.handle(5, 0)], CGPoint(x: 20, y: 30)))
    }

    /// An anchor carries its handles with it, and only the lines through it bend to reach it.
    @Test func anAnchorCarriesItsHandlesAndBendsTheLinesThroughIt() {
        let mesh = WarpMesh().moved(5, by: .init(0, -20), in: transform)
        let controls = mesh.controls(transform)
        #expect(close(controls[5], CGPoint(x: 30, y: 10)))
        #expect(close(controls[WarpMesh.handle(5, 1)], CGPoint(x: 40, y: 10)))
        #expect(close(controls[WarpMesh.handle(5, 3)], CGPoint(x: 30, y: 20)))
        #expect(close(controls[6], CGPoint(x: 60, y: 30)))
        #expect(close(controls[1], CGPoint(x: 30, y: 0)))
        let grid = mesh.grid(transform, divisions: 48)
        #expect(abs(grid[16 * 49 + 24].y - 20) < 0.001)
        #expect(abs(grid[16 * 49 + 8].y - 20) < 0.001)
        // The column through it bends as well: its handles went along with it.
        #expect(abs(grid[8 * 49 + 16].y - 5) < 0.001)
    }

    /// A drag on the picture carries the anchors round it along, the nearest most, and the grabbed place goes the
    /// whole way.
    @Test func draggingThePictureCarriesTheAnchorsRoundIt() {
        let mesh = WarpMesh().moved(.surface(CGPoint(x: 0.5, y: 0.5)), by: .init(0, -20), in: transform)
        #expect(mesh.changed)
        let grid = mesh.grid(transform, divisions: 6)
        #expect(close(grid[3 * 7 + 3], CGPoint(x: 45, y: 25)))
        let controls = mesh.controls(transform), original = WarpMesh().controls(transform)
        func lift(_ i: Int) -> CGFloat { original[i].y - controls[i].y }
        #expect(lift(5) > 0 && abs(lift(5) - lift(6)) < 1e-6 && abs(lift(5) - lift(9)) < 1e-6 && abs(lift(5) - lift(10)) < 1e-6)
        #expect(lift(1) > 0 && lift(1) < lift(5))
        #expect(lift(4) > 0 && lift(4) < lift(5))
        // Two cells off, the corners are out of reach.
        #expect(close(controls[0], CGPoint(x: 0, y: 0)) && close(controls[15], CGPoint(x: 90, y: 90)))
        // The box's own outline still runs through the corners it did not move.
        #expect(close(grid[0], CGPoint(x: 0, y: 0)) && close(grid[6 * 7], CGPoint(x: 0, y: 90)))
    }

    @Test func pinnedPointsHoldThroughEveryEdit() {
        var mesh = WarpMesh()
        mesh.pins.insert(5)
        let original = mesh.controls(transform)
        // Neither another anchor, nor a handle, nor the picture itself moves a pinned point.
        mesh = mesh.moved(0, by: .init(10, 20), in: transform)
        mesh = mesh.moved(WarpMesh.handle(5, 1), by: .init(0, -25), in: transform)
        mesh = mesh.moved(.surface(CGPoint(x: 0.5, y: 0.5)), by: .init(0, -20), in: transform)
        #expect(mesh.moved(5, by: .init(5, 3), in: transform) == mesh)
        #expect(close(mesh.controls(transform)[5], original[5]))
        #expect(mesh.controls(transform)[0] != original[0])
        mesh.pins.remove(5)
        mesh = mesh.moved(5, by: .init(5, 3), in: transform)
        #expect(close(mesh.controls(transform)[5], CGPoint(x: 35, y: 33)))
    }

    @Test func anOutlineIsCarriedThroughTheMeshWithItsStraightRunsBent() throws {
        let size = CGSize(width: 90, height: 90)
        let placement = BrushRaster.pixelToDocument(transform, width: 90, height: 90)
        let square = CGPath(rect: CGRect(origin: .zero, size: size), transform: nil)
        func close(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 0.001 && abs(a.minY - b.minY) < 0.001 && abs(a.maxX - b.maxX) < 0.001 && abs(a.maxY - b.maxY) < 0.001
        }
        // Untouched, the outline stays where it is; in a box moved elsewhere, it goes with the box.
        let same = try #require(WarpMesh().mapPath(square, pixelToDocument: placement, pixelSize: size, transform: transform))
        #expect(close(same.boundingBoxOfPath, CGRect(origin: .zero, size: size)))
        let elsewhere = LayerTransform(origin: CGPoint(x: 100, y: 50), size: CGSize(width: 180, height: 90))
        let carried = try #require(WarpMesh().mapPath(square, pixelToDocument: placement, pixelSize: size, transform: elsewhere))
        #expect(close(carried.boundingBoxOfPath, CGRect(x: 100, y: 50, width: 180, height: 90)))
        // A handle on the top edge bends it: the outline's top run arches as the pixels under it do, its bottom stays.
        let mesh = WarpMesh().moved(WarpMesh.handle(1, 1), by: .init(0, -20), in: transform)
        let bent = try #require(mesh.mapPath(square, pixelToDocument: placement, pixelSize: size, transform: transform))
        let top = mesh.grid(transform, divisions: 48)[0...48].map(\.y).min()!
        #expect(top < -5 && abs(bent.boundingBoxOfPath.minY - top) < 0.5)
        #expect(abs(bent.boundingBoxOfPath.maxY - 90) < 0.001)
        #expect(bent.contains(CGPoint(x: 45, y: top / 2)) && !bent.contains(CGPoint(x: 2, y: top / 2)))
        // A corner moved takes the outline's corner with it exactly.
        let pulled = try #require(WarpMesh().moved(3, by: .init(30, 0), in: transform)
            .mapPath(square, pixelToDocument: placement, pixelSize: size, transform: transform))
        #expect(abs(pulled.boundingBoxOfPath.maxX - 120) < 0.001)
        #expect(WarpMesh().mapPath(square, pixelToDocument: placement, pixelSize: .zero, transform: transform) == nil)
    }

    @Test func pixelsFollowAHandleWithOneUndo() throws {
        let session = EditorSession()
        session.createDocument(width: 90, height: 90)
        let context = try BrushRaster.context(width: 90, height: 90, mask: false)
        context.setFillColor(NSColor.red.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 90, height: 90))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].transform = transform
        let mask = try BrushRaster.context(width: 90, height: 90, mask: true)
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: 90, height: 45))
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: #require(mask.makeImage())))
        let before = session.history.undoCount
        session.beginWarp()
        // The top edge's handle between anchors 1 and 2, pulled up: the edge arches above the box.
        let mesh = WarpMesh().moved(WarpMesh.handle(1, 1), by: .init(0, -20), in: transform)
        session.transformEdit?.mesh = mesh
        let layer = try #require(session.activeLayer)
        let preview = try #require(session.meshPreview(for: layer))
        #expect(preview.transform.origin.y < -5)
        #expect(preview.mask?.height == Int(preview.transform.size.height))
        session.cancelTransform()
        #expect(session.activeLayer?.asset?.image === image)
        session.beginWarp()
        session.transformEdit?.mesh = mesh
        session.commitTransform()
        #expect(session.history.undoCount == before + 1)
        let result = try #require(session.activeLayer)
        #expect(result.transform == preview.transform)
        // The mask went through the same bend: its top rows are clear where the picture arched away.
        let coverage = try #require(result.mask?.asset.image)
        let data = try #require(coverage.dataProvider?.data)
        let values = try #require(CFDataGetBytePtr(data))
        #expect(values[0] == 0)
        session.undo()
        #expect(session.activeLayer?.asset?.image === image)
        #expect(session.activeLayer?.transform == transform)
    }

    @Test func flippedDeepPixelsHaveNoTriangleSeams() throws {
        let input = try DeepLayer.context(width: 90, height: 90)
        let source = try #require(input.data).assumingMemoryBound(to: UInt16.self)
        for i in 0..<8100 {
            source[i * 4] = UInt16(i)
            source[i * 4 + 3] = 65535
        }
        var flipped = transform
        flipped.flipX = true
        flipped.flipY = true
        let result = try WarpMesh().warp(#require(input.makeImage()), transform: flipped, mask: false, limit: nil, deep: true)
        let data = try #require(result.image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        let pixels = UnsafeRawPointer(bytes).assumingMemoryBound(to: UInt16.self)
        #expect((0..<8100).allSatisfy { pixels[$0 * 4] == UInt16(8099 - $0) && pixels[$0 * 4 + 3] == 65535 })
    }

    // MARK: Puppet pins

    private static let box = LayerTransform(origin: CGPoint(x: 100, y: 50), size: CGSize(width: 400, height: 300))

    /// Pins placed and not dragged change nothing: the surface is the box as it was.
    @Test func pinsThatHaveNotMovedLeaveTheSurfaceAlone() {
        var mesh = WarpMesh()
        let plain = mesh.grid(Self.box, divisions: 12)
        mesh.addPuppetPin(at: CGPoint(x: 0.2, y: 0.3), transform: Self.box)
        mesh.addPuppetPin(at: CGPoint(x: 0.8, y: 0.6), transform: Self.box)
        mesh.addPuppetPin(at: CGPoint(x: 0.5, y: 0.9), transform: Self.box)
        #expect(!mesh.changed && mesh.puppet.count == 3)
        #expect(zip(mesh.grid(Self.box, divisions: 12), plain).allSatisfy { close($0, $1) })
        #expect(close(mesh.puppetPoints(Self.box)[0], CGPoint(x: 180, y: 140)))
    }

    /// One pin alone carries the whole picture with it.
    @Test func onePinShiftsEverything() {
        var mesh = WarpMesh()
        let plain = mesh.grid(Self.box, divisions: 6)
        let pin = mesh.addPuppetPin(at: CGPoint(x: 0.5, y: 0.5), transform: Self.box)
        mesh = mesh.moved(.puppet(pin), by: WarpMesh.Vector(30, -12), in: Self.box)
        #expect(mesh.changed)
        #expect(zip(mesh.grid(Self.box, divisions: 6), plain).allSatisfy { close($0, CGPoint(x: $1.x + 30, y: $1.y - 12)) })
    }

    /// A dragged pin lands where it is dragged, and the pins left alone stay exactly where they were.
    @Test func eachPinLandsWhereItIsHeld() {
        var mesh = WarpMesh()
        let held = mesh.addPuppetPin(at: CGPoint(x: 0.25, y: 0.5), transform: Self.box)
        let other = mesh.addPuppetPin(at: CGPoint(x: 0.75, y: 0.25), transform: Self.box)
        let dragged = mesh.addPuppetPin(at: CGPoint(x: 0.75, y: 0.75), transform: Self.box)
        mesh = mesh.moved(.puppet(dragged), by: WarpMesh.Vector(40, 25), in: Self.box)
        let pins = mesh.puppetPoints(Self.box)
        #expect(close(pins[held], CGPoint(x: 200, y: 200)) && close(pins[other], CGPoint(x: 400, y: 125)))
        #expect(close(pins[dragged], CGPoint(x: 440, y: 300)))
        // The surface itself passes through them: the grid's points at the pins' own places.
        let grid = mesh.grid(Self.box, divisions: 4)
        #expect(close(grid[2 * 5 + 1], pins[held]) && close(grid[1 * 5 + 3], pins[other]) && close(grid[3 * 5 + 3], pins[dragged]))
        // Near the dragged pin the picture goes most of the way with it; by the held pin it barely moves.
        let plain = WarpMesh().grid(Self.box, divisions: 40)
        let moved = mesh.grid(Self.box, divisions: 40)
        func shift(_ column: Int, _ row: Int) -> CGFloat {
            hypot(moved[row * 41 + column].x - plain[row * 41 + column].x, moved[row * 41 + column].y - plain[row * 41 + column].y)
        }
        #expect(shift(29, 30) > 30 && shift(11, 20) < 8)
    }

    /// Two pins turned about each other turn the picture with them, rigidly: lengths stay as they were.
    @Test func pinsTurnThePictureWithoutStretchingIt() {
        // A quarter turn about the middle: (x, y) from it goes to (-y, x).
        let handles: [(from: WarpMesh.Vector, to: WarpMesh.Vector)] = [
            (WarpMesh.Vector(-100, 0), WarpMesh.Vector(0, -100)), (WarpMesh.Vector(100, 0), WarpMesh.Vector(0, 100))]
        for point in [WarpMesh.Vector(0, 50), WarpMesh.Vector(30, -70), WarpMesh.Vector(-200, 120), WarpMesh.Vector(0, 0)] {
            let moved = WarpMesh.puppetMoved(point, handles)
            #expect(abs(moved.x - -point.y) < 1e-6 && abs(moved.y - point.x) < 1e-6, "\(point) went to \(moved)")
        }
        // Pulled apart, they can't be followed rigidly: the picture between keeps its size rather than stretching.
        let apart: [(from: WarpMesh.Vector, to: WarpMesh.Vector)] = [
            (WarpMesh.Vector(-100, 0), WarpMesh.Vector(-150, 0)), (WarpMesh.Vector(100, 0), WarpMesh.Vector(150, 0))]
        let a = WarpMesh.puppetMoved(WarpMesh.Vector(0, 40), apart), b = WarpMesh.puppetMoved(WarpMesh.Vector(0, -40), apart)
        #expect(abs(hypot(a.x - b.x, a.y - b.y) - 80) < 1e-6)
        // No handles, or none moved, is no change.
        #expect(WarpMesh.puppetMoved(WarpMesh.Vector(5, 6), []) == WarpMesh.Vector(5, 6))
        #expect(WarpMesh.puppetMoved(WarpMesh.Vector(5, 6), [(WarpMesh.Vector(1, 1), WarpMesh.Vector(1, 1))]) == WarpMesh.Vector(5, 6))
    }

    /// A pin placed after the picture has moved holds it where it is now, and finds its place under the pointer.
    @Test func aPinPlacedLaterMovesNothing() throws {
        var mesh = WarpMesh()
        mesh.addPuppetPin(at: CGPoint(x: 0.2, y: 0.5), transform: Self.box)
        let dragged = mesh.addPuppetPin(at: CGPoint(x: 0.8, y: 0.5), transform: Self.box)
        mesh = mesh.moved(.puppet(dragged), by: WarpMesh.Vector(0, 60), in: Self.box)
        let before = mesh.grid(Self.box, divisions: 12), pinsBefore = mesh.puppetPoints(Self.box)
        // The pointer is over the picture's bent surface: the place under it is found through the bend.
        let pointer = before[4 * 13 + 9]
        let unit = try #require(mesh.surfacePoint(at: pointer, transform: Self.box))
        #expect(abs(unit.x - 0.75) < 0.01 && abs(unit.y - 4.0 / 12) < 0.01)
        let added = mesh.addPuppetPin(at: unit, transform: Self.box)
        #expect(close(mesh.puppetPoints(Self.box)[added], pointer, 1.5))
        // The pins already there are where they were, and the surface has barely stirred.
        let after = mesh.grid(Self.box, divisions: 12), pinsAfter = mesh.puppetPoints(Self.box)
        #expect(close(pinsAfter[0], pinsBefore[0]) && close(pinsAfter[1], pinsBefore[1]))
        #expect(zip(after, before).allSatisfy { close($0, $1, 4) })
        // Taken out again, the surface is as before.
        mesh.removePuppetPin(added)
        #expect(zip(mesh.grid(Self.box, divisions: 12), before).allSatisfy { close($0, $1) })
    }

    /// The pins ride on the grid: bending the grid moves them with it, and a selection's outline follows both.
    @Test func pinsWorkOverTheGridAndCarryASelectionsOutline() throws {
        var mesh = WarpMesh().moved(0, by: WarpMesh.Vector(-20, -10), in: Self.box)
        let pin = mesh.addPuppetPin(at: CGPoint(x: 0, y: 0), transform: Self.box)
        // The pin sits on the corner the grid moved.
        #expect(close(mesh.puppetPoints(Self.box)[pin], CGPoint(x: 80, y: 40)))
        mesh.addPuppetPin(at: CGPoint(x: 1, y: 1), transform: Self.box)
        mesh = mesh.moved(.puppet(pin), by: WarpMesh.Vector(-30, 0), in: Self.box)
        #expect(close(mesh.grid(Self.box, divisions: 3)[0], CGPoint(x: 50, y: 40)))
        #expect(close(mesh.grid(Self.box, divisions: 3)[15], CGPoint(x: 500, y: 350)))
        // An outline round the whole box goes with its corners.
        let path = CGPath(rect: CGRect(x: 100, y: 50, width: 400, height: 300), transform: nil)
        let mapped = try #require(mesh.mapPath(path, pixelToDocument: CGAffineTransform(translationX: 100, y: 50),
                                                pixelSize: CGSize(width: 400, height: 300), transform: Self.box))
        // It runs round the surface's own edge, wherever the pins have swung it.
        let edge = mesh.grid(Self.box, divisions: 48).enumerated().filter { $0.offset % 49 == 0 || $0.offset % 49 == 48 || $0.offset / 49 == 0 || $0.offset / 49 == 48 }
            .map(\.element)
        let bounds = mapped.boundingBoxOfPath
        #expect(abs(bounds.minX - edge.map(\.x).min()!) < 1.5 && abs(bounds.maxX - edge.map(\.x).max()!) < 1.5)
        #expect(abs(bounds.minY - edge.map(\.y).min()!) < 1.5 && abs(bounds.maxY - edge.map(\.y).max()!) < 1.5)
        #expect(bounds.minX < 51 && bounds.contains(CGPoint(x: 499, y: 349)))
    }

    /// Puppet Warp opens the mesh in pin mode, on a layer as on a selection's pixels.
    @Test func puppetWarpStartsTheMeshWithPins() throws {
        let session = EditorSession()
        session.createDocument(width: 64, height: 48)
        let context = try BrushRaster.context(width: 64, height: 48, mask: false)
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        #expect(session.canStartWarp)
        session.beginPuppetWarp()
        let mesh = try #require(session.transformEdit?.mesh)
        #expect(mesh.usesPuppet && !mesh.changed)
        // With nothing dragged there is nothing to commit: the transform closes and the layer is as it was.
        let steps = session.history.undoCount
        session.commitTransform()
        #expect(session.transformEdit == nil && session.history.undoCount == steps)
    }
}
