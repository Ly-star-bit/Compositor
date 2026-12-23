import AppKit
import Observation
import SwiftUI
import Testing
@testable import Compositor

/// The History panel: its list, going straight to a step, snapshots and the memory they take, and what keeps it from acting.
@MainActor @Suite(.serialized)
struct HistoryPanelTests {
    typealias Made = CameraRawLayerRenderingTests

    private static func image(_ side: Int) throws -> CGImage { try #require(BrushRaster.context(width: side, height: side, mask: false).makeImage()) }
    private static func photo(_ side: Int) throws -> ImportedImage {
        ImportedImage(image: try image(side), thumbnail: try image(1), name: "Photo")
    }
    /// What an edit that replaces such a photo leaves behind.
    private static func bytes(_ side: Int) -> Int { side * side * 4 + 4 }

    private static func session(_ width: Int = 200, _ height: Int = 150) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        session.insert(Made.imported(try Made.picture(width, height), "Photo"))
        return session
    }
    private func names(_ session: EditorSession) -> [String] { session.history.states.map(\.name) }
    private func position(_ session: EditorSession) -> Int? { session.history.states.firstIndex(of: session.history.current) }

    // MARK: Steps

    /// Every state from every other gives what so many undos or redos give, whatever the edits were.
    @Test func anyStepIsReachedFromAnyOther() async throws {
        let session = try Self.session()
        session.addBlankLayer()
        session.selectTool(.brush)
        session.brushSettings.diameter = 20
        session.beginBrush(at: CGPoint(x: 40, y: 40))
        session.continueBrush(at: CGPoint(x: 90, y: 60))
        await session.finishBrush()
        session.applySelection(CGPath(rect: CGRect(x: 5, y: 5, width: 60, height: 40), transform: nil), mode: .replace, name: "Lasso")
        session.selectLayer(session.document?.layers.first?.id)
        session.setLayerOpacity(0.5)
        session.rotateCanvas(clockwise: true)
        #expect(names(session) == ["New Canvas", "Import", "New Blank Layer", "Brush Stroke", "Lasso", "Layer Opacity", "Rotate Canvas 90° Clockwise"])
        let ids = session.history.states.map(\.id)
        var documents = [session.document], active = [session.activeLayerID], revisions = [session.history.currentRevision]
        while session.canUndo {
            session.undo()
            documents.insert(session.document, at: 0); active.insert(session.activeLayerID, at: 0)
            revisions.insert(session.history.currentRevision, at: 0)
        }
        #expect(documents.count == ids.count && position(session) == 0)
        // Redo leaves the layer the step ended on active, Undo the one the next step began on.
        var redone = [session.activeLayerID]
        while session.canRedo { session.redo(); redone.append(session.activeLayerID) }
        #expect(redone != active, "the two do differ here")
        for from in ids.indices {
            for to in ids.indices {
                session.goToStep(ids[from])
                session.goToStep(ids[to])
                #expect(session.document == documents[to], "\(from) to \(to)")
                if from != to { #expect(session.activeLayerID == (from < to ? redone : active)[to], "\(from) to \(to)") }
                #expect(session.history.currentRevision == revisions[to] && position(session) == to && session.history.undoCount == to)
                // The list itself stays as it was: undone steps are still in it.
                #expect(session.history.states.map(\.id) == ids)
            }
        }
        // Undo and Redo go on from there.
        session.goToStep(ids[3])
        session.redo()
        #expect(session.document == documents[4])
        session.undo()
        session.undo()
        #expect(session.document == documents[2])
        // A new step after going back takes the place of those undone, as after Undo.
        session.goToStep(ids[1])
        session.addBlankLayer()
        #expect(session.history.states.map(\.id).prefix(2) == ids.prefix(2) && names(session).count == 3 && !session.canRedo)
        // One that is no more changes nothing.
        let now = session.document
        session.goToStep(ids[5])
        #expect(session.document == now && session.history.undoCount == 2)
    }

    /// The document changes once however many steps lie between.
    @Test func goingFarIsOneChange() throws {
        let session = try Self.session()
        for _ in 0..<40 { session.addBlankLayer() }
        final class Count { var changes = 0 }
        let count = Count()
        func watch() {
            withObservationTracking { _ = session.document } onChange: {
                // Told of one change for each time it's asked, so it asks again.
                MainActor.assumeIsolated { count.changes += 1; watch() }
            }
        }
        watch()
        let revision = session.brushRevision
        session.goToStep(session.history.states[3].id)
        #expect(count.changes == 1 && session.document?.layers.count == 3 && session.brushRevision == revision)
        #expect(session.history.undoCount == 3)
        for _ in 0..<5 { session.redo() }
        #expect(count.changes == 6)
    }

    @Test func theFirstRowIsWhatStartedTheDocument() async throws {
        let session = EditorSession()
        session.insert(Made.imported(try Made.picture(60, 40), "Photo"))
        #expect(names(session) == ["Import"] && position(session) == 0)
        // A new project in its place is another document: nothing of this one's is left in the list.
        session.makeSnapshot()
        #expect(session.history.snapshots.count == 1)
        session.createNewProject(width: 50, height: 40)
        #expect(names(session) == ["New Canvas"] && session.history.snapshots.isEmpty && session.history.retained == 0)
        session.addBlankLayer()
        let snapshot = try #require(session.projectSnapshot())
        session.installProject(snapshot, from: nil)
        #expect(names(session) == ["Open"])
    }

    /// Steps dropped at the limit, or for memory, are counted rather than listed, and the list begins where they ended.
    @Test func droppedStepsAreCountedAndNotListed() throws {
        let session = EditorSession()
        session.createDocument(width: 100, height: 80)
        for _ in 0..<130 { session.addBlankLayer() }
        #expect(session.history.droppedSteps == 30 && session.history.trimmedForMemory == 0)
        #expect(names(session).count == 101 && position(session) == 100 && names(session)[0] == "New Blank Layer")
        // The first row is the oldest there is: thirty layers.
        session.goToStep(session.history.states[0].id)
        #expect(session.document?.layers.count == 30 && !session.canUndo)

        let history = DocumentHistory(retainedByteLimit: 3 * Self.bytes(64))
        var document = CanvasDocument(width: 64, height: 64, layers: [ImageLayer(asset: try Self.photo(64), origin: .zero)])
        for index in 0..<8 {
            history.begin("Edit \(index)", document: document, selection: nil)
            document.layers[0].asset = try Self.photo(64)
            history.end(document: document, selection: nil)
        }
        #expect(history.droppedSteps == 5 && history.trimmedForMemory == 5 && history.states.map(\.name) == ["Edit 4", "Edit 5", "Edit 6", "Edit 7"])
        // At the first of them, less is shared with what is open: what goes now is the end of the list.
        let small = DocumentHistory(retainedByteLimit: Self.bytes(128))
        document = CanvasDocument(width: 64, height: 64, layers: [ImageLayer(asset: try Self.photo(16), origin: .zero)])
        for side in [32, 64, 128] {
            small.begin("Side \(side)", document: document, selection: nil)
            document.layers[0].asset = try Self.photo(side)
            small.end(document: document, selection: nil)
        }
        #expect(small.droppedSteps == 0 && small.states.map(\.name) == ["Open", "Side 32", "Side 64", "Side 128"])
        let first = small.go(to: small.states[0].id)
        #expect(first?.document?.layers[0].asset?.image.width == 16)
        #expect(small.states.map(\.name) == ["Open", "Side 32", "Side 64"] && small.droppedUndone == 1 && small.droppedSteps == 0)
        // Its note goes with the rest of what was undone.
        small.begin("Rename", document: first?.document, selection: nil)
        var renamed = first?.document
        renamed?.layers[0].name = "Other"
        small.end(document: renamed, selection: nil)
        #expect(small.states.map(\.name) == ["Open", "Rename"] && small.droppedUndone == 0)
    }

    // MARK: Snapshots

    @Test func aSnapshotComesBackAsOneStep() async throws {
        let session = try Self.session()
        session.history.markSaved()
        session.makeSnapshot()
        #expect(session.history.snapshots.map(\.name) == [DefaultName.snapshot(1)] && !session.isModified, "it is no edit")
        let first = try #require(session.history.snapshots.first), kept = session.document, active = session.activeLayerID
        // Enough steps for the one it was made at to be long gone.
        session.setLayerOpacity(0.4)
        session.rotateCanvas(clockwise: true)
        for _ in 0..<110 { session.addBlankLayer() }
        #expect(session.history.droppedSteps == 13 && session.isModified)
        session.makeSnapshot()
        let before = session.document, beforeActive = session.activeLayerID
        session.restoreSnapshot(first.id)
        #expect(session.document == kept && session.activeLayerID == active)
        #expect(session.history.undoName == "Restore Snapshot" && session.history.undoCount == 100 && names(session).last == "Restore Snapshot")
        #expect(!session.isModified, "it is what was saved")
        session.undo()
        #expect(session.document == before && session.activeLayerID == beforeActive && session.isModified)
        session.redo()
        #expect(session.document == kept)
        // Already there: no step, and what was undone could still be redone.
        session.restoreSnapshot(first.id)
        #expect(session.history.undoCount == 100)
        // Renamed, but never to nothing; deleted, the next is still given a number of its own.
        session.renameSnapshot(first.id, to: "  Before the crop ")
        session.renameSnapshot(first.id, to: "   ")
        #expect(session.history.snapshots.map(\.name) == ["Before the crop", DefaultName.snapshot(2)])
        session.deleteSnapshot(session.history.snapshots[1].id)
        session.makeSnapshot()
        #expect(session.history.snapshots.map(\.name) == ["Before the crop", DefaultName.snapshot(3)])
        session.restoreSnapshot(UUID())
        session.clearProject()
        #expect(session.history.snapshots.isEmpty && session.history.retained == 0)
        session.makeSnapshot()
        #expect(session.history.snapshots.isEmpty, "there is nothing to keep")
    }

    /// Bit depth and a Camera Raw layer's mask come back as they were kept, not brought in line with the state they take the
    /// place of.
    @Test func whatItsLayersHoldComesBackAsItWas() async throws {
        let session = EditorSession()
        session.createDocument(width: 200, height: 150)
        session.insert(Made.imported(try Made.picture(200, 150), "Photo"))
        let photo = try #require(session.activeLayerID)
        session.makeSnapshot()
        let shallow = session.document
        session.document?.layers[0].asset = try DeepLayer.asset(try DeepLayer.image(try Made.picture(200, 150)), name: "Photo")
        session.beginEdit("Deeper")
        session.document?.layers[0].name = "Deep"
        session.endEdit()
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let raw = try #require(session.document?.layers.lastIndex { $0.adjustment?.kind == .cameraRaw })
        var settings = CameraRawSettings()
        settings.exposure = 0.6
        session.beginEdit("Grade")
        session.document?.layers[raw].adjustment?.cameraRaw = settings
        session.document?.layers[raw].mask = try Made.mask(200, 150)
        session.endEdit()
        session.makeSnapshot()
        let deep = session.document
        #expect(deep?.layers.first { $0.id == photo }?.asset?.deep != nil)
        let ids = session.history.snapshots.map(\.id)
        for (id, state) in [(ids[0], shallow), (ids[1], deep), (ids[0], shallow)] {
            session.restoreSnapshot(id)
            #expect(session.document == state)
            for (layer, kept) in zip(session.document?.layers ?? [], state?.layers ?? []) {
                #expect(layer.asset?.image === kept.asset?.image && layer.asset?.deep === kept.asset?.deep && layer.mask?.asset.image === kept.mask?.asset.image)
            }
        }
    }

    /// A liquify layer's moves, brushed over again since, come back as the grid that was kept, by a snapshot and by a jump.
    @Test func aLiquifyLayersMovesComeBack() throws {
        guard MetalWarp.pipelines != nil else { return }
        let session = try Self.session()
        session.addAdjustment(.liquify, opensEditor: false)
        session.selectTool(.blur)
        session.blurMode = .liquify
        session.brushSettings.diameter = 60
        func push(_ y: CGFloat) -> LiquifyField? {
            session.beginBrush(at: CGPoint(x: 60, y: y))
            session.continueBrush(at: CGPoint(x: 90, y: y + 8))
            session.finishBrushImmediately()
            return moves
        }
        var moves: LiquifyField? { session.activeLayer?.adjustment?.liquifySettings?.brush }
        let first = try #require(push(50)), kept = session.document, step = session.history.current.id
        session.makeSnapshot()
        let second = try #require(push(80))
        #expect(second !== first)
        session.restoreSnapshot(session.history.snapshots[0].id)
        #expect(moves === first && session.document == kept)
        // The next stroke goes on from what came back, and leaves it as it was.
        #expect(push(100) !== first)
        recount(session)
        session.goToStep(step)
        #expect(moves === first && session.document == kept)
        recount(session)
    }

    /// Painted layers share their tiles with the strokes before them: what a snapshot kept stays as it was painted, and is
    /// counted once however many steps hold it.
    @Test func aPaintedLayerComesBack() async throws {
        let session = try Self.session()
        session.selectTool(.brush)
        session.brushSettings.diameter = 20
        func paint(_ y: CGFloat) async {
            session.beginBrush(at: CGPoint(x: 30, y: y))
            session.continueBrush(at: CGPoint(x: 150, y: y + 5))
            await session.finishBrush()
        }
        func picture() throws -> Data { try Made.bytes(try SnapshotCompositor.composite(try #require(session.projectSnapshot()))) }
        await paint(30)
        let kept = session.document, look = try picture(), raster = try #require(session.activeLayer?.asset?.raster)
        session.makeSnapshot()
        recount(session)
        await paint(90)
        let after = session.document
        #expect(try picture() != look)
        recount(session)
        session.restoreSnapshot(session.history.snapshots[0].id)
        #expect(session.document == kept && session.activeLayer?.asset?.raster === raster && session.history.retainedBySnapshots == 0)
        recount(session)
        await paint(60)
        recount(session)
        session.undo()
        #expect(session.document == kept)
        #expect(try picture() == look)
        session.undo()
        #expect(session.document == after)
        recount(session)
        session.deleteSnapshot(session.history.snapshots[0].id)
        #expect(session.history.retainedBySnapshots == 0)
        recount(session)
    }

    /// What the history says it keeps is what looking through every layer of every step and snapshot gives.
    private func recount(_ session: EditorSession) {
        let history = session.history, snapshots = history.snapshots.map { history.snapshotState($0.id)?.document }
        #expect(history.retained == UndoAccountingTests.Plain.retained(by: history.keptDocuments + snapshots, current: session.document))
        #expect(history.retainedBySnapshots == UndoAccountingTests.Plain.retained(by: snapshots, current: session.document))
    }

    /// Another program wrote the file: the steps start over, the snapshots are what is left of the picture before.
    @Test func aReloadFromOutsideKeepsSnapshots() throws {
        let session = try Self.session()
        let saved = try #require(session.projectSnapshot())
        session.installProject(saved, from: URL(fileURLWithPath: "/nowhere/Photo.comp"))
        session.setLayerOpacity(0.3)
        session.makeSnapshot()
        let mine = session.document
        session.reloadProject(saved)
        #expect(names(session) == ["Reload from Disk"] && session.history.snapshots.count == 1 && !session.isModified)
        // Its picture is no longer the one open, and is counted from now on.
        #expect(session.history.retainedBySnapshots == session.history.retainedBytes(current: session.document) && session.history.retainedBySteps == 0)
        session.restoreSnapshot(session.history.snapshots[0].id)
        #expect(session.document == mine && session.isModified && session.history.undoCount == 1)
        session.undo()
        #expect(session.document?.layers.first?.opacity == 1 && !session.isModified)
        // Another project, opened in the same place, takes them away.
        session.installProject(saved, from: URL(fileURLWithPath: "/nowhere/Other.comp"))
        #expect(session.history.snapshots.isEmpty && session.history.retained == 0)
    }

    // MARK: Memory

    /// A document whose every edit replaces a picture of `side` squared.
    @MainActor private final class Open {
        let history: DocumentHistory
        var document: CanvasDocument
        let side: Int
        init(_ budget: UndoBudget?, side: Int, limit: Int = .max) throws {
            history = DocumentHistory(retainedByteLimit: limit)
            self.side = side
            document = CanvasDocument(width: 256, height: 256, layers: [ImageLayer(asset: try HistoryPanelTests.photo(side), origin: .zero)])
            budget?.share(with: history)
        }
        func edit(_ times: Int = 1) throws {
            for _ in 0..<times {
                history.begin("Filter", document: document, selection: nil)
                document.layers[0].asset = try HistoryPanelTests.photo(side)
                history.end(document: document, selection: nil)
            }
        }
        func snapshot() { history.takeSnapshot(named: "Snapshot", document: document, selection: nil) }
        /// The parts there are add up to the whole, and to what the budget has cached.
        func check() {
            #expect(history.retained == history.retainedBytes(current: document) && history.retainedBySnapshots >= 0 && history.retainedBySteps >= 0)
        }
    }

    @Test func snapshotsAreCountedAndStepsMakeRoomForThem() throws {
        let each = Self.bytes(64)
        for shared in [true, false] {
            let budget = shared ? UndoBudget(byteLimit: 10 * each) : nil
            let open = try Open(budget, side: 64, limit: shared ? .max : 10 * each)
            budget?.inUse = { open.history }
            open.snapshot()
            #expect(open.history.retained == 0, "it holds what is open")
            try open.edit()
            // The step holds it as well: once, and no step dropped would free it.
            #expect(open.history.retained == each && open.history.retainedBySnapshots == each)
            try open.edit(2)
            open.snapshot()
            try open.edit(30)
            open.check()
            #expect(open.history.snapshots.count == 2 && open.history.retainedBySnapshots == 2 * each)
            #expect(open.history.undoCount == 8 && open.history.retained == 10 * each, "\(open.history.undoCount) steps")
            // Past half of the budget the steps give up no more.
            for _ in 0..<7 { open.snapshot(); try open.edit() }
            open.check()
            #expect(open.history.snapshots.count == 9 && open.history.retainedBySnapshots == 9 * each && open.history.retainedBySteps == 5 * each)
            #expect(!open.history.snapshotsFillBudget)
            open.snapshot()
            try open.edit()
            #expect(open.history.snapshotsFillBudget)
            // Deleted, they are gone from memory: the pixels nothing else holds.
            weak var gone: CGImage?
            gone = open.history.snapshotState(open.history.snapshots[0].id)?.document?.layers[0].asset?.image
            #expect(gone != nil)
            autoreleasepool { open.history.deleteSnapshot(open.history.snapshots[0].id, current: open.document) }
            #expect(gone == nil && open.history.retainedBySnapshots == 9 * each && !open.history.snapshotsFillBudget)
            for snapshot in open.history.snapshots { open.history.deleteSnapshot(snapshot.id, current: open.document) }
            open.check()
            #expect(open.history.retainedBySnapshots == 0)
            try open.edit(30)
            #expect(open.history.undoCount == 10 && open.history.retained == 10 * each)
        }
    }

    /// Snapshots heavier than the whole budget cost the open documents no more than half their steps, and none that would
    /// free nothing; memory running short doesn't take one either.
    @Test func snapshotsInOneDocumentLeaveTheOthersTheirSteps() throws {
        let each = Self.bytes(64), budget = UndoBudget(byteLimit: 12 * each)
        let heavy = try Open(budget, side: 64), other = try Open(budget, side: 64)
        var shown = other
        budget.inUse = { shown.history }
        try other.edit(4)
        shown = heavy
        for _ in 0..<20 { heavy.snapshot(); try heavy.edit() }
        [heavy, other].forEach { $0.check() }
        #expect(heavy.history.snapshots.count == 20 && heavy.history.retainedBySnapshots == 20 * each)
        // What the snapshots hold the steps keep for nothing: none of them went.
        #expect(heavy.history.undoCount == 20 && other.history.undoCount == 4 && other.history.trimmedForMemory == 0)
        try heavy.edit(20)
        #expect(other.history.undoCount >= 3 && heavy.history.retainedBySteps + other.history.retainedBySteps <= 6 * each)
        budget.memoryIsShort(critical: false)
        #expect(heavy.history.retainedBySteps + other.history.retainedBySteps <= 3 * each)
        budget.memoryIsShort(critical: true)
        #expect(heavy.history.snapshots.count == 20 && heavy.history.retainedBySnapshots == 20 * each && heavy.history.undoCount >= 1)
        [heavy, other].forEach { $0.check() }
        // The last step of a document not on screen gone, what its snapshot shares with the open picture is still not counted.
        let tight = UndoBudget(byteLimit: 4), hidden = try Open(tight, side: 64), used = try Open(tight, side: 64)
        tight.inUse = { used.history }
        try hidden.edit(2)
        hidden.snapshot()
        try used.edit(2)
        tight.memoryIsShort(critical: true)
        #expect(!hidden.history.hasSteps && hidden.history.retained == 0 && hidden.history.snapshots.count == 1 && hidden.history.droppedSteps == 2)
        // A closed document's go with it.
        let left = UndoBudget(byteLimit: 10 * each)
        try autoreleasepool {
            let closing = try Open(left, side: 64)
            closing.snapshot()
            try closing.edit()
            #expect(left.retainedBySnapshots == each)
        }
        #expect(left.retainedBySnapshots == 0 && left.retainedBytes == 0)
    }

    /// With the budget filled by snapshots, one more is refused, and the status bar says so.
    @Test func noMoreAreMadeThanTheBudgetHolds() throws {
        let session = try Self.session(64, 64), budget = UndoBudget(byteLimit: 3 * 64 * 64 * 4)
        budget.share(with: session.history)
        budget.inUse = { session.history }
        for index in 0..<6 {
            session.makeSnapshot()
            session.beginEdit("Edit")
            session.document?.layers[0].asset = Made.imported(try Made.picture(64, 64), "Photo \(index)")
            session.endEdit()
        }
        #expect(session.history.snapshots.count < 6 && session.history.snapshotsFillBudget)
        #expect(session.notice?.text.contains(ByteCountFormatter.string(fromByteCount: Int64(session.history.snapshotBytes), countStyle: .memory)) == true)
    }

    // MARK: What stands in the way

    @Test(arguments: ["stroke", "healing", "transform", "selection transform", "gradient", "pixels", "Curves", "Levels", "Hue/Saturation", "filter",
                      "liquify", "Camera Raw", "Color Range", "expand", "text", "busy", "importing", "renaming", "edit"])
    func nothingMovesWhile(_ what: String) async throws {
        let session = try Self.session()
        session.addBlankLayer()
        session.addAdjustment(.exposure, opensEditor: false)
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let raw = try #require(session.activeLayerID)
        session.selectLayer(session.document?.layers.first?.id)
        session.makeSnapshot()
        session.setLayerOpacity(0.5)
        let snapshot = try #require(session.history.snapshots.first).id, target = session.history.states[1].id
        session.notice = nil
        var release: () async -> Void = {}
        var title: String?
        switch what {
        case "stroke":
            session.selectTool(.brush)
            session.beginBrush(at: CGPoint(x: 40, y: 40))
            #expect(session.brushStroke != nil)
            release = { session.cancelBrush() }
        case "liquify":
            guard MetalWarp.pipelines != nil else { return }
            session.addAdjustment(.liquify, opensEditor: false)
            session.selectTool(.blur)
            session.blurMode = .liquify
            session.beginBrush(at: CGPoint(x: 60, y: 60))
            #expect(session.warpStroke != nil)
            release = { session.cancelBrush() }
        case "healing":
            session.selectTool(.spotHealing)
            session.spotHealingSamplesAllLayers = false
            session.brushSettings.diameter = 20
            session.beginBrush(at: CGPoint(x: 100, y: 80))
            session.continueBrush(at: CGPoint(x: 104, y: 80))
            #expect(session.finishBrushImmediately() && session.healing != nil)
            release = { await session.healingLanded(); #expect(session.history.undoName == "Spot Healing") }
        case "transform":
            session.beginTransform()
            #expect(session.transformPhase.isActive)
            release = { session.cancelTransform() }
        case "selection transform":
            session.applySelection(CGPath(rect: CGRect(x: 20, y: 20, width: 60, height: 40), transform: nil), mode: .replace, name: "Select")
            await session.beginSelectionTransform()
            #expect(session.transformEdit?.floating != nil)
            release = { session.cancelTransform(); session.undo() }
        case "gradient":
            session.selectTool(.gradient)
            session.beginGradient(at: CGPoint(x: 10, y: 10))
            #expect(session.gradientEdit != nil)
            release = { session.cancelGradient() }
        case "pixels":
            session.applySelection(CGPath(rect: CGRect(x: 20, y: 20, width: 60, height: 40), transform: nil), mode: .replace, name: "Select")
            #expect(session.beginPixelMove())
            release = { session.cancelPixelMove(); session.undo() }
        case "Curves": session.beginFilter(.curves); title = "Curves"; release = { session.cancelFilter() }
        case "filter": session.beginFilter(.gaussianBlur); title = "Gaussian Blur"; release = { session.cancelFilter() }
        case "Levels": session.beginLevels(); title = "Levels"; release = { session.cancelLevels() }
        case "Hue/Saturation": session.beginHueSaturation(); title = "Hue/Saturation"; release = { session.cancelHueSaturation() }
        case "Camera Raw":
            session.selectLayer(raw)
            session.adjustmentEditingID = raw
            await session.beginAdjustmentEditing(raw)
            release = { session.finishAdjustmentEditing(commit: false) }
        case "Color Range": await session.beginColorRange(); title = "Color Range"; release = { session.cancelColorRange() }
        case "expand":
            session.applySelection(CGPath(rect: CGRect(x: 20, y: 20, width: 60, height: 40), transform: nil), mode: .replace, name: "Select")
            session.promptSelectionAmount(.expand)
            release = { session.selectionAmountOperation = nil; session.undo() }
        case "text": session.beginText(at: CGPoint(x: 10, y: 30)); release = { session.cancelText() }
        case "busy": session.isProjectBusy = true; release = { session.isProjectBusy = false }
        case "importing": session.isImporting = true; release = { session.isImporting = false }
        case "renaming": session.renamingLayerID = raw; release = { session.renamingLayerID = nil }
        default: session.beginEdit("Drag"); release = { session.endEdit() }
        }
        let count = session.history.states.count, revision = session.history.currentRevision
        for act in [{ session.goToStep(target) }, { session.restoreSnapshot(snapshot) }, { session.makeSnapshot() }] {
            session.notice = nil
            act()
            #expect(session.history.states.count == count && session.history.currentRevision == revision && session.history.snapshots.count == 1, "\(what)")
            #expect(session.notice != nil, "\(what)")
            if let title { #expect(session.notice?.text.contains(title.localized) == true) }
        }
        await release()
        session.notice = nil
        session.goToStep(target)
        #expect(position(session) == 1 && session.notice == nil, "\(what) over, it goes")
        session.restoreSnapshot(snapshot)
        #expect(session.history.undoName == "Restore Snapshot" && session.notice == nil)
    }

    /// An open effects panel doesn't stop Undo, and doesn't stop this: what it is trying out is in no step and no snapshot.
    @Test func whatTheEffectsPanelTriesOutIsKeptOutOfASnapshot() throws {
        let session = try Self.session()
        let plain = session.document
        session.addEffect(.stroke)
        #expect(session.holdsEffectsWork && session.document != plain)
        session.makeSnapshot()
        #expect(session.history.snapshotState(session.history.snapshots[0].id)?.document == plain)
        session.finishEffectsEditing(commit: true)
        #expect(session.document != plain)
        session.restoreSnapshot(session.history.snapshots[0].id)
        #expect(session.document == plain && session.history.undoCount == 3)
    }

    /// With something being tried out, a jump and a snapshot do what Undo does: it goes on showing, over the state gone to,
    /// and is in no step.
    @Test(arguments: ["undo", "step", "snapshot"]) func theEffectsPanelGoesOnTryingThrough(_ way: String) throws {
        for commits in [false, true] {
            let session = try Self.session()
            session.makeSnapshot()
            session.setLayerOpacity(0.5)
            session.addEffect(.stroke)
            #expect(session.holdsEffectsWork)
            func check(_ opacity: Double) {
                let layer = session.document?.layers[0], settled = session.settledDocument?.layers[0]
                #expect(session.holdsEffectsWork && layer?.effects?.stroke != nil && layer?.opacity == opacity, "\(way)")
                #expect(settled?.effects == nil && settled?.opacity == opacity, "\(way)")
                #expect(session.history.keptDocuments.allSatisfy { $0?.layers.allSatisfy { $0.effects == nil } != false }, "\(way)")
            }
            switch way {
            case "undo": session.undo()
            case "step": session.goToStep(session.history.states[1].id)
            default: session.restoreSnapshot(session.history.snapshots[0].id)
            }
            check(1)
            if way == "snapshot" {
                #expect(names(session) == ["New Canvas", "Import", "Layer Opacity", "Restore Snapshot"])
                session.undo()
                check(0.5)
                session.redo()
                check(1)
            }
            let steps = session.history.undoCount
            session.finishEffectsEditing(commit: commits)
            #expect(!session.holdsEffectsWork && session.document?.layers[0].opacity == 1, "\(way)")
            #expect((session.document?.layers[0].effects?.stroke != nil) == commits && session.history.undoCount == steps + (commits ? 1 : 0), "\(way)")
        }
    }

    // MARK: The panel

    /// What the panel reads for its list, all of it.
    private func read(_ session: EditorSession) {
        let history = session.history
        _ = (session.hasDocument, history.states, history.current, history.snapshots, history.retainedBySnapshots, history.droppedSteps, history.droppedUndone)
    }

    /// Nothing it reads changes while a stroke is painted, a slider dragged or the canvas moved: only with the step they make.
    @Test func theListRestsWhilePainting() async throws {
        let session = try Self.session()
        for _ in 0..<100 { session.addBlankLayer() }
        session.makeSnapshot()
        session.selectLayer(session.document?.layers.first?.id)
        final class Count { var changes = 0 }
        let count = Count()
        func watch() {
            withObservationTracking { read(session) } onChange: { MainActor.assumeIsolated { count.changes += 1 } }
        }
        watch()
        session.selectTool(.brush)
        session.brushSettings.diameter = 30
        session.beginBrush(at: CGPoint(x: 20, y: 20))
        for step in 1...40 { session.continueBrush(at: CGPoint(x: 20 + step * 3, y: 20 + step * 2)) }
        session.zoom(to: 2)
        session.fit()
        #expect(count.changes == 0)
        await session.finishBrush()
        #expect(count.changes == 1 && session.history.undoName == "Brush Stroke")
        watch()
        session.beginOpacityEdit()
        for step in 1...20 { session.setLayerOpacity(Double(step) / 25) }
        #expect(count.changes == 1)
        session.finishOpacityEdit()
        #expect(count.changes == 2)
    }

    /// The view on, a step dropped or a snapshot deleted lets go of its pixels, and a closed tab of all it had.
    @Test func thePanelKeepsNothingAlive() async throws {
        let workspace = ProjectWorkspace()
        workspace.current.session.createDocument(width: 64, height: 64)
        let host = NSHostingView(rootView: HistoryPanelView(workspace: workspace))
        host.frame = CGRect(x: 0, y: 0, width: 270, height: 420)
        let window = CanvasWindow(host)
        func draw() async {
            for _ in 0..<5 { host.layoutSubtreeIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
        }
        await draw()
        weak var pixels: CGImage?
        weak var closed: EditorSession?
        try autoreleasepool {
            workspace.newCanvas()
            let session = workspace.current.session
            session.createDocument(width: 64, height: 64)
            session.insert(try Self.photo(64))
            session.makeSnapshot()
            pixels = session.activeLayer?.asset?.image
            closed = session
        }
        await draw()
        #expect(pixels != nil && closed != nil)
        try autoreleasepool {
            let session = try #require(closed)
            session.beginEdit("Edit")
            session.document?.layers[0].asset = try Self.photo(32)
            session.endEdit()
            session.installProject(try #require(session.projectSnapshot()), from: nil)
        }
        await draw()
        #expect(pixels == nil, "the steps and snapshot that held it are gone")
        workspace.removeTab(workspace.selectedID)
        for _ in 0..<50 where closed != nil { await draw() }
        #expect(closed == nil)
        _ = window
    }

    /// The step the document is in is in view: as the panel opens, after a jump and after a new step.
    @Test func theListFollowsTheDocument() async throws {
        let workspace = ProjectWorkspace(), session = workspace.current.session
        session.createDocument(width: 64, height: 64)
        for _ in 0..<130 { session.addBlankLayer() }
        let host = NSHostingView(rootView: HistoryPanelView(workspace: workspace))
        host.frame = CGRect(x: 0, y: 0, width: 270, height: 420)
        let window = CanvasWindow(host)
        func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
        /// How far down the list is, from 0 at its top to 1 at its end, once it has come to rest there.
        func place(_ wanted: ClosedRange<CGFloat>) async throws -> CGFloat {
            var place: CGFloat = -1
            for _ in 0..<200 where !wanted.contains(place) {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
                let list = try #require(scrolls(host).first), room = (list.documentView?.frame.height ?? 0) - list.contentView.bounds.height
                #expect(room > 1000, "a hundred rows don't fit")
                place = list.contentView.bounds.minY / room
            }
            return place
        }
        /// Whether there are rows where the list is: they are only made as they come into view.
        func showsRows() throws -> Bool {
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / host.bounds.width
            func color(_ x: CGFloat, _ y: CGFloat) -> NSColor? { rep.colorAt(x: Int(x * scale), y: Int(y * scale)) }
            // Every one of the rows between has some of its name in it.
            return stride(from: CGFloat(60), to: 320, by: 24).allSatisfy { top in
                Set((0..<24).flatMap { y in (20..<100).map { color(CGFloat($0), top + CGFloat(y)) } }).count > 4
            }
        }
        var found = try await place(0.99...1.01)
        #expect(found > 0.98, "as it opens: \(found)")
        #expect(try showsRows())
        session.goToStep(session.history.states[50].id)
        found = try await place(0.4...0.6)
        #expect((0.4...0.6).contains(found), "in the middle: \(found)")
        #expect(try showsRows())
        session.goToStep(session.history.states[0].id)
        found = try await place(-0.01...0.01)
        #expect(abs(found) < 0.02, "at the first, with the note above it: \(found)")
        #expect(try showsRows())
        session.goToStep(session.history.states[100].id)
        session.addBlankLayer()
        found = try await place(0.99...1.01)
        #expect(found > 0.98, "at a new step: \(found)")
        #expect(try showsRows())
        _ = window
    }

    @Test func itOpensClearOfThePanelsAlreadyUp() {
        let frame = NSRect(x: 900, y: 200, width: 270, height: 450), histogram = NSRect(x: 865, y: 330, width: 340, height: 190)
        #expect(FloatingPanelController.beside([], frame) == frame)
        #expect(FloatingPanelController.beside([NSRect(x: 0, y: 0, width: 200, height: 200)], frame) == frame)
        let moved = FloatingPanelController.beside([histogram], frame)
        #expect(!moved.intersects(histogram) && moved.maxX < histogram.minX && moved.minY == frame.minY && moved.size == frame.size)
        let second = NSRect(x: moved.minX - 100, y: 300, width: 150, height: 100)
        let again = FloatingPanelController.beside([second, histogram], frame)
        #expect(!again.intersects(histogram) && !again.intersects(second))
    }

    @Test func menuAndCommandSearchFindIt() throws {
        let command = try #require(ShortcutDefinition.all.first { $0.title == "History" })
        #expect(command.menu == .view && command.original.isNone)
        let session = EditorSession()
        #expect(CommandPaletteEntry.historyCommands(for: session).allSatisfy { !$0.isEnabled })
        session.createDocument(width: 20, height: 20)
        let entries = CommandPaletteEntry.historyCommands(for: session)
        let found = try #require(CommandPaletteSearch.rank(entries + CommandPaletteEntry.tools(for: session), query: "new snapshot").first)
        found.perform()
        #expect(session.history.snapshots.count == 1)
    }

    /// The names that come from no edit; `UndoNameTests` has the rest.
    @Test(.enabled(if: AppSources.canRead)) func itsOwnNamesHaveTheirChinese() throws {
        let table = try AppSources.chinese()
        for name in ["Open", "Reload from Disk", "New Canvas", "Import", "Restore Snapshot", "Snapshot %@", "History", "New Snapshot"] {
            #expect(table[name] != nil, "\(name)")
        }
    }
}
