import SwiftUI

/// Over the column, in the title bar: the name of the dialog in it, and the two panels that are windows of their own.
struct StudioColumnBar: View {
    let session: EditorSession
    let workspace: ProjectWorkspace?

    var body: some View {
        // Beside a dialog's long name the signs alone.
        ViewThatFits(in: .horizontal) {
            row(isCompact: false)
            row(isCompact: true)
        }
        .padding(.leading, columnMargin)
    }

    private func row(isCompact: Bool) -> some View {
        HStack(spacing: 6) {
            ZStack(alignment: .leading) {
                // What the buttons leave still drags the window, as beside the tabs.
                TitleBarDragArea().frame(minWidth: 6, idealWidth: 6, maxWidth: .infinity)
                if let edit = StudioColumn.shared.edit {
                    Text(edit.title).font(PanelText.heading).foregroundStyle(CompositorAppearance.ink.opacity(0.92)).lineLimit(1)
                        .accessibilityAddTraits(.isHeader).allowsHitTesting(false)
                }
            }
            button("Camera Raw", symbol: "camera.aperture", isOn: session.filterEdit?.kind == .cameraRaw, isCompact: isCompact) { session.openCameraRaw() }
                .help("Open Camera Raw on the selected layer")
            if let workspace {
                let isShown = RetouchPanels.isPortraitShown
                button("Portrait", symbol: "person.crop.square", isOn: isShown, isCompact: isCompact) {
                    if isShown { RetouchPanels.closePortrait() } else { RetouchPanels.showPortrait(workspace) }
                }
                .help(isShown ? "Close the Portrait Retouch panel" : "Open the Portrait Retouch panel")
            }
        }
        .frame(height: 30)
    }

    private func button(_ title: LocalizedStringKey, symbol: String, isOn: Bool, isCompact: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            let label = Label(title, systemImage: symbol)
            // Said outright: in a title bar a label is its sign alone otherwise.
            if isCompact { label.labelStyle(.iconOnly) } else { label.labelStyle(.titleAndIcon) }
        }
        .buttonStyle(StudioButtonStyle(on: isOn)).controlSize(.large).fixedSize()
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension EditorSession {
    /// Camera Raw from its button: the settings of the Camera Raw layer that is selected, or the filter on the layer's pixels.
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

/// Before and after, under the photo they are of: the hold that hides the adjustment and retouch layers, in a project that has
/// any. Camera Raw has its own in its panel.
struct StudioCompare: View {
    let session: EditorSession
    /// Under a narrow canvas: signs alone.
    var isCompact = false
    var body: some View {
        if session.filterEdit == nil, session.canCompare || session.isComparing {
            HoldToCompare(session: session, isCompact: isCompact).fixedSize()
        }
    }
}

/// What a button held to compare says; `isCompact`, only its sign.
struct HoldToCompareLabel: View {
    let held: Bool
    var isCompact = false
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
