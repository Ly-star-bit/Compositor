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
        // The reference point is the shape's own middle, (150, 155), where the overlay draws it, not the box's.
        let anchor = try #require(session.transformEdit?.anchor)
        #expect(near(anchor, CGPoint(x: 150, y: 155)))
        session.rotateTransform(by: 90)
        let turned = try #require(session.transformEdit?.corners)
        // Each corner goes a quarter turn round it.
        #expect(near(turned[0], CGPoint(x: 205, y: 105)) && near(turned[1], CGPoint(x: 185, y: 205)), "\(turned)")
        session.flipTransform(horizontal: true)
        let flipped = try #require(session.transformEdit?.corners)
        // Each corner mirrors across x = 150 and keeps its place in the picture, so the picture's top-left corner is
        // now on the left: the picture is mirrored, not only its outline.
        #expect(near(flipped[0], CGPoint(x: 95, y: 105)) && near(flipped[1], CGPoint(x: 115, y: 205)), "\(flipped)")
        #expect(near(try #require(session.transformEdit?.anchor), anchor))
        #expect(session.transformEdit?.draft == original, "the box under a distortion is left alone")
    }

    /// A flip mirrors the picture with its shape, distorted or not, and the reference point stays where it is on the
    /// document, upright or turned.
    @Test func flippingMirrorsADistortedPictureAndKeepsTheReferencePoint() throws {
        let (session, _) = try makeSession()
        session.beginTransform()
        session.beginDistort()
        // An undistorted shape is its own mirror: the flip shows only in which corner the picture's top-left is.
        session.flipTransform(horizontal: true)
        let mirrored = try #require(session.transformEdit?.corners)
        #expect(near(mirrored[0], CGPoint(x: 200, y: 100)) && near(mirrored[1], CGPoint(x: 100, y: 100)), "\(mirrored)")
        session.cancelTransform()
        for rotation in [0.0, 30] {
            for horizontal in [true, false] {
                session.beginTransform()
                var turned = try #require(session.transformEdit?.draft)
                turned.rotation = rotation
                session.previewTransform(turned)
                session.setTransformPivot(CGPoint(x: 0, y: 0.25))
                let anchor = try #require(session.transformEdit?.anchor)
                session.flipTransform(horizontal: horizontal)
                #expect(near(try #require(session.transformEdit?.anchor), anchor), "rotation \(rotation), horizontal \(horizontal)")
                session.cancelTransform()
            }
        }
    }

    /// Applied, a distortion flipped left to right has its picture mirrored: what was on the left is on the right.
    @Test func aFlippedDistortionMirrorsItsPixels() throws {
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 100, height: 100, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 50, height: 100))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 50, y: 0, width: 50, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Halves"))
        session.selectTool(.move)
        func red(atLeft left: Bool) throws -> Bool {
            let pixels = try #require(session.activeLayer?.asset?.image)
            let copy = try BrushRaster.copy(pixels)
            let bytes = try #require(copy.data).assumingMemoryBound(to: UInt8.self)
            let x = left ? copy.width / 4 : copy.width * 3 / 4, y = copy.height / 2
            let pixel = bytes + y * copy.bytesPerRow + x * 4
            return pixel[0] > 200 && pixel[2] < 50
        }
        #expect(try red(atLeft: true))
        session.beginTransform()
        session.beginDistort()
        session.previewCorners([CGPoint(x: 150, y: 100), CGPoint(x: 260, y: 110), CGPoint(x: 250, y: 200), CGPoint(x: 150, y: 200)])
        session.flipTransform(horizontal: true)
        session.commitTransform()
        #expect(session.transformEdit == nil)
        #expect(try red(atLeft: false), "red went over to the right")
        #expect(try !red(atLeft: true))
    }

    /// A drag round the box turns it about the reference point, which stays where it is.
    @Test func draggingRoundTheBoxTurnsItAboutTheReferencePoint() throws {
        let (_, original) = try makeSession()
        let pivot = CGPoint(x: 0, y: 0)
        let corner = original.point(pivot)
        // From the right of that corner round to below it: a quarter turn.
        let drag = TransformDrag(original: original, start: CGPoint(x: 300, y: 100), mode: .rotate, pivot: pivot)
        let turned = drag.updated(to: CGPoint(x: 100, y: 300), lockRatio: false, shift: false)
        #expect(abs(turned.rotation - 90) < 0.001)
        #expect(near(turned.point(pivot), corner), "\(turned)")
        let snapped = drag.updated(to: CGPoint(x: 110, y: 300), lockRatio: false, shift: true)
        #expect(abs(snapped.rotation - 90) < 0.001 && near(snapped.point(pivot), corner), "Shift turns in 15° steps, about it too")
    }

    /// Undo takes a typed skew's angle back with its shape, so typing the same angle again skews again, from the box.
    @Test func undoingASkewTakesItsAngleBackToo() throws {
        let (session, _) = try makeSession()
        session.beginTransform()
        session.skewTransform(horizontal: 20)
        session.undo()
        #expect(session.transformEdit?.corners == nil && session.transformEdit?.skew == .zero)
        session.skewTransform(horizontal: 20)
        let corners = try #require(session.transformEdit?.corners)
        let twenty = tan(CGFloat(20) * .pi / 180) * 50
        #expect(near(corners[0], CGPoint(x: 100 - twenty, y: 100)) && near(corners[3], CGPoint(x: 100 + twenty, y: 200)))
    }

    /// A value typed or dragged in a Move bar field is one step of the transform, not one a keystroke: Undo takes the
    /// whole of it back, and the field used again afterwards is a step of its own.
    @Test func aFieldsValueIsOneStepHoweverManyChangesItTakes() throws {
        let (session, original) = try makeSession()
        session.beginTransform()
        for x: CGFloat in [1, 12, 123] {
            session.recordTransformStep(field: "X")
            var moved = original
            moved.origin.x = x
            session.previewTransform(moved)
        }
        session.endTransformField()
        #expect(session.transformEdit?.history.count == 1)
        session.recordTransformStep(field: "X")
        #expect(session.transformEdit?.history.count == 2)
        session.undo()
        session.undo()
        #expect(session.transformEdit?.draft == original)
        // The skew fields too.
        session.skewTransform(horizontal: 2, field: "Skew H")
        session.skewTransform(horizontal: 20, field: "Skew H")
        #expect(session.transformEdit?.history.count == 1)
        session.undo()
        #expect(session.transformEdit?.corners == nil && session.transformEdit?.skew == .zero)
    }

    /// The reference point of a distorted shape can be put anywhere in it: read back, a place in the shape is the
    /// unit point that lands there.
    @Test func aPlaceInADistortedShapeReadsBackAsItsUnitPoint() {
        let corners = [CGPoint(x: 100, y: 100), CGPoint(x: 220, y: 130), CGPoint(x: 200, y: 240), CGPoint(x: 90, y: 200)]
        for unit in [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0, y: 0), CGPoint(x: 0.2, y: 0.9), CGPoint(x: 1, y: 0.3)] {
            let place = TransformEdit.point(unit, in: corners)
            #expect(near(TransformEdit.unit(place, in: corners), unit), "\(unit)")
        }
    }
}
