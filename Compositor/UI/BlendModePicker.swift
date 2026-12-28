import SwiftUI
import AppKit

/// The active layer's blend mode on a button like the panels' others, with AppKit's own pop-up over it, unseen, for its menu:
/// that one shows a mode on the canvas as the pointer passes it.
struct BlendModeMenu: View {
    let session: EditorSession
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
        HStack(spacing: 5) {
            Text((session.activeLayer?.blendMode ?? .normal).title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
        }
        .font(PanelText.row.weight(.medium)).foregroundStyle(CompositorAppearance.ink.opacity(0.92))
        .padding(.horizontal, 9).frame(width: Self.width, height: 24)
        .background(Studio.raised, in: shape)
        .overlay { StudioEdge(shape: shape) }
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityHidden(true)
        .overlay { BlendModePicker(session: session) }
        .help("Blend mode")
    }

    /// Room for every mode's name but the one far longer than the rest, Linear Dodge (Add): the slider beside it stays where
    /// it is whatever the mode.
    private static let width: CGFloat = {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let names = LayerBlendMode.allCases.map { ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) }.sorted()
        return max(84, names[names.count - 2] + 33)
    }()
}

struct BlendModePicker: NSViewRepresentable {
    let session: EditorSession
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }
    /// Drawn by `BlendModeMenu` under it.
    private final class UnseenPopUp: NSPopUpButton {
        override var wantsUpdateLayer: Bool { false }
        override func draw(_ dirtyRect: NSRect) {}
    }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = UnseenPopUp(frame: .zero, pullsDown: false)
        // Grouped as Photoshop groups them — darkening, lightening, contrast, comparative, component —
        // with a line between, so a long list stays readable.
        for (index, group) in LayerBlendMode.groups.enumerated() {
            if index > 0 { button.menu?.addItem(.separator()) }
            for mode in group {
                // Added under the raw value, which is unique, so two modes translated alike can't replace each other.
                button.addItem(withTitle: mode.rawValue)
                button.lastItem?.title = mode.title
                button.lastItem?.representedObject = mode.rawValue
            }
        }
        button.menu?.delegate = context.coordinator
        button.target = context.coordinator
        button.action = #selector(Coordinator.choose(_:))
        button.setAccessibilityLabel(String(localized: "Blend mode"))
        button.isBordered = false
        return button
    }
    /// The size of what it lies over. Left to itself, the pop-up insists on the width of its longest mode.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView button: NSPopUpButton, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        button.isEnabled = session.canEditAppearance
        if !context.coordinator.tracking {
            button.selectItem(at: button.indexOfItem(withRepresentedObject: (session.activeLayer?.blendMode ?? .normal).rawValue))
        }
    }
    static func dismantleNSView(_ button: NSPopUpButton, coordinator: Coordinator) {
        if coordinator.tracking { coordinator.session.previewBlendMode(nil, for: nil) }
        button.menu?.delegate = nil
    }
    final class Coordinator: NSObject, NSMenuDelegate {
        let session: EditorSession
        var tracking = false
        private var layerID: UUID?
        private var highlightedMode: LayerBlendMode?
        init(session: EditorSession) { self.session = session }
        func menuWillOpen(_ menu: NSMenu) {
            tracking = true
            layerID = session.activeLayerID
            highlightedMode = nil
        }
        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
            // AppKit briefly reports no highlighted item while dismissing the menu.
            // Keep the last preview alive until the selection action has committed so
            // the canvas never flashes back to the layer's previous mode.
            guard let mode = item.flatMap({ ($0.representedObject as? String).flatMap(LayerBlendMode.init(rawValue:)) }) else { return }
            highlightedMode = mode
            session.previewBlendMode(mode, for: layerID)
        }
        func menuDidClose(_ menu: NSMenu) {
            tracking = false
            // A chosen item's action runs as the menu finishes closing. Clearing on the
            // next turn lets that action replace the preview with the committed mode;
            // when the menu was cancelled, this simply restores the original mode.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.tracking else { return }
                self.session.previewBlendMode(nil, for: nil)
            }
        }
        @objc func choose(_ button: NSPopUpButton) {
            guard session.activeLayerID == layerID,
                  let mode = highlightedMode ?? button.selectedItem.flatMap({ ($0.representedObject as? String).flatMap(LayerBlendMode.init(rawValue:)) }) else { return }
            session.setLayerBlendMode(mode)
            button.selectItem(at: button.indexOfItem(withRepresentedObject: mode.rawValue))
            highlightedMode = nil
            session.refreshCanvasPreview?()
        }
    }
}
