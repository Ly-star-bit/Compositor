import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The panel's presets and Auto: Auto sets the light and color sliders from the picture, and the menu puts on, keeps and
/// looks after looks by name. After them, what was applied before, and the panel's own menu.
struct CameraRawPresetBar: View {
    @Bindable var session: EditorSession
    var store: CameraRawPresetStore = .shared
    @State private var working = false
    @State private var naming: Naming?
    @State private var deleting: CameraRawPreset?
    /// Why the last thing asked of the presets didn't happen.
    @State private var message: String?

    /// What the name popover is open for.
    enum Naming: Identifiable {
        case save
        case rename(CameraRawPreset)
        var id: String { if case .rename(let preset) = self { preset.name } else { "" } }
    }

    private var isBusy: Bool { session.filterEdit?.committing != false }

    var body: some View {
        let use = session.cameraRawPresetInUse
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button("Auto") { runAuto() }
                    .disabled(working || isBusy)
                    .help("Set exposure, contrast, highlights, shadows, whites, blacks, vibrance and saturation from the picture. White balance and everything else stay as they are.")
                    .fixedSize()
                menu(use)
                    .popover(item: $naming, arrowEdge: .bottom) { naming in
                        CameraRawPresetNaming(session: session, store: store, naming: naming)
                    }
                CameraRawReuse(session: session)
            }
            if let use, use.preset.scales {
                RawSliderRow(title: "Amount", value: use.amount, range: CameraRawPreset.amountRange, defaultValue: 100,
                             help: "How strongly the preset is on: 0 is not at all, 100 as it was saved, 200 twice as strongly.",
                             set: { session.applyCameraRawPreset(use.preset, amount: $0) },
                             reset: { session.applyCameraRawPreset(use.preset) })
            }
            if let message {
                Text(message).font(PanelText.note).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { store.reload() }
        .alert("Delete the preset “\(deleting?.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { preset in
                Button("Delete", role: .destructive) {
                    attempt { try store.delete(preset) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("Pictures it was used on stay as they are.") }
    }

    private func menu(_ use: CameraRawPresetUse?) -> some View {
        Menu {
            Section("Built-in") {
                ForEach(CameraRawPreset.builtIn, id: \.name) { choice($0, use) }
            }
            if !store.saved.isEmpty {
                Section("My Presets") {
                    ForEach(store.saved, id: \.name) { choice($0, use) }
                }
            }
            Divider()
            Button("Save Preset…") { message = nil; naming = .save }
            Button("Import…") { importPresets() }
            Menu("Manage Presets") {
                ForEach(store.saved, id: \.name) { preset in
                    Menu(preset.name) {
                        Button("Rename…") { message = nil; naming = .rename(preset) }
                        Button("Update with Current Settings") {
                            attempt { try session.updateCameraRawPreset(preset, in: store) }
                        }
                        Button("Export…") { export(preset) }
                        Divider()
                        Button("Delete…", role: .destructive) { deleting = preset }
                    }
                }
            }
            .disabled(store.saved.isEmpty)
        } label: {
            if let use { StudioMenuLabel("\(use.preset.title)") } else { StudioMenuLabel("Presets") }
        }
        .menuStyle(.button).menuIndicator(.hidden).nativeMenuToggles()
        .disabled(isBusy)
        // The whole name first, for a long one that's cut.
        .help((use.map { $0.preset.title + "\n" } ?? "") + String(localized: "Put on a look kept by name. It changes only the sections it was saved with."))
        .accessibilityLabel("Presets")
    }

    private func choice(_ preset: CameraRawPreset, _ use: CameraRawPresetUse?) -> some View {
        Toggle(isOn: Binding(get: { use?.preset == preset }, set: { _ in message = nil; session.applyCameraRawPreset(preset) })) {
            Text(verbatim: preset.title)
        }
        .disabled(!session.canApply(preset))
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change(); message = nil } catch { message = error.localizedDescription }
    }

    private func runAuto() {
        working = true
        Task {
            await session.applyCameraRawAuto()
            working = false
        }
    }

    private func importPresets() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        // One that can't be read doesn't keep the others out.
        var failures: [String] = []
        for url in panel.urls {
            do { try store.importPreset(from: url) } catch { failures.append(error.localizedDescription) }
        }
        message = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    private func export(_ preset: CameraRawPreset) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = CameraRawPresetStore.fileName(preset.name)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try store.export(preset, to: url) }
    }
}

/// The settings applied last, to this photo or the one before, in one menu, and the menu that puts every section back. By
/// itself, as it goes by all the settings.
private struct CameraRawReuse: View {
    let session: EditorSession

    var body: some View {
        Menu { CameraRawReuseItems(session: session) } label: { StudioMenuLabel("Reuse Settings") }
        .menuStyle(.button).menuIndicator(.hidden)
        .fixedSize()
        .help("Put on settings applied before, in this document or to another photo.")
        Spacer(minLength: 0)
        Menu {
            Button("Reset All") { session.resetCameraRaw() }
                .disabled((session.filterEdit?.settings ?? FilterSettings()).cameraRaw == CameraRawSettings())
        } label: {
            // Narrower than a button with a name on it.
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold)).padding(.horizontal, -4)
        }
        .menuStyle(.button).menuIndicator(.hidden)
        .fixedSize()
        .help("Putting every section back to its defaults.")
        .accessibilityLabel("Camera Raw options")
    }
}

/// Under each name, in the menu itself, what it is or why there is none: a menu's help is slow to come.
struct CameraRawReuseItems: View {
    let session: EditorSession

    var body: some View {
        Button { session.applyLastCameraRaw() } label: {
            Text("Last Applied")
            Text(session.lastCameraRaw == nil ? "Nothing applied in this document yet" : "What was last applied in this document")
        }
        .disabled(session.lastCameraRaw == nil)
        .help(session.lastCameraRaw == nil
              ? "Nothing to put on yet: no Camera Raw settings but Skin Tone have been applied in this document since Compositor was opened."
              : "Put on what was last applied in this document. If the picture already has it, it goes on again on top.")
        Button { session.applyPreviousCameraRaw() } label: {
            Text("Previous Settings")
            Text(session.previousCameraRaw == nil ? "Nothing applied to another photo yet" : "What was last applied to another photo")
        }
        .disabled(session.previousCameraRaw == nil)
        .help(session.previousCameraRaw == nil
              ? "Nothing to put on yet: no Camera Raw settings but Skin Tone have been applied to another photo since Compositor was opened."
              : "Put on what was last applied to another photo, except its crop, geometry and Skin Tone")
    }
}

/// The popover that names a preset: for a new one with which sections go in, for a saved one just the name.
struct CameraRawPresetNaming: View {
    @Bindable var session: EditorSession
    let store: CameraRawPresetStore
    let naming: CameraRawPresetBar.Naming
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var sections: Set<CameraRawGroup> = []
    @State private var message: String?
    @FocusState private var editsName: Bool

    private var renamed: CameraRawPreset? { if case .rename(let preset) = naming { preset } else { nil } }
    private var groups: [CameraRawGroup] { CameraRawGroup.allCases.filter { $0 != .geometry || !session.editsCameraRawLayer } }
    /// Saving under the name of a preset that's there puts this one in its place.
    private var replaces: Bool { renamed == nil && store.preset(named: name) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(renamed == nil ? "Save Preset" : "Rename Preset").groupTitle(PanelText.heading, first: true)
            TextField("Name", text: $name)
                .textFieldStyle(.compositor)
                .focused($editsName)
                .onSubmit(finish)
            if renamed == nil {
                Text("Include").groupTitle(first: true)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 6) {
                    ForEach(groups, id: \.self) { group in
                        Toggle(isOn: Binding(get: { sections.contains(group) },
                                             set: { if $0 { sections.insert(group) } else { sections.remove(group) } })) {
                            Text(verbatim: group.title)
                        }
                    }
                }
                Text("The preset changes only these sections. One with nothing set in it goes back to its defaults.")
                    .noteStyle()
            }
            if let message {
                Text(message).font(PanelText.note).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(renamed != nil ? "Rename" : replaces ? "Replace" : "Save") { finish() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (renamed == nil && sections.isEmpty))
            }
        }
        .padding(16).frame(width: 300)
        .onAppear {
            name = renamed?.name ?? ""
            sections = session.cameraRawSectionsToSave
            editsName = true
        }
    }

    private func finish() {
        do {
            if let renamed { try session.renameCameraRawPreset(renamed, to: name, in: store) }
            else { try session.saveCameraRawPreset(name: name, sections: sections, in: store) }
            dismiss()
        } catch { message = error.localizedDescription }
    }
}
