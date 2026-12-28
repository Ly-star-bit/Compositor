import SwiftUI

/// The Layers panel's type filter: the kinds of layer the list narrows to while their toggles are on, and Selected,
/// the layers selected right now.
enum LayerType: String, CaseIterable {
    case image, shape, text, folder, adjustment, selected
}

extension LayerType {
    var titleKey: LocalizedStringKey {
        switch self {
        case .image: "Images"
        case .shape: "Shapes"
        case .text: "Text"
        case .folder: "Folders"
        case .adjustment: "Adjustments"
        case .selected: "Selected"
        }
    }
    var systemImageName: String {
        switch self {
        case .image: "photo"
        case .shape: "square.on.circle"
        case .text: "character"
        case .folder: "folder"
        case .adjustment: "circle.righthalf.filled"
        case .selected: "checkmark.circle"
        }
    }
    /// VoiceOver's description of the type's toggle.
    var filterLabel: LocalizedStringKey {
        switch self {
        case .image: "Filter to image layers"
        case .shape: "Filter to shape layers"
        case .text: "Filter to text layers"
        case .folder: "Filter to folder layers"
        case .adjustment: "Filter to adjustment layers"
        case .selected: "Filter to the selected layers"
        }
    }
    /// The toggle's stable identifier, cased to match "layerFilterAll".
    var accessibilityID: String {
        "layerFilter" + rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }
}

extension ImageLayer {
    /// Which of the panel's type filters the layer belongs to. Text means editable text; rasterized
    /// text counts as an image, as it does everywhere else in the app.
    var layerType: LayerType {
        if isGroup { return .folder }
        if adjustment != nil { return .adjustment }
        if liveText != nil { return .text }
        if shape != nil { return .shape }
        return .image
    }
}

extension EditorSession {
    /// Whether the panel's search text or type filter is on.
    var isFilteringLayers: Bool { !layerSearchText.isEmpty || !layerTypeFilter.isEmpty }
    /// The rows the panel shows: `layerRows` narrowed by the search text and type filter. While a filter
    /// is on, folders list themselves opened, so layers inside collapsed folders can be found too.
    var filteredLayerRows: [LayerHierarchy.Entry] {
        let entries = LayerHierarchy.entries(listedLayers.map(\.hierarchyRecord), topFirst: true,
                                             collapsed: isFilteringLayers ? [] : collapsedGroupIDs)
        guard isFilteringLayers else { return entries }
        let query = layerSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        let byID = Dictionary(uniqueKeysWithValues: (document?.layers ?? []).map { ($0.id, $0) })
        func matches(_ layer: ImageLayer) -> Bool {
            (query.isEmpty || layer.name.lowercased().contains(query))
                && (layerTypeFilter.isEmpty || layerTypeFilter.contains(layer.layerType)
                    || (layerTypeFilter.contains(.selected) && selectedLayerIDs.contains(layer.id)))
        }
        // A folder that matches brings everything inside it along, so its contents can be seen and worked on.
        let matched = Set((document?.layers ?? []).filter(matches).map(\.id))
        func insideMatchedFolder(_ layer: ImageLayer) -> Bool {
            var parent = layer.parentID
            while let id = parent {
                if matched.contains(id) { return true }
                parent = byID[id]?.parentID
            }
            return false
        }
        return entries.filter { entry in
            guard let layer = byID[entry.layer.id] else { return false }
            return matched.contains(layer.id) || insideMatchedFolder(layer)
        }
    }
    /// Clears the panel's search text.
    func clearLayerSearch() {
        layerSearchText = ""
    }
    /// Clears the panel's every type toggle.
    func clearLayerTypeFilter() {
        layerTypeFilter = []
    }
}

/// The Layers panel's title row: "Layers", with a magnifier that turns the title into a search field for layer names
/// (and itself into a close button), and a funnel that opens the type filter (lit while one is on). Escape on an
/// empty search, or the close button, puts the title back.
struct LayersHeader: View {
    @Bindable var session: EditorSession
    var fold: (() -> Void)? = nil
    @State private var searching = false
    /// Whether the funnel's type-filter panel is open.
    @State private var isPresentingFilter = false

    var body: some View {
        HStack(spacing: 0) {
            if searching {
                LayerSearchField(text: $session.layerSearchText) { searching = false }
                    .padding(.trailing, 6)
            } else {
                Text("Layers").font(PanelText.heading)
                Spacer()
            }
            Button {
                if searching { session.clearLayerSearch() }
                searching.toggle()
            } label: { headerIcon(searching ? "xmark" : "magnifyingglass") }
                .buttonStyle(.plain)
                .help(searching ? "Close the search" : "Search layers by name")
                .accessibilityLabel(searching ? "Close search" : "Search layers")
                .accessibilityIdentifier("layerSearchButton")
            Button { isPresentingFilter.toggle() } label: {
                headerIcon("line.3.horizontal.decrease", active: !session.layerTypeFilter.isEmpty)
            }
            .buttonStyle(.plain)
            .help("Show only some kinds of layer").accessibilityLabel("Filter the layer list")
            .popover(isPresented: $isPresentingFilter) { typeFilterPopover }
            if let fold {
                Button(action: fold) { Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 22, height: 26).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Fold the layers away").accessibilityLabel("Fold the layers away")
            }
        }
        // Taller than the search field, so the row keeps its height when the title turns into one.
        .frame(height: 34)
        .padding(.leading, columnMargin).padding(.trailing, 9)
        .disabled(session.document?.layers.isEmpty != false)
    }

    /// A title-row icon with room around it to click: the whole square, not just the glyph.
    private func headerIcon(_ name: String, active: Bool = false) -> some View {
        Image(systemName: name).font(.system(size: 12))
            .foregroundStyle(active ? AnyShapeStyle(Studio.mark) : AnyShapeStyle(.secondary))
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
    }

    /// The funnel's contents: All Layers reads as on while no toggle is on, and turning it on clears them.
    private var typeFilterPopover: some View {
        VStack(alignment: .leading) {
            Toggle("All Layers", systemImage: "square.3.layers.3d", isOn: Binding(
                get: { session.layerTypeFilter.isEmpty },
                set: { on in if on { session.clearLayerTypeFilter() } }
            ))
            .labelReservedIconWidth(16)
            .accessibilityIdentifier("layerFilterAll")
            Divider()
            ForEach(LayerType.allCases.filter { $0 != .selected }, id: \.self) { typeToggle($0) }
            Divider()
            typeToggle(.selected)
        }
        .font(PanelText.row).toggleStyle(.studio)
        .padding()
    }

    private func typeToggle(_ kind: LayerType) -> some View {
        Toggle(kind.titleKey, systemImage: kind.systemImageName, isOn: Binding(
            get: { session.layerTypeFilter.contains(kind) },
            set: { on in if on { session.layerTypeFilter.insert(kind) } else { session.layerTypeFilter.remove(kind) } }
        ))
        .labelReservedIconWidth(16)
        .accessibilityLabel(kind.filterLabel)
        .accessibilityIdentifier(kind.accessibilityID)
    }
}

/// The Layers panel's search field: a magnifier and plain text in a box with a thin light border. It takes the keyboard when it appears; `end` runs once it's left empty, by Escape or a click elsewhere.
private struct LayerSearchField: View {
    @Binding var text: String
    var end: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
            PlainSearchText(text: $text, end: end)
        }
        .padding(.leading, 6).padding(.trailing, 6)
        .frame(height: 24)
        .fieldBox(focused: true)
    }
}

/// The field itself: plain text, no bezel, no focus ring and no clear button.
private struct PlainSearchText: NSViewRepresentable {
    @Binding var text: String
    var end: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12)
        field.placeholderString = String(localized: "Search Layers")
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("layerSearch")
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        // Only when they differ: writing the string back mid-edit would move the insertion point.
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, end: end) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let text: Binding<String>
        let end: () -> Void
        init(text: Binding<String>, end: @escaping () -> Void) { self.text = text; self.end = end }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if text.wrappedValue.isEmpty { end() }
        }

        /// Escape clears the search, then on an empty one closes it and gives the canvas back the keyboard.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            if text.wrappedValue.isEmpty {
                control.window?.makeFirstResponder(nil)
                end()
            } else {
                text.wrappedValue = ""
                (control as? NSTextField)?.stringValue = ""
            }
            return true
        }
    }
}
