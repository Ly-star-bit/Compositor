import AppKit
import SwiftUI

/// A panel's scroll view. Its scroller lies over the contents, whatever the system is set to: with a mouse attached, macOS
/// takes 17 points for it, and the cards and rows inside stopped that short of the buttons above and below them. Where
/// there is more to scroll to, the contents fade out rather than being cut through a line of text.
struct PanelScrollView<Content: View>: View {
    /// The panel's own margin at the right, which the scroller goes in, clear of the contents.
    var margin: CGFloat = 0
    /// Off for a list that keeps its current row in sight, which may be the last one there's room for.
    var fades = true
    @ViewBuilder let content: () -> Content
    @State private var more = false

    var body: some View {
        ScrollView {
            content().padding(.trailing, margin).background(alignment: .top) { OverlayScroller().frame(width: 0, height: 0) }
        }
        .padding(.trailing, -margin)
        .onScrollGeometryChange(for: Bool.self) { $0.contentSize.height - $0.visibleRect.maxY > 4 } action: { _, new in more = new }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [PanelAppearance.content.opacity(0), PanelAppearance.content], startPoint: .top, endPoint: .bottom)
                .frame(height: 22)
                .opacity(fades && more ? 1 : 0)
                .animation(.easeOut(duration: 0.12), value: more)
                .allowsHitTesting(false)
        }
    }
}

/// Keeps the scroll view it is in on scrollers that lie over the contents.
private struct OverlayScroller: NSViewRepresentable {
    final class Finder: NSView {
        private var observation: NSKeyValueObservation?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = nil
            guard window != nil, let scroll = enclosingScrollView else { return }
            // Set back whenever the system's own setting is put on it, as it is when a mouse comes or goes.
            observation = scroll.observe(\.scrollerStyle, options: [.initial]) { scroll, _ in
                MainActor.assumeIsolated { if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay } }
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) {}
}

/// The layer list's scroll view: its scroller lies over the rows, so they and the highlight reach the panel's edge.
final class OverlayScrollView: NSScrollView {
    override var scrollerStyle: NSScroller.Style {
        get { .overlay }
        set { super.scrollerStyle = .overlay }
    }
}
