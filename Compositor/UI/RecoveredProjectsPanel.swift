import SwiftUI

/// The work a run of the app that ended without quitting left behind, offered at the next launch. Floats beside the
/// editor, which stays in use; closing it keeps everything for later.
@MainActor
enum RecoveredProjectsPanel {
    private static let controller = FloatingPanelController(name: "recoveredProjects")

    /// Puts the panel up once there's a window to show it over, if anything was left behind.
    static func offer(_ autosave: ProjectAutosave, over workspace: ProjectWorkspace) async {
        await autosave.findLeftBehind()
        while !autosave.recovered.isEmpty, workspace.window?.isVisible != true { try? await Task.sleep(for: .milliseconds(200)) }
        if !autosave.recovered.isEmpty { show(autosave) }
    }

    static func show(_ autosave: ProjectAutosave) {
        if controller.isVisible { controller.bringToFront(); return }
        controller.show(title: String(localized: "Recovered Projects"),
                        content: RecoveredProjectsList(autosave: autosave) { controller.close() }, showsCloseButton: true)
    }
}

struct RecoveredProjectsList: View {
    let autosave: ProjectAutosave
    let close: () -> Void
    @State private var isWorking = false
    @State private var recovering: Set<UUID> = []
    @State private var workingName: String?
    @State private var problem: String?
    @State private var deleting: RecoveredCopy?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Compositor didn’t quit normally. These projects had changes that weren’t saved.")
                .noteStyle()
            PanelScrollView {
                VStack(spacing: 0) {
                    ForEach(autosave.recovered) { copy in
                        if copy.id != autosave.recovered.first?.id { Divider() }
                        row(copy)
                    }
                }
            }
            .frame(height: min(290, CGFloat(max(1, autosave.recovered.count)) * 58))
            Text(problem ?? " ").font(PanelText.note).foregroundStyle(.red).lineLimit(2)
            PanelFooter(leading: {
                if isWorking {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(workingName.map { String(localized: "Recovering “\($0)”…") } ?? String(localized: "Recovering…"))
                            .noteStyle().lineLimit(1)
                    }
                }
            }) {
                Button { close() } label: { Text("Later").footerTitle() }
                    .configuredNativeShortcut(.escape).disabled(isWorking)
                Button { startRecover(autosave.recovered) } label: { Text("Recover All").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.studioPrimary).disabled(isWorking)
            }
        }
        .padding(24).frame(width: 520)
        .onChange(of: autosave.recovered.isEmpty) { _, isEmpty in if isEmpty { close() } }
        .alert("Delete the recovered copy of “\(deleting?.record.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { copy in
                Button("Delete", role: .destructive) { Task { problem = await autosave.delete(copy) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("The changes in it can’t be brought back. A project file you saved stays as it is.") }
    }

    private func row(_ copy: RecoveredCopy) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(copy.record.name).font(PanelText.heading).lineLimit(1).truncationMode(.middle)
                Text(detail(copy)).noteStyle().lineLimit(1)
            }
            .help(copy.record.original?.path ?? copy.record.name)
            Spacer(minLength: 8)
            if recovering.contains(copy.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Recovering…").noteStyle()
                }
            } else {
                Button("Recover") { startRecover([copy]) }.disabled(isWorking)
            }
            Button("Delete", systemImage: "trash") { deleting = copy }.labelStyle(.iconOnly).help("Delete")
                .disabled(isWorking)
        }
        .frame(height: 57)
        .accessibilityElement(children: .contain)
    }

    private func detail(_ copy: RecoveredCopy) -> String {
        var parts = [copy.record.date.formatted(date: .abbreviated, time: .shortened)]
        if copy.record.width > 0 { parts.append("\(copy.record.width) × \(copy.record.height) px") }
        if copy.record.original == nil { parts.append(String(localized: "Never saved")) }
        // Offered in its place once it's deleted, or at the next launch.
        if !copy.earlier.isEmpty { parts.append(String(localized: "\(copy.earlier.count) earlier")) }
        return parts.joined(separator: " · ")
    }

    private func startRecover(_ copies: [RecoveredCopy]) {
        Task { await recover(copies) }
    }

    private func recover(_ copies: [RecoveredCopy]) async {
        guard !isWorking else { return }
        isWorking = true
        recovering = Set(copies.map(\.id))
        workingName = copies.count == 1 ? copies[0].record.name : nil
        defer {
            isWorking = false
            recovering = []
            workingName = nil
        }
        problem = nil
        for copy in copies {
            if let reason = await autosave.recover(copy) {
                problem = String(localized: "“\(copy.record.name)” couldn’t be opened: \(reason)")
            }
        }
    }
}
