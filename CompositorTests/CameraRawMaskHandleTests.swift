import AppKit
import Testing
@testable import Compositor

/// The handles of Camera Raw's gradients: where they are, which one a press takes, and what dragging it does.
@MainActor struct CameraRawMaskHandleTests {
    /// The document at half size, 30 points in and 40 down.
    private let toView = CGAffineTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: 30, ty: 40)
    private func view(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y).applying(toView) }
    private var linear: CameraRawMaskSource {
        var shape = CameraRawMaskSource(kind: .linear)
        shape.start = CGPoint(x: 200, y: 100); shape.end = CGPoint(x: 200, y: 300)
        return shape
    }
    private var radial: CameraRawMaskSource {
        var shape = CameraRawMaskSource(kind: .radial)
        shape.center = CGPoint(x: 300, y: 200); shape.radiusX = 160; shape.radiusY = 80
        return shape
    }
    private func drag(_ shape: CameraRawMaskSource, _ from: CGPoint, _ to: CGPoint, shift: Bool = false) -> CameraRawMaskSource {
        CameraRawMaskHandles.dragged(CameraRawMaskHandles.press(at: from, on: shape, toView: toView), to: to, toView: toView, shift: shift)
    }
    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.001 }

    @Test func aPressTakesTheNearestHandleWithinTenPoints() {
        func hit(_ shape: CameraRawMaskSource, _ point: CGPoint) -> CameraRawMaskHandles.Handle? { CameraRawMaskHandles.handle(at: point, of: shape, toView: toView) }
        #expect(hit(linear, view(200, 100)) == .start && hit(linear, view(218, 300)) == .end && hit(linear, view(200, 210)) == .middle)
        #expect(hit(linear, view(222, 100)) == nil)
        #expect(hit(radial, view(300, 200)) == .center && hit(radial, view(460, 200)) == .right && hit(radial, view(140, 200)) == .left)
        #expect(hit(radial, view(300, 120)) == .top && hit(radial, view(300, 280)) == .bottom)
        #expect(hit(radial, CGPoint(x: view(460, 200).x + 26, y: view(460, 200).y)) == .rotate)
        // Where the soft edge begins, up and to the right.
        #expect(hit(radial, view(300 + 80 * 0.5.squareRoot(), 200 - 40 * 0.5.squareRoot())) == .feather)
        // Turned a quarter counterclockwise, the right one is at the top.
        var turned = radial
        turned.rotation = 90
        #expect(hit(turned, view(300, 40)) == .right && hit(turned, view(380, 200)) == .bottom)
        // Shrunk to nothing on screen, the center is still the one a press on it takes.
        #expect(CameraRawMaskHandles.handle(at: .zero, of: radial, toView: CGAffineTransform(scaleX: 0, y: 0)) == .center)
    }

    @Test func aLinesEndsAndMiddleFollowThePointer() {
        // Taken a little off, a handle doesn't jump under the pointer.
        let end = drag(linear, view(206, 296), view(306, 396))
        #expect(near(end.end, CGPoint(x: 300, y: 400)) && end.start == linear.start)
        let whole = drag(linear, view(200, 200), view(150, 220))
        #expect(near(whole.start, CGPoint(x: 150, y: 120)) && near(whole.end, CGPoint(x: 150, y: 320)))
        // Shift: steps of 45° around the other end.
        let straight = drag(linear, view(200, 300), view(390, 310), shift: true)
        #expect(abs((straight.end.x - 200) - (straight.end.y - 100)) < 0.001)
        // Away from the handles a new line is drawn.
        let anew = drag(linear, view(40, 40), view(60, 90))
        #expect(near(anew.start, CGPoint(x: 40, y: 40)) && near(anew.end, CGPoint(x: 60, y: 90)))
    }

    @Test func anEllipseTakesItsRadiiTurnAndFeatherFromTheHandles() {
        #expect(abs(drag(radial, view(460, 200), view(500, 260)).radiusX - 200) < 0.001)
        #expect(drag(radial, view(460, 200), view(500, 260)).radiusY == 80)
        #expect(abs(drag(radial, view(300, 120), view(300, 100)).radiusY - 100) < 0.001)
        let both = drag(radial, view(460, 200), view(540, 200), shift: true)
        #expect(abs(both.radiusX - 240) < 0.001 && abs(both.radiusY - 120) < 0.001)
        // Through the center and out the other side it's a radius still, and never none.
        #expect(abs(drag(radial, view(460, 200), view(200, 200)).radiusX - 100) < 0.001 && drag(radial, view(460, 200), view(300, 200)).radiusX == 1)
        let moved = drag(radial, view(300, 200), view(320, 170))
        #expect(near(moved.center, CGPoint(x: 320, y: 170)) && moved.radiusX == 160)
        let knob = CGPoint(x: view(460, 200).x + 26, y: view(460, 200).y)
        #expect(abs(drag(radial, knob, view(300, 20)).rotation - 90) < 0.11)
        #expect(drag(radial, knob, view(500, 40), shift: true).rotation == 45)
        let feather = view(300 + 80 * 0.5.squareRoot(), 200 - 40 * 0.5.squareRoot())
        #expect(drag(radial, feather, view(300 + 160 * 0.8 * 0.5.squareRoot(), 200 - 80 * 0.8 * 0.5.squareRoot())).feather == 20)
        #expect(drag(radial, feather, view(900, 200)).feather == 0)
        // Turned, the radii still run along its own axes.
        var turned = radial
        turned.rotation = 90
        #expect(abs(drag(turned, view(300, 40), view(300, 0)).radiusX - 200) < 0.001)
        let anew = drag(turned, view(100, 300), view(160, 330))
        #expect(near(anew.center, CGPoint(x: 100, y: 300)) && abs(anew.radiusX - 60) < 0.001 && abs(anew.radiusY - 30) < 0.001 && anew.rotation == 0)
        #expect(drag(radial, view(100, 300), view(160, 330), shift: true).radiusY == drag(radial, view(100, 300), view(160, 330), shift: true).radiusX)
        for point in [CGPoint(x: 1e9, y: -1e9), CGPoint(x: -1e9, y: 5)] {
            #expect(CameraRawMaskSource.radiusRange.contains(drag(radial, view(460, 200), point).radiusX))
        }
    }

    /// With the mouse on the canvas itself: a drag on a handle redraws the mask, a click away from them does nothing, and
    /// the eyedropper and the hand come first.
    @Test func theCanvasDragsTheHandles() async throws {
        let session = try await CameraRawMaskPanelTests.panel()
        await session.makeCameraRawMask(.linear)
        await session.settleCameraRawMask()
        let size = try #require(session.document?.size)
        let view = CanvasView(session: session)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: size)
        session.zoom(to: 1)
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
            let spot = session.viewport.viewPoint(from: CGPoint(x: x, y: y), documentSize: size)
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: spot.x, y: view.bounds.height - spot.y), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: view.mouseDown(with: event)
            case .leftMouseDragged: view.mouseDragged(with: event)
            default: view.mouseUp(with: event)
            }
        }
        let before = try #require(session.cameraRawMaskEdit?.recipe.shape)
        try send(.leftMouseDown, 10, 10); try send(.leftMouseDragged, 11, 11); try send(.leftMouseUp, 11, 11)
        #expect(session.cameraRawMaskEdit?.recipe.shape == before && session.cameraRawMaskEdit?.drag == nil)
        try send(.leftMouseDown, before.end.x, before.end.y); try send(.leftMouseDragged, before.end.x, before.end.y + 20); try send(.leftMouseUp, before.end.x, before.end.y + 20)
        #expect(session.cameraRawMaskEdit?.recipe.shape?.end == CGPoint(x: before.end.x, y: before.end.y + 20))
        await session.settleCameraRawMask()
        #expect(session.document?.layers.last?.adjustment?.cameraRawMask == session.cameraRawMaskEdit?.recipe.shape)
        // Folded away, no handles.
        session.cameraRawMaskEdit?.isFolded = true
        try send(.leftMouseDown, before.start.x, before.start.y); try send(.leftMouseDragged, 5, 5); try send(.leftMouseUp, 5, 5)
        #expect(session.cameraRawMaskEdit?.recipe.shape?.start == before.start)
        session.cameraRawMaskEdit?.isFolded = false
        // Color Range's eyedropper takes the click.
        await session.makeCameraRawMask(.color)
        #expect(session.cameraRawMaskHandles == nil)
        try send(.leftMouseDown, 5, 5); try send(.leftMouseUp, 5, 5)
        await session.settleCameraRawMask()
        for _ in 0..<200 where session.cameraRawMaskEdit?.recipe.shape?.kind != .color { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.cameraRawMaskEdit?.recipe.shape?.kind == .color)
        window.contentView = nil
        session.cancelFilter()
    }

    /// The red and the handles as the canvas draws them, zoomed and scrolled: over the part of the picture they're about.
    @Test func theRedAndTheHandlesLieWhereTheMaskDoes() async throws {
        let session = try await CameraRawMaskPanelTests.panel()
        let size = try #require(session.document?.size)
        await session.makeCameraRawMask(.radial)
        // Off the middle and turned, so nothing drawn mirrored or unscaled falls in the same place.
        session.changeCameraRawMask {
            $0.center = CGPoint(x: size.width * 0.3, y: size.height * 0.25)
            $0.radiusX = size.width * 0.2; $0.radiusY = size.width * 0.08; $0.rotation = 30; $0.feather = 0
        }
        session.showCameraRawMask(true)
        await session.settleCameraRawMask()
        for _ in 0..<400 where session.cameraRawMaskEdit?.overlay?.mask !== session.document?.layers.last?.mask?.asset.image { try await Task.sleep(for: .milliseconds(5)) }
        session.viewport.resize(to: CGSize(width: 500, height: 420), backingScale: 1, documentSize: size)
        session.zoom(to: 2.5)
        session.viewport.translate(by: CGSize(width: 37, height: -21))
        let toView = session.documentToView, shape = try #require(session.cameraRawMaskEdit?.recipe.shape)
        #expect(toView.a > 1 && toView.tx != 0)

        func drawn(_ draw: (CGContext) -> Void) throws -> [UInt8] {
            let context = try BrushRaster.context(width: 500, height: 420, mask: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            draw(context)
            NSGraphicsContext.restoreGraphicsState()
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: bytes, count: 500 * 420 * 4))
        }
        let red = try drawn { session.drawCameraRawMaskOverlay(in: $0) }
        func covered(_ x: Double, _ y: Double) -> Int {
            let point = CGPoint(x: x, y: y).applying(toView)
            guard (0..<500).contains(Int(point.x)), (0..<420).contains(Int(point.y)) else { return -1 }
            return Int(red[(Int(point.y) * 500 + Int(point.x)) * 4 + 3])
        }
        let along = CGVector(dx: cos(Double.pi / 6), dy: -sin(Double.pi / 6))
        #expect(covered(shape.center.x, shape.center.y) == 127)
        // Up to the rim along its long axis, which rises to the right, and not past it or along the mirrored one.
        for side in [-1.0, 1] {
            #expect(covered(shape.center.x + side * along.dx * shape.radiusX * 0.9, shape.center.y + side * along.dy * shape.radiusX * 0.9) > 110)
            #expect(covered(shape.center.x + side * along.dx * shape.radiusX * 1.1, shape.center.y + side * along.dy * shape.radiusX * 1.1) == 0)
            #expect(covered(shape.center.x + side * along.dx * shape.radiusX * 0.8, shape.center.y - side * along.dy * shape.radiusX * 0.8) == 0)
        }
        // Every handle leaves ink under it, and there's none where no line runs.
        let ink = try drawn { _ in session.drawCameraRawMaskHandles() }
        func marked(_ point: CGPoint) -> Bool {
            (-3...3).contains { dy in (-3...3).contains { dx in
                let x = Int(point.x) + dx, y = Int(point.y) + dy
                return (0..<500).contains(x) && (0..<420).contains(y) && ink[(y * 500 + x) * 4 + 3] > 0
            } }
        }
        for (handle, point) in CameraRawMaskHandles.places(shape, toView: toView) { #expect(marked(point), "\(handle)") }
        #expect(!marked(CGPoint(x: size.width * 0.7, y: size.height * 0.75).applying(toView)))
        if let folder = ProcessInfo.processInfo.environment["GRAPH_OUT"] { try save(red, ink, to: folder) }
        session.cancelFilter()
    }
    private func save(_ red: [UInt8], _ ink: [UInt8], to folder: String) throws {
        let context = try BrushRaster.context(width: 500, height: 420, mask: false), bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for i in 0..<500 * 420 {
            for c in 0..<3 {
                let under = 150 * (255 - Int(red[i * 4 + 3])) / 255 + Int(red[i * 4 + c])
                bytes[i * 4 + c] = UInt8(min(255, under * (255 - Int(ink[i * 4 + 3])) / 255 + Int(ink[i * 4 + c])))
            }
            bytes[i * 4 + 3] = 255
        }
        let image = try #require(context.makeImage())
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("canvas-drawn.png"))
    }
}
