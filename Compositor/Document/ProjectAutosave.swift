import AppKit
import Observation

/// Writes a copy of each document with unsaved changes to the recovery folder every few minutes, and offers what a run
/// that ended without quitting left there. The person's own project files, the undo history and whether a document counts
/// as changed are never touched.
@MainActor @Observable
final class ProjectAutosave {
    static let enabledKey = "autosave.enabled", minutesKey = "autosave.minutes"
    static let intervals = [1, 5, 10, 15]
    static let defaultInterval = 5

    /// The app's own recovery folder. None in a process that runs tests, as with `EditorSession.pasteboard`: a test that
    /// wants one hands over a folder of its own.
    static var defaultFolder: URL? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, !CompositorApplicationDelegate.runsTests else { return nil }
        return URL.applicationSupportDirectory.appendingPathComponent("Compositor/Recovery", isDirectory: true)
    }
    /// The one the app started, for Settings.
    private(set) static weak var running: ProjectAutosave?

    /// What earlier runs left behind and nobody has opened or deleted yet.
    private(set) var recovered: [RecoveredCopy] = []
    /// The last copy that couldn't be written, until one can: Settings says it for as long as it's so.
    private(set) var problem: String?

    @ObservationIgnored private(set) weak var workspace: ProjectWorkspace?
    @ObservationIgnored private let store: RecoveryStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Whether a mouse button is down: a drag the documents may know nothing of yet, such as a slider's.
    @ObservationIgnored var pointerIsDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    /// What each tab's copy holds: a revision of the document, and over it what an open Camera Raw panel has for its layer.
    private struct Held: Equatable {
        let revision: UUID, panel: ImageLayer?
        @MainActor init(_ session: EditorSession) { revision = session.history.currentRevision; panel = session.cameraRawWork }
    }
    @ObservationIgnored private var copied: [UUID: Held] = [:]
    @ObservationIgnored private var writing: (tab: UUID, task: Task<Void, Error>)?
    @ObservationIgnored private var discarding: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var isPassing = false
    /// The problems already said, each once until a copy is written again.
    @ObservationIgnored private var said: Set<String> = []
    /// How long the main thread was held for the last copy's snapshot. Read by tests.
    @ObservationIgnored private(set) var lastHold: Duration = .zero

    init(workspace: ProjectWorkspace, store: RecoveryStore, defaults: UserDefaults = .standard) {
        self.workspace = workspace
        self.store = store
        self.defaults = defaults
    }

    deinit {
        timer?.cancel()
        writing?.task.cancel()
    }

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: enabledKey) as? Bool ?? true }
    static func minutes(_ defaults: UserDefaults = .standard) -> Int {
        let minutes = defaults.integer(forKey: minutesKey)
        return intervals.contains(minutes) ? minutes : defaultInterval
    }

    // MARK: Copies

    /// Keeps the copies up to date for as long as this lives.
    func start() {
        guard timer == nil else { return }
        Self.running = self
        timer = Task { [weak self] in
            var last = ContinuousClock.now
            var isBehind = false
            while !Task.isCancelled {
                // Short steps, as the interval can be changed meanwhile. A document in the middle of something is looked at
                // again soon.
                try? await Task.sleep(for: .seconds(isBehind ? 2 : 15), tolerance: .seconds(isBehind ? 0.5 : 5))
                guard let self, !Task.isCancelled else { return }
                guard isBehind || last.duration(to: .now) >= .seconds(Self.minutes(defaults) * 60) else { continue }
                if !isBehind { last = .now }
                isBehind = !(await copyChanged())
            }
        }
    }

    /// Brings every tab's copy up to date: written if the document changed since, gone if there's nothing unsaved in it.
    /// False when a document has to be come back to, being in the middle of something.
    @discardableResult
    func copyChanged() async -> Bool {
        guard !isPassing else { return true }
        isPassing = true
        defer { isPassing = false }
        // A copy on its way out can't take one written after it along.
        await discarding?.value
        var isDone = true
        for tab in workspace?.quitOrder ?? [] {
            guard isOpen(tab.id) else { continue }
            let session = tab.session
            guard session.document != nil, session.isModified || session.holdsCameraRawWork else { discard(tab.id); continue }
            // Turned off, it writes no more, but a copy already there goes only as any other does.
            guard Self.isEnabled(defaults), copied[tab.id] != Held(session) else { continue }
            guard canCopy(tab) else { isDone = false; continue }
            await write(tab)
        }
        await discarding?.value
        return isDone
    }

    private func isOpen(_ id: UUID) -> Bool { workspace?.tabs.contains { $0.id == id } == true }

    /// Whether nobody would be held up: nothing under way in the tab, nor in the one on screen.
    private func canCopy(_ tab: ProjectTab) -> Bool {
        guard let workspace else { return false }
        return !pointerIsDown() && !workspace.isManaging && !tab.controller.isWriting
            // The Liquify window works on a picture of its own: the document is at rest under it.
            && [tab.session, workspace.current.session].allSatisfy { $0.isBetweenEdits || $0.restsInCameraRawPanel || $0.isLiquifyWorkspaceOpen }
    }

    private func write(_ tab: ProjectTab) async {
        let session = tab.session, id = tab.id
        let held = Held(session)
        let began = ContinuousClock.now
        guard var snapshot = session.projectSnapshot() else { return }
        // Only the copy has it: the document and its history wait for the panel's OK.
        if let panel = held.panel, let index = snapshot.manifest.layers.firstIndex(where: { $0.id == panel.id }) {
            var manifest = snapshot.manifest
            manifest.layers[index].adjustment = panel.adjustment
            snapshot = ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: snapshot.masks, animations: snapshot.animations)
        }
        lastHold = began.duration(to: .now)
        let record = RecoveryRecord(name: tab.title, width: snapshot.manifest.width, height: snapshot.manifest.height,
                                    layerCount: snapshot.manifest.layers.count, original: session.projectURL,
                                    originalDigest: tab.controller.externalChanges.knownDigest?.value, source: session.sourceImageURL)
        let store = store
        let task = Task.detached(priority: .utility) { [weak self] in
            try await store.write(snapshot, record, for: id) { [weak self] in await self?.waitForPause(of: id) ?? false }
        }
        writing = (id, task)
        let result = await task.result
        writing = nil
        switch result {
        case .success:
            // Saved or closed as it finished: the copy is already on its way out.
            guard !task.isCancelled, isOpen(id) else { return }
            copied[id] = held
            said = []
            problem = nil
        case .failure(let error as RecoveryProblem): say(error, about: tab)
        // Saved, closed or quitting: there's nothing to say.
        case .failure: break
        }
    }

    /// Between two files of a copy: waits while the person is in the middle of something, so nothing is compressed or
    /// written under a stroke, a drag or an open filter. False once the copy isn't wanted.
    private func waitForPause(of id: UUID) async -> Bool {
        while let tab = workspace?.tabs.first(where: { $0.id == id }) {
            guard !Task.isCancelled else { return false }
            if canCopy(tab) { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    /// A problem is said once, in the status bar, and never stops anything.
    private func say(_ problem: RecoveryProblem, about tab: ProjectTab) {
        let text = switch problem {
        case .diskFull: String(localized: "Autosave has stopped: the disk is almost full.")
        case .folderFull: String(localized: "Autosave has stopped: its recovery copies take up all the room they may.")
        case .tooLarge: String(localized: "“\(tab.title)” is over the size a project can have, so it isn’t being autosaved.")
        case .invalid(let reason): String(localized: "“\(tab.title)” can’t be autosaved: \(reason)")
        case .unwritable(let reason): String(localized: "Autosave can’t write its recovery copies: \(reason)")
        }
        self.problem = text
        let key = switch problem {
        case .diskFull: "disk"
        case .folderFull: "folder"
        case .unwritable: "write"
        case .tooLarge, .invalid: tab.id.uuidString
        }
        guard said.insert(key).inserted else { return }
        workspace?.current.session.say(text)
    }

    private func discard(_ id: UUID) {
        if writing?.tab == id { writing?.task.cancel() }
        else if copied[id] == nil { return }
        copied[id] = nil
        let store = store, earlier = discarding
        discarding = Task {
            await earlier?.value
            await store.discard(id)
        }
    }

    // MARK: What the project does

    /// A save has begun: a copy being written of the same document is dropped, so the save has the machine to itself.
    func saveBegan(_ session: EditorSession) {
        guard let tab = workspace?.tabs.first(where: { $0.session === session }), writing?.tab == tab.id else { return }
        writing?.task.cancel()
    }

    /// The document is in its file. Its copy is older than that, even if it has been changed again meanwhile.
    func saveFinished(_ session: EditorSession) {
        guard let tab = workspace?.tabs.first(where: { $0.session === session }) else { return }
        discard(tab.id)
    }

    /// Tabs were closed: what was in them was saved, or let go of.
    func tabsChanged() {
        let open = Set(workspace?.tabs.map(\.id) ?? [])
        for id in Set(copied.keys).union(writing.map { [$0.tab] } ?? []) where !open.contains(id) { discard(id) }
    }

    /// The app is quitting, with everything saved or let go of. Waits for nothing.
    func finish() {
        timer?.cancel()
        writing?.task.cancel()
        store.close()
    }

    // MARK: Recovery

    func findLeftBehind() async { recovered = await store.leftBehind() }

    /// Opens a copy as an unsaved document in a tab of its own. It's kept until that document is saved or closed.
    /// Returns what went wrong, if anything did; the copy is then still there.
    func recover(_ copy: RecoveredCopy) async -> String? {
        guard let workspace, workspace.canSwitch else { return String(localized: "Finish what’s in progress first.") }
        workspace.isManaging = true
        defer { workspace.isManaging = false }
        do {
            let snapshot = try await store.load(copy)
            let record = copy.record
            let original = await Task.detached { RecoveryStore.original(of: record) }.value
            let tab = workspace.openRecovered(snapshot, record: record, original: original)
            recovered = recovered.filter { $0.id != copy.id }
            // Should that fail, the copy stays where it is and is offered again next time.
            if (try? await store.adopt(copy, as: tab.id)) != nil { copied[tab.id] = Held(tab.session) }
            return nil
        } catch {
            // Those before it may still open, and another version of the app may open it: each has a row from now on.
            var alone = copy
            alone.earlier = []
            recovered = recovered.flatMap { $0.id == copy.id ? [alone] + ($0.next.map { [$0] } ?? []) : [$0] }
            return error.localizedDescription
        }
    }

    func delete(_ copy: RecoveredCopy) async -> String? {
        do {
            try await store.delete(copy)
            recovered = recovered.flatMap { $0.id == copy.id ? $0.next.map { [$0] } ?? [] : [$0] }
            return nil
        } catch { return error.localizedDescription }
    }
}

extension EditorSession {
    /// Nothing is under way that a copy of the document would hold up or catch half done: no stroke, drag, transform, open
    /// filter or dialog, and no edit still being made.
    var isBetweenEdits: Bool {
        canStartProjectOperation && !history.isEditing && !transformPhase.isActive && gradientEdit == nil && pixelMove == nil
            && hueSaturation == nil && filterEdit == nil && effectsEditing == nil && shapeDraft == nil && !gifTimelineIsLoadingFrame
    }

    /// Says something in the status bar for a few seconds.
    func say(_ text: String) { notice = EditorNotice(text: text) }
}

/// A line the status bar shows for a few seconds: something to know, that stops nothing.
struct EditorNotice: Identifiable, Equatable {
    let id = UUID()
    let text: String
}
