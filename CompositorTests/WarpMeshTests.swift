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
}
