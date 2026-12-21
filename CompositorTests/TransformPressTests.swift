import AppKit
import Testing
@testable import Compositor

/// With the Move tool a press drags the active layer wherever it lands, not only inside its bounds.
///
/// The drags below hold Control, which is what drags a layer freely (EditorCanvas: "Control drags freely").
/// Without it the move snaps to the canvas and to the other layers, and a 20 x 10 drag from the middle of a
/// 400 x 300 canvas lands inside `TransformSnap.distance`, so the layer springs back - the snapping working,
/// not the press failing. What these tests are about is that the press drags at all.
@MainActor
struct TransformPressTests {
    private func makeCanvas() throws -> (EditorSession, CanvasView, NSWindow) {
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 100, height: 100, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Red")) // centered: 150–250 × 100–200
        session.selectTool(.move)
        let view = CanvasView(session: session)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = view
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: try #require(session.document?.size))
        view.synchronizeDisplay()
        return (session, view, window)
    }

    private func drag(_ session: EditorSession, _ view: CanvasView, in window: NSWindow, from start: CGPoint, to end: CGPoint,
                      flags: NSEvent.ModifierFlags = []) throws {
        let size = try #require(session.document?.size)
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            let spot = session.viewport.viewPoint(from: point, documentSize: size)
            return try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: spot.x, y: view.bounds.height - spot.y),
                modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, at: start))
        view.mouseDragged(with: try event(.leftMouseDragged, at: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)))
        view.mouseDragged(with: try event(.leftMouseDragged, at: end))
        view.mouseUp(with: try event(.leftMouseUp, at: end))
    }

    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 }

    @Test func warpDragsStayPendingAndOptionPinsInsteadOfDuplicating() throws {
        let (session, view, window) = try makeCanvas()
        session.beginWarp()
        let transform = try #require(session.transformEdit?.draft)
        let points = WarpMesh().controls(transform)
        try drag(session, view, in: window, from: points[5], to: points[5], flags: .option)
        #expect(session.transformEdit?.mesh?.pins == [5])
        #expect(session.document?.layers.count == 1)
        // A handle of an anchor that is not pinned bends the line through it, and that anchor holds its place.
        let handle = WarpMesh.handle(6, 2)
        let end = CGPoint(x: points[handle].x + 15, y: points[handle].y - 15)
        try drag(session, view, in: window, from: points[handle], to: end)
        let mesh = try #require(session.transformEdit?.mesh)
        #expect(near(mesh.controls(transform)[handle], end))
        #expect(near(mesh.controls(transform)[6], points[6]))
        #expect(near(mesh.controls(transform)[5], points[5]))
        #expect(session.transformEdit?.persistent == true)
        try drag(session, view, in: window, from: points[5], to: points[5], flags: .option)
        try drag(session, view, in: window, from: points[5], to: end)
        let updated = try #require(session.transformEdit?.mesh)
        #expect(near(updated.controls(transform)[5], end))
    }

    @Test func draggingOutsideTheLayerMovesIt() throws {
        let (session, view, window) = try makeCanvas()
        try drag(session, view, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 40, y: 30), flags: .control)
        #expect(session.transformEdit?.persistent == true, "a drag waits for Return, as in Photoshop")
        session.commitTransform()
        #expect(session.transformEdit == nil)
        let origin = try #require(session.activeLayer?.transform.origin)
        #expect(near(origin, CGPoint(x: 170, y: 110)), "layer origin \(origin)")
    }

    /// A drag no longer applies itself: the box stays up for more adjustments until Return, and Esc throws it away.
    @Test func aDragWaitsForReturnAndEscTakesItBack() throws {
        let (session, view, window) = try makeCanvas()
        func key(_ code: UInt16) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                                          isARepeat: false, keyCode: code))
        }
        try drag(session, view, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 40, y: 30), flags: .control)
        #expect(session.activeLayer?.transform.origin == CGPoint(x: 150, y: 100), "nothing applied yet")
        view.keyDown(with: try key(53))
        #expect(session.transformEdit == nil && session.activeLayer?.transform.origin == CGPoint(x: 150, y: 100))
        try drag(session, view, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 40, y: 30), flags: .control)
        view.keyDown(with: try key(36))
        #expect(session.transformEdit == nil)
        #expect(near(try #require(session.activeLayer?.transform.origin), CGPoint(x: 170, y: 110)))
    }

    /// With the box up, the reference point can be dragged elsewhere, and rotation then turns about it.
    @Test func theReferencePointCanBeDraggedAndRotationTurnsAboutIt() throws {
        let (session, view, window) = try makeCanvas()
        try drag(session, view, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 20, y: 20), flags: .control)
        #expect(session.transformEdit?.persistent == true)
        try drag(session, view, in: window, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 150, y: 150), flags: .control)
        #expect(near(try #require(session.transformEdit?.pivot), CGPoint(x: 0, y: 0.5)), "\(session.transformEdit?.pivot ?? .zero)")
        let before = try #require(session.transformEdit?.draft.point(CGPoint(x: 0, y: 0.5)))
        session.rotateTransform(by: 90)
        #expect(near(try #require(session.transformEdit?.draft.point(CGPoint(x: 0, y: 0.5))), before))
    }

    /// With the box up a press outside the canvas applies the transform, but not one on a handle out there: a layer
    /// the size of the canvas has half of each corner handle past its edge.
    @Test func aHandleOutsideTheCanvasIsStillDragged() throws {
        let (session, view, window) = try makeCanvas()
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        let whole = LayerTransform(origin: .zero, size: CGSize(width: 400, height: 300))
        session.document?.layers[index].transform = whole
        session.beginTransform()
        view.synchronizeDisplay()
        let scale = session.viewport.pointsPerPixel
        // Four points up and to the left of the top-left corner: on its handle, off the canvas.
        try drag(session, view, in: window, from: CGPoint(x: -4 / scale, y: -4 / scale), to: CGPoint(x: 40, y: 30), flags: .control)
        let draft = try #require(session.transformEdit?.draft, "still transforming")
        #expect(draft.origin.x > 20 && draft.size.width < 390, "\(draft)")
        // Well clear of the box and its handles, left of the canvas: that press applies it.
        try drag(session, view, in: window, from: CGPoint(x: -60 / scale, y: 150), to: CGPoint(x: -60 / scale, y: 150), flags: .control)
        #expect(session.transformEdit == nil)
        #expect(session.activeLayer?.transform == draft)
    }

    /// A gesture chosen from the box's menu is what a handle dragged with no key held does, and the next transform
    /// starts free again.
    @Test func aGestureChosenFromTheBoxMenuIsWhatAPlainHandleDragDoes() throws {
        let (session, view, window) = try makeCanvas()
        session.beginTransform()
        session.transformEdit?.gesture = .skew
        view.synchronizeDisplay()
        // The top side's handle, dragged along it: the top edge slides and the bottom one holds.
        try drag(session, view, in: window, from: CGPoint(x: 200, y: 100), to: CGPoint(x: 230, y: 100), flags: .control)
        let corners = try #require(session.transformEdit?.corners)
        #expect(near(corners[0], CGPoint(x: 180, y: 100)) && near(corners[1], CGPoint(x: 280, y: 100)), "\(corners)")
        #expect(near(corners[3], CGPoint(x: 150, y: 200)) && near(corners[2], CGPoint(x: 250, y: 200)), "\(corners)")
        #expect(session.transformEdit?.gesture == .skew)
        session.commitTransform()
        session.beginTransform()
        #expect(session.transformEdit?.gesture == .free)
    }

    /// The reference point of a distorted shape is drawn where turns go about it, and dragged, it follows the pointer.
    @Test func aDistortedShapesReferencePointFollowsTheDrag() throws {
        let (session, view, window) = try makeCanvas()
        session.beginTransform()
        session.beginDistort()
        session.previewCorners([CGPoint(x: 150, y: 100), CGPoint(x: 260, y: 110), CGPoint(x: 250, y: 200), CGPoint(x: 150, y: 200)])
        view.synchronizeDisplay()
        let middle = try #require(session.transformEdit?.anchor)
        try drag(session, view, in: window, from: middle, to: CGPoint(x: 170, y: 120), flags: .control)
        #expect(near(try #require(session.transformEdit?.anchor), CGPoint(x: 170, y: 120)))
        #expect(session.transformEdit?.corners?.first.map { near($0, CGPoint(x: 150, y: 100)) } == true, "the shape stays")
    }

    @Test func draggingInsideWarpCarriesTheAnchorsRoundItAndLeavesPinnedPoints() throws {
        let (session, view, window) = try makeCanvas()
        session.beginWarp()
        let transform = try #require(session.transformEdit?.draft)
        let original = WarpMesh().controls(transform)
        try drag(session, view, in: window, from: original[5], to: original[5], flags: .option)
        let center = transform.point(CGPoint(x: 0.5, y: 0.5))
        try drag(session, view, in: window, from: center, to: CGPoint(x: center.x, y: center.y - 20))
        let mesh = try #require(session.transformEdit?.mesh)
        let moved = mesh.controls(transform)
        // The pinned anchor holds; the anchors round the grabbed place go up with it, the nearest furthest, and the
        // corners, two cells off, stay where they were.
        #expect(near(moved[5], original[5]))
        #expect(moved[6].y < original[6].y && moved[10].y < original[10].y && moved[9].y < original[9].y)
        #expect(original[1].y - moved[1].y > 0 && original[1].y - moved[1].y < original[6].y - moved[6].y)
        #expect(near(moved[0], original[0]) && near(moved[15], original[15]))
        // The grabbed place itself went nearly the whole way: the anchors left to carry it are one short.
        let grid = mesh.grid(transform, divisions: 6)
        #expect(abs(grid[3 * 7 + 3].y - (center.y - 20)) < 1 && abs(grid[3 * 7 + 3].x - center.x) < 1)
        // The center cell has shifted above its original position. Hit its current shape.
        let currentCenter = mesh.grid(transform, divisions: 12)[6 * 13 + 6]
        let unit = try #require(mesh.surfacePoint(at: currentCenter, transform: transform))
        #expect(near(unit, CGPoint(x: 0.5, y: 0.5)))
        #expect(mesh.surfacePoint(at: transform.origin, transform: transform) != nil)
        #expect(mesh.surfacePoint(at: CGPoint(x: transform.origin.x - 15, y: center.y), transform: transform) == nil)
    }

    @Test func optionDraggingOutsideTheLayerDuplicatesIt() throws {
        let (session, view, window) = try makeCanvas()
        try drag(session, view, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 40, y: 30), flags: [.option, .control])
        session.commitTransform()
        let origins = try #require(session.document?.layers.map(\.transform.origin))
        #expect(origins.count == 2, "\(origins)")
        #expect(origins.contains { near($0, CGPoint(x: 150, y: 100)) } && origins.contains { near($0, CGPoint(x: 170, y: 110)) },
                "the original stays and the copy moves: \(origins)")
    }

    /// Command flips Auto Select for as long as it's held, as in Photoshop: with the box off it picks the layer
    /// under the pointer, and with it on it leaves the active layer where the drag goes.
    @Test(arguments: [false, true])
    func commandFlipsAutoSelectWhileHeld(autoSelect: Bool) throws {
        let (session, view, window) = try makeCanvas()
        let red = try #require(session.activeLayerID)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Blue"))
        let blue = try #require(session.activeLayerID)
        // The blue layer goes to the bottom, under the red square, and stays the active layer.
        let layers = try #require(session.document?.layers)
        session.document?.layers = layers.filter { $0.id == blue } + layers.filter { $0.id != blue }
        session.transformAutoSelect = autoSelect
        view.synchronizeDisplay()
        try drag(session, view, in: window, from: CGPoint(x: 210, y: 170), to: CGPoint(x: 230, y: 180), flags: [.command, .control])
        session.commitTransform()
        let moved = autoSelect ? blue : red
        #expect(session.activeLayerID == moved)
        let origin = try #require(session.document?.layers.first { $0.id == moved }?.transform.origin)
        #expect(near(origin, autoSelect ? CGPoint(x: 20, y: 10) : CGPoint(x: 170, y: 110)), "\(origin)")
    }

    /// Cmd-Shift-click adds the layer under the pointer to the selection even with Auto Select on.
    @Test func commandShiftClickAddsALayerWithAutoSelectOn() throws {
        let (session, view, window) = try makeCanvas()
        let red = try #require(session.activeLayerID)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Blue"))
        let blue = try #require(session.activeLayerID)
        let layers = try #require(session.document?.layers)
        session.document?.layers = layers.filter { $0.id == blue } + layers.filter { $0.id != blue }
        session.transformAutoSelect = true
        view.synchronizeDisplay()
        try drag(session, view, in: window, from: CGPoint(x: 210, y: 170), to: CGPoint(x: 210, y: 170), flags: [.command, .shift])
        #expect(session.selectedLayerIDs == [red, blue])
    }

    // MARK: Pixels selected

    private func select(_ session: EditorSession, _ view: CanvasView, _ rect: CGRect) {
        session.applySelection(CGPath(rect: rect, transform: nil), mode: .replace, name: "Select")
        view.synchronizeDisplay()
    }

    private func mouse(_ type: NSEvent.EventType, _ session: EditorSession, _ view: CanvasView, in window: NSWindow, at point: CGPoint,
                       flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        let spot = session.viewport.viewPoint(from: point, documentSize: try #require(session.document?.size))
        return try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: spot.x, y: view.bounds.height - spot.y),
            modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// Waits for what a press or a release left going: pixels being lifted, or put back.
    private func settle(_ done: () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(for: .milliseconds(5)) }
        #expect(done())
    }

    private func alpha(_ session: EditorSession, x: Int, y: Int) async throws -> Int {
        let image = try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Int(bytes[(y * image.width + x) * 4 + 3])
    }

    /// With pixels selected the Move tool's box goes round them, not round their layer, as Photoshop's does.
    @Test func theBoxGoesRoundSelectedPixels() throws {
        let (session, view, _) = try makeCanvas()
        #expect(session.selectionTransformBox == nil)
        select(session, view, CGRect(x: 160, y: 110, width: 40, height: 30))
        #expect(session.selectionTransformBox == LayerTransform(origin: CGPoint(x: 160, y: 110), size: CGSize(width: 40, height: 30)))
        session.deselect()
        #expect(session.selectionTransformBox == nil)
    }

    /// A drag with pixels selected moves them, from wherever it starts, and leaves their layer where it was.
    @Test func draggingWithPixelsSelectedMovesThemAndNotTheirLayer() async throws {
        let (session, view, window) = try makeCanvas()
        select(session, view, CGRect(x: 160, y: 110, width: 40, height: 30))
        let layer = try #require(session.activeLayer?.transform)
        try drag(session, view, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 40, y: 25))
        try await settle { session.pixelMove == nil }
        #expect(session.transformEdit == nil && session.activeLayer?.transform == layer)
        #expect(session.selection?.path.boundingBoxOfPath == CGRect(x: 180, y: 115, width: 40, height: 30))
        #expect(session.history.undoName == "Move Pixels")
        #expect(session.selectionTransformBox?.origin == CGPoint(x: 180, y: 115), "the box goes with them")
        // A hole where they were, and the layer's red where they are now.
        #expect(try await alpha(session, x: 165, y: 112) == 0)
        #expect(try await alpha(session, x: 200, y: 130) == 255)
    }

    /// The box's menu with pixels selected turns them, lifted as a press on the box lifts them, not their layer: the
    /// box drawn round them is what it acts on.
    @Test func theBoxMenuTurnsTheSelectedPixelsNotTheirLayer() async throws {
        let (session, view, _) = try makeCanvas()
        select(session, view, CGRect(x: 160, y: 110, width: 40, height: 30))
        let layer = try #require(session.activeLayer?.transform)
        #expect(session.canMoveSelectedPixels)
        let item = NSMenuItem()
        item.representedObject = NSNumber(value: 90.0)
        // The menu's own action, as Rotate 90° Clockwise calls it: popping the menu up would show it on screen.
        view.perform(NSSelectorFromString("turnTransform:"), with: item)
        try await settle { session.transformEdit?.floating != nil }
        let draft = try #require(session.transformEdit?.draft)
        #expect(abs(draft.rotation - 90) < 0.01 && draft.size == CGSize(width: 40, height: 30), "\(draft)")
        session.commitTransform()
        #expect(session.activeLayer?.transform == layer, "the layer itself stays")
    }

    /// A drag of one of the box's handles lifts the selected pixels as Cmd-T does and scales them: the layer stays.
    @Test func draggingAHandleOfTheBoxTransformsTheSelectedPixels() async throws {
        let (session, view, window) = try makeCanvas()
        select(session, view, CGRect(x: 160, y: 110, width: 40, height: 30))
        let layer = try #require(session.activeLayer?.transform), count = session.history.undoCount
        // The middle of the box's right side.
        let handle = CGPoint(x: 200, y: 125)
        view.mouseDown(with: try mouse(.leftMouseDown, session, view, in: window, at: handle, flags: .control))
        try await settle { session.transformEdit?.floating != nil }
        view.mouseDragged(with: try mouse(.leftMouseDragged, session, view, in: window, at: CGPoint(x: 220, y: 125), flags: .control))
        view.mouseUp(with: try mouse(.leftMouseUp, session, view, in: window, at: CGPoint(x: 220, y: 125), flags: .control))
        let edit = try #require(session.transformEdit)
        #expect(edit.floating != nil && edit.persistent, "it waits for Return, as Cmd-T's does")
        #expect(abs(edit.draft.size.width - 60) < 1, "\(edit.draft)")
        #expect(session.document?.layers.count == 2)
        session.commitTransform()
        #expect(session.document?.layers.count == 1 && session.activeLayer?.transform == layer)
        #expect(session.history.undoCount == count + 1 && session.history.undoName == "Transform Selection")
        #expect(abs((session.selectionTransformBox?.size.width ?? 0) - 60) < 1, "the box is round what was transformed")
    }

    /// The button up again before the pixels are lifted: the box waits, and the next drag of a handle scales them.
    @Test func aClickOnAHandleLiftsTheSelectedPixelsForTheNextDrag() async throws {
        let (session, view, window) = try makeCanvas()
        select(session, view, CGRect(x: 160, y: 110, width: 40, height: 30))
        let handle = CGPoint(x: 200, y: 125)
        view.mouseDown(with: try mouse(.leftMouseDown, session, view, in: window, at: handle))
        view.mouseUp(with: try mouse(.leftMouseUp, session, view, in: window, at: handle))
        try await settle { session.transformEdit?.floating != nil }
        #expect(session.transformEdit?.draft.size == CGSize(width: 40, height: 30))
        try drag(session, view, in: window, from: handle, to: CGPoint(x: 220, y: 125), flags: .control)
        #expect(abs((session.transformEdit?.draft.size.width ?? 0) - 60) < 1)
        session.cancelTransform()
        #expect(session.document?.layers.count == 1 && session.transformEdit == nil)
    }

    /// A second press while the pixels are still being lifted — on the handle again, or inside the box — starts
    /// nothing of its own: one floating layer, and Escape puts everything back.
    @Test(arguments: [200.0, 180.0])
    func aPressWhileTheSelectedPixelsAreLiftedWaits(x: Double) async throws {
        let (session, view, window) = try makeCanvas()
        select(session, view, CGRect(x: 160, y: 110, width: 40, height: 30))
        let before = session.document, count = session.history.undoCount
        let handle = CGPoint(x: 200, y: 125), second = CGPoint(x: x, y: 125)
        view.mouseDown(with: try mouse(.leftMouseDown, session, view, in: window, at: handle))
        view.mouseUp(with: try mouse(.leftMouseUp, session, view, in: window, at: handle))
        view.mouseDown(with: try mouse(.leftMouseDown, session, view, in: window, at: second))
        view.mouseUp(with: try mouse(.leftMouseUp, session, view, in: window, at: second))
        try await settle { session.transformEdit?.floating != nil }
        try await Task.sleep(for: .milliseconds(150))
        #expect(session.pixelMove == nil && session.document?.layers.count == 2)
        #expect(session.transformEdit?.draft.size == CGSize(width: 40, height: 30))
        session.cancelTransform()
        #expect(session.document == before && session.history.undoCount == count)
    }

    /// The mask the target, not the pixels: the selection isn't of them, and the box and the drag are the layer's.
    @Test func aSelectionWithTheMaskTargetedLeavesTheMoveToolOnTheLayer() throws {
        let (session, view, window) = try makeCanvas()
        session.addLayerMask()
        #expect(session.isMaskSelected)
        select(session, view, CGRect(x: 160, y: 110, width: 40, height: 30))
        #expect(session.selectionTransformBox == nil && !session.canTransformSelection)
        try drag(session, view, in: window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 40, y: 30), flags: .control)
        session.commitTransform()
        let origin = try #require(session.activeLayer?.transform.origin)
        #expect(near(origin, CGPoint(x: 170, y: 110)), "layer origin \(origin)")
    }

    /// A live shape with a selection left over it still moves whole: cutting pixels out of it would make plain pixels
    /// of it.
    @Test func aLiveShapeMovesWholeWhateverIsSelected() throws {
        let (session, view, window) = try makeCanvas()
        session.selectTool(.shape)
        session.beginShape(at: CGPoint(x: 40, y: 40))
        session.dragShape(to: CGPoint(x: 120, y: 100), square: false, fromCenter: false)
        session.finishShape()
        session.selectTool(.move)
        let shape = try #require(session.activeLayer)
        #expect(shape.liveShape != nil)
        select(session, view, CGRect(x: 50, y: 50, width: 30, height: 20))
        #expect(session.canTransformSelection && session.selectionTransformBox == nil && !session.canMoveSelectedPixels)
        try drag(session, view, in: window, from: CGPoint(x: 300, y: 250), to: CGPoint(x: 320, y: 260), flags: .control)
        session.commitTransform()
        let moved = try #require(session.activeLayer)
        #expect(moved.id == shape.id && moved.liveShape != nil, "still the shape")
        #expect(near(moved.transform.origin, CGPoint(x: shape.transform.origin.x + 20, y: shape.transform.origin.y + 10)),
                "\(moved.transform.origin)")
    }

    // MARK: Puppet pins

    /// A click on the picture places a pin, a drag from one moves it while the others hold, Option-click takes one out.
    @Test func puppetPinsArePlacedDraggedAndTakenOut() throws {
        let (session, view, window) = try makeCanvas()
        session.beginPuppetWarp()
        let transform = try #require(session.transformEdit?.draft)
        let first = CGPoint(x: 160, y: 110)
        try drag(session, view, in: window, from: first, to: first)
        #expect(session.transformEdit?.mesh?.puppet.count == 1 && session.transformEdit?.mesh?.changed == false)
        try drag(session, view, in: window, from: CGPoint(x: 240, y: 190), to: CGPoint(x: 250, y: 195))
        let mesh = try #require(session.transformEdit?.mesh)
        let pins = mesh.puppetPoints(transform)
        #expect(pins.count == 2 && mesh.changed && session.transformEdit?.persistent == true)
        #expect(near(pins[0], first) && near(pins[1], CGPoint(x: 250, y: 195)), "\(pins)")
        // A drag from a pin already there moves that one, and places no other.
        try drag(session, view, in: window, from: pins[1], to: CGPoint(x: 245, y: 185))
        let moved = try #require(session.transformEdit?.mesh).puppetPoints(transform)
        #expect(moved.count == 2 && near(moved[1], CGPoint(x: 245, y: 185)) && near(moved[0], first), "\(moved)")
        try drag(session, view, in: window, from: moved[1], to: moved[1], flags: .option)
        #expect(session.transformEdit?.mesh?.puppet.count == 1)
        #expect(session.document?.layers.count == 1)
    }
}
