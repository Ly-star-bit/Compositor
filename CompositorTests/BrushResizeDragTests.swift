import AppKit
import Testing
@testable import Compositor

/// A drag with Control and Option held resizes the brush, as Photoshop's does on the Mac and as a right-drag here does,
/// rather than picking a color or setting Clone Stamp's source.
@MainActor struct BrushResizeDragTests {
    typealias Made = CameraRawLayerRenderingTests
    private static let keys: NSEvent.ModifierFlags = [.control, .option]
    nonisolated private static let tools = [NavigationTool.brush, .spotHealing, .cloneStamp, .blur]

    private func canvas(_ tool: NavigationTool) throws -> (session: EditorSession, view: CanvasView, window: NSWindow) {
        let session = try Made.session(.eight), view = CanvasView(session: session)
        view.frame = CGRect(x: 0, y: 0, width: 600, height: 450)
        let window = CanvasWindow(view, scale: 1)
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: session.document?.size)
        session.selectTool(tool)
        session.brushSettings.diameter = 40
        session.brushSettings.hardness = 0.5
        session.foregroundColor = PaletteColor(red: 1, green: 0, blue: 1)
        return (session, view, window)
    }

    private func event(_ type: NSEvent.EventType, x: CGFloat, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 220), modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @Test(arguments: tools, [false, true]) func itResizesTheBrushAndNothingElse(tool: NavigationTool, right: Bool) throws {
        let (session, view, window) = try canvas(tool)
        defer { _ = window }
        let steps = session.history.undoCount, perPixel = session.viewport.pointsPerPixel
        func send(_ type: NSEvent.EventType, _ x: CGFloat, _ flags: NSEvent.ModifierFlags) throws {
            switch (type, right) {
            case (.leftMouseDown, false): view.mouseDown(with: try event(.leftMouseDown, x: x, flags))
            case (.leftMouseDown, true): view.rightMouseDown(with: try event(.rightMouseDown, x: x, flags))
            case (.leftMouseDragged, false): view.mouseDragged(with: try event(.leftMouseDragged, x: x, flags))
            case (.leftMouseDragged, true): view.rightMouseDragged(with: try event(.rightMouseDragged, x: x, flags))
            case (_, false): view.mouseUp(with: try event(.leftMouseUp, x: x, flags))
            case (_, true): view.rightMouseUp(with: try event(.rightMouseUp, x: x, flags))
            }
        }
        let keys: NSEvent.ModifierFlags = right ? [] : Self.keys
        try send(.leftMouseDown, 300, keys)
        try send(.leftMouseDragged, 330, keys)
        #expect(session.brushSettings.diameter == (40 + 60 / perPixel).rounded() && session.brushSettings.hardness == 0.5)
        // Back past the press, smaller; and with Shift the hardness instead, the size as it was.
        try send(.leftMouseDragged, 290, keys)
        #expect(session.brushSettings.diameter == (40 - 20 / perPixel).rounded())
        try send(.leftMouseDragged, 350, keys.union(.shift))
        #expect(session.brushSettings.diameter == 40 && abs(session.brushSettings.hardness - 0.75) < 0.001)
        // A key let go before the button: still the same drag.
        try send(.leftMouseDragged, 310, right ? [] : .option)
        #expect(session.brushSettings.diameter == (40 + 20 / perPixel).rounded())
        try send(.leftMouseUp, 310, right ? [] : .option)
        #expect(session.foregroundColor == PaletteColor(red: 1, green: 0, blue: 1) && session.cloneSource == nil)
        #expect(session.brushStroke == nil && session.warpStroke == nil && session.brushError == nil && session.history.undoCount == steps)
        // Over: the next move without the button resizes nothing.
        try send(.leftMouseDragged, 400, [])
        #expect(session.brushSettings.diameter == (40 + 20 / perPixel).rounded())
    }

    /// Option alone is what it was: the eyedropper, or Clone Stamp's source.
    @Test(arguments: tools) func optionAloneStillPicks(tool: NavigationTool) throws {
        let (session, view, window) = try canvas(tool)
        defer { _ = window }
        // After a resizing drag, too.
        for flags in [Self.keys, .option] {
            view.mouseDown(with: try event(.leftMouseDown, x: 300, flags))
            view.mouseDragged(with: try event(.leftMouseDragged, x: 301, flags))
            view.mouseUp(with: try event(.leftMouseUp, x: 301, flags))
        }
        session.cancelBrush()
        #expect((session.cloneSource != nil) == (tool == .cloneStamp))
        #expect((session.foregroundColor != PaletteColor(red: 1, green: 0, blue: 1)) == (tool == .brush || tool == .spotHealing))
    }
}
