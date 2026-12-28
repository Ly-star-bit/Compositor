import AppKit
import SwiftUI

/// The column at the window's right: the layers, and over them the dialog that is open until its OK or Cancel. One for the app,
/// as there is one window: which project is in front makes no difference to it. Camera Raw and the portrait panel aren't in it:
/// they are windows, to be moved where the person likes.
@MainActor @Observable final class StudioColumn {
    static let shared = StudioColumn()

    /// A dialog handed to the column, its view kept by it: taken out of the window and put back, it is as it was left.
    @MainActor @Observable final class Panel: Identifiable {
        let identifier: NSUserInterfaceItemIdentifier
        let title: String
        /// What its contents take, once they have been laid out.
        fileprivate(set) var height: CGFloat?
        @ObservationIgnored fileprivate(set) var view = NSView()
        /// Where it is in a window, while it's on show.
        @ObservationIgnored fileprivate(set) weak var holder: StudioPanelHolder?
        nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }

        fileprivate init(identifier: NSUserInterfaceItemIdentifier, title: String) {
            self.identifier = identifier
            self.title = title
        }
    }

    /// The dialog that is open.
    private(set) var edit: Panel?
    /// In an editor's window, while there is one: without it dialogs open in windows of their own.
    @ObservationIgnored fileprivate weak var place: NSView?
    var window: NSWindow? { place?.window }

    /// The column's width, and how far it can be dragged: any narrower and the sliders have no travel left.
    static let widths: ClosedRange<Double> = 340...480
    static let width = 350.0
    static let widthKey = "studio.columnWidth"
    /// `wanted` brought into range, and in a small window no wider than leaves the photo and the tool's options as much.
    static func width(_ wanted: Double, in window: Double) -> Double { min(widths.upperBound, max(widths.lowerBound, min(wanted, window - 420))) }

    /// Opens a dialog in the column. False without a column to open it in.
    func open(_ identifier: NSUserInterfaceItemIdentifier, title: String, content: some View) -> Bool {
        guard window != nil else { return false }
        let panel = Panel(identifier: identifier, title: title)
        let host = NSHostingView(rootView: ColumnContents(panel: panel, content: content.environment(\.isInColumn, true).roundedControls().toggleStyle(.studio)))
        // It fills the room it's given. Measured by AppKit in its constraint pass it would throw (see `FloatingPanelController`).
        host.sizingOptions = []
        panel.view = host
        edit = panel
        takeKeyboard()
        watchKeys()
        return true
    }

    /// The keyboard may be in a panel's window, whose button opened the dialog: Return, Escape and what is typed are the dialog's.
    private func takeKeyboard() {
        if let window, window.isVisible, !window.isKeyWindow, window.attachedSheet == nil { window.makeKey() }
    }

    @ObservationIgnored private var keyMonitor: Any?

    private func watchKeys() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.sendsPast(event) == true || self?.goesRound(event) == true } ? nil : event
        }
    }

    /// Return and Escape are the dialog's OK and Cancel wherever the keyboard is in the window. Where something else is under
    /// way that has its own, they go straight to that, and the dialog doesn't hear of them. In the middle of a slider's drag
    /// they are nobody's: passed on, they would come back to the dialog's buttons by way of the window.
    func sendsPast(_ event: NSEvent) -> Bool {
        guard let holder = edit?.holder, let window = holder.window, event.window === window, [36, 76, 53].contains(event.keyCode),
              event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        if holder.isTypingElsewhere || holder.isCanvasAtWork { window.firstResponder?.keyDown(with: event); return true }
        return NSEvent.pressedMouseButtons != 0
    }

    /// Tab goes round in the dialog the keyboard is in, as in a window of its own, and not on to the layers and the options bar.
    func goesRound(_ event: NSEvent) -> Bool {
        guard let holder = edit?.holder, event.window === holder.window, event.keyCode == 48,
              event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        guard holder.goRound(backward: event.modifierFlags.contains(.shift)) else { return false }
        // The sliders may not hear of the key: their monitor can come after this one.
        SliderArrows.current?.giveUp()
        return true
    }

    /// Closes the dialog in the column, if it's this one, and gives the canvas the keyboard it had.
    func close(_ identifier: NSUserInterfaceItemIdentifier) {
        guard let panel = edit, panel.identifier == identifier else { return }
        let window = panel.holder?.window, hadKeyboard = panel.holder?.hasKeyboard == true
        edit = nil
        if hadKeyboard, let window { FloatingPanelController.canvas(in: window).map { _ = window.makeFirstResponder($0) } }
    }

    /// The dialog's project has left the window, its dialog closed or not.
    func closeEdit() { edit = nil }

    /// Gives the dialog in the column the keyboard back where it had it, after a click on the canvas that was meant for it.
    func refocus(_ identifier: NSUserInterfaceItemIdentifier) -> Bool {
        guard let edit, edit.identifier == identifier, let holder = edit.holder, holder.window != nil else { return false }
        takeKeyboard()
        holder.takeKeyboardBack()
        return true
    }

    /// How the column's height is shared out under a dialog: what that gets, and the layers. `contents` is what it takes, once
    /// that's known.
    static func heights(in total: CGFloat, contents: CGFloat?) -> (panel: CGFloat, layers: CGFloat) {
        let room = max(0, total - Studio.gap)
        let wanted = min(contents ?? room * 0.5, max(0, room - foldedHeight)), rest = room - wanted
        // A list with room for a row or two is no list: then they are one line.
        return rest < leastLayersHeight ? (max(0, room - foldedHeight), foldedHeight) : (wanted, rest)
    }
    static let foldedHeight: CGFloat = 40
    static let leastLayersHeight: CGFloat = 210
}

/// A dialog's contents, which tell the column how tall they are, and scroll where it hasn't the room.
private struct ColumnContents<Content: View>: View {
    let panel: StudioColumn.Panel
    let content: Content

    var body: some View {
        PanelScrollView {
            content.frame(maxWidth: .infinity, alignment: .top).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panel.height = $0 }
        }
    }
}

/// Whether a panel is in the column, as wide as that is, rather than in a window of its own.
private struct IsInColumn: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var isInColumn: Bool {
        get { self[IsInColumn.self] }
        set { self[IsInColumn.self] = newValue }
    }
}

extension View {
    /// A panel's margin and width: its own in a window, the column's in the column.
    func panelFrame(width: CGFloat, margin: CGFloat = 24) -> some View { modifier(PanelFrame(width: width, margin: margin)) }
}

/// A panel's margin in the column.
let columnMargin: CGFloat = 15

private struct PanelFrame: ViewModifier {
    let width: CGFloat, margin: CGFloat
    @Environment(\.isInColumn) private var isInColumn

    func body(content: Content) -> some View {
        content.padding(.horizontal, isInColumn ? columnMargin : margin).padding(.vertical, isInColumn ? columnMargin - 1 : margin)
            .frame(width: isInColumn ? nil : width).frame(maxWidth: isInColumn ? .infinity : nil)
    }
}

// MARK: In the window

/// The column itself: the dialog that is open, and the layers under it, in full or as one line. In Canvas Only it is there only
/// for a dialog, without the layers.
struct StudioColumnView: View {
    let session: EditorSession

    var body: some View {
        let panel = StudioColumn.shared.edit
        GeometryReader { proxy in
            let heights = session.canvasOnly ? (panel: proxy.size.height, layers: 0)
                : panel.map { StudioColumn.heights(in: proxy.size.height, contents: $0.height) } ?? (panel: 0, layers: proxy.size.height)
            VStack(spacing: Studio.gap) {
                if let panel {
                    // One straight after another has a view of its own: in the first one's it would get no Return or Escape.
                    StudioPanelView(panel: panel).id(panel.id).frame(height: heights.panel).studioPlate()
                }
                if !session.canvasOnly {
                    let folded = panel != nil && heights.layers <= StudioColumn.foldedHeight
                    Group {
                        if folded { LayersLine(session: session) }
                        else {
                            LayersPanel(session: session, width: proxy.size.width)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { session.layersPanelFrame = $0 }
                                .onDisappear { session.layersPanelFrame = .zero; session.layerControlsFrame = .zero }
                        }
                    }
                    .frame(height: heights.layers).studioPlate()
                }
            }
        }
    }
}

/// The layers in one line, under a dialog that needs the height: the layer in use, and how it lies on the ones below.
private struct LayersLine: View {
    let session: EditorSession

    var body: some View {
        HStack(spacing: 8) {
            Text("Layers").font(PanelText.heading)
            if let layer = session.activeLayer {
                LayerLinePicture(layer: layer).padding(.leading, 4)
                Text(layer.name).font(PanelText.row.weight(.medium)).foregroundStyle(CompositorAppearance.rowText).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text(verbatim: "\(layer.blendMode.rawValue.localized) · \(Int((layer.opacity * 100).rounded()))%")
                    .font(PanelText.note.monospacedDigit()).foregroundStyle(CompositorAppearance.secondaryText).lineLimit(1).fixedSize()
            } else { Spacer(minLength: 4) }
        }
        .padding(.horizontal, columnMargin).frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Tells the column which window it is in, whether or not it's on show there, and gives the canvas the keyboard when nothing
/// in that window has it any more: its field was in a dialog that has closed.
struct StudioColumnPlace: NSViewRepresentable {
    final class Marker: NSView {
        private var watch: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { StudioColumn.shared.place = self }
            watch = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    guard window.firstResponder === window else { return }
                    // Once whatever let go of it has settled: often the next field is on its way.
                    DispatchQueue.main.async { self?.giveCanvasTheKeyboard() }
                }
            }
        }

        private func giveCanvasTheKeyboard() {
            guard let window, window.firstResponder === window, window.attachedSheet == nil,
                  let canvas = FloatingPanelController.canvas(in: window) else { return }
            window.makeFirstResponder(canvas)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {}
}

/// A panel of the column in its place.
private struct StudioPanelView: NSViewRepresentable {
    let panel: StudioColumn.Panel
    func makeNSView(context: Context) -> StudioPanelHolder { StudioPanelHolder() }
    func updateNSView(_ view: StudioPanelHolder, context: Context) { view.hold(panel) }
    static func dismantleNSView(_ view: StudioPanelHolder, coordinator: ()) { view.letGo() }
}

/// Holds a panel's view, and gives it what a window of its own gave it: a field ready to type in, and the keyboard back where
/// it had it.
final class StudioPanelHolder: NSView {
    private var panel: StudioColumn.Panel?
    private var watch: NSKeyValueObservation?
    /// What in the panel last had the keyboard: a field, or a curve's graph.
    private weak var lastResponder: NSResponder?

    override var isFlipped: Bool { true }

    func hold(_ panel: StudioColumn.Panel) {
        guard self.panel !== panel || panel.view.superview !== self else { return }
        // Another project came to the front and its column has the panel by now: the one on its way out leaves it there.
        if self.panel === panel, let holder = panel.holder, holder !== self { return }
        letGo()
        self.panel = panel
        panel.holder = self
        panel.view.frame = bounds
        panel.view.autoresizingMask = [.width, .height]
        addSubview(panel.view)
        // As a dialog's window has: the first field ready to type in, its number selected.
        DispatchQueue.main.async { [weak self] in self?.takeKeyboard(panel) }
    }

    /// Only what it still has: a new window's holder may have the panel already.
    func letGo() {
        if let panel, panel.view.superview === self { panel.view.removeFromSuperview() }
        if panel?.holder === self { panel?.holder = nil }
        panel = nil
        lastResponder = nil
    }

    override func layout() {
        super.layout()
        panel?.view.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watch = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self, let owner = Self.owner(of: window.firstResponder), owner.isDescendant(of: self) else { return }
                self.lastResponder = owner
            }
        }
    }

    /// The view that has the keyboard: for a field being typed in, the field and not the editor the window lends it.
    private static func owner(of responder: NSResponder?) -> NSView? {
        if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSView }
        return responder as? NSView
    }

    var hasKeyboard: Bool { Self.owner(of: window?.firstResponder)?.isDescendant(of: self) == true }

    private func takeKeyboard(_ panel: StudioColumn.Panel) {
        guard self.panel === panel, let window, !hasKeyboard, window.attachedSheet == nil else { return }
        if let field = Self.fields(in: panel.view).first { window.makeFirstResponder(field) }
    }

    func takeKeyboardBack() {
        guard let window, let lastResponder else { return }
        window.makeFirstResponder(lastResponder)
    }

    /// What has a Return and an Escape of its own, before they are the panel's: a field outside it, and a stroke, an outline
    /// or a frame on the canvas.
    fileprivate var isTypingElsewhere: Bool { window?.firstResponder is NSText && !hasKeyboard }
    fileprivate var isCanvasAtWork: Bool { window.flatMap(FloatingPanelController.canvas)?.answersKeysItself == true }

    /// From the panel's last field to its first, or back; false between them, where Tab finds its own way.
    fileprivate func goRound(backward: Bool) -> Bool {
        guard hasKeyboard, let window, let panel, let owner = Self.owner(of: window.firstResponder) else { return false }
        let next = backward ? owner.previousValidKeyView : owner.nextValidKeyView
        if let next, next.isDescendant(of: panel.view) { return false }
        // As they are read: a row at a time, and those of a row from the left.
        let fields = Self.fields(in: panel.view).sorted { (one: NSTextField, other: NSTextField) -> Bool in
            let a = one.convert(one.bounds, to: panel.view), b = other.convert(other.bounds, to: panel.view)
            if abs(a.midY - b.midY) > 4 { return a.midY < b.midY }
            return a.minX < b.minX
        }
        guard let field = backward ? fields.last : fields.first else { return false }
        return window.makeFirstResponder(field)
    }

    /// The fields that can be typed in.
    private static func fields(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField, field.isEditable, field.isEnabled, !field.isHiddenOrHasHiddenAncestor { return [field] }
        return view.subviews.flatMap(fields)
    }
}
