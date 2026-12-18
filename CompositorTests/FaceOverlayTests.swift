import CoreGraphics
import Testing
@testable import Compositor

@MainActor struct FaceOverlayTests {
    /// Untouched, the outlines lie on the features found; moved, each point sits where the warp now draws the feature
    /// it traced: the picture there comes from that feature's place.
    @Test func outlinesFollowTheWarp() throws {
        let face = FaceLiquifyTests.face()
        var settings = FaceLiquifySettings(faces: 1)
        let still = FaceLiquify.outlines(settings, faces: [face])
        #expect(still.count == 1 && still[0].count == 7)
        #expect(still[0][0].points == face.contour && !still[0][0].closed && still[0][3].closed)
        settings.faces[0].eyeSize = 100
        settings.faces[0].jawline = -60
        let moved = FaceLiquify.outlines(settings, faces: [face])
        let primitives = FaceLiquify.primitives(settings, faces: [face])
        // Each moved point shows what was at its feature's own place.
        for (outline, original) in zip(moved[0], [face.contour, face.leftBrow, face.rightBrow, face.leftEye, face.rightEye, face.nose, face.outerLips]) {
            for (p, q) in zip(outline.points, original) {
                var dx: Float = 0, dy: Float = 0
                primitives.withUnsafeBufferPointer { warp_field_displacement($0.baseAddress, Int32($0.count), Float(p.x), Float(p.y), &dx, &dy) }
                #expect(hypot(p.x - CGFloat(dx) - q.x, p.y - CGFloat(dy) - q.y) < 0.05)
            }
        }
        // Bigger eyes: the outline grows about the eye's middle.
        func spread(_ points: [CGPoint]) -> CGFloat {
            let cx = points.map(\.x).reduce(0, +) / CGFloat(points.count), cy = points.map(\.y).reduce(0, +) / CGFloat(points.count)
            return points.map { hypot($0.x - cx, $0.y - cy) }.reduce(0, +) / CGFloat(points.count)
        }
        #expect(spread(moved[0][3].points) > spread(face.leftEye) * 1.1)
    }

    /// A click picks the face under it: the nearest whose box holds it; none where there's no face.
    @Test func clickPicksTheFace() {
        let left = FaceLiquifyTests.face(center: CGPoint(x: 300, y: 300)), right = FaceLiquifyTests.face(center: CGPoint(x: 900, y: 320))
        #expect(FaceLiquify.face(at: CGPoint(x: 310, y: 350), in: [left, right]) == 0)
        #expect(FaceLiquify.face(at: CGPoint(x: 880, y: 360), in: [left, right]) == 1)
        #expect(FaceLiquify.face(at: CGPoint(x: 600, y: 1200), in: [left, right]) == nil)
    }

    /// On the canvas, only a click on an outlined face is the panel's: away from every face, or with the overlay hidden,
    /// it's left to the tool (the Hand, the Zoom), as it was before the overlay.
    @Test func canvasClickTakesOnlyAnOutlinedFace() throws {
        let session = EditorSession()
        session.createDocument(width: 1200, height: 800)
        let blank = try #require(try BrushRaster.context(width: 1200, height: 800, mask: false).makeImage())
        session.insert(ImportedImage(image: blank, thumbnail: blank, name: "Photo"))
        let layer = try #require(session.activeLayer)
        var settings = FilterSettings()
        settings.faceLiquify = FaceLiquifySettings(faces: 2)
        let edit = try FilterEdit(kind: .faceLiquify, layer: layer, selection: nil, settings: settings)
        edit.faces = [FaceLiquifyTests.face(center: CGPoint(x: 300, y: 300)), FaceLiquifyTests.face(center: CGPoint(x: 900, y: 320))]
        session.filterEdit = edit
        #expect(session.selectFace(at: CGPoint(x: 880, y: 360)))
        #expect(session.filterEdit?.settings.faceLiquify.selected == 1)
        #expect(session.selectFace(at: CGPoint(x: 880, y: 360)), "the face already chosen is still a face")
        #expect(!session.selectFace(at: CGPoint(x: 600, y: 780)), "no face there")
        edit.showsFaceOverlay = false
        #expect(!session.selectFace(at: CGPoint(x: 310, y: 350)), "nothing outlined to click")
        #expect(session.filterEdit?.settings.faceLiquify.selected == 1)
        session.filterEdit = nil
    }

    /// The overlay draws the chosen face bright and the others faint, where the faces are.
    @Test func overlayDrawsOverTheFaces() throws {
        let left = FaceLiquifyTests.face(center: CGPoint(x: 300, y: 300)), right = FaceLiquifyTests.face(center: CGPoint(x: 900, y: 320))
        let settings = FaceLiquifySettings(faces: 2)
        let outlines = FaceLiquify.outlines(settings, faces: [left, right])
        let context = try BrushRaster.context(width: 600, height: 400, mask: false)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        // Half size into the view.
        CanvasView.drawFaceOverlay(in: context, toView: CGAffineTransform(scaleX: 0.5, y: 0.5), faces: [left, right],
                                   outlines: outlines, selected: 0)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func brightest(_ rect: CGRect) -> Int {
            var top = 0
            for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { top = max(top, Int(data[y * context.bytesPerRow + x * 4])) } }
            return top
        }
        // The chosen face's left eye, around (100, 150) in the view, and the other's, around (400, 160).
        let chosen = brightest(CGRect(x: 75, y: 138, width: 50, height: 24)), other = brightest(CGRect(x: 375, y: 148, width: 50, height: 24))
        #expect(chosen > 230 && other > 150 && other < chosen)
        // The gray as the context holds it, nothing drawn on it.
        let background = Int(data[2 * context.bytesPerRow + 590 * 4])
        #expect(brightest(CGRect(x: 300, y: 8, width: 40, height: 30)) == background, "nothing above and between the faces")
        #expect(chosen > background + 60)
    }

    /// Every Camera look names its maker and the style it follows; each maker has at least one.
    @Test func cameraLooksAreGroupedByMaker() {
        let camera = ColorLook.recipes.filter { $0.category == .camera }
        #expect(!camera.isEmpty && camera.allSatisfy { $0.brand != nil && $0.reference?.isEmpty == false })
        #expect(Set(camera.compactMap(\.brand)) == Set(CameraBrand.allCases))
        #expect(ColorLook.recipes.filter { $0.category != .camera }.allSatisfy { $0.brand == nil })
    }
}
