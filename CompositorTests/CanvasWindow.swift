import AppKit
@testable import Compositor

/// A window, never shown, for a canvas under test, on a screen of the scale the test asks for whatever this Mac's is: the
/// canvas takes its scale from its window as soon as a test waits for anything, and a frame made for another scale then
/// shows another part of the page.
final class CanvasWindow: NSWindow {
    private let scale: CGFloat

    init(_ canvas: NSView, scale: CGFloat = 1) {
        self.scale = scale
        super.init(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
        contentView = canvas
    }

    override var backingScaleFactor: CGFloat { scale }

    /// Whether the canvas goes by it, for a test to say so rather than find its pictures apart.
    var isFollowed: Bool { (contentView as? CanvasView)?.session.viewport.backingScale == scale }
}
