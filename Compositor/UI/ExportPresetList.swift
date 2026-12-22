import SwiftUI

/// Export As's left side: everything that can go out in one export, ticked or not. The settings beside it come first, then
/// the presets; clicking a preset puts its settings in the dialog, to look at or to change.
struct ExportPresetList: View {
    let choices: ExportChoices
    @Binding var export: ExportSettings
    @Binding var includesSettings: Bool
    @Binding var ticked: Set<UUID>
    @Binding var selected: UUID?
    @Binding var folder: ExportFolder?
    /// More than one file is ticked, so they go to a folder.
    let writesSeveral: Bool
    @State private var renaming: UUID?
    @State private var name = ""
    @FocusState private var editsName: Bool

    private var selectedPreset: ExportPreset? { choices.presets.first { $0.id == selected } }
    /// The ticked preset the settings only repeat, which is written once.
    private var repeated: ExportPreset? {
        choices.presets.first { ticked.contains($0.id) && $0.settings.makesSameFile(as: export) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Presets").font(.title2.bold()).modifier(PanelTitleColor())
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row(String(localized: "Current Settings"), isOn: $includesSettings, chosen: false) {
                        Text("Current Settings")
                    } caption: {
                        repeated.map { String(localized: "Same as “\($0.title)”") } ?? export.summary
                    }
                    Divider().padding(.vertical, 4)
                    ForEach(choices.presets) { preset in
                        row(preset.title, isOn: tick(preset), chosen: selected == preset.id) {
                            if renaming == preset.id {
                                TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($editsName)
                                    .onSubmit(finishRenaming)
                                    .onExitCommand { renaming = nil }
                                    .onChange(of: editsName) { _, editing in if !editing { finishRenaming() } }
                            } else {
                                Text(preset.title)
                            }
                        } caption: { preset.settings.summary }
                            .onTapGesture(count: 2) { rename(preset) }
                            .onTapGesture {
                                selected = preset.id
                                export = preset.settings
                            }
                            .contextMenu {
                                Button("Rename…") { rename(preset) }
                                Button("Update with Current Settings") { choices.update(preset.id, to: export) }
                                    .disabled(!export.format.suitsPreset || preset.settings == export)
                                Divider()
                                Button("Delete") { delete(preset) }
                            }
                    }
                }
            }
            .frame(minHeight: 180, maxHeight: .infinity)
            HStack(spacing: 6) {
                Button {
                    let preset = choices.add(export)
                    selected = preset.id
                    rename(preset)
                } label: { Image(systemName: "plus").frame(width: 14, height: 14) }
                    .disabled(!export.format.suitsPreset)
                    .help(export.format.suitsPreset ? "Keep the current settings as a preset" : "Presets are for JPEG, PNG, WebP, HEIC, TIFF, PDF and PSD. The other formats depend on the document.")
                    .accessibilityLabel("Add Preset")
                Button { if let selectedPreset { delete(selectedPreset) } } label: { Image(systemName: "minus").frame(width: 14, height: 14) }
                    .disabled(selectedPreset == nil)
                    .help("Delete the selected preset").accessibilityLabel("Delete Preset")
                Spacer()
                // Only once its settings have been changed: otherwise there's nothing to keep.
                if let selectedPreset, selectedPreset.settings != export, export.format.suitsPreset {
                    Button("Update Preset") { choices.update(selectedPreset.id, to: export) }
                        .help("Keep the current settings in “\(selectedPreset.title)”")
                }
            }
            if writesSeveral {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Folder").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        if let url = folder?.url {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16)
                            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                        } else {
                            Text("Asked for on export").foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("Choose…") { chooseFolder() }
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 24)
    }

    private func row(_ label: String, isOn: Binding<Bool>, chosen: Bool, @ViewBuilder title: () -> some View, caption: () -> String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(label, isOn: isOn).toggleStyle(.checkbox).labelsHidden().help("Tick what to export: several go out at once")
            VStack(alignment: .leading, spacing: 2) {
                title()
                Text(caption()).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(chosen ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
    }

    private func tick(_ preset: ExportPreset) -> Binding<Bool> {
        Binding(get: { ticked.contains(preset.id) }, set: { if $0 { ticked.insert(preset.id) } else { ticked.remove(preset.id) } })
    }
    private func rename(_ preset: ExportPreset) {
        name = preset.title
        renaming = preset.id
        DispatchQueue.main.async { editsName = true }
    }
    private func finishRenaming() {
        guard let id = renaming else { return }
        renaming = nil
        choices.rename(id, to: name)
    }
    private func delete(_ preset: ExportPreset) {
        ticked.remove(preset.id)
        if selected == preset.id { selected = nil }
        choices.delete(preset.id)
        // Something is always ticked to begin with.
        if ticked.isEmpty { includesSettings = true }
    }
    private func chooseFolder() {
        let panel = ExportFolder.panel(startingAt: folder)
        if panel.runModal() == .OK, let url = panel.url { folder = ExportFolder(url) }
    }
}

extension ExportFolder {
    /// The panel asking where several files go.
    static func panel(startingAt folder: ExportFolder?) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.title = String(localized: "Export")
        panel.message = String(localized: "Choose the folder to export to.")
        panel.prompt = String(localized: "Choose")
        panel.directoryURL = folder.map { $0.url ?? URL(fileURLWithPath: $0.path, isDirectory: true) }
        return panel
    }
}
