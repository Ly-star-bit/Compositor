import AppKit

/// A document opened from a recovery copy, and the project file it belongs to.
extension ProjectController {
    enum ReplacingOriginal { case replace, saveAs, cancel }

    /// Puts a recovered copy up as unsaved work. `digest` is what its project file held when the copy was made: while it
    /// still holds that, Save writes there without a word, as it would have before.
    func installRecovered(_ snapshot: ProjectSnapshot, original: URL?, digest: ProjectDigest?) {
        // Kept open to the app for as long as it runs, as a file chosen in an Open panel is.
        _ = original?.startAccessingSecurityScopedResource()
        session.installProject(snapshot, from: original)
        // As nothing on disk holds this revision, the document counts as changed.
        session.history.markSaved(UUID())
        recoveredOriginal = original
        externalChanges.knownDigest = digest
        if let original { watchProject(at: original) }
    }

    /// Whether the original holds something else than when the copy was made. Not when it's gone: nothing is lost then.
    func hasChangedSinceCopy(_ url: URL) async -> Bool {
        let known = externalChanges.knownDigest
        return await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: url.path) else { return false }
            return (try? ProjectDigest.compute(for: url)).map { $0 != known } ?? true
        }.value
    }

    func confirmReplacingOriginal(_ url: URL) async -> ReplacingOriginal {
        if let confirmsReplacing { return await confirmsReplacing(url) }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "“\(url.lastPathComponent)” has changed since its recovery copy was made.")
        alert.informativeText = String(localized: "Replacing it loses what was saved in it since. Save As keeps both.")
        alert.addButton(withTitle: String(localized: "Save As…"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Replace")).hasDestructiveAction = true
        return switch await show(alert) {
        case .alertFirstButtonReturn: .saveAs
        case .alertThirdButtonReturn: .replace
        default: .cancel
        }
    }
}
