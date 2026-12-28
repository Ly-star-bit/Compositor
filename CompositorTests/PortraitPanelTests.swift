import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The Portrait Retouch panel laid out as its window has it. Nothing is put on the screen.
@MainActor struct PortraitPanelTests {
    private func scrolls(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
    }

    /// The panel at its own size, in a window never shown.
    private func window(_ workspace: ProjectWorkspace, page: PortraitPanelPage = .auto) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: PortraitRetouchPanel(workspace: workspace, page: page).roundedControls().toggleStyle(.studio))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        return (window, host)
    }

    private func until(_ window: NSWindow, _ done: () -> Bool) async throws {
        for _ in 0..<200 {
            window.layoutIfNeeded()
            if done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The window is sized once, as it opens: every page is as tall as the first, lies between the tabs and the panel's foot, and
    /// scrolls there.
    @Test func everyPageStaysUnderTheTabs() async throws {
        let workspace = ProjectWorkspace()
        workspace.current.session.createDocument(width: 60, height: 40)
        for page in PortraitPanelPage.allCases {
            let (window, host) = window(workspace, page: page)
            #expect(host.fittingSize.width == 400 && host.fittingSize.height < 700, "\(page.rawValue): \(host.fittingSize), on a laptop's screen")
            try await until(window) { !scrolls(in: host).isEmpty }
            let frames = scrolls(in: host).map { $0.convert($0.bounds, to: host) }
            // The page on show alone: its own, and what scrolls in it.
            #expect(!frames.isEmpty && frames.count <= 2, "\(page.rawValue)")
            for frame in frames {
                #expect(frame.minY >= 20 + 28 && frame.maxY <= 20 + 28 + 12 + PortraitRetouchPanel.pageHeight && frame.height > 0, "\(page.rawValue): \(frame)")
            }
            window.contentView = nil
        }
    }

    /// Nothing on a page is wider than its cards: it would be cut off at the window's edge. Measured without the window's own width,
    /// which the panel has whatever is in it: what the column's narrower margins, and cards without any, leave.
    @Test func everyPageFitsThePanel() {
        let workspace = ProjectWorkspace(), room: CGFloat = 400 - 2 * 20 - 2 * 12 + 2 * columnMargin
        workspace.current.session.createDocument(width: 60, height: 40)
        for page in PortraitPanelPage.allCases {
            let panel = PortraitRetouchPanel(workspace: workspace, page: page).environment(\.isInColumn, true).roundedControls().toggleStyle(.studio)
            #expect(NSHostingController(rootView: panel).sizeThatFits(in: NSSize(width: room, height: 4000)).width <= room, "\(page.rawValue)")
        }
    }

    /// The backslash the button shows works with the keyboard in the panel's window, but not while a number is being typed.
    @Test func theBackslashComparesFromThePanel() throws {
        let session = EditorSession()
        session.createDocument(width: 60, height: 40)
        session.addBlankLayer()
        session.addAdjustment(.curves, opensEditor: false)
        #expect(session.canCompare)
        func key(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                          characters: "\\", charactersIgnoringModifiers: "\\", isARepeat: false, keyCode: 42))
        }
        #expect(try !session.holdsCompare(key(.keyDown), typing: true) && !session.holdsCompare(key(.keyDown, .command)) && !session.holdsCompare(key(.keyUp)))
        #expect(try session.holdsCompare(key(.keyDown)) && session.isComparing)
        #expect(try session.holdsCompare(key(.keyUp), typing: true) && !session.isComparing)
    }

    @MainActor @Observable final class Pages {
        var page = 1
        var number = 60.0
    }
    private struct TwoPages: View {
        let pages: Pages
        var body: some View {
            PanelPages(pages.page) { page in
                if page == 1 { TypedNumberField(title: "Strength", value: pages.number, range: 0...100) { pages.number = $0 } } else { Text(verbatim: "2") }
            }
        }
    }

    /// A number still being typed when another page is chosen is taken, though its page goes.
    @Test func aNumberBeingTypedIsTakenAsThePageChanges() async throws {
        let pages = Pages(), host = NSHostingView(rootView: TwoPages(pages: pages))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil }
        func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }
        try await until(window) { field(host) != nil }
        let number = try #require(field(host))
        #expect(window.makeFirstResponder(number))
        for _ in 0..<5 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        let editor = try #require(number.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("37", replacementRange: editor.selectedRange())
        pages.page = 2
        try await until(window) { field(host) == nil }
        #expect(field(host) == nil && pages.number == 37)
    }
}
