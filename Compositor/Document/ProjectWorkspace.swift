import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable final class ProjectTab: Identifiable {
    let id = UUID()
    let session: EditorSession
    let controller: ProjectController
    /// Shown until the project is saved: Untitled, the opened file's name, or a Photoshop artboard's.
    var defaultName: String
    var title: String { session.projectURL?.deletingPathExtension().lastPathComponent ?? defaultName }
    init(name: String) {
        defaultName = name
        session = EditorSession()
        controller = ProjectController(session: session)
    }
}

@MainActor @Observable
final class ProjectWorkspace {
    private(set) var tabs: [ProjectTab] = [] { didSet { autosave?.tabsChanged() } }
    private(set) var selectedID: UUID
    var isManaging = false
    @ObservationIgnored weak var window: NSWindow?
    /// Filter settings go from one tab to the next.
    @ObservationIgnored private let filterMemory = FilterMemory()
    /// What the undo steps of every tab may keep between them.
    @ObservationIgnored let undoBudget = UndoBudget()
    /// The copy Apply to All Open Photos made of a layer in each tab, by the layer and the tab, to change when applied again.
    @ObservationIgnored var appliedCopies: [UUID: [UUID: UUID]] = [:]
    /// Copies of unsaved work, once the app has started them (`startAutosave`).
    @ObservationIgnored private(set) var autosave: ProjectAutosave?
    var current: ProjectTab { tabs.first { $0.id == selectedID } ?? tabs[0] }
    var canSwitch: Bool {
        let s = current.session
        return !isManaging && s.canStartProjectOperation && s.hueSaturation == nil && s.filterEdit == nil
            && s.gradientEdit == nil && s.pixelMove == nil && s.colorPicker == nil
    }
    /// `canSwitch`, for something asked for by hand: when it can't be, the status bar says what is in the way.
    func canSwitchNow() -> Bool {
        if canSwitch { return true }
        if !current.session.sayPanelIsOpen() { current.session.say(String(localized: "Finish what’s in progress first.")) }
        return false
    }
    /// As `canSwitchNow`, to put another project in front: an effects dialog is in the column until its OK or Cancel too.
    func canLeaveNow() -> Bool { canSwitchNow() && (current.session.effectsEditing == nil || !current.session.sayPanelIsOpen()) }
    /// Whether nothing is open, nor on its way: the start screen is up.
    var isAtStart: Bool { tabs.count == 1 && !current.session.hasDocument && !isManaging && !current.session.isImporting }
    /// Goes up with every tab and document the person begins. A batch's come and go on their own.
    var begun: Int { tabs.filter { $0.session.beganFromFile != nil }.reduce(0) { $0 + ($1.session.hasDocument ? 2 : 1) } }
    init() {
        let first = ProjectTab(name: DefaultName.untitled)
        defer { attach(first) }
        first.session.skipsInitialClipboardCanvasSize = true
        tabs = [first]; selectedID = first.id
        first.controller.workspace = self
        undoBudget.inUse = { [weak self] in self?.tabs.first { $0.id == self?.selectedID }?.session.history }
    }
    /// A new tab's name: "Untitled" if no tab shows it, otherwise the lowest "Untitled N" free, as Finder and Safari
    /// number them. Counting up for ever, closing the last tab made Untitled 2, then 3, and on.
    private var freeUntitledName: String {
        let taken = Set(tabs.map(\.title))
        guard taken.contains(DefaultName.untitled) else { return DefaultName.untitled }
        return (2...).lazy.map { DefaultName.untitled($0) }.first { !taken.contains($0) }!
    }
    /// Whether a tab can close: not the only one while it's empty, the blank start it would only be replaced with.
    func canClose(_ tab: ProjectTab) -> Bool {
        !(tabs.count == 1 && tab.session.document == nil && tab.session.projectURL == nil)
    }
    /// `after`: the tab that was in use, when it has just closed. `inFront`: it's the one shown.
    @discardableResult
    func addTab(reuseEmpty: Bool = true, after closed: ProjectTab? = nil, inFront: Bool = true) -> ProjectTab {
        if reuseEmpty, tabs.count == 1, current.session.document == nil { return current }
        let tab = ProjectTab(name: freeUntitledName)
        tab.controller.workspace = self; tab.controller.window = window
        attach(tab, after: closed ?? current)
        tabs.append(tab)
        if inFront { selectedID = tab.id }
        return tab
    }
    /// Gives `tab` the way to open a Photoshop file's artboards, each as a document in a tab of its own: the first in
    /// `tab` while it's still empty, the rest in new tabs named for them. And the filter settings and undo budget the tabs
    /// share, and the tools' options as they are in `other`, the tab in use.
    private func attach(_ tab: ProjectTab, after other: ProjectTab? = nil) {
        tab.session.filterMemory = filterMemory
        undoBudget.share(with: tab.session.history)
        if let other { tab.session.takeToolOptions(of: other.session) }
        tab.session.beganFromFile = { RecentFiles.shared.note($0) }
        tab.session.opensArtboard = { [weak self, weak tab] document, name in
            guard let self, let tab else { return }
            let target: ProjectTab
            if tab.session.document == nil, tabs.contains(where: { $0 === tab }) {
                target = tab
                target.defaultName = name
            } else {
                target = ProjectTab(name: name)
                target.controller.workspace = self; target.controller.window = window
                attach(target, after: current)
                tabs.append(target)
            }
            selectedID = target.id
            await target.session.importArtboard(document, named: name)
        }
    }

    /// Reorders a tab by dragging it in the strip. Chrome, not a document edit, so it never touches undo.
    /// `index` is where the tab should land in the final order, clamped to the array's bounds.
    func moveTab(_ id: UUID, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(0, index), tabs.count - 1)
        guard target != from else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: target)
    }
    func select(_ id: UUID) {
        guard id != selectedID, tabs.contains(where: { $0.id == id }), canLeaveNow() else { return }
        current.session.commitTransform()
        selectedID = id
        current.controller.window = window
        current.controller.resumeExternalChangeCheck()
    }
    func newCanvas() {
        guard canLeaveNow() else { return }
        current.session.commitTransform()
        _ = addTab(reuseEmpty: false)
    }
    @discardableResult
    func open(_ suppliedURL: URL? = nil) async -> Bool {
        guard canLeaveNow() else { return false }
        isManaging = true
        defer { isManaging = false }
        let urls = suppliedURL.map { [$0] } ?? []
        if urls.isEmpty {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.compositorProject] + UTType.importableImages
            panel.allowsMultipleSelection = true
            panel.treatsFilePackagesAsDirectories = false
            let response = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
            guard response == .OK else { return false }
            // Projects and pictures alike, each in a tab of its own, as when they're dropped on the Dock icon.
            isManaging = false
            await receive(panel.urls)
            return current.session.document != nil
        }
        var opened = false
        for url in urls { opened = await loadProject(url) || opened }
        return opened
    }
    private func loadProject(_ url: URL) async -> Bool {
        if let existing = tabs.first(where: { $0.session.projectURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() }) {
            selectedID = existing.id; return true
        }
        // Load into an unattached session, so a failed open never leaves a broken tab.
        let tab = ProjectTab(name: url.deletingPathExtension().lastPathComponent)
        attach(tab, after: current)
        tab.controller.window = window
        guard await tab.controller.open(url) else { return false }
        if tabs.count == 1, current.session.document == nil { tabs.removeAll() }
        tab.controller.workspace = self; tabs.append(tab); selectedID = tab.id
        return true
    }
    /// Starts keeping copies of unsaved work in `store`'s folder. The app does so at launch; a workspace on its own keeps none.
    @discardableResult
    func startAutosave(in store: RecoveryStore, defaults: UserDefaults = .standard) -> ProjectAutosave {
        let autosave = ProjectAutosave(workspace: self, store: store, defaults: defaults)
        self.autosave = autosave
        return autosave
    }
    /// Opens a recovered copy in a tab of its own, as a document with unsaved changes. `original` is the project file it
    /// belongs to, if that's still there.
    func openRecovered(_ snapshot: ProjectSnapshot, record: RecoveryRecord, original: URL?) -> ProjectTab {
        // Open already, from its file or from another copy: this one is saved elsewhere rather than over that.
        let isTaken = original.map { url in tabs.contains { $0.session.projectURL?.resolvingSymlinksInPath() == url.resolvingSymlinksInPath() } } ?? false
        let original = isTaken ? nil : original
        let tab = ProjectTab(name: record.original == nil || original != nil ? record.name : String(localized: "\(record.name) (Recovered)"))
        attach(tab, after: current)
        tab.controller.window = window
        tab.controller.installRecovered(snapshot, original: original, digest: record.originalDigest.map(ProjectDigest.init))
        // A first save is offered the image's name and folder, or the lost project's.
        if original == nil {
            tab.session.sourceImageURL = record.original.map { $0.deletingLastPathComponent().appendingPathComponent(tab.defaultName + ".comp") } ?? record.source
        }
        if tabs.count == 1, current.session.document == nil { tabs.removeAll() }
        tab.controller.workspace = self; tabs.append(tab); selectedID = tab.id
        return tab
    }
    func close(_ id: UUID) async {
        await current.session.healingLanded()
        guard let tab = tabs.first(where: { $0.id == id }), canClose(tab), canSwitchNow() else { return }
        isManaging = true
        defer { isManaging = false }
        tab.controller.window = window
        guard await tab.controller.confirmQuit() else { return }
        removeTab(id)
    }
    func removeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let closed = tabs.remove(at: index)
        if tabs.isEmpty { _ = addTab(reuseEmpty: false, after: closed) }
        else if selectedID == id { selectedID = tabs[min(index, tabs.count-1)].id }
    }
    /// The order Quit (and closing the window) asks about unsaved projects: the tab on screen first,
    /// then the rest left to right, so it never jumps to another project before the one you're viewing.
    var quitOrder: [ProjectTab] { [current] + tabs.filter { $0.id != current.id } }
    private func finishTextEditing() -> Bool {
        for tab in quitOrder where tab.session.textDraft != nil {
            guard tab.session.finishText() else { return false }
        }
        return true
    }
    /// Readies the project on screen for quitting or closing, rather than refusing over what's in progress. Edits on
    /// the canvas (a gradient waiting for Apply, pixels being moved) are applied, as switching tools does; an open dialog
    /// (a filter, Levels, Hue/Saturation, the color picker…) is cancelled, as its Cancel button would, so nothing is
    /// applied that wasn't OK'd. A layer's Camera Raw panel with changes in it was asked about before (`confirmQuit`), and
    /// the effects panel's changes are asked about with the project's.
    func settlePendingEdits() async {
        let session = current.session
        current.controller.cancelGridSettings()
        await session.healingLanded()
        if session.gradientEdit != nil { await session.commitGradient() }
        if session.pixelMove != nil { await session.finishPixelMove() }
        session.cancelFilter()
        session.cancelHueSaturation()
        session.cancelLevels()
        session.finishAdjustmentEditing(commit: false)
        session.cancelColorRange()
        session.cancelPanelEdit()
        session.selectionAmountOperation = nil
        if let picker = session.colorPicker {
            // The effects panel's picker has been changing what the panel holds.
            if case .effect = picker.target { session.closeColorPicker(commit: true) } else { session.closeColorPicker(commit: false) }
        }
        if !session.holdsEffectsWork { session.finishEffectsEditing(commit: false) }
    }
    func confirmQuit() async -> Bool {
        guard !isManaging, finishTextEditing() else { return false }
        let asked = current.session.holdsCameraRawWork ? current : nil
        if let asked {
            isManaging = true; defer { isManaging = false }
            asked.controller.window = window
            guard await asked.controller.confirmQuit() else { return false }
        }
        await settlePendingEdits()
        guard canSwitch else { NSSound.beep(); return false }
        isManaging = true; defer { isManaging = false }
        for tab in quitOrder where tab !== asked {
            selectedID = tab.id; tab.controller.window = window
            guard await tab.controller.confirmQuit() else { return false }
        }
        return true
    }
    func closeWindow(_ window: NSWindow) async {
        guard await confirmQuit() else { return }
        let closed = current
        tabs.removeAll(); _ = addTab(reuseEmpty: false, after: closed)
        window.close()
    }

    private func takeTurn() async -> Bool {
        while !canSwitch || current.session.effectsEditing != nil {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(30))
        }
        isManaging = true
        return true
    }
    /// Capture the destination before asynchronous provider loading. Dock/new-tab
    /// drops create one project per image; existing-tab drops add image layers.
    func receive(_ urls: [URL], into destination: UUID? = nil, at point: CGPoint? = nil, allowDirectSave: Bool = true) async {
        let files = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        defer { for (url, scoped) in files where scoped { url.stopAccessingSecurityScopedResource() } }
        guard await takeTurn() else { return }
        defer { isManaging = false }
        var failures: [String] = []
        let raws = RawSeries(urls)
        for (index, url) in urls.enumerated() {
            // Files with a tab each take turns: one waits until Camera Raw, opened on the one before, is done with. So
            // does a layer.
            if index > 0, destination == nil || current.session.filterEdit != nil { isManaging = false; guard await takeTurn() else { return } }
            if url.pathExtension.lowercased() == "comp" { _ = await loadProject(url); continue }
            let tab: ProjectTab
            if let destination {
                guard let existing = tabs.first(where: { $0.id == destination }) else { continue }
                tab = existing
            } else { tab = addTab() }
            selectedID = tab.id
            await tab.session.importImages([url], at: point, raws: raws,
                                           allowDirectSave: allowDirectSave && (destination == nil || urls.count == 1))
            // A document begun from this image is named after it until it's saved, as an opened project is.
            if tab.session.sourceImageURL == url { tab.defaultName = url.deletingPathExtension().lastPathComponent }
            // Its sheet was cancelled, or it couldn't be read: no empty tab is left, and why is said on the one shown.
            if destination == nil, tab.session.document == nil {
                if let failure = tab.session.importError { failures.append(failure); tab.session.importError = nil }
                if tabs.count > 1 { removeTab(tab.id) }
            }
        }
        if !failures.isEmpty { current.session.importError = failures.joined(separator: "\n\n") }
    }
    /// What's dropped on the canvas, a tab or New. Layers dragged together go over together, as they're arranged: each
    /// comes as an item of its own, and taken one at a time, three dropped on New made three projects.
    func receiveProviders(_ providers: [NSItemProvider], into destination: UUID? = nil) async {
        var layers: [UUID] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(Self.layerType) {
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: Self.layerType) { data, _ in continuation.resume(returning: data) }
            }
            if let data, let value = String(data: data, encoding: .utf8), let id = UUID(uuidString: value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                layers.append(id)
            }
        }
        if !layers.isEmpty { await copyLayers(layers, into: destination) }
        // Together, so RAW files know of each other. Centered on the canvas, as File › Import places them, wherever they
        // were let go.
        let files = providers.filter { !$0.hasItemConformingToTypeIdentifier(Self.layerType) }
        if !files.isEmpty { await ImageFileDrop.importProviders(files, into: current.session, at: nil, workspace: self, destination: destination) }
    }
    static let layerType = "com.compositor.layer-row"
    /// Cmd-V with a whole layer copied: pastes it complete — a copy above it in its own project, or brought over as
    /// dragging it onto this tab does. False when there is none, and Paste goes on with pixels.
    func pasteCopiedLayer() -> Bool {
        let count = EditorSession.pasteboard.changeCount
        guard let source = tabs.first(where: { $0.session.copiedLayer?.changeCount == count }),
              let copied = source.session.copiedLayer?.ids, let layers = source.session.document?.layers else { return false }
        let ids = copied.filter { id in layers.contains { $0.id == id } }
        guard !ids.isEmpty else { return false }
        if source.id == selectedID {
            guard source.session.canEditLayers else { return false }
            source.session.duplicateLayers(ids, editName: "Paste")
            return true
        }
        let destination = selectedID
        Task { await copyLayers(ids, into: destination) }
        return true
    }
    func copyLayer(_ id: UUID, into destination: UUID?) async {
        await copyLayers([id], into: destination)
    }
    /// Copies layers (folders with all they hold) into another project, or a new one, as one undo step there. They
    /// keep their position, measured from the canvas's center: it was chosen, and a logo or background carried between
    /// versions of a design belongs where it was. On a canvas of the same size that's the very same place; on a larger
    /// one, as far from the middle, not up in its corner. Only when none of them would show on that canvas are they
    /// centered on it, together.
    func copyLayers(_ ids: [UUID], into destination: UUID?) async {
        guard let id = ids.first, canSwitch, let sourceTab = tabs.first(where: { $0.session.document?.layers.contains(where: { $0.id == id }) == true }),
              sourceTab.session.canEditLayers, let snapshot = sourceTab.session.projectSnapshot(),
              let sourceDocument = sourceTab.session.settledDocument else { return }
        if let destination, destination == sourceTab.id { return }
        let target: ProjectTab
        if let destination {
            guard let existing = tabs.first(where: { $0.id == destination }), existing.session.canStartProjectOperation else { return }
            target = existing
        } else { target = addTab(reuseEmpty: false) }
        guard target.session.document == nil || target.session.canEditLayers else { return }
        let included = ids.reduce(into: Set(ids)) { $0.formUnion(sourceTab.session.descendantIDs(of: $1)) }
        var copied = sourceDocument.layers.filter { included.contains($0.id) }.map { layer in
            var copy = layer
            copy.asset = snapshot.images[layer.id]
            copy.gifAnimation = snapshot.animations[layer.id]
            return copy
        }
        let used = target.session.document?.layers.reduce(0) { $0 + ($1.asset.map { $0.image.width * $0.image.height } ?? 0) } ?? 0
        let added = copied.reduce(0) { $0 + ($1.asset.map { $0.image.width * $0.image.height } ?? 0) }
        guard used + added <= DocumentLimits.documentPixelBudget else { target.session.importError = String(localized: "The copied layers exceed this project’s \(DocumentLimits.documentBudgetMegapixels)-megapixel limit."); return }
        guard target.session.canRetainGIFSources(in: (target.session.document?.layers ?? []) + copied) else {
            target.session.importError = String(localized: "The copied GIFs exceed this project’s animation memory limit.")
            return
        }
        isManaging = true
        sourceTab.session.isProjectBusy = true
        target.session.isProjectBusy = true
        defer {
            isManaging = false
            sourceTab.session.isProjectBusy = false
            target.session.isProjectBusy = false
        }
        do {
            for i in copied.indices where copied[i].maskSourceID.map({ !included.contains($0) }) == true {
                if copied[i].adjustment != nil { copied[i].maskSourceID = nil; continue }
                let layerID = copied[i].id
                copied[i].asset = try await Task.detached(priority: .userInitiated) { try LiveMaskBaker.bake(snapshot, target: layerID) }.value
                if copied[i].gifAnimation != nil {
                    // An omitted live-mask source is baked into the displayed frame; keep that raster result
                    // and its current mask, rather than replacing it with an unclipped frame during playback.
                    if let record = snapshot.manifest.layers.first(where: { $0.id == layerID }) {
                        copied[i].mask = snapshot.mask(for: record)
                    }
                    copied[i].gifAnimation = nil
                }
                // A movie's frame the same: played, it would be shown whole.
                copied[i].movie = nil
                copied[i].maskSourceID = nil
            }
            let mapping = Dictionary(uniqueKeysWithValues: copied.map { ($0.id, UUID()) })
            // A new project is the size of the pixels dragged in (turned as they're shown), not of the canvas they
            // came from; layers with none of their own (adjustments, blank layers) don't count.
            let drawn = copied.filter { !$0.isGroup && $0.adjustment == nil && ($0.asset != nil || $0.text != nil) }.map { layer in
                let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)].map(layer.transform.point)
                let xs = corners.map(\.x), ys = corners.map(\.y)
                return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            }
            let fitted = target.session.document == nil && !drawn.isEmpty
                ? drawn.dropFirst().reduce(drawn[0]) { $0.union($1) }.integral : nil
            let size = target.session.document?.size ?? fitted.map {
                CGSize(width: min(CGFloat(DocumentLimits.maxSide), $0.width), height: min(CGFloat(DocumentLimits.maxSide), $0.height))
            } ?? sourceDocument.size
            // A new project is fitted around the layers, so they're moved to fill it.
            let whole = drawn.dropFirst().reduce(drawn.first) { $0?.union($1) }
            // Whole pixels, so the layers aren't resampled.
            let kept = CGSize(width: ((size.width - sourceDocument.size.width) / 2).rounded(),
                              height: ((size.height - sourceDocument.size.height) / 2).rounded())
            let canvas = CGRect(origin: .zero, size: size)
            let offset: CGSize = if let fitted {
                CGSize(width: size.width / 2 - fitted.midX, height: size.height / 2 - fitted.midY)
            } else if let whole, !drawn.contains(where: { $0.offsetBy(dx: kept.width, dy: kept.height).intersects(canvas) }) {
                CGSize(width: (size.width / 2 - whole.midX).rounded(), height: (size.height / 2 - whole.midY).rounded())
            } else { kept }
            let layers = copied.map { layer -> ImageLayer in
                var transform = layer.transform
                transform.origin.x += offset.width; transform.origin.y += offset.height
                var mask = layer.mask
                mask?.placement?.origin.x += offset.width; mask?.placement?.origin.y += offset.height
                let adjustment = offset == .zero ? layer.adjustment
                    : layer.adjustment?.moved(by: CanvasMove(CGAffineTransform(translationX: offset.width, y: offset.height)), canvas: sourceDocument.size)
                return ImageLayer(id: mapping[layer.id]!, asset: layer.asset, name: layer.name, isVisible: layer.isVisible,
                    transform: transform, parentID: layer.parentID.flatMap { mapping[$0] }, isGroup: layer.isGroup,
                    opacity: layer.opacity, blendMode: layer.blendMode, mask: mask, maskSourceID: layer.maskSourceID.flatMap { mapping[$0] }, adjustment: adjustment, shape: layer.shape, effects: layer.effects, text: layer.text,
                    gifAnimation: layer.gifAnimation, movie: layer.movie)
            }
            target.session.isProjectBusy = false
            target.session.beginEdit("Copy Layers from Project")
            if target.session.document == nil { target.session.createDocument(width: Int(size.width), height: Int(size.height)) }
            target.session.document?.layers.append(contentsOf: layers)
            target.session.activeLayerID = mapping[id]
            target.session.selectedLayerIDs = Set(ids.compactMap { mapping[$0] })
            target.session.endEdit()
            selectedID = target.id
        } catch { target.session.importError = error.localizedDescription }
    }
}
