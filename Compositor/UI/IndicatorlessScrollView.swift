import AppKit
import SwiftUI

/// The tool rail scrolls when it overflows without showing or reserving space
/// for a macOS scroller, even when the system setting always shows scroll bars.
struct IndicatorlessScrollView<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> Container {
        Container(rootView: content())
    }

    func updateNSView(_ view: Container, context: Context) {
        view.update(content())
    }

    final class Container: NSScrollView {
        let host: NSHostingView<AnyView>

        /// Rows run down from the top, so contents shorter than the scroll view sit at its top, not its foot, as an
        /// unflipped clip view would leave them.
        final class TopClipView: NSClipView {
            override var isFlipped: Bool { true }
        }

        init(rootView: Content) {
            host = NSHostingView(rootView: AnyView(EmptyView()))
            super.init(frame: .zero)
            contentView = TopClipView()
            drawsBackground = false
            borderType = .noBorder
            hasVerticalScroller = false
            hasHorizontalScroller = false
            horizontalScrollElasticity = .none
            documentView = host
            update(rootView)
        }

        /// New contents, kept at the top of the frame they're given and telling it when their height changes, so the
        /// document follows contents that grow or shrink by themselves (Liquify's tools opening and folding away in
        /// the rail), not only when SwiftUI hands over new ones; left to the hosting view, shorter contents in the old,
        /// taller frame sat in its middle, with an empty band above them.
        func update(_ content: Content) {
            host.rootView = AnyView(content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] _ in
                    DispatchQueue.main.async { self?.updateDocumentSize() }
                }
                .frame(maxHeight: .infinity, alignment: .top))
            host.invalidateIntrinsicContentSize()
            updateDocumentSize()
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            updateDocumentSize()
        }

        func updateDocumentSize() {
            let height = host.fittingSize.height
            // As wide as the scroll view, so contents of any width (one column of tools or two) fit it.
            let size = NSSize(width: contentView.bounds.width, height: height)
            if host.frame.size != size { host.setFrameSize(size) }
            // Shorter than it was scrolled to (Liquify's tools folded away in the rail): back within it, at the top
            // when it all fits, rather than leaving the space it took empty.
            let clip = contentView
            let lowest = max(0, height - clip.bounds.height)
            if clip.bounds.origin.y > lowest || clip.bounds.origin.y < 0 {
                clip.scroll(to: NSPoint(x: 0, y: min(max(0, clip.bounds.origin.y), lowest)))
                reflectScrolledClipView(clip)
            }
            verticalScrollElasticity = height > contentView.bounds.height + 1 ? .allowed : .none
        }
    }
}
