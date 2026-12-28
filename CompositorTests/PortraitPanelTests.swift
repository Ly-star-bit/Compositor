import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The Portrait Retouch panel laid out in the window's right column. Nothing is put on the screen.
@MainActor struct PortraitPanelTests {
    private func scrolls(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
    }

    /// The panel as the column has it, in a window never shown.
    private func window(_ workspace: ProjectWorkspace, page: PortraitPanelPage = .auto, height: CGFloat = 700) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: PortraitRetouchPanel(workspace: workspace, page: page).environment(\.isInColumn, true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: StudioColumn.width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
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

    /// However little height the column has left, every page lies between the tabs and the panel's foot, and scrolls there:
    /// one that is taller would push the tabs out of sight.
    @Test(arguments: [900, 420, 230] as [CGFloat]) func everyPageStaysUnderTheTabs(_ height: CGFloat) async throws {
        let workspace = ProjectWorkspace()
        workspace.current.session.createDocument(width: 60, height: 40)
        for page in PortraitPanelPage.allCases {
            let (window, host) = window(workspace, page: page, height: height)
            try await until(window) { !scrolls(in: host).isEmpty }
            let frames = scrolls(in: host).map { $0.convert($0.bounds, to: host) }
            // The page on show alone: its own, and what scrolls in it.
            #expect(!frames.isEmpty && frames.count <= 2, "\(page.rawValue)")
            for frame in frames {
                #expect(frame.minY >= columnMargin + 24 && frame.maxY <= height && frame.height > 0, "\(page.rawValue): \(frame) in \(height)")
            }
            window.contentView = nil
        }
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
