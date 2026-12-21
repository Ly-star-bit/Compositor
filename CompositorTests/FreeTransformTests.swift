import AppKit
import Testing
@testable import Compositor

/// Free Transform as Photoshop does it: skew and perspective by modifier key, a reference point that can be moved,
/// and a transform that stays up — adjusting, taking an adjustment back — until Return.
@MainActor
struct FreeTransformTests {
    private func makeSession() throws -> (EditorSession, LayerTransform) {
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 100, height: 100, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red"))
        let transform = LayerTransform(origin: CGPoint(x: 100, y: 100), size: CGSize(width: 100, height: 100))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].transform = transform
        session.selectTool(.move)
        return (session, transform)
    }

    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01 }

    /// Command-Shift on a side handle: the edge slides along itself and the opposite edge holds, so the box becomes a
    /// parallelogram.
    @Test func skewingASideHandleSlidesItsEdgeAndHoldsTheOppositeOne() throws {
        let (_, original) = try makeSession()
        let start = original.point(CGPoint(x: 0.5, y: 0))
        let drag = TransformDrag(original: original, start: start, mode: .skew(1),
                                 originalCorners: DistortWarp.corners(of: original))
        let corners = try #require(drag.corners(to: CGPoint(x: start.x + 20, y: start.y + 30)))
        #expect(near(corners[0], CGPoint(x: 120, y: 100)) && near(corners[1], CGPoint(x: 220, y: 100)))
        #expect(near(corners[2], CGPoint(x: 200, y: 200)) && near(corners[3], CGPoint(x: 100, y: 200)))
        // A corner is not a side: nothing skews.
        let corner = TransformDrag(original: original, start: original.point(CGPoint(x: 0, y: 0)), mode: .skew(0),
                                   originalCorners: DistortWarp.corners(of: original))
        #expect(corner.corners(to: CGPoint(x: 120, y: 120)) == nil)
    }

    /// Command-Option-Shift on a corner: the opposite corner opens or closes to the same extent, mirrored through the
    /// reference point, and the other two hold.
    @Test func perspectiveMirrorsTheOppositeCornerThroughTheReferencePoint() throws {
        let (_, original) = try makeSession()
        let start = original.point(CGPoint(x: 0, y: 0))
        let drag = TransformDrag(original: original, start: start, mode: .perspective(0),
                                 originalCorners: DistortWarp.corners(of: original))
        let corners = try #require(drag.corners(to: CGPoint(x: start.x + 10, y: start.y + 10)))
        #expect(near(corners[0], CGPoint(x: 110, y: 110)))
        #expect(near(corners[2], CGPoint(x: 190, y: 190)))
        #expect(near(corners[1], CGPoint(x: 200, y: 100)) && near(corners[3], CGPoint(x: 100, y: 200)))
    }

    /// A skew typed into the Move bar takes the box into a distortion, which Apply resamples as one undo step; typing
    /// another angle replaces the first, as the box never skewed by the first one.
    @Test func typedSkewResamplesOnApplyAndANewAngleReplacesTheOneBefore() throws {
        let (session, _) = try makeSession()
        session.beginTransform()
        session.skewTransform(horizontal: 20)
        var corners = try #require(session.transformEdit?.corners)
        let twenty = tan(CGFloat(20) * .pi / 180) * 50
        #expect(near(corners[0], CGPoint(x: 100 - twenty, y: 100)) && near(corners[3], CGPoint(x: 100 + twenty, y: 200)))
        session.skewTransform(horizontal: 30)
        corners = try #require(session.transformEdit?.corners)
        let thirty = tan(CGFloat(30) * .pi / 180) * 50
        #expect(near(corners[0], CGPoint(x: 100 - thirty, y: 100)), "30° from the box, not 20° plus 30°")
        #expect(session.transformEdit?.skew == CGPoint(x: 30, y: 0))
        let count = session.history.undoCount
        session.commitTransform()
        #expect(session.transformEdit == nil && session.history.undoCount == count + 1)
        #expect(session.activeLayer?.transform.rotation == 0)
    }

    /// The reference point: rotation, typed scale and flips turn about wherever it is put.
    @Test func rotationScaleAndFlipsTurnAboutTheReferencePoint() throws {
        let (session, original) = try makeSession()
        session.beginTransform()
        session.setTransformPivot(CGPoint(x: 0, y: 0))
        #expect(session.transformEdit?.pivot == CGPoint(x: 0, y: 0))
        let corner = original.point(CGPoint(x: 0, y: 0))
        session.rotateTransform(by: 90)
        let turned = try #require(session.transformEdit?.draft)
        #expect(near(turned.point(CGPoint(x: 0, y: 0)), corner), "the corner holds while the box turns")
        #expect(abs(turned.rotation - 90) < 0.001)
        // Flipping mirrors the box about the vertical line through the corner: the turned box comes out turned the
        // other way, on the other side of that line.
        session.flipTransform(horizontal: true)
        let flipped = try #require(session.transformEdit?.draft)
        #expect(flipped.flipX && abs(flipped.rotation + 90) < 0.001)
        #expect(near(flipped.center, CGPoint(x: 2 * corner.x - turned.center.x, y: turned.center.y)))
        // Upright, flipping about the left edge mirrors the box across it.
        let upright = original.flippedHorizontally(about: CGPoint(x: 0, y: 0.5))
        #expect(upright.flipX && near(upright.center, CGPoint(x: 50, y: 150)))
        let scaled = original.scaled(width: 2, height: 2, about: CGPoint(x: 0, y: 0))
        #expect(near(scaled.point(CGPoint(x: 0, y: 0)), corner))
        #expect(scaled.size == CGSize(width: 200, height: 200))
        // Read the other way: where a document position falls in the box.
        #expect(near(original.unit(corner), CGPoint(x: 0, y: 0)))
    }

    /// Undo with the box up takes back the last handle adjustment, not a document step — Photoshop's Edit › Undo.
    @Test func undoTakesBackTheLastHandleAdjustmentWhileTheBoxIsUp() throws {
        let (session, original) = try makeSession()
        let count = session.history.undoCount
        session.beginTransform()
        var moved = original
        moved.origin.x += 30
        session.recordTransformStep()
        session.previewTransform(moved)
        var resized = moved
        resized.size = CGSize(width: 50, height: 50)
        session.recordTransformStep()
        session.previewTransform(resized)
        #expect(session.canUndo)
        session.undo()
        #expect(session.transformEdit?.draft == moved)
        session.undo()
        #expect(session.transformEdit?.draft == original)
        session.undo()
        #expect(session.transformEdit?.draft == original, "nothing left to take back")
        #expect(session.history.undoCount == count, "the document's own history is untouched")
    }

    /// The box's menu turns and flips about the reference point, and a shape already distorted keeps its picture.
    @Test func menuTurnsAndFlipsCarryADistortedShapeWithThem() throws {
        let (session, original) = try makeSession()
        session.beginTransform()
        session.beginDistort()
        session.previewCorners([CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 120), CGPoint(x: 200, y: 200), CGPoint(x: 100, y: 200)])
        session.rotateTransform(by: 90)
        let turned = try #require(session.transformEdit?.corners)
        // The middle (150, 150) stays; each corner goes a quarter turn round it.
        #expect(near(turned[0], CGPoint(x: 200, y: 100)) && near(turned[1], CGPoint(x: 180, y: 200)))
        session.flipTransform(horizontal: true)
        let flipped = try #require(session.transformEdit?.corners)
        #expect(near(flipped[0], CGPoint(x: 120, y: 200)) && near(flipped[1], CGPoint(x: 100, y: 100)), "\(flipped)")
        #expect(session.transformEdit?.draft == original, "the box under a distortion is left alone")
    }
}
