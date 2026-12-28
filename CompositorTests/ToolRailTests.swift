import AppKit
import SwiftUI
import Testing
@testable import Compositor

@MainActor
struct ToolRailTests {
    /// Whatever the window's height, a tool is where it was: the rail once went to one column in a tall window.
    @Test(arguments: [300, 760, 1200, 2400] as [CGFloat]) func alwaysTwoColumns(height: CGFloat) throws {
        let host = NSHostingView(rootView: ToolRail(session: EditorSession()).frame(height: height))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: height)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width == ToolRailLayout.width)
        // Scrolls when the window is too short, in an AppKit scroll view that has to give its contents the rail's whole width.
        func scrollView(in view: NSView) -> NSScrollView? { view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first }
        let scroll = try #require(scrollView(in: host))
        #expect(scroll.frame.width == ToolRailLayout.width && scroll.documentView?.frame.width == ToolRailLayout.width)
    }

    @Test func rowsKeepTheOrderAndFillLeftToRight() {
        let rows = ToolRailLayout.rows(ToolRailItem.all)
        #expect(rows.count == (ToolRailItem.all.count + 1) / 2)
        #expect(rows.flatMap { $0 } == ToolRailItem.all, "same order, read row by row")
        #expect(rows.dropLast().allSatisfy { $0.count == 2 })
        #expect(ToolRailLayout.rows([Int]()).isEmpty)
        // A line before the tools that retouch, that draw and that look, each at the start of a row.
        #expect(rows.filter(ToolRailLayout.startsGroup).count == 3)
    }

    @Test func theRailFitsALaptopsWindow() {
        let size = NSHostingView(rootView: ToolRailStack(session: EditorSession())).fittingSize
        #expect(size.width == ToolRailLayout.width && size.height < 520, "\(size)")
    }

    /// macOS draws some symbols in the app's language: Type's letters came out as the word 格式 in Chinese.
    @Test(arguments: ["zh-Hans", "ja", "ar"]) func theToolsLookTheSameInEveryLanguage(language: String) throws {
        let session = EditorSession()
        func drawn(_ language: String) throws -> Data {
            let renderer = ImageRenderer(content: ToolRailStack(session: session).environment(\.locale, Locale(identifier: language)))
            return try #require(renderer.cgImage?.dataProvider?.data) as Data
        }
        // A word in a symbol's place is there every time; a rendering that once came out otherwise on a busy machine isn't.
        #expect(try (0..<3).contains { _ in try drawn(language) == drawn("en") })
    }

    /// Liquify has a button of its own beside Smear, sharing its row in two columns; Smear's own goes back to Blur or
    /// Smudge, whichever was last used.
    @Test func liquifyHasItsOwnButtonBesideSmear() throws {
        let items = ToolRailItem.all
        let smear = try #require(items.firstIndex(of: .tool(.blur)))
        #expect(items[smear + 1] == .liquify)
        #expect(items.count == NavigationTool.allCases.count, "every tool but none, and Liquify")
        #expect(ToolRailLayout.rows(items).contains([.tool(.blur), .liquify]))
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.selectTool(.blur)
        session.blurMode = .smudge
        session.selectLiquify(.bloat)
        #expect(session.tool == .blur && session.blurMode == .liquify && session.brushSettings.liquify == .bloat)
        #expect(session.smearMode == .smudge)
    }

    /// Liquify's tools are in the options bar, so picking it leaves the rail as it was.
    @Test func liquifyKeepsTheRailsSize() {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.selectTool(.brush)
        let size = NSHostingView(rootView: ToolRailStack(session: session)).fittingSize
        session.selectLiquify(.push)
        #expect(NSHostingView(rootView: ToolRailStack(session: session)).fittingSize == size)
    }

    /// Contents that grow or shrink by themselves, not only when SwiftUI hands over new ones, start at the top of the
    /// scroll view; shrunk after scrolling down, they go back to the top, with nothing empty above them.
    @Test func scrollingContentsStayAtTheTop() async throws {
        let model = ScrollModel()
        let host = NSHostingView(rootView: IndicatorlessScrollView { ScrollModelView(model: model) }.frame(width: 92, height: 560))
        host.frame = CGRect(x: 0, y: 0, width: 92, height: 560)
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(Self.scrollView(in: host))
        let document = try #require(scroll.documentView)
        #expect(scroll.contentView.isFlipped)
        #expect(document.frame.height == 300 && document.frame.origin == .zero, "shorter than the view, at its top")
        /// The contents redraw, then tell the scroll view their height, a turn of the run loop later: however long that
        /// takes while other tests keep the main thread busy.
        func settle(_ done: () -> Bool) async throws {
            for _ in 0..<150 where !done() {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
        }
        // Taller than the view, scrolled to the foot, then short again.
        model.tall = true
        try await settle { document.frame.height == 900 }
        #expect(document.frame.height == 900)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 900 - scroll.contentView.bounds.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        #expect(scroll.contentView.bounds.origin.y > 0)
        model.tall = false
        try await settle { document.frame.height == 300 && scroll.contentView.bounds.origin.y == 0 }
        #expect(document.frame.height == 300 && document.frame.origin == .zero)
        #expect(scroll.contentView.bounds.origin.y == 0, "back at the top, nothing empty above")
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first
    }
}

/// Contents whose height changes by themselves.
@Observable private final class ScrollModel {
    var tall = false
}

private struct ScrollModelView: View {
    let model: ScrollModel
    var body: some View { Color.gray.frame(height: model.tall ? 900 : 300) }
}
