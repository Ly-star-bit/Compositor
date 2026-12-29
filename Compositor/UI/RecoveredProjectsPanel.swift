import SwiftUI

/// The projects and photos opened before, as pictures, put up as the app opens, and over them the work a run of the app that
/// ended without quitting left behind. Floats over the editor, which stays in use; closing it keeps everything for later.
/// File › Open Recent has it too.
@MainActor
enum RecoveredProjectsPanel {
    private static let controller = FloatingPanelController(name: "recoveredProjects")

    /// Puts the panel up at launch, once there's a window to show it over: for what was left behind, or to go on with what was
    /// open before. `cameWithFiles`: the app was started to open something.
    static func offer(_ autosave: ProjectAutosave, over workspace: ProjectWorkspace, showsRecent: Bool = RecentFiles.showsAtLaunch(),
                      cameWithFiles: () -> Bool) async {
        await autosave.findLeftBehind()
        let hasFiles = autosave.recovered.isEmpty && showsRecent ? await !RecentFiles.shared.found().isEmpty : false
        func isWanted() -> Bool { !autosave.recovered.isEmpty || hasFiles && !cameWithFiles() && workspace.isAtStart }
        // A photo the app was started with may be asking how it's to be developed.
        while isWanted(), workspace.window?.isVisible != true || workspace.window?.attachedSheet != nil {
            try? await Task.sleep(for: .milliseconds(200))
        }
        if isWanted() { show(workspace) }
    }

    static func show(_ workspace: ProjectWorkspace) {
        if controller.isVisible { controller.bringToFront(); return }
        let isRecovery = workspace.autosave?.recovered.isEmpty == false
        let previews = FilePreviews()
        // The panel keeps its contents once it's closed, and dozens of pictures aren't to be kept for that.
        controller.onClose = { previews.forget() }
        controller.show(title: isRecovery ? String(localized: "Recovered Projects") : String(localized: "Recent Files"),
                        content: ProjectsBrowser(workspace: workspace, recent: .shared, previews: previews, isRecovery: isRecovery) {
            controller.close()
            previews.forget()
        }, placement: .centered, showsCloseButton: true,
                        sizing: .init(least: NSSize(width: 480, height: 380), opening: NSSize(width: 900, height: 640), key: "recentFiles.size"))
    }

    /// ⌘W closes the panel then, not the project behind it.
    static func contains(_ window: NSWindow) -> Bool { window.identifier == controller.identifier }
}

/// Everything there is to go on with, each by its picture: a click opens it.
struct ProjectsBrowser: View {
    let workspace: ProjectWorkspace
    let recent: RecentFiles
    let previews: FilePreviews
    /// Put up for what was left behind, and called that.
    var isRecovery = false
    let close: () -> Void
    /// Those still there, once they have been looked for.
    @State private var files: [RecentFiles.Found]?
    /// What is being opened, by the file of its picture.
    @State private var opening: Set<URL> = []
    @State private var status: String?
    @State private var problem: String?
    @State private var deleting: RecoveredCopy?
    @State private var isTargeted = false

    private var recovered: [RecoveredCopy] { workspace.autosave?.recovered ?? [] }
    private var isWorking: Bool { !opening.isEmpty }
    private static let margin: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Right under a title bar, macOS lays a blurred edge over what scrolls.
            Rectangle().fill(Studio.line).frame(height: 1)
            PanelScrollView(margin: Self.margin) {
                VStack(alignment: .leading, spacing: 26) {
                    if !recovered.isEmpty { recoveredFiles }
                    if let files, !files.isEmpty { recentFiles(files) }
                    else if files != nil, recovered.isEmpty { nothing }
                }
                .padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Self.margin)
            Rectangle().fill(Studio.line).frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                if let problem { Text(problem).font(PanelText.note).foregroundStyle(.red).lineLimit(2).padding(.top, 6) }
                footer
            }
            .padding(.horizontal, Self.margin).padding(.top, 6).padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: PanelCorner.card).strokeBorder(isTargeted ? Studio.mark : .clear, lineWidth: 2).padding(4))
        // It lies where a photo is let go of to open it.
        .onDrop(of: ProjectTabDropDelegate.types, delegate: ProjectTabDropDelegate(workspace: workspace, destination: nil, targeted: $isTargeted))
        .task(id: recent.entries) { files = await recent.found() }
        // Something was begun without it, such as a new canvas: it's in the way of that. What was left behind still waits.
        .onChange(of: workspace.begun) { old, new in if new > old, !isWorking, recovered.isEmpty { close() } }
        .alert("Delete the recovered copy of “\(deleting?.record.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { copy in
                Button("Delete", role: .destructive) { Task { problem = await workspace.autosave?.delete(copy) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("The changes in it can’t be brought back. A project file you saved stays as it is.") }
    }

    private var footer: some View {
        PanelFooter(leading: {
            if let status {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(status).noteStyle().lineLimit(1)
                }
            } else {
                Button("New Canvas…") {
                    guard workspace.canLeaveNow() else { return }
                    close()
                    // The start screen asks for its size.
                    if !workspace.isAtStart { workspace.newCanvas() }
                }
                Button("Open…") {
                    guard workspace.canLeaveNow() else { return }
                    close()
                    Task { await workspace.open() }
                }
                .help("Choose a project or a photo on this Mac")
            }
        }) {
            Button { close() } label: { Text(recovered.isEmpty ? "Close" : "Later").footerTitle() }
                .configuredNativeShortcut(.escape).disabled(isWorking)
            if !recovered.isEmpty {
                Button { recover(recovered) } label: { Text("Recover All").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.studioPrimary).disabled(isWorking)
            }
        }
    }

    private func heading(_ title: LocalizedStringKey, _ note: LocalizedStringKey? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(PanelText.heading).accessibilityAddTraits(.isHeader)
            if let note { Text(note).noteStyle() }
        }
    }
    private func grid(@ViewBuilder _ cards: () -> some View) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 260), spacing: 18, alignment: .top)], alignment: .leading, spacing: 20, content: cards)
    }

    // MARK: Left behind

    private var recoveredFiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Not Saved", "Compositor didn’t quit normally. These projects had changes that weren’t saved.")
            grid {
                ForEach(recovered) { copy in
                    let url = copy.package
                    FileCard(name: copy.record.name, detail: detail(copy), url: url, changed: copy.record.date, previews: previews,
                             isOpening: opening.contains(url)) { recover([copy]) } buttons: {
                        Button("Recover") { recover([copy]) }.controlSize(.small)
                        Button("Delete", systemImage: "trash") { deleting = copy }.labelStyle(.iconOnly).controlSize(.small).help("Delete")
                    }
                    .help(help(copy))
                    .disabled(isWorking)
                    .contextMenu {
                        Button("Recover") { recover([copy]) }
                        Button("Delete", role: .destructive) { deleting = copy }
                    }
                }
            }
        }
    }

    private func detail(_ copy: RecoveredCopy) -> String {
        var parts = [copy.record.date.formatted(.dateTime.month().day().hour().minute())]
        if copy.record.original == nil { parts.append(String(localized: "Never saved")) }
        // Offered in its place once it's deleted, or at the next launch.
        if !copy.earlier.isEmpty { parts.append(String(localized: "\(copy.earlier.count) earlier")) }
        return parts.joined(separator: " · ")
    }
    /// All of what a card may have no room for.
    private func help(_ copy: RecoveredCopy) -> String {
        let record = copy.record
        return [record.original?.path ?? record.name, record.width > 0 ? "\(record.width) × \(record.height) px" : nil, detail(copy)]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private func recover(_ copies: [RecoveredCopy]) {
        guard !isWorking, let autosave = workspace.autosave else { return }
        opening = Set(copies.map(\.package))
        status = copies.count == 1 ? String(localized: "Recovering “\(copies[0].record.name)”…") : String(localized: "Recovering…")
        problem = nil
        Task {
            for copy in copies {
                if let reason = await autosave.recover(copy) {
                    problem = String(localized: "“\(copy.record.name)” couldn’t be opened: \(reason)")
                }
                opening.remove(copy.package)
            }
            opening = []
            status = nil
            if recovered.isEmpty { close() }
        }
    }

    // MARK: Opened before

    private func recentFiles(_ files: [RecentFiles.Found]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Otherwise the window is called that itself.
            if isRecovery { heading("Recently Opened") }
            grid {
                ForEach(files) { file in
                    FileCard(name: file.url.lastPathComponent, detail: detail(file), url: file.url, changed: file.changed, previews: previews,
                             isOpening: opening.contains(file.url)) { open(file) }
                    .help(file.url.path)
                    .disabled(isWorking)
                    .contextMenu {
                        Button("Open") { open(file) }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                        Divider()
                        Button("Remove from List") { recent.remove(file) }
                    }
                }
            }
        }
    }

    private func detail(_ file: RecentFiles.Found) -> String {
        var parts = [file.date.formatted(.relative(presentation: .named))]
        if let preview = previews[file.url], preview.width > 0 { parts.append("\(preview.width) × \(preview.height)") }
        return parts.joined(separator: " · ")
    }

    private func open(_ file: RecentFiles.Found) {
        guard !isWorking, workspace.canLeaveNow() else { return }
        problem = nil
        // A photo may ask how it's to be developed, over the window this would lie on.
        guard file.isProject else { close(); Task { await workspace.receive([file.url]) }; return }
        opening = [file.url]
        status = String(localized: "Opening “\(file.url.lastPathComponent)”…")
        Task {
            // Kept open to the app for as long as it runs, as a file chosen in an Open panel is.
            let scoped = file.url.startAccessingSecurityScopedResource()
            let isOpen = await workspace.open(file.url)
            opening = []
            status = nil
            if isOpen { close(); return }
            if scoped { file.url.stopAccessingSecurityScopedResource() }
            files = await recent.found()
        }
    }

    private var nothing: some View {
        Text("The projects and photos you open will be here.").noteStyle()
            .frame(maxWidth: .infinity, minHeight: 200)
    }
}

/// One of them: its picture, which opens it, over its name and when it was last worked on.
private struct FileCard<Buttons: View>: View {
    let name: String, detail: String
    let url: URL, changed: Date?
    let previews: FilePreviews
    let isOpening: Bool
    let open: () -> Void
    @ViewBuilder let buttons: Buttons
    @State private var isOver = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: open) { picture }.buttonStyle(.plain).accessibilityLabel(name)
                .onHover { isOver = $0 }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(PanelText.row.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(detail).noteStyle().lineLimit(1)
            }
            if Buttons.self != EmptyView.self { HStack(spacing: 6) { buttons } }
        }
        .task(id: changed) { await previews.read(url, changed: changed) }
        .accessibilityElement(children: .contain)
    }

    private var picture: some View {
        let shape = RoundedRectangle(cornerRadius: PanelCorner.card, style: .continuous)
        return shape.fill(Studio.well).aspectRatio(1, contentMode: .fit)
            .overlay {
                if let preview = previews[url] {
                    Image(decorative: preview.image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .background(.white).clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous)).padding(10)
                        .opacity(isOpening ? 0.35 : 1)
                } else if previews.isRead(url) {
                    Image(systemName: "photo").font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
                }
            }
            .overlay { if isOpening { ProgressView().controlSize(.regular) } }
            .overlay { shape.strokeBorder(isOver && isEnabled ? Studio.mark : Studio.line, lineWidth: isOver && isEnabled ? 1.5 : 1) }
            .contentShape(shape)
    }
}

extension FileCard where Buttons == EmptyView {
    init(name: String, detail: String, url: URL, changed: Date?, previews: FilePreviews, isOpening: Bool, open: @escaping () -> Void) {
        self.init(name: name, detail: detail, url: url, changed: changed, previews: previews, isOpening: isOpening, open: open) { EmptyView() }
    }
}
