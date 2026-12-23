import AppKit
import SwiftUI
import Testing
@testable import Compositor

@MainActor
struct ToolRailTests {
    private let tools = NavigationTool.allCases.filter { $0 != .idle }

    @Test func widthsForOneAndTwoColumns() {
        #expect(ToolRailLayout.width(columns: 1) == 56)
        #expect(ToolRailLayout.width(columns: 2) == 92)
        #expect(ToolRailLayout.width(columns: 7) == 92, "anything past two is two")
    }

    @Test func rowsKeepTheOrderAndFillLeftToRight() {
        let one = ToolRailLayout.rows(tools, columns: 1)
        #expect(one.count == tools.count && one.allSatisfy { $0.count == 1 })
        let two = ToolRailLayout.rows(tools, columns: 2)
        #expect(two.count == (tools.count + 1) / 2)
        #expect(two.flatMap { $0 } == tools, "same order, read row by row")
        #expect(two.dropLast().allSatisfy { $0.count == 2 })
        #expect(ToolRailLayout.rows([], columns: 2).isEmpty)
    }

    @Test func railIsAsWideAsItsColumnsAndShorterInTwo() {
        let session = EditorSession()
        func size(_ columns: Int) -> CGSize {
            // The rail's contents: the scroll view around them would take any height it's offered.
            NSHostingView(rootView: ToolRailStack(session: session, columns: columns)).fittingSize
        }
        #expect(size(1).width == 56)
        #expect(size(2).width == 92)
        #expect(size(2).height < size(1).height * 0.75)
        // The rail chooses its columns by these, without measuring.
        #expect(size(1).height == ToolRailLayout.height(tools: ToolRailItem.all.count, columns: 1))
        #expect(size(2).height == ToolRailLayout.height(tools: ToolRailItem.all.count, columns: 2))
    }

    /// macOS draws some symbols in the app's language: Type's letters came out as the word 格式 in Chinese.
    @Test(arguments: ["zh-Hans", "ja", "ar"]) func theToolsLookTheSameInEveryLanguage(language: String) throws {
        let session = EditorSession()
        func drawn(_ language: String) throws -> Data {
            let renderer = ImageRenderer(content: ToolRailStack(session: session, columns: 1).environment(\.locale, Locale(identifier: language)))
            return try #require(renderer.cgImage?.dataProvider?.data) as Data
        }
        // A word in a symbol's place is there every time; a rendering that once came out otherwise on a busy machine isn't.
        #expect(try (0..<3).contains { _ in try drawn(language) == drawn("en") })
    }

    @Test func theRailTakesASecondColumnOnlyWhenOneDoesNotFit() {
        let needed = ToolRailLayout.height(tools: ToolRailItem.all.count, columns: 1)
        let host = NSHostingView(rootView: HStack(spacing: 0) { ToolRail(session: EditorSession()); Color.clear })
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: needed), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        func scrolls(at height: CGFloat) -> Bool {
            window.setContentSize(CGSize(width: 300, height: height))
            for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
            func find(_ view: NSView) -> Bool { view is NSScrollView || view.subviews.contains(where: find) }
            return find(host)
        }
        #expect(!scrolls(at: needed))
        #expect(scrolls(at: needed - 1), "two columns, in their scroll view")
        #expect(!scrolls(at: needed + 50), "and back to one")
    }

    /// One column while the window is tall enough for it; two, scrolling in an AppKit scroll view that has to give
    /// its contents the rail's whole width, when it isn't.
    @Test func railTakesTwoColumnsWhenOneDoesntFit() throws {
        let session = EditorSession()
        let tall = NSHostingView(rootView: ToolRailStack(session: session, columns: 1)).fittingSize.height
        func scrollView(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap(scrollView).first
        }
        func rail(height: CGFloat) -> NSHostingView<some View> {
            let host = NSHostingView(rootView: ToolRail(session: session).frame(height: height))
            host.frame = CGRect(x: 0, y: 0, width: 200, height: height)
            host.layoutSubtreeIfNeeded()
            return host
        }
        let roomy = rail(height: tall + 20)
        #expect(roomy.fittingSize.width == 56)
        #expect(scrollView(in: roomy) == nil, "one column needs no scrolling")
        let short = rail(height: 300)
        #expect(short.fittingSize.width == 92)
        let scroll = try #require(scrollView(in: short))
        #expect(scroll.frame.width == 92)
        #expect(scroll.documentView?.frame.width == 92)
    }

    /// Liquify has a button of its own beside Smear, sharing its row in two columns; Smear's own goes back to Blur or
    /// Smudge, whichever was last used.
    @Test func liquifyHasItsOwnButtonBesideSmear() throws {
        let items = ToolRailItem.all
        let smear = try #require(items.firstIndex(of: .tool(.blur)))
        #expect(items[smear + 1] == .liquify)
        #expect(items.count == NavigationTool.allCases.count, "every tool but none, and Liquify")
        #expect(ToolRailLayout.rows(items, columns: 2).contains([.tool(.blur), .liquify]))
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.selectTool(.blur)
        session.blurMode = .smudge
        session.selectLiquify(.bloat)
        #expect(session.tool == .blur && session.blurMode == .liquify && session.brushSettings.liquify == .bloat)
        #expect(session.smearMode == .smudge)
    }

    /// Liquify's tools are in the options bar, so picking it leaves the rail as it was: in a window tall enough for one
    /// column it stays one column, not flipping to two and back, moving the canvas, each time Liquify comes and goes.
    @Test func liquifyKeepsTheRailsSize() {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.selectTool(.brush)
        let sizes = [1, 2].map { NSHostingView(rootView: ToolRailStack(session: session, columns: $0)).fittingSize }
        session.selectLiquify(.push)
        #expect([1, 2].map { NSHostingView(rootView: ToolRailStack(session: session, columns: $0)).fittingSize } == sizes)
        let rail = NSHostingView(rootView: ToolRail(session: session).frame(height: sizes[0].height + 20))
        #expect(rail.fittingSize.width == 56, "one column, Liquify or not")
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
