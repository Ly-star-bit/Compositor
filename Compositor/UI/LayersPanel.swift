import SwiftUI

struct LayersPanel: View {
    @Bindable var session: EditorSession
    /// The column's: the names give way as it narrows.
    var width: CGFloat = 261
    /// The least is what the footer takes: its icons can't shrink, and a footer wider than the panel pushed everything in
    /// it out past both edges.
    static let widths: ClosedRange<Double> = 261...372
    /// Folds the panel to one line, where it lies under another.
    var fold: (() -> Void)? = nil
    /// Between the blend and opacity controls and the first layer.
    private static let listGap: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LayersHeader(session: session, fold: fold)
            LayerAppearanceControls(session: session, layerID: session.activeLayerID)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { session.layerControlsFrame = $0 }
                // A layer drag that left the list and comes back over the controls is the list's again.
                // It reaches a few points down, over the gap under it and the list's top edge: between the two, the
                // window's own drop briefly took the drag, showing it small with a "+". It's put in place as the row is
                // picked up, rather than as the drag leaves the list, which came a frame late for a drag turned straight back.
                .overlay { if session.layerDragIsOutside { LayerDropForwarder(session: session).padding(.bottom, -Self.listGap - 5) } }
            if let layers = session.document?.layers, !layers.isEmpty {
                if session.isFilteringLayers, session.filteredLayerRows.isEmpty {
                    LayersUnavailableView("No layers match the filter.", systemImage: "line.3.horizontal.decrease.circle.fill") {
                        Button("Clear All") {
                            session.clearLayerSearch()
                            session.clearLayerTypeFilter()
                        }
                    }
                } else {
                    NativeLayerList(session: session).padding(.top, Self.listGap)
                }
            } else {
                LayersUnavailableView("No layers yet", systemImage: "square.3.layers.3d") {
                    Text(session.document == nil ? "Create a canvas or import a file." : "Import a file or add a blank layer.")
                }
            }
            LayersFooter(session: session)
        }
        .frame(width: width)
    }
}

/// The panel's empty states: a light icon over a title, with a line or two of detail beneath.
private struct LayersUnavailableView<Content: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    @ViewBuilder let content: () -> Content

    init(_ title: LocalizedStringKey, systemImage: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.content = content
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage).font(.system(size: 22, weight: .light))
            Text(title).font(PanelText.row.weight(.medium))
            content()
                .font(PanelText.note).multilineTextAlignment(.center)
        }
        .foregroundStyle(.secondary).padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The buttons under the layers: new layer, folder, mask, adjustment and filter layers, effects, and delete.
struct LayersFooter: View {
    static let height: CGFloat = 36
    let session: EditorSession

    var body: some View {
        // No spacing: each button's hit area supplies it.
        HStack(spacing: 0) {
            Button { session.addBlankLayer() } label: { FooterIcon(systemName: "plus.square") }
                .help("New blank layer (⇧⌘N)").accessibilityLabel("New blank layer")
                .accessibilityIdentifier("addBlankLayer").disabled(!session.layersLookEditable)
            Button { session.groupSelectedLayers() } label: { FooterIcon(systemName: "folder.badge.plus") }
                .help("Group selected layers (⌘G)").accessibilityLabel("New folder").disabled(!session.layersLookEditable)
            LayerMaskMenu(session: session)
            // Two menus, as the menu bar has: the Image menu's adjustments, then the Filter menu's filters.
            FooterMenu(systemName: "circle.lefthalf.filled", items: AdjustmentKind.imageAdjustments.map { kind in
                (kind.rawValue.localized, { @MainActor in session.addAdjustment(kind) })
            })
                .help("New adjustment layer").accessibilityLabel("New adjustment layer")
                .disabled(!session.layersLookEditable)
            let filters = FilterMenuSettings.shared.visibleAdjustments
            // Liquify opens its non-destructive window, so it leads the list beside the filter layers it sits with
            // in the Filter menu.
            let filterItems: [(title: String, action: @MainActor () -> Void)] = [
                (AdjustmentKind.liquify.title + "…", { @MainActor in LiquifyWorkspace.openNew(on: session) })
            ] + filters.map { kind in
                (kind.rawValue.localized, { @MainActor in session.addAdjustment(kind) })
            }
            FooterMenu(systemName: "checkerboard.rectangle", items: filterItems)
                .help("New filter layer").accessibilityLabel("New filter layer")
                .disabled(!session.layersLookEditable)
            FooterMenu(systemName: "sparkles", items: LayerEffectKind.allCases.map { kind in
                (kind.title + "…", { session.addEffect(kind) })
            })
                .help("Add layer effect").accessibilityLabel("Layer effects")
                .accessibilityIdentifier("layerEffects").disabled(!session.layersLookEditable || session.activeLayer?.isGroup != false || session.activeLayer?.asset == nil)
            Spacer(minLength: 0)
            Button { session.deleteLayerOrMask() } label: { FooterIcon(systemName: "trash") }
                .help(session.selectedEffect != nil ? "Delete selected effect" : session.isMaskSelected ? "Delete layer mask" : session.selectedLayerIDs.count > 1 ? "Delete selected layers" : "Delete selected layer")
                .accessibilityLabel(session.selectedEffect != nil ? "Delete selected effect" : session.isMaskSelected ? "Delete layer mask" : session.selectedLayerIDs.count > 1 ? "Delete selected layers" : "Delete selected layer")
                .accessibilityIdentifier("deleteLayer")
                .disabled(!session.layersLookEditable || session.activeLayer == nil)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
        .frame(height: Self.height)
    }
}

/// A footer button that opens a menu, with the plain buttons' whole hit area: a SwiftUI Menu's pop-up button is only as
/// tall as its icon, however much room its label is given. Its arrow is the pop-up's.
struct FooterMenu: View {
    let systemName: String
    let items: [(title: String, action: @MainActor () -> Void)]
    @State private var anchor = FooterMenuAnchor()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button { anchor.show(items) } label: {
            HStack(spacing: 4) {
                Image(systemName: systemName).font(.system(size: 14))
                Image(systemName: "chevron.down").font(.system(size: 7.5, weight: .bold)).opacity(0.6)
            }
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(CompositorAppearance.ink.opacity(0.5)))
            .background(FooterMenuAnchorView(anchor: anchor))
            .footerHitArea(width: 44)
        }
    }
}

/// Where a `FooterMenu`'s menu opens: just above its icon, which sits at the bottom of the window.
@MainActor final class FooterMenuAnchor {
    weak var view: NSView?

    func show(_ items: [(title: String, action: @MainActor () -> Void)]) {
        guard let view else { return }
        let menu = NSMenu()
        for item in items { menu.addItem(FooterMenuItem(title: item.title, action: item.action)) }
        // The menu's top-left corner goes at the point given, so its own height plus a gap above the icon's top.
        let top = menu.size.height + 6
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? -top : view.bounds.maxY + top), in: view)
    }
}

private final class FooterMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, action: @escaping @MainActor () -> Void) {
        run = action
        super.init(title: title, action: #selector(choose), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("Not used") }

    @objc private func choose() { MainActor.assumeIsolated { run() } }
}

private struct FooterMenuAnchorView: NSViewRepresentable {
    let anchor: FooterMenuAnchor
    func makeNSView(context: Context) -> NSView {
        let view = Passthrough()
        anchor.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }

    /// Only a place to open from: clicks go on to the button.
    private final class Passthrough: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// A footer button's icon: full strength when the button can be used, and as dim as the footer's menus (Effects,
/// Adjustments) when it can't. A plain button with its own color doesn't dim when disabled, so the footer looked
/// uneven, some disabled icons barely fading and others nearly gone.
struct FooterIcon: View {
    let systemName: String
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        // Disabled, as dim as the menus' icons (a quarter-strength white, measured): SwiftUI halves a disabled
        // button's own color again, so the button asks for half-strength white.
        Image(systemName: systemName)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(CompositorAppearance.ink.opacity(0.5)))
            .font(.system(size: 14))
            .footerHitArea(width: 36)
    }
}

extension View {
    /// A small footer icon's room, all of which can be clicked. A panel at its narrowest gives each a little less.
    func footerHitArea(width: CGFloat) -> some View {
        frame(minWidth: width - 8, maxWidth: width).frame(height: 28)
            .contentShape(Rectangle())
    }
}
