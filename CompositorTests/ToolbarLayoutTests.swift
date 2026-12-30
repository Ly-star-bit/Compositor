import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The title bar's tabs and buttons hold still as the window is resized: the tabs just after what's before them, the
/// buttons at the right edge, at every width and without a second pass.
@MainActor @Suite(.serialized)
struct ToolbarLayoutTests {
    @Test func tabsAndButtonsHoldStillAsTheWindowResizes() async throws {
        // The test host's own editor window, with the real toolbar; run without the app, one of this test's, never shown.
        var window: NSWindow?
        let delegate = CompositorApplicationDelegate()
        if NSApplication.shared.delegate == nil {
            let host = NSHostingController(rootView: ContentView(session: delegate.session, applicationDelegate: delegate))
            host.sceneBridgingOptions = [.toolbars]
            host.sizingOptions = []
            let own = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            own.isReleasedWhenClosed = false
            // As the app's own is: a title has room of its own in the toolbar.
            own.titleVisibility = .hidden
            own.contentViewController = host
            own.setContentSize(NSSize(width: 1200, height: 700))
            own.layoutIfNeeded()
            window = own
        }
        for _ in 0..<50 where window == nil {
            window = NSApp.windows.first { $0.toolbar != nil && $0.contentView.flatMap { find(CanvasView.self, in: $0) } != nil }
            if window == nil { try await Task.sleep(for: .milliseconds(100)) }
        }
        let editor = try #require(window)
        let before = editor.frame
        defer { editor.setFrame(before, display: true) }
        var lefts: Set<CGFloat> = [], rights: Set<CGFloat> = []
        for width: CGFloat in [1300, 1310, 1323, 1290, 1200, 1050, 1180, 1320] {
            editor.setFrame(NSRect(x: before.minX, y: before.minY, width: width, height: before.height), display: true)
            for pass in 0..<2 {
                if pass == 1 { try await Task.sleep(for: .milliseconds(60)) }
                let items = editor.toolbar?.items.compactMap(\.view).filter { $0.window != nil } ?? []
                let strip = try #require(items.first { find(ToolbarItemStretchView.self, in: $0) != nil }, "no tabs at \(width)")
                let frame = strip.convert(strip.bounds, to: nil)
                let last = try #require(items.map { $0.convert($0.bounds, to: nil) }.max { $0.maxX < $1.maxX })
                let area = try #require(find(TitleBarDragView.self, in: strip))
                let drag = area.convert(area.bounds, to: nil)
                lefts.insert(frame.minX.rounded())
                rights.insert((editor.frame.width - last.maxX).rounded())
                #expect(last.minX > frame.maxX - 1, "the buttons are gone or under the tabs at \(width)")
                #expect(drag.maxX <= frame.maxX + 1 && drag.minX > frame.minX, "the tabs spill out of their room at \(width)")
                #expect(frame.width > width - last.width - 180, "the tabs have only \(frame.width) of \(width), beside \(last.width)")
            }
        }
        #expect(lefts.count == 1, "the tabs moved: \(lefts)")
        #expect(rights.count == 1, "the buttons moved: \(rights)")
        #expect((lefts.first ?? 0) > 80, "the tabs are over the window buttons")
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for child in view.subviews { if let match = find(type, in: child) { return match } }
        return nil
    }
}
