import AppKit
import SwiftUI

/// The View menu's History panel, as Photoshop's: the open document's steps to go back and forth among, and snapshots.
@MainActor enum HistoryPanels {
    private static let controller = FloatingPanelController(name: "History")
    /// Whether the panel is open, kept between launches, as the Histogram's is.
    static let visibleKey = "history.visible"

    static func show(_ workspace: ProjectWorkspace) {
        // A window closed on the way out of the app is not the person closing the panel.
        controller.onClose = { if !HistogramPanels.isTerminating { UserDefaults.standard.set(false, forKey: visibleKey) } }
        controller.show(title: String(localized: "History"), content: HistoryPanelView(workspace: workspace), placement: .besideOthers,
                        showsCloseButton: true)
        UserDefaults.standard.set(true, forKey: visibleKey)
    }

    static func setVisible(_ visible: Bool, workspace: ProjectWorkspace) {
        if visible { return show(workspace) }
        UserDefaults.standard.set(false, forKey: visibleKey)
        controller.close()
    }

    /// Opens the panel again when a window appears and it was left open.
    static func restore(_ workspace: ProjectWorkspace) {
        guard UserDefaults.standard.bool(forKey: visibleKey), !controller.isVisible, !CompositorApplicationDelegate.runsTests else { return }
        show(workspace)
    }

    /// ⌘W closes the panel then, not the project behind it.
    static func contains(_ window: NSWindow) -> Bool { window.identifier == controller.identifier }
}

/// Reads nothing but the history's list and whether a document is open, neither of which changes while a stroke is painted or
/// a slider dragged.
struct HistoryPanelView: View {
    let workspace: ProjectWorkspace
    @State private var renaming: UUID?
    @State private var name = ""
    @FocusState private var editsName: Bool
    @State private var deleting: DocumentHistory.State?

    private var session: EditorSession { workspace.current.session }
    private static let rowHeight: CGFloat = 24
    /// The note on dropped steps, to scroll to: an id of the same type as the rows', or it isn't found.
    private static let goneID = UUID()

    var body: some View {
        let session = session, history = session.history
        VStack(alignment: .leading, spacing: 0) {
            if session.hasDocument {
                if !history.snapshots.isEmpty {
                    snapshots(history)
                    Divider().padding(.horizontal, 8).padding(.vertical, 6)
                }
                steps(history)
            } else {
                Text("Open or create a project first.")
                    .font(PanelText.row).foregroundStyle(CompositorAppearance.secondaryText).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button("New Snapshot", systemImage: "camera") { act { $0.makeSnapshot() } }
                    .disabled(!session.hasDocument)
                    .help("Keep the document as it is now, to come back to at any time until it’s closed. Snapshots aren’t saved with the project.")
                Spacer(minLength: 0)
            }
            .padding(.top, 10)
        }
        .padding(12)
        // The panel is sized once, when it opens.
        .frame(width: 270, height: 420, alignment: .top)
        .onChange(of: workspace.selectedID) { _, _ in renaming = nil; deleting = nil }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { snapshot in
                Button("Delete", role: .destructive) { session.deleteSnapshot(snapshot.id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("The state it keeps can’t be brought back. The document stays as it is.") }
    }

    /// Does something to the open document, and leaves the keyboard with its window, so the tools' keys go on working.
    private func act(_ body: (EditorSession) -> Void) {
        finishRenaming()
        body(session)
        workspace.window?.makeKey()
    }

    // MARK: Snapshots

    @ViewBuilder private func snapshots(_ history: DocumentHistory) -> some View {
        HStack {
            Text("Snapshots").font(PanelText.group).foregroundStyle(CompositorAppearance.secondaryText).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if history.retainedBySnapshots > 0 {
                Text(ByteCountFormatter.string(fromByteCount: Int64(history.retainedBySnapshots), countStyle: .memory)).monospacedDigit().noteStyle()
            }
        }
        .padding(.horizontal, 8).frame(height: Self.rowHeight)
        .help("What the snapshots keep in memory beside the document as it is. It counts toward the memory undo may use: older steps make room for it, but a snapshot goes only when you delete it.")
        // Four at a time, and half of a fifth to say there are more.
        PanelScrollView(fades: false) {
            VStack(spacing: 0) { ForEach(history.snapshots) { row($0) } }
        }
        .frame(height: Self.rowHeight * min(4.5, CGFloat(history.snapshots.count)))
        .defaultScrollAnchor(.bottom)
    }

    private func row(_ snapshot: DocumentHistory.State) -> some View {
        HStack(spacing: 6) {
            if renaming == snapshot.id {
                TextField("Name", text: $name).textFieldStyle(.compositor).controlSize(.small).focused($editsName)
                    .onSubmit(finishRenaming)
                    .onExitCommand { renaming = nil }
                    .onChange(of: editsName) { _, editing in if !editing { finishRenaming() } }
            } else {
                Text(snapshot.name).font(PanelText.row).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Text(snapshot.date, format: .dateTime.hour().minute()).font(PanelText.note.monospacedDigit()).foregroundStyle(CompositorAppearance.secondaryText)
                Button("Delete", systemImage: "trash") { deleting = snapshot }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(PanelText.note).foregroundStyle(.secondary)
                    .help("Delete")
            }
        }
        .padding(.horizontal, 8).frame(height: Self.rowHeight)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { rename(snapshot) }
        .onTapGesture { act { $0.restoreSnapshot(snapshot.id) } }
        .contextMenu {
            Button("Rename…") { rename(snapshot) }
            Button("Delete…") { deleting = snapshot }
        }
        .help("Click to bring this state back, as one step to undo. Double-click to rename it.")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(snapshot.name)
        .accessibilityAction { act { $0.restoreSnapshot(snapshot.id) } }
    }

    private func rename(_ snapshot: DocumentHistory.State) {
        name = snapshot.name
        renaming = snapshot.id
        DispatchQueue.main.async { editsName = true }
    }
    private func finishRenaming() {
        guard let id = renaming else { return }
        renaming = nil
        session.renameSnapshot(id, to: name)
    }

    // MARK: Steps

    private func steps(_ history: DocumentHistory) -> some View {
        let states = history.states, current = history.current.id
        let here = states.firstIndex { $0.id == current } ?? 0
        // The first state is shown with the note above it.
        let shown = here == 0 && history.droppedSteps > 0 ? Self.goneID : current
        return ScrollViewReader { proxy in
            PanelScrollView(fades: false) {
                // Lazy, all of its rows being as high: with a hundred, each step made laid every one out again.
                LazyVStack(alignment: .leading, spacing: 0) {
                    if history.droppedSteps > 0 {
                        gone(history.droppedSteps == 1 ? String(localized: "1 earlier step is gone")
                            : String(localized: "\(history.droppedSteps) earlier steps are gone"), limit: history.entryLimit)
                            .id(Self.goneID)
                    }
                    ForEach(Array(states.enumerated()), id: \.element.id) { index, state in
                        HistoryStepRow(name: state.name.localized, isCurrent: index == here, isUndone: index > here) {
                            act { $0.goToStep(state.id) }
                        }
                        .equatable()
                    }
                    if history.droppedUndone > 0 {
                        gone(history.droppedUndone == 1 ? String(localized: "1 undone step is gone")
                            : String(localized: "\(history.droppedUndone) undone steps are gone"), limit: history.entryLimit)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .defaultScrollAnchor(.top, for: .alignment)
            .onAppear { proxy.scrollTo(shown, anchor: .center) }
            .onChange(of: shown) { _, id in proxy.scrollTo(id) }
        }
    }

    /// Steps there were and can't be gone to any more.
    private func gone(_ text: String, limit: Int) -> some View {
        Text(text).noteStyle().lineLimit(1)
            .padding(.horizontal, 8).frame(height: Self.rowHeight)
            .help("Compositor keeps the last \(limit) steps, or fewer when they take too much memory. A snapshot keeps a state for as long as the document is open.")
    }
}

/// One step: the state it led to, lit while the document is in it and dimmed once undone.
private struct HistoryStepRow: View, Equatable {
    let name: String
    let isCurrent: Bool
    let isUndone: Bool
    let action: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.isCurrent == b.isCurrent && a.isUndone == b.isUndone }

    var body: some View {
        Button(action: action) {
            Text(name).font(isCurrent ? PanelText.row.weight(.semibold) : PanelText.row).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(isCurrent ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.rowText)
                .opacity(isUndone ? 0.5 : 1)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
                .background(isCurrent ? CompositorAppearance.ink.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityValue(isUndone ? Text("Undone") : Text(verbatim: ""))
    }
}
