import AppKit
import SwiftUI

/// Before and after: a divider over the picture, or the whole picture as it was while the button or the backslash is held.
/// All of it is the canvas's (`CameraRawCompare`): nothing here changes the settings or what OK makes.
struct CameraRawCompareBar: View {
    @Bindable var session: EditorSession
    @State private var keyMonitor: Any?
    @State private var panel = PanelWindow()

    private var edit: FilterEdit? { session.filterEdit }

    var body: some View {
        HStack(spacing: 8) {
            Text("Before and After").font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: CameraRawControls.labelWidth, alignment: .leading)
            Picker("Before and After", selection: Binding(get: { edit?.compare.split ?? .off }, set: { edit?.compare.split = $0 })) {
                Text("Off").tag(CameraRawCompare.Split.off)
                Image(systemName: "rectangle.split.2x1").tag(CameraRawCompare.Split.vertical)
                    .accessibilityLabel("Before on the left, after on the right")
                Image(systemName: "rectangle.split.1x2").tag(CameraRawCompare.Split.horizontal)
                    .accessibilityLabel("Before at the top, after at the bottom")
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .help("Shows the picture as it was beside the picture as it will be, on the canvas only. Drag the divider to move it; Off shows the change everywhere.")
            holdButton
        }
        .disabled(edit?.preview != true)
        .background(PanelWindowReader(panel: panel))
        .onAppear { installKeyMonitor() }
        .onDisappear {
            removeKeyMonitor()
            edit?.compare.showsBefore = false
        }
        // Let go in another app, the release never arrives here.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in edit?.compare.showsBefore = false }
    }

    private var holdButton: some View {
        let held = edit?.compare.showsBefore == true
        return Label(held ? "Showing Original" : "Hold to Compare", systemImage: "eye")
            .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 22)
            .background(held ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if edit?.preview == true, !held { edit?.compare.showsBefore = true } }
                .onEnded { _ in edit?.compare.showsBefore = false })
            .help("Hold to see the whole picture as it was before Camera Raw, or hold \\ over the panel or the canvas.")
            .accessibilityAddTraits(.isButton)
    }

    /// The backslash while the panel has the keyboard; over the canvas, the canvas hears it. Let go, it counts wherever
    /// the keyboard has gone meanwhile.
    private func installKeyMonitor() {
        removeKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [session, panel] event in
            if event.type == .keyDown { guard let window = event.window, window === panel.window || window.parent === panel.window else { return event } }
            return session.holdsCameraRawBefore(event, typing: event.window?.firstResponder is NSText) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// The window the panel is in, held weakly for the key monitor.
    private final class PanelWindow { weak var window: NSWindow? }

    private struct PanelWindowReader: NSViewRepresentable {
        let panel: PanelWindow
        final class Reader: NSView {
            var panel: PanelWindow?
            override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); panel?.window = window }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }
        func makeNSView(context: Context) -> Reader { let view = Reader(); view.panel = panel; return view }
        func updateNSView(_ view: Reader, context: Context) { panel.window = view.window }
    }
}
