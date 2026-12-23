import Foundation
import CoreGraphics
import Observation

/// Value snapshots share immutable CGImages; no pixel copies for layer edits.
@Observable
final class DocumentHistory {
    struct Snapshot {
        let document: CanvasDocument?
        let activeLayerID: UUID?
        let revision: UUID
    }
    /// A state of the document by the name of the step that led to it, or a snapshot by its own. The document isn't in it,
    /// so a list of them keeps none alive.
    struct State: Identifiable, Equatable {
        let id = UUID()
        var name: String
        let date = Date()
    }
    private struct Entry {
        let state: State
        let before: Snapshot
        let after: Snapshot
        var name: String { state.name }
    }
    private var past: [Entry] = []
    private var future: [Entry] = []
    /// Where the steps begin: the document as it was opened, or as the last step dropped left it.
    private var start = State(name: "Open")
    /// The states kept by hand, in the order they were made.
    private(set) var snapshots: [State] = []
    @ObservationIgnored private var snapshotStates: [UUID: Snapshot] = [:]
    /// Every one made, deleted or not, so no two are given the same number.
    @ObservationIgnored private(set) var snapshotsMade = 0
    /// What the steps and snapshots keep alive, kept in step with them by `keep` and `forget`; and the snapshots alone.
    @ObservationIgnored private var held = HeldPieces()
    @ObservationIgnored private var heldBySnapshots = HeldPieces()
    private var revision = UUID()
    private var savedRevision: UUID?
    private var pending: Snapshot?
    private var pendingName = "Edit"
    private var depth = 0
    let entryLimit: Int
    let retainedByteLimit: Int
    /// The newest entries kept whatever they cost, as the byte budget alone would drop them.
    let retainedEntryFloor: Int
    /// Shared with the other open documents, in place of `retainedByteLimit`.
    @ObservationIgnored var budget: UndoBudget?
    /// `retainedBytes` as of the last change to the steps, for that budget: other documents' are only added up as they change.
    @ObservationIgnored private(set) var retained = 0
    /// The part of it snapshots hold, which dropping steps wouldn't free.
    private(set) var retainedBySnapshots = 0
    var retainedBySteps: Int { retained - retainedBySnapshots }
    /// Steps dropped to stay within the byte budget, since the document's history began.
    private(set) var trimmedForMemory = 0
    /// Steps dropped for that or for the entry limit: the oldest, and with nothing left to undo, the last of those undone.
    private(set) var droppedSteps = 0
    private(set) var droppedUndone = 0

    /// An eighth of the Mac's memory: 2 GB of 16. One Blur or Smudge stroke on a 20-megapixel RAW keeps some 230 MB, as
    /// much as every step together was once allowed, so there was never more than one to undo.
    static let defaultByteLimit = max(512 * 1024 * 1024, Int(ProcessInfo.processInfo.physicalMemory / 8))

    init(entryLimit: Int = 100, retainedByteLimit: Int = DocumentHistory.defaultByteLimit,
         retainedEntryFloor: Int = 1) {
        self.entryLimit = max(0, entryLimit)
        self.retainedByteLimit = max(0, retainedByteLimit)
        self.retainedEntryFloor = max(0, retainedEntryFloor)
        savedRevision = revision
    }

    var canUndo: Bool { depth == 0 && !past.isEmpty }
    var canRedo: Bool { depth == 0 && !future.isEmpty }
    var undoName: String { past.last?.name ?? "" }
    var redoName: String { future.last?.name ?? "" }
    var isModified: Bool { revision != savedRevision }
    var undoCount: Int { past.count }
    /// Whether an edit has begun and not ended: a slider being dragged, say, already shows in the document.
    var isEditing: Bool { depth > 0 }
    func markSaved() { savedRevision = revision }
    /// The document as it stands, for a save that captures it now and finishes later.
    var currentRevision: UUID { revision }
    /// A save of `saved` finished. Edits made while it was writing leave the document modified; undoing back to it doesn't.
    func markSaved(_ saved: UUID) { savedRevision = saved }
    /// Every document the steps hold, before and after each, oldest first and then those to redo. Read by tests.
    var keptDocuments: [CanvasDocument?] { (past + future).flatMap { [$0.before.document, $0.after.document] } }
    /// Every state that can be gone to, oldest first: where the steps begin, each step's, and those undone.
    var states: [State] { [start] + past.map(\.state) + future.reversed().map(\.state) }
    /// The one the document is in.
    var current: State { past.last?.state ?? start }
    /// How many layers have been looked at to add up what the steps hold. Read by tests.
    var layersCounted: Int { held.layersCounted }
    /// Another document, or none: `name` is what brought it here.
    func reset(startingWith name: String = "Open") {
        snapshots.removeAll()
        snapshotStates.removeAll()
        snapshotsMade = 0
        heldBySnapshots = HeldPieces()
        restart(with: name, document: nil)
    }
    /// The same document, read again as `document`. Its steps begin anew; its snapshots stay, being all there is of it from
    /// before.
    func restart(with name: String, document: CanvasDocument?) {
        clearSteps(startingWith: name)
        pending = nil
        depth = 0
        revision = UUID()
        savedRevision = revision
        trim(current: document)
    }

    func begin(_ name: String, document: CanvasDocument?, selection: UUID?) {
        if depth == 0 {
            pending = Snapshot(document: document, activeLayerID: selection, revision: revision)
            pendingName = name
        }
        depth += 1
    }

    /// The document as it was when the edit now ending began, if this is its outermost `end`.
    var endingEditBefore: CanvasDocument? { depth == 1 ? pending?.document : nil }

    /// `restored`: the revision of a state brought back whole, so that bringing back the saved one leaves nothing to save.
    func end(document: CanvasDocument?, selection: UUID?, restored: UUID? = nil) {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0, let before = pending else { return }
        pending = nil
        // Selecting, navigating, and no-op edits must preserve redo history.
        guard before.document != document else { return }
        revision = restored ?? UUID()
        // What starts a document (an image opened onto the welcome screen, a new canvas) is where its history
        // starts: undoing all the way back stops at it rather than closing it.
        guard before.document != nil else {
            clearSteps(startingWith: pendingName)
            return
        }
        let entry = Entry(state: State(name: pendingName), before: before,
                          after: Snapshot(document: document, activeLayerID: selection, revision: revision))
        future.forEach(forget)
        future.removeAll()
        droppedUndone = 0
        past.append(entry)
        keep(entry)
        trim(current: document)
    }

    func undo() -> Snapshot? {
        guard canUndo, let entry = past.popLast() else { return nil }
        future.append(entry)
        revision = entry.before.revision
        trim(current: entry.before.document)
        return entry.before
    }

    func redo() -> Snapshot? {
        guard canRedo, let entry = future.popLast() else { return nil }
        past.append(entry)
        revision = entry.after.revision
        trim(current: entry.after.document)
        return entry.after
    }

    /// Straight to the state with that `id`, past every step between in one go. Nil in it already, or if it is gone.
    func go(to id: UUID) -> Snapshot? {
        guard depth == 0, id != current.id else { return nil }
        let state: Snapshot
        if let count = id == start.id ? 0 : past.firstIndex(where: { $0.state.id == id }).map({ $0 + 1 }) {
            state = past[count].before
            future.append(contentsOf: past[count...].reversed())
            past.removeSubrange(count...)
        } else if let index = future.firstIndex(where: { $0.state.id == id }) {
            state = future[index].after
            past.append(contentsOf: future[index...].reversed())
            future.removeSubrange(index...)
        } else { return nil }
        revision = state.revision
        trim(current: state.document)
        return state
    }

    /// Keeps the document as it is under `name`, until it's deleted or the document closes.
    func takeSnapshot(named name: String, document: CanvasDocument, selection: UUID?) {
        guard depth == 0 else { return }
        let snapshot = State(name: name)
        snapshots.append(snapshot)
        snapshotStates[snapshot.id] = Snapshot(document: document, activeLayerID: selection, revision: revision)
        snapshotsMade += 1
        held.add(document)
        heldBySnapshots.add(document)
        trim(current: document)
    }
    func snapshotState(_ id: UUID) -> Snapshot? { snapshotStates[id] }
    func renameSnapshot(_ id: UUID, to name: String) {
        guard let index = snapshots.firstIndex(where: { $0.id == id }), snapshots[index].name != name else { return }
        snapshots[index].name = name
    }
    func deleteSnapshot(_ id: UUID, current: CanvasDocument?) {
        guard let state = snapshotStates.removeValue(forKey: id) else { return }
        snapshots.removeAll { $0.id == id }
        held.remove(state.document)
        heldBySnapshots.remove(state.document)
        trim(current: current)
    }
    /// Whether the snapshots, of all the documents sharing the budget, fill it by themselves: no more are made then, as
    /// they'd be kept whatever they came to.
    var snapshotsFillBudget: Bool { snapshotBytes >= max(1, budget?.byteLimit ?? retainedByteLimit) }
    /// What those snapshots come to.
    var snapshotBytes: Int { budget?.retainedBySnapshots ?? retainedBySnapshots }

    /// What a budget of `limit` leaves the steps beside snapshots, which count toward it but never go by themselves: the
    /// steps make room for them, and keep half of it whatever they come to.
    static func room(of limit: Int, besideSnapshots bytes: Int) -> Int { limit - min(bytes, limit / 2) }

    private func keep(_ entry: Entry) {
        held.add(entry.before.document)
        held.add(entry.after.document)
    }
    private func forget(_ entry: Entry) {
        held.remove(entry.before.document)
        held.remove(entry.after.document)
    }
    private func clearSteps(startingWith name: String) {
        past.removeAll()
        future.removeAll()
        start = State(name: name)
        droppedSteps = 0
        droppedUndone = 0
        trimmedForMemory = 0
        held = heldBySnapshots
        retained = 0
        retainedBySnapshots = 0
    }

    /// Bytes retained only by history, its snapshots among it, excluding what the live document holds.
    func retainedBytes(current: CanvasDocument?) -> Int { held.bytes(besides: current) }

    /// Adds up what is held now that `current` is the live document.
    private func measure(current: CanvasDocument?) {
        retained = retainedBytes(current: current)
        let snapshots = snapshots.isEmpty ? 0 : heldBySnapshots.bytes(besides: current)
        if retainedBySnapshots != snapshots { retainedBySnapshots = snapshots }
    }

    /// Drops the oldest entries: past the entry limit, or — past `retainedEntryFloor` — past the byte budget, which
    /// counts what only history holds. The newest entries stay whatever they cost, so an edit that leaves a whole
    /// 16-bit layer behind on a large canvas can still be undone instead of taking the steps before it with it. Snapshots
    /// stay too: only the person drops those.
    private func trim(current: CanvasDocument?) {
        held.releaseGrids(besides: current)
        while past.count + future.count > entryLimit { removeOldest() }
        measure(current: current)
        if let budget { return budget.settle() }
        while canDropStep, retainedBySteps > Self.room(of: retainedByteLimit, besideSnapshots: retainedBySnapshots) {
            removeOldest()
            trimmedForMemory += 1
            measure(current: current)
        }
    }

    private func removeOldest() {
        if past.isEmpty {
            forget(future.removeFirst())
            droppedUndone += 1
        } else {
            let entry = past.removeFirst()
            forget(entry)
            start = entry.state
            droppedSteps += 1
        }
    }

    var hasSteps: Bool { !past.isEmpty || !future.isEmpty }
    /// Whether a step can go for memory and leave the newest `retainedEntryFloor`.
    var canDropStep: Bool { past.count + future.count > max(0, retainedEntryFloor) }

    /// The shared budget is short: the oldest step goes.
    func dropOldestStep() {
        // The document as it stands is where the steps to undo end and those to redo begin.
        guard let state = past.last?.after ?? future.last?.before else { return }
        removeOldest()
        trimmedForMemory += 1
        measure(current: state.document)
    }
}

/// What the undo steps keep alive between them, each piece once with how many of their layers hold it. It is kept up as
/// steps come and go, so a finished edit costs a look at the layers of its own two documents and the live one: adding up
/// every layer of every step held the window 50 ms after each edit of a document with 330 layers.
private struct HeldPieces {
    private struct Held { var holders: Int; let bytes: Int }
    /// Images by their rows — a 16-bit layer's 16-bit pixels too, twice the size of its 8-bit copy — and what painted
    /// layers' rasters are made of.
    private var images: [ObjectIdentifier: Held] = [:]
    private var imageBytes = 0
    /// These are held as they are, for what each comes to can change: a raster's whole grid is laid out once something
    /// reads it, and of the grids of moves made one from another only the one read last is whole.
    private var rasters: [ObjectIdentifier: (holders: Int, raster: RasterSnapshot)] = [:]
    private var fields: [ObjectIdentifier: (holders: Int, field: LiquifyField)] = [:]
    private var sources: [ObjectIdentifier: (holders: Int, source: GIFSource)] = [:]
    private(set) var layersCounted = 0

    mutating func add(_ document: CanvasDocument?) { count(document, 1) }
    mutating func remove(_ document: CanvasDocument?) { count(document, -1) }

    private mutating func count(_ document: CanvasDocument?, _ change: Int) {
        // By index: copying each layer out would cost more than the counting.
        guard let layers = document?.layers else { return }
        layersCounted += layers.count
        for index in layers.indices {
            if let asset = layers[index].asset { count(asset, change) }
            if let mask = layers[index].mask { count(mask.asset, change) }
            Self.eachField(of: layers[index]) { count($0, change) }
            guard let gif = layers[index].gifAnimation else { continue }
            for frame in gif.framePixels.values { count(frame, change) }
            count(gif.source, change)
        }
    }

    private mutating func count(_ image: CGImage, bytes: Int, _ change: Int) {
        let id = ObjectIdentifier(image)
        var entry = images[id] ?? Held(holders: 0, bytes: bytes)
        if entry.holders == 0 { imageBytes += entry.bytes }
        entry.holders += change
        if entry.holders == 0 { imageBytes -= entry.bytes }
        images[id] = entry.holders == 0 ? nil : entry
    }

    /// A painted asset's `image` is a view over its raster: grid-sized, but holding nothing of its own until something
    /// reads it, so charging its rows would bill a stroke for the whole layer.
    private mutating func count(_ asset: ImportedImage, _ change: Int) {
        count(asset.thumbnail, bytes: Self.bytes(of: asset.thumbnail), change)
        if let deep = asset.deep { count(deep, bytes: Self.bytes(of: deep), change) }
        if let raster = asset.raster { count(raster, change) } else { count(asset.image, bytes: Self.bytes(of: asset.image), change) }
    }

    private mutating func count(_ raster: RasterSnapshot, _ change: Int) {
        let id = ObjectIdentifier(raster), old = rasters[id]?.holders ?? 0
        rasters[id] = old + change == 0 ? nil : (old + change, raster)
        // What it's made of, once for the raster however many steps hold it.
        if old == 0 || old + change == 0 { raster.eachPiece { count($0, bytes: $1, change) } }
    }

    private mutating func count(_ field: LiquifyField, _ change: Int) {
        let id = ObjectIdentifier(field), holders = (fields[id]?.holders ?? 0) + change
        fields[id] = holders == 0 ? nil : (holders, field)
    }

    private mutating func count(_ source: GIFSource, _ change: Int) {
        let id = ObjectIdentifier(source), old = sources[id]?.holders ?? 0
        sources[id] = old + change == 0 ? nil : (old + change, source)
        if old == 0 || old + change == 0 {
            for frame in source.frames { count(frame.thumbnail, bytes: Self.bytes(of: frame.thumbnail), change) }
        }
    }

    private static func bytes(of image: CGImage) -> Int { image.bytesPerRow * image.height }

    /// A liquify layer's grids of moves: the brush's, and what is drawn from it and the face and body warps.
    private static func eachField(of layer: ImageLayer, _ body: (LiquifyField) -> Void) {
        guard let settings = layer.adjustment?.liquifySettings else { return }
        if let brush = settings.brush { body(brush) }
        if let drawn = settings.drawn { body(drawn) }
    }

    /// Lets go of the grids of painted layers only steps hold. Clone Stamp, Blur, Smudge and Liquify read the layer they
    /// start from whole, and each stroke left that behind for good: 92 MB of a 24-megapixel photo, under 1 for its tiles.
    func releaseGrids(besides live: CanvasDocument?) {
        var shown = Set<ObjectIdentifier>()
        for layer in live?.layers ?? [] {
            if let raster = layer.asset?.raster { shown.insert(ObjectIdentifier(raster)) }
            if let raster = layer.mask?.asset.raster { shown.insert(ObjectIdentifier(raster)) }
            for frame in layer.gifAnimation?.framePixels.values ?? [:].values {
                if let raster = frame.raster { shown.insert(ObjectIdentifier(raster)) }
            }
        }
        for (id, entry) in rasters where !shown.contains(id) { entry.raster.releaseGrid() }
    }

    /// What all of it comes to, but for what `live` holds as well.
    func bytes(besides live: CanvasDocument?) -> Int {
        var bytes = imageBytes
        var seen = Set<ObjectIdentifier>()
        func leaveOut(_ image: CGImage) {
            let id = ObjectIdentifier(image)
            if let entry = images[id], seen.insert(id).inserted { bytes -= entry.bytes }
        }
        func leaveOut(_ asset: ImportedImage) {
            leaveOut(asset.thumbnail)
            if let deep = asset.deep { leaveOut(deep) }
            guard let raster = asset.raster else { return leaveOut(asset.image) }
            if seen.insert(ObjectIdentifier(raster)).inserted { raster.eachPiece { image, _ in leaveOut(image) } }
        }
        let layers = live?.layers ?? []
        for index in layers.indices {
            if let asset = layers[index].asset { leaveOut(asset) }
            if let mask = layers[index].mask { leaveOut(mask.asset) }
            Self.eachField(of: layers[index]) { seen.insert(ObjectIdentifier($0)) }
            guard let gif = layers[index].gifAnimation else { continue }
            for frame in gif.framePixels.values { leaveOut(frame) }
            if seen.insert(ObjectIdentifier(gif.source)).inserted { for frame in gif.source.frames { leaveOut(frame.thumbnail) } }
        }
        for (id, entry) in rasters where !seen.contains(id) { bytes += entry.raster.materializedBytes }
        for (id, entry) in fields where !seen.contains(id) { bytes += entry.field.bytes }
        for (id, entry) in sources where !seen.contains(id) { bytes += entry.source.data.count }
        return bytes
    }
}
