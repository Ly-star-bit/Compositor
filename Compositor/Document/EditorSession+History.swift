import CoreGraphics
import Foundation

/// What the History panel does: straight to any step there is, and snapshots, which keep a state for as long as the document
/// is open.
extension EditorSession {
    /// Whether the document can be put in another state now: just when Undo would take back one of its steps, not a part of
    /// what is in progress or a setting in an open panel. When it can't, the status bar says what is in the way.
    private func canChangeStateNow() -> Bool {
        if canUseHistory, !history.isEditing, healing == nil, gradientEdit == nil, pixelMove == nil, filterEdit == nil,
           hueSaturation == nil, adjustmentEditingID == nil { return true }
        if !sayPanelIsOpen() { say(String(localized: "Finish what’s in progress first.")) }
        return false
    }

    /// Goes to a state in the list, as so many undos or redos would, in one change of the document.
    func goToStep(_ id: UUID) {
        guard id != history.current.id, canChangeStateNow() else { return }
        cancelShapeColorPreview()
        if let state = history.go(to: id) { restore(state) }
    }

    /// Keeps the document as it is now under a name of its own.
    func makeSnapshot() {
        guard hasDocument, canChangeStateNow(), var document = settledDocument else { return }
        guard !history.snapshotsFillBudget else {
            let held = ByteCountFormatter.string(fromByteCount: Int64(history.snapshotBytes), countStyle: .memory)
            say(String(localized: "The snapshots in the open documents already take up \(held). Delete some to make another."))
            return
        }
        document.compareHidden = []
        history.takeSnapshot(named: DefaultName.snapshot(history.snapshotsMade + 1), document: document, selection: activeLayerID)
    }

    func renameSnapshot(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { history.renameSnapshot(id, to: name) }
    }

    /// Lets go of a snapshot, and of the pixels nothing else holds.
    func deleteSnapshot(_ id: UUID) { history.deleteSnapshot(id, current: settledDocument) }

    /// Brings a snapshot's state back, as one step: the steps before it stay, and undoing it leads back to them.
    func restoreSnapshot(_ id: UUID) {
        guard let state = history.snapshotState(id), canChangeStateNow() else { return }
        cancelShapeColorPreview()
        beginEdit("Restore Snapshot")
        restore(state)
        // Not `endEdit`, which brings an edit's layers in line with those before it (their bit depth, what made their masks):
        // these are as they were kept.
        history.end(document: settledDocument, selection: activeLayerID, restored: state.revision)
    }
}
