import AppKit
import SwiftUI

/// The measurements of a row in the Layers panel, in points, and its few grays.
enum LayerRow {
    /// A row's plate, seen while the layer is selected, and the gap under it.
    static let height: CGFloat = 40, gap: CGFloat = 1
    /// From the panel's edges to the plate.
    static let inset: CGFloat = 6
    /// From the panel's edge to the thumbnail; the eye has the room between that and the plate's edge.
    static let thumbnailStart: CGFloat = 36
    static let thumbnail = CGSize(width: 48, height: 32)
    /// Between the thumbnails and the name.
    static let nameGap: CGFloat = 9
    /// How far a folder's contents, and a clipped layer, step in. No more than eight steps, or no name would be left.
    static func indent(depth: Int, clipped: Bool) -> CGFloat { CGFloat(min(depth, 8) + (clipped ? 1 : 0)) * 16 }
    static let effectHeight: CGFloat = 24

    /// How tall a row with that many effects listed under the layer is: they end a little above the plate's edge.
    static func height(effects: Int) -> CGFloat { height + gap + (effects == 0 ? 0 : CGFloat(effects) * effectHeight + 3) }

    /// The plate of a selected layer, or of a selected effect.
    static let chosen = NSColor(CompositorAppearance.gray(dark: 60.0 / 255, light: 0.875))
    /// Behind a picture narrower than its thumbnail, and an adjustment's sign.
    static let picture = NSColor(CompositorAppearance.gray(dark: 46.0 / 255, light: 0.92))
    static let ink = NSColor(CompositorAppearance.ink)
    static let text = NSColor(CompositorAppearance.rowText)
    static let quiet = NSColor(CompositorAppearance.secondaryText)

    /// The box a canvas's picture is made for so that it fits the thumbnail either way (`CanvasThumbnail.fittedSize`).
    static func box(canvas: CGSize) -> CGFloat {
        guard canvas.width > 0, canvas.height > 0, canvas.width.isFinite, canvas.height.isFinite else { return thumbnail.height }
        return max(canvas.width, canvas.height) * min(thumbnail.width / canvas.width, thumbnail.height / canvas.height)
    }
}

/// A hairline along the layer list's top or bottom edge while there are more rows past it, and none where the list ends.
/// Ignored by clicks.
final class LayerListEdge: NSView {
    private let atTop: Bool

    /// One at each edge of `scroll`, which has its list.
    static func add(to scroll: NSScrollView) {
        for atTop in [true, false] { scroll.addSubview(LayerListEdge(atTop: atTop, scroll)) }
    }

    private init(atTop: Bool, _ scroll: NSScrollView) {
        self.atTop = atTop
        super.init(frame: .zero)
        isHidden = true
        // The list scrolls, or it or the panel gets taller or shorter.
        for (name, view) in [(NSView.boundsDidChangeNotification, scroll.contentView), (NSView.frameDidChangeNotification, scroll.contentView),
                             (NSView.frameDidChangeNotification, scroll.documentView)] {
            view?.postsBoundsChangedNotifications = true
            view?.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(update), name: name, object: view)
        }
    }
    required init?(coder: NSCoder) { nil }

    @objc private func update() {
        guard let scroll = superview as? NSScrollView, let list = scroll.documentView else { return }
        let shown = scroll.contentView.bounds, whole = scroll.bounds
        // A scroll view leaves what else is in it as it was when it's resized.
        frame = NSRect(x: 0, y: atTop == scroll.isFlipped ? 0 : whole.height - 1, width: whole.width, height: 1)
        isHidden = atTop ? shown.minY < 1 : list.frame.maxY - LayerRow.gap - shown.maxY < 1
    }
    override func draw(_ dirtyRect: NSRect) {
        LayerRow.ink.withAlphaComponent(0.08).setFill()
        bounds.fill()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A layer as the folded panel's one line shows it: its picture, or what kind of layer it is.
struct LayerLinePicture: View {
    let layer: ImageLayer
    private var symbol: String? { layer.adjustment?.kind.symbol ?? (layer.isGroup ? "folder" : layer.liveText != nil ? "textformat" : nil) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        ZStack {
            Color(nsColor: LayerRow.picture)
            // In Chinese the text symbol is a word of its own, too long for this.
            if let symbol { Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(CompositorAppearance.rowText).environment(\.locale, Locale(identifier: "en")) }
            else if let image = layer.asset?.thumbnail { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(width: 33, height: 22).clipShape(shape)
        .overlay { shape.strokeBorder(CompositorAppearance.ink.opacity(0.10), lineWidth: 0.5) }
    }
}
