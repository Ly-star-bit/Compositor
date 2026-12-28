import SwiftUI

/// The column's pages, over it in the title bar: the layers, Camera Raw or the dialog that is open, and the portrait panel.
struct StudioPages: View {
    let session: EditorSession
    let workspace: ProjectWorkspace?

    private enum Tab: Hashable { case layers, edit, portrait }
    private var column: StudioColumn { .shared }
    private var tab: Tab { column.edit != nil ? .edit : column.page == .portrait ? .portrait : .layers }

    var body: some View {
        StudioSegments(selection: Binding(get: { tab }, set: choose), options: [.layers, .edit, .portrait], height: 30) { tab in
            HStack(spacing: 6) {
                switch tab {
                case .layers:
                    Image(systemName: "square.3.layers.3d").font(.system(size: 12))
                    Text("Layers")
                case .edit:
                    Image(systemName: isCameraRaw ? "camera.aperture" : "slider.horizontal.3").font(.system(size: 12))
                    // The dialog that is open, by its name; with none, what is behind the page.
                    Text(isCameraRaw ? "Camera Raw" : column.edit?.title ?? "Camera Raw")
                case .portrait:
                    Image(systemName: "person.crop.square").font(.system(size: 12))
                    Text("Portrait")
                }
            }
        }
        .environment(\.isOnFrame, true)
        .accessibilityLabel("Panels")
    }

    private var isCameraRaw: Bool { column.edit == nil || session.filterEdit?.kind == .cameraRaw }

    /// Nothing leaves a dialog but its OK or Cancel, as everywhere else in the window: the bar under the photo says so.
    private func choose(_ tab: Tab) {
        guard column.edit == nil else { session.sayPanelIsOpen(); return }
        switch tab {
        case .layers: column.showLayers()
        case .edit: session.openCameraRaw()
        case .portrait: if let workspace { RetouchPanels.showPortrait(workspace) }
        }
    }
}

extension EditorSession {
    /// Camera Raw from its page: the settings of the Camera Raw layer that is selected, or the filter on the layer's pixels.
    func openCameraRaw() {
        guard !sayPanelIsOpen() else { return }
        if activeLayer?.adjustment?.kind == .cameraRaw, layersLookEditable { adjustmentEditingID = activeLayerID; return }
        // It's the layer's picture that is meant, with its mask selected too.
        let target = isMaskSelected
        if target, activeLayer?.asset != nil { isMaskSelected = false }
        guard canBeginFilter(.cameraRaw) else { isMaskSelected = target; say(cameraRawIsKeptBy); return }
        beginFilter(.cameraRaw)
    }

    /// Why Camera Raw can't open on what is selected.
    private var cameraRawIsKeptBy: String {
        if let layer = activeLayer, layer.asset != nil, selectedLayerIDs.count == 1, document?.effectiveVisibleIDs.contains(layer.id) != true {
            return String(localized: "This layer is hidden. Show it first.")
        }
        return String(localized: "Camera Raw needs a layer with a picture on it. Select one first.")
    }
}

/// The zoom under the photo: a step out, the zoom, a step in, then Fit and actual pixels.
struct StudioZoom: View {
    let session: EditorSession

    /// What the canvas is at: neither once it has been zoomed by hand.
    private enum Preset: Hashable { case none, fit, actual }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                step(-1, symbol: "minus", name: "Zoom out")
                // As wide whatever the number, and laid out apart: one as wide as its digits had the tool's options and all
                // round the canvas measured again with every step of a zoom.
                Color.clear.frame(width: 52).overlay { ZoomNumber(session: session) }
                step(1, symbol: "plus", name: "Zoom in")
            }
            .frame(height: 24).background(Studio.control, in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
            HStack(spacing: 0) {
                preset(.fit, "Fit", identifier: "fitCanvas", help: "Fit canvas in window (⌘0)") { session.fit() }
                preset(.actual, "100%", identifier: "actualPixels", help: "Actual pixels (⌘1)") { session.zoom(to: 1) }
            }
            .padding(2).background(Studio.control, in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
        }
        .fixedSize()
    }

    private func step(_ step: Int, symbol: String, name: LocalizedStringKey) -> some View {
        Button { session.zoomKeyboard(by: step) } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(CompositorAppearance.rowText)
        .help(step > 0 ? "Zoom in (⌘+)" : "Zoom out (⌘−)").accessibilityLabel(name)
    }

    private var current: Preset {
        session.viewport.followsFit ? .fit : session.viewport.zoom == 1 ? .actual : .none
    }

    private func preset(_ preset: Preset, _ name: LocalizedStringKey, identifier: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        let selected = current == preset
        return Button(action: action) {
            Text(name).font(selected ? PanelText.row.weight(.semibold) : PanelText.row)
                .foregroundStyle(selected ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.rowText)
                .frame(minWidth: 28).padding(.horizontal, 9).frame(height: 20)
                .background { if selected { StudioChosen(radius: PanelCorner.control - 2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityIdentifier(identifier).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ZoomNumber: View {
    let session: EditorSession
    var body: some View {
        Text(session.viewport.zoom, format: .percent.precision(.fractionLength(0...1)))
            .font(PanelText.row.weight(.medium).monospacedDigit()).foregroundStyle(CompositorAppearance.ink.opacity(0.92))
            .lineLimit(1).minimumScaleFactor(0.75).accessibilityIdentifier("zoomStatus")
    }
}

/// Before and after, under the photo they are of: Camera Raw's divider and its hold while that is open, else the hold that
/// hides the adjustment and retouch layers, in a project that has any.
struct StudioCompare: View {
    let session: EditorSession
    /// Under a narrow canvas: signs alone.
    var isCompact = false
    var body: some View {
        if let edit = session.filterEdit {
            if edit.kind == .cameraRaw { CameraRawCompareBar(session: session, isCompact: isCompact).fixedSize() }
        } else if session.canCompare || session.isComparing {
            HoldToCompare(session: session, isCompact: isCompact).fixedSize()
        }
    }
}

/// What a button held to compare says; `isCompact`, only its sign.
struct HoldToCompareLabel: View {
    let held: Bool
    let isCompact: Bool
    var body: some View {
        let label = Label(held ? "Showing Original" : "Hold to Compare", systemImage: "eye")
        if isCompact { label.labelStyle(.iconOnly) } else { label }
        BackslashKey()
    }
}

/// The backslash, as a key, beside what it does.
struct BackslashKey: View {
    var body: some View {
        Text(verbatim: "\\").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16, height: 16)
            .overlay { RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(CompositorAppearance.ink.opacity(0.2), lineWidth: 0.75) }
            .accessibilityHidden(true)
    }
}
