import AppKit

/// The handles of a Camera Raw layer's gradients on the canvas: where they are, which one a press takes, what a drag
/// makes of the shape, and how they are drawn. Places are in view coordinates and drags in document pixels.
nonisolated enum CameraRawMaskHandles {
    enum Handle: Sendable {
        /// Linear: where the adjustment shows wholly, where it's gone, and between them, which moves both.
        case start, end, middle
        /// Radial: the center, which moves it; a radius on either side; turning it; and where the soft edge begins.
        case center, right, left, top, bottom, rotate, feather
    }
    /// A drag under way.
    struct Drag {
        /// The handle taken; nil: a press away from them, which draws the shape anew.
        let handle: Handle?
        let original: CameraRawMaskSource
        /// Where the press was, in document pixels, and how far off the handle, which doesn't jump under the pointer.
        let start: CGPoint
        let offset: CGVector
        /// The pointer has gone far enough for a drag rather than a click.
        var hasMoved: Bool
    }
    /// How near a press has to be to a handle, in view points, as for the canvas's other handles.
    static let reach: CGFloat = 10
    /// How far past the rim the turning handle stands, in view points.
    static let rotateDistance: CGFloat = 26
    /// How far a press away from the handles has to go to draw a new shape, in view points.
    static let drawDistance: CGFloat = 3
    static let rotationStep = 15.0

    /// The radial's own axes in the document, whose y runs down: along `radiusX`, and along `radiusY`.
    private static func axes(_ shape: CameraRawMaskSource) -> (x: CGVector, y: CGVector) {
        let angle = -shape.rotation * .pi / 180
        return (CGVector(dx: cos(angle), dy: sin(angle)), CGVector(dx: -sin(angle), dy: cos(angle)))
    }
    private static func along(_ shape: CameraRawMaskSource, _ x: Double, _ y: Double) -> CGPoint {
        let axes = axes(shape)
        return CGPoint(x: shape.center.x + axes.x.dx * x + axes.y.dx * y, y: shape.center.y + axes.x.dy * x + axes.y.dy * y)
    }

    /// Each handle and where it is in the view, `toView` taking document pixels there.
    static func places(_ shape: CameraRawMaskSource, toView: CGAffineTransform) -> [(handle: Handle, point: CGPoint)] {
        switch shape.kind {
        case .linear:
            return [(.end, shape.end.applying(toView)), (.start, shape.start.applying(toView)),
                    (.middle, CGPoint(x: (shape.start.x + shape.end.x) / 2, y: (shape.start.y + shape.end.y) / 2).applying(toView))]
        case .radial:
            let center = shape.center.applying(toView), right = along(shape, shape.radiusX, 0).applying(toView)
            let length = max(0.001, hypot(right.x - center.x, right.y - center.y))
            let rotate = CGPoint(x: right.x + (right.x - center.x) / length * rotateDistance, y: right.y + (right.y - center.y) / length * rotateDistance)
            let inner = (1 - shape.feather / 100) * 0.5.squareRoot()
            return [(.center, center), (.right, right), (.left, along(shape, -shape.radiusX, 0).applying(toView)),
                    (.bottom, along(shape, 0, shape.radiusY).applying(toView)), (.top, along(shape, 0, -shape.radiusY).applying(toView)),
                    (.rotate, rotate), (.feather, along(shape, shape.radiusX * inner, -shape.radiusY * inner).applying(toView))]
        default: return []
        }
    }

    /// The handle within reach of `point` (view coordinates), the nearest; nil when there's none.
    static func handle(at point: CGPoint, of shape: CameraRawMaskSource, toView: CGAffineTransform) -> Handle? {
        places(shape, toView: toView).map { (handle: $0.handle, distance: hypot($0.point.x - point.x, $0.point.y - point.y)) }
            .filter { $0.distance <= reach }.min { $0.distance < $1.distance }?.handle
    }

    /// A press at `point` (view coordinates) on `shape`.
    static func press(at point: CGPoint, on shape: CameraRawMaskSource, toView: CGAffineTransform) -> Drag {
        let pixel = point.applying(toView.inverted())
        let handle = handle(at: point, of: shape, toView: toView)
        let place = places(shape, toView: toView).first { $0.handle == handle }?.point.applying(toView.inverted()) ?? pixel
        return Drag(handle: handle, original: shape, start: pixel, offset: CGVector(dx: place.x - pixel.x, dy: place.y - pixel.y),
                    hasMoved: handle != nil)
    }

    /// The shape with `drag`'s handle taken to the pointer at `point` (view coordinates). `shift`: a line in steps of 45°,
    /// both radii together, and turning in steps of 15°.
    static func dragged(_ drag: Drag, to point: CGPoint, toView: CGAffineTransform, shift: Bool) -> CameraRawMaskSource {
        let pixel = point.applying(toView.inverted())
        // Where the handle itself goes.
        let place = CGPoint(x: pixel.x + drag.offset.dx, y: pixel.y + drag.offset.dy)
        var shape = drag.original
        func moved(_ point: CGPoint) -> CGPoint {
            let target = CGPoint(x: point.x + pixel.x - drag.start.x, y: point.y + pixel.y - drag.start.y)
            return shift ? snapped(target, around: point) : target
        }
        func radius(_ value: Double) -> Double { min(CameraRawMaskSource.radiusRange.upperBound, max(1, value)) }
        let axes = axes(shape), dx = place.x - shape.center.x, dy = place.y - shape.center.y
        let across = abs(dx * axes.x.dx + dy * axes.x.dy), down = abs(dx * axes.y.dx + dy * axes.y.dy)
        switch drag.handle {
        case .start: shape.start = shift ? snapped(place, around: shape.end) : place
        case .end: shape.end = shift ? snapped(place, around: shape.start) : place
        case .middle: (shape.start, shape.end) = (moved(shape.start), moved(shape.end))
        case .center: shape.center = moved(shape.center)
        case .right, .left:
            shape.radiusX = radius(across)
            if shift { shape.radiusY = radius(drag.original.radiusY * shape.radiusX / drag.original.radiusX) }
        case .top, .bottom:
            shape.radiusY = radius(down)
            if shift { shape.radiusX = radius(drag.original.radiusX * shape.radiusY / drag.original.radiusY) }
        case .rotate:
            guard hypot(dx, dy) > 0.001 else { break }
            let degrees = -atan2(dy, dx) * 180 / .pi
            shape.rotation = shift ? (degrees / rotationStep).rounded() * rotationStep : (degrees * 10).rounded() / 10
        case .feather:
            shape.feather = ((1 - min(1, hypot(across / shape.radiusX, down / shape.radiusY))) * 100).rounded()
        case nil where shape.kind == .linear:
            (shape.start, shape.end) = (drag.start, shift ? snapped(pixel, around: drag.start) : pixel)
        case nil:
            // From the middle out.
            shape.center = drag.start
            shape.rotation = 0
            let x = abs(pixel.x - drag.start.x), y = abs(pixel.y - drag.start.y)
            (shape.radiusX, shape.radiusY) = shift ? (radius(max(x, y)), radius(max(x, y))) : (radius(x), radius(y))
        }
        return shape
    }

    /// Shift constrains a line to 45° steps, as for the canvas's other lines.
    private static func snapped(_ point: CGPoint, around anchor: CGPoint) -> CGPoint {
        let dx = point.x - anchor.x, dy = point.y - anchor.y
        let length = hypot(dx, dy), angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
        return CGPoint(x: anchor.x + cos(angle) * length, y: anchor.y + sin(angle) * length)
    }

    // MARK: Drawing

    /// The lines and handles, in a context whose rows run down. `page`: the canvas in the view, which the linear gradient's
    /// lines run across.
    static func draw(_ shape: CameraRawMaskSource, toView: CGAffineTransform, page: CGRect, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        let places = Dictionary(uniqueKeysWithValues: places(shape, toView: toView).map { ($0.handle, $0.point) })
        func stroke(_ path: CGPath, dashed: Bool = false) {
            context.setLineDash(phase: 0, lengths: dashed ? [4, 4] : [])
            for (width, color) in [(3.0, CGColor(gray: 0, alpha: dashed ? 0.35 : 0.6)), (1.0, CGColor(gray: 1, alpha: dashed ? 0.8 : 1))] {
                context.addPath(path)
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.strokePath()
            }
            context.setLineDash(phase: 0, lengths: [])
        }
        func segment(_ a: CGPoint, _ b: CGPoint) -> CGPath {
            let path = CGMutablePath()
            path.move(to: a)
            path.addLine(to: b)
            return path
        }
        func knob(_ handle: Handle, size: CGFloat = 10, gray: CGFloat = 1) {
            guard let point = places[handle] else { return }
            let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fillEllipse(in: rect)
            // Not where it's gone: a ring, as Progressive Blur's far end.
            if gray < 1 {
                context.setStrokeColor(CGColor(gray: 1, alpha: 1))
                context.setLineWidth(2)
                context.strokeEllipse(in: rect.insetBy(dx: 1, dy: 1))
            }
            context.setStrokeColor(CGColor(gray: 0, alpha: 1))
            context.setLineWidth(1)
            context.strokeEllipse(in: rect)
        }
        if let start = places[.start], let end = places[.end], let middle = places[.middle] {
            // Along the edge of what is wholly shown, half and gone, right across the canvas.
            let length = hypot(end.x - start.x, end.y - start.y)
            if length > 0.5 {
                let far = page.width + page.height
                let side = CGVector(dx: -(end.y - start.y) / length * far, dy: (end.x - start.x) / length * far)
                context.saveGState()
                context.clip(to: page)
                for (point, dashed) in [(start, false), (end, false), (middle, true)] {
                    stroke(segment(CGPoint(x: point.x - side.dx, y: point.y - side.dy), CGPoint(x: point.x + side.dx, y: point.y + side.dy)), dashed: dashed)
                }
                context.restoreGState()
            }
            stroke(segment(start, end))
            knob(.middle, size: 8)
            knob(.start, size: 12)
            knob(.end, size: 12, gray: 0.6)
        } else if let right = places[.right], let rotate = places[.rotate] {
            func ellipse(_ part: Double) -> CGPath {
                var turned = CGAffineTransform(translationX: shape.center.x, y: shape.center.y).rotated(by: -shape.rotation * .pi / 180)
                    .concatenating(toView)
                return CGPath(ellipseIn: CGRect(x: -shape.radiusX * part, y: -shape.radiusY * part, width: shape.radiusX * part * 2,
                                                height: shape.radiusY * part * 2), transform: &turned)
            }
            stroke(ellipse(1))
            if shape.feather > 0 { stroke(ellipse(1 - shape.feather / 100), dashed: true) }
            stroke(segment(right, rotate))
            for handle in [Handle.right, .left, .top, .bottom] { knob(handle, size: 9) }
            knob(.rotate, size: 9, gray: 0.6)
            knob(.feather, size: 7)
            knob(.center, size: 12)
        }
    }
}

extension EditorSession {
    /// The gradient whose handles the canvas shows: while the Mask section is open, and no eyedropper or on-picture tool
    /// of the panel's has the canvas.
    var cameraRawMaskHandles: CameraRawMaskSource? {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, !masks.isFolded, !masks.samplesColor, colorPicker == nil,
              !edit.samplesWhiteBalance, !edit.samplesPointColor, !edit.samplesDefringe, !edit.picksSkinTone, !edit.targetsCameraRawCurve, !edit.targetsCameraRawMixer,
              !edit.drawingCameraRawGeometryGuide, let shape = masks.recipe.shape, shape.kind.isGradient else { return nil }
        return shape
    }
    /// A press on the canvas belongs to the gradient: with the Hand and the Zoom, only on a handle.
    var drawsCameraRawMask: Bool { cameraRawMaskHandles != nil && tool != .hand && tool != .zoom }

    /// Document pixels to the canvas view's points.
    var documentToView: CGAffineTransform {
        guard let size = document?.size else { return .identity }
        let origin = viewport.viewPoint(from: .zero, documentSize: size)
        let across = viewport.viewPoint(from: CGPoint(x: 1, y: 0), documentSize: size), down = viewport.viewPoint(from: CGPoint(x: 0, y: 1), documentSize: size)
        return CGAffineTransform(a: across.x - origin.x, b: across.y - origin.y, c: down.x - origin.x, d: down.y - origin.y, tx: origin.x, ty: origin.y)
    }

    /// Whether a handle of the mask's gradient lies at `point`, in view coordinates.
    func hitsCameraRawMaskHandle(at point: CGPoint) -> Bool {
        guard let shape = cameraRawMaskHandles else { return false }
        return CameraRawMaskHandles.press(at: point, on: shape, toView: documentToView).handle != nil
    }
    /// A press on the canvas at `point` (view coordinates): takes a handle, or starts to draw the gradient anew. False when
    /// it isn't the gradient's.
    func beginCameraRawMaskDrag(at point: CGPoint) -> Bool {
        guard let masks = cameraRawMaskEdit, let shape = cameraRawMaskHandles, filterEdit?.committing == false else { return false }
        let drag = CameraRawMaskHandles.press(at: point, on: shape, toView: documentToView)
        guard drag.handle != nil || drawsCameraRawMask else { return false }
        masks.drag = drag
        return true
    }
    /// False when no handle is being dragged.
    func dragCameraRawMask(to point: CGPoint, shift: Bool) -> Bool {
        guard let masks = cameraRawMaskEdit, var drag = masks.drag else { return false }
        let toView = documentToView, pressed = drag.start.applying(toView)
        guard drag.hasMoved || hypot(point.x - pressed.x, point.y - pressed.y) >= CameraRawMaskHandles.drawDistance else { return true }
        drag.hasMoved = true
        masks.drag = drag
        let shape = CameraRawMaskHandles.dragged(drag, to: point, toView: toView, shift: shift)
        changeCameraRawMask { $0 = shape }
        return true
    }
    func endCameraRawMaskDrag() -> Bool {
        guard let masks = cameraRawMaskEdit, masks.drag != nil else { return false }
        masks.drag = nil
        return true
    }

    /// The canvas's overlay of handles.
    func drawCameraRawMaskHandles() {
        guard let shape = cameraRawMaskHandles, let size = document?.size, let context = NSGraphicsContext.current?.cgContext else { return }
        let toView = documentToView
        CameraRawMaskHandles.draw(shape, toView: toView, page: CGRect(origin: .zero, size: size).applying(toView), in: context)
    }
    /// The head of the person the pointer is on in the Mask section, or in Skin Tone's row, between the marks Face-Aware Liquify's
    /// chosen face has.
    func drawPointedPerson(in context: CGContext) {
        guard let masks = cameraRawMaskEdit else { return }
        let (people, pointed) = masks.pointedInSkinTone.map { (masks.people?.people ?? [], $0) } ?? (masks.peopleToChoose, masks.pointedPerson)
        guard let pointed, people.indices.contains(pointed) else { return }
        CanvasView.drawCornerMarks(around: people[pointed].head.applying(documentToView), in: context)
    }
    /// Show Mask: the layer's mask in red where it lies, over the canvas's pixels, in a context whose rows run down.
    func drawCameraRawMaskOverlay(in context: CGContext) {
        guard let masks = cameraRawMaskEdit, masks.showsMask, let overlay = masks.overlay,
              let layer = document?.layers.first(where: { $0.id == masks.layerID }), layer.mask != nil, let size = document?.size else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.concatenate(documentToView)
        context.clip(to: CGRect(origin: .zero, size: size))
        context.concatenate(BrushRaster.pixelToDocument(layer.maskTransform, width: overlay.image.width, height: overlay.image.height))
        // An image draws its first row at the top only the other way up.
        context.translateBy(x: 0, y: CGFloat(overlay.image.height))
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .low
        context.draw(overlay.image, in: CGRect(x: 0, y: 0, width: overlay.image.width, height: overlay.image.height))
    }
}
