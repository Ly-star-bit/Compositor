import AppKit
import Testing
@testable import Compositor

@MainActor
struct WarpMeshTests {
    let transform = LayerTransform(origin: .zero, size: CGSize(width: 90, height: 90))

    @Test func centerDragArchesAcrossBothMiddleRows() {
        let mesh = WarpMesh().moved(.surface(CGPoint(x: 0.5, y: 0.5)), by: .init(0, -20))
        let grid = mesh.grid(transform, divisions: 48)
        for row in [16, 32] {
            let start = row * 49
            let originalY = Double(row) * 90 / 48
            for column in [0, 8, 16, 24, 32, 40, 48] {
                let u = Double(column) / 48
                let expectedY = originalY - 20 * (8.0 / 9) * 4 * u * (1 - u)
                #expect(abs(grid[start + column].y - expectedY) < 0.001)
            }
        }
        #expect(abs(grid[24 * 49 + 24].y - 25) < 0.001)
    }

    @Test func bottomDragBendsTheEdgeAndBothInteriorRows() {
        let mesh = WarpMesh().moved(.surface(CGPoint(x: 0.5, y: 0.9)), by: .init(0, 20))
        let grid = mesh.grid(transform, divisions: 48)
        let controls = mesh.controls(transform)
        #expect(grid[48 * 49] == CGPoint(x: 0, y: 90))
        #expect(grid[49 * 49 - 1] == CGPoint(x: 90, y: 90))
        #expect(grid[24].y == 0)
        let edgePull = grid[48 * 49 + 24].y - 90
        let nearPull = grid[32 * 49 + 24].y - 60
        let farPull = grid[16 * 49 + 24].y - 30
        #expect(edgePull > 10)
        #expect(nearPull > edgePull)
        #expect(farPull > 0 && farPull < nearPull)
        #expect(controls[18].y > 90 && controls[19].y > 90)
    }

    @Test func tangentInfluenceFallsOffTowardTheOppositeEdge() {
        let points = WarpMesh().moved(16, by: .init(0, -27)).grid(transform, divisions: 3)
        let topPull = -points[1].y
        #expect(abs(topPull - 24) < 0.001)
        #expect(abs((30 - points[5].y) / topPull - 8.0 / 27) < 0.001)
        #expect(abs((60 - points[9].y) / topPull - 1.0 / 27) < 0.001)
        #expect(points[13].y == 90)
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
        // The top edge pulled up: its corners hold, and the straight run between them arches as the pixels under it do.
        let mesh = WarpMesh().moved(.surface(CGPoint(x: 0.5, y: 0.1)), by: .init(0, -20))
        let bent = try #require(mesh.mapPath(square, pixelToDocument: placement, pixelSize: size, transform: transform))
        let top = mesh.grid(transform, divisions: 48)[24].y
        #expect(top < -5 && abs(bent.boundingBoxOfPath.minY - top) < 0.5)
        #expect(bent.contains(CGPoint(x: 45, y: top / 2)) && !bent.contains(CGPoint(x: 2, y: top / 2)))
        // A corner moved takes the outline's corner with it exactly.
        let pulled = try #require(WarpMesh().moved(3, by: .init(30, 0)).mapPath(square, pixelToDocument: placement, pixelSize: size, transform: transform))
        #expect(abs(pulled.boundingBoxOfPath.maxX - 120) < 0.001)
        #expect(WarpMesh().mapPath(square, pixelToDocument: placement, pixelSize: .zero, transform: transform) == nil)
    }

    @Test func pinnedPointsHoldThroughCornerAndCurveEdits() {
        var mesh = WarpMesh()
        mesh.pins.insert(5)
        let original = mesh.controls(transform)
        mesh = mesh.moved(0, by: .init(10, 20)).moved(16, by: .init(0, -25))
        #expect(mesh.moved(5, by: .init(5, 3)) == mesh)
        let grid = mesh.grid(transform, divisions: 48)
        #expect(grid[16 * 49 + 16] == original[5])
        #expect(grid[16] != original[1])
        mesh.pins.remove(5)
        mesh = mesh.moved(5, by: .init(5, 3))
        #expect(mesh.grid(transform, divisions: 48)[16 * 49 + 16] == CGPoint(x: 35, y: 33))
    }

    @Test func tangentBendsEdgeAndPixelsFollowWithOneUndo() throws {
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
        let mesh = WarpMesh().moved(16, by: .init(0, -20)).moved(17, by: .init(0, -20))
        session.transformEdit?.mesh = mesh
        let layer = try #require(session.activeLayer)
        let preview = try #require(session.meshPreview(for: layer))
        #expect(preview.transform.origin.y == -30)
        #expect(preview.mask?.height == 120)
        session.cancelTransform()
        #expect(session.activeLayer?.asset?.image === image)
        session.beginWarp()
        session.transformEdit?.mesh = mesh
        session.commitTransform()
        #expect(session.history.undoCount == before + 1)
        let result = try #require(session.activeLayer)
        #expect(result.transform == preview.transform)
        let output = try BrushRaster.copy(#require(result.asset?.image))
        let bytes = try #require(output.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[3] == 0)
        #expect(bytes[45 * 4 + 3] == 255)
        let coverage = try #require(result.mask?.asset.image)
        #expect(coverage.height == 120)
        let data = try #require(coverage.dataProvider?.data)
        let values = try #require(CFDataGetBytePtr(data))
        #expect(values[45] == 255)
        #expect(values[80 * coverage.bytesPerRow + 45] == 0)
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

    private func close(_ a: CGPoint, _ b: CGPoint, _ tolerance: CGFloat = 1e-6) -> Bool { hypot(a.x - b.x, a.y - b.y) <= tolerance }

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
        mesh = mesh.moved(.puppet(pin), by: WarpMesh.Vector(30, -12))
        #expect(mesh.changed)
        #expect(zip(mesh.grid(Self.box, divisions: 6), plain).allSatisfy { close($0, CGPoint(x: $1.x + 30, y: $1.y - 12)) })
    }

    /// A dragged pin lands where it is dragged, and the pins left alone stay exactly where they were.
    @Test func eachPinLandsWhereItIsHeld() {
        var mesh = WarpMesh()
        let held = mesh.addPuppetPin(at: CGPoint(x: 0.25, y: 0.5), transform: Self.box)
        let other = mesh.addPuppetPin(at: CGPoint(x: 0.75, y: 0.25), transform: Self.box)
        let dragged = mesh.addPuppetPin(at: CGPoint(x: 0.75, y: 0.75), transform: Self.box)
        mesh = mesh.moved(.puppet(dragged), by: WarpMesh.Vector(40, 25))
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
        mesh = mesh.moved(.puppet(dragged), by: WarpMesh.Vector(0, 60))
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
        var mesh = WarpMesh().moved(0, by: WarpMesh.Vector(-20, -10))
        let pin = mesh.addPuppetPin(at: CGPoint(x: 0, y: 0), transform: Self.box)
        // The pin sits on the corner the grid moved.
        #expect(close(mesh.puppetPoints(Self.box)[pin], CGPoint(x: 80, y: 40)))
        mesh.addPuppetPin(at: CGPoint(x: 1, y: 1), transform: Self.box)
        mesh = mesh.moved(.puppet(pin), by: WarpMesh.Vector(-30, 0))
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
