import AppKit
import Testing
@testable import Compositor

/// What the open effects panel is trying out, until its OK: shown on the canvas, but in no file, export or step.
@MainActor
struct EffectsPanelTests {
    private func photo() throws -> ImportedImage {
        let context = try BrushRaster.context(width: 40, height: 30, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.7, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 10, y: 8, width: 20, height: 14))
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Photo")
    }

    /// A tab on a project saved in a folder of its own, a photo over a blank layer, nothing changed since.
    private func saved(_ test: (ProjectWorkspace, ProjectTab) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorEffectsPanelTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = EditorSession()
        first.createDocument(width: 40, height: 30, emptyLayer: true)
        first.insert(try photo())
        let url = folder.appendingPathComponent("Photo.comp")
        try await ProjectStore.shared.save(try #require(first.projectSnapshot()), to: url)
        let workspace = ProjectWorkspace()
        #expect(await workspace.open(url))
        try await test(workspace, workspace.current)
        await workspace.current.controller.finishWriting()
        workspace.current.controller.stopWatchingProject()
    }

    private func stroke(_ layers: [ImageLayer]?) -> CGFloat? { layers?.last?.effects?.stroke?.size }
    private func strokeOnDisk(_ session: EditorSession) async throws -> CGFloat? {
        try await ProjectStore.shared.load(from: try #require(session.projectURL)).manifest.layers.last?.effects?.stroke?.size
    }
    private func tryStroke(_ size: CGFloat, on session: EditorSession) throws {
        session.selectLayer(try #require(session.document?.layers.last?.id))
        session.addEffect(.stroke)
        session.changeEffects { $0.stroke?.size = size }
        #expect(stroke(session.document?.layers) == size && session.holdsEffectsWork)
    }

    @Test func aSaveHasOnlyWhatWasOKd() async throws {
        try await saved { workspace, tab in
            let session = tab.session
            try tryStroke(20, on: session)
            #expect(await tab.controller.save())
            #expect(try await strokeOnDisk(session) == nil)
            #expect(stroke(session.document?.layers) == 20 && session.effectsEditing != nil, "still shown, and still open")
            session.finishEffectsEditing(commit: false)
            #expect(stroke(session.document?.layers) == nil && !session.isModified)

            try tryStroke(12, on: session)
            #expect(await tab.controller.save())
            session.finishEffectsEditing(commit: true)
            #expect(session.isModified && stroke(session.document?.layers) == 12, "OK'd after the save, it's unsaved")
            #expect(await tab.controller.save())
            #expect(try await strokeOnDisk(session) == 12)

            // One of two effects: the other is saved as it is.
            session.selectEffect(.stroke, on: try #require(session.activeLayerID), editing: true)
            session.changeEffects { $0.stroke?.size = 3 }
            session.setEffects({ var effects = session.activeEffects; effects.shadow = ShadowEffect(); return effects }(), name: "Paste")
            let settled = try #require(session.projectSnapshot()?.manifest.layers.last?.effects)
            #expect(settled.stroke?.size == 12 && settled.shadow != nil)
        }
    }

    @Test func anExportHasOnlyWhatWasOKd() async throws {
        try await saved { workspace, tab in
            let session = tab.session, before = try #require(session.projectSnapshot())
            let plain = try await ImageExporter.shared.rasters(before, for: [ExportSettings(format: .png)])
            let expected = try await ImageExporter.shared.file(ExportSettings(format: .png), from: plain).data
            try tryStroke(8, on: session)
            let rasters = try await ImageExporter.shared.rasters(try #require(session.projectSnapshot()), for: [ExportSettings(format: .png)])
            #expect(try await ImageExporter.shared.file(ExportSettings(format: .png), from: rasters).data == expected)
            #expect(session.shownSnapshot()?.manifest.layers.last?.effects?.stroke?.size == 8, "the canvas's own still has it")
        }
    }

    /// Other edits can be made while the panel is open: their steps have none of it, before or after.
    @Test func aStepMadeMeanwhileLeavesItOut() throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.insert(try photo())
        let before = try #require(session.document?.layers), steps = session.history.undoCount
        try tryStroke(20, on: session)
        session.setLayerBlendMode(.multiply)
        #expect(session.history.undoCount == steps + 1)
        session.finishEffectsEditing(commit: false)
        #expect(session.activeLayer?.blendMode == .multiply && session.activeLayer?.effects == nil)
        session.undo()
        #expect(session.document?.layers == before, "the canceled stroke doesn't come back")
        session.redo()
        #expect(session.activeLayer?.blendMode == .multiply && session.activeLayer?.effects == nil)

        // Undone under the open panel, the blend mode goes and what is being tried out stays, to be OK'd or not.
        try tryStroke(20, on: session)
        session.undo()
        #expect(session.activeLayer?.blendMode == .normal && stroke(session.document?.layers) == 20 && session.effectsEditing != nil)
        session.redo()
        #expect(session.activeLayer?.blendMode == .multiply && stroke(session.document?.layers) == 20)
        session.finishEffectsEditing(commit: true)
        #expect(session.history.undoName == "Add Stroke" && session.history.undoCount == steps + 2)
        session.undo()
        #expect(session.activeLayer?.blendMode == .multiply && session.activeLayer?.effects == nil)

        // The layer itself undone, there is nothing left to edit.
        session.undo()
        try tryStroke(20, on: session)
        session.undo()
        #expect(session.document?.layers.isEmpty == true && session.effectsEditing == nil)
        session.redo()
        #expect(session.document?.layers == before)
    }

    /// With nothing changed in the panel, an undo shows: the step before may be the very effect it is open on.
    @Test func anUndoUnderAnUntouchedPanelShows() throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.insert(try photo())
        let id = try #require(session.activeLayerID)
        try tryStroke(5, on: session)
        session.finishEffectsEditing(commit: true)
        session.selectEffect(.stroke, on: id, editing: true)
        session.changeEffects { $0.stroke?.size = 9 }
        session.finishEffectsEditing(commit: true)
        session.selectEffect(.stroke, on: id, editing: true)
        #expect(!session.holdsEffectsWork)
        session.undo()
        #expect(stroke(session.document?.layers) == 5 && session.effectsEditing != nil && !session.holdsEffectsWork)
        session.undo()
        #expect(stroke(session.document?.layers) == nil && session.effectsEditing == nil)
    }

    @Test(arguments: ["quit", "tab"]) func closingAsksAboutIt(_ how: String) async throws {
        try await saved { workspace, tab in
            let session = tab.session, url = try #require(session.projectURL)
            var asked = 0, answer = NSApplication.ModalResponse.alertSecondButtonReturn
            tab.controller.answersSaving = { asked += 1; return answer }
            @MainActor func close() async -> Bool {
                if how == "quit" { return await workspace.confirmQuit() }
                await workspace.close(tab.id)
                return workspace.current !== tab
            }
            try tryStroke(20, on: session)
            #expect(!session.isModified)
            #expect(await close() == false)
            #expect(asked == 1 && stroke(session.document?.layers) == 20 && session.effectsEditing != nil, "called off, it's as it was")
            answer = .alertFirstButtonReturn
            #expect(await close())
            #expect(asked == 2)
            #expect(try await ProjectStore.shared.load(from: url)
                .manifest.layers.last?.effects?.stroke?.size == 20)
        }
        // Don't Save leaves the file alone; a panel nothing was changed in asks nothing.
        try await saved { workspace, tab in
            let url = try #require(tab.session.projectURL)
            var asked = 0
            tab.controller.answersSaving = { asked += 1; return .alertThirdButtonReturn }
            try tryStroke(20, on: tab.session)
            #expect(await workspace.confirmQuit())
            #expect(asked == 1)
            #expect(try await ProjectStore.shared.load(from: url).manifest.layers.last?.effects == nil)
            #expect(await tab.controller.save())
            tab.session.selectEffect(.stroke, on: try #require(tab.session.activeLayerID), editing: true)
            #expect(await workspace.confirmQuit())
            #expect(asked == 1 && tab.session.effectsEditing == nil)
        }
    }

    /// Something else writes the project while the panel is open: it's read again once the panel is closed.
    @Test func anOutsideChangeWaits() async throws {
        try await saved { _, tab in
            let session = tab.session, url = try #require(session.projectURL)
            try tryStroke(20, on: session)
            let read = try await ProjectStore.shared.load(from: url)
            var manifest = read.manifest
            manifest.layers[1].opacity = 0.5
            try await ProjectStore.shared.save(ProjectSnapshot(manifest: manifest, images: read.images, masks: read.masks), to: url)
            try await Task.sleep(for: .milliseconds(1200))
            #expect(tab.controller.externalChanges.reloadCount == 0 && stroke(session.document?.layers) == 20)
            session.finishEffectsEditing(commit: false)
            for _ in 0..<400 where tab.controller.externalChanges.reloadCount == 0 { try await Task.sleep(for: .milliseconds(50)) }
            #expect(session.document?.layers.last?.opacity == 0.5 && session.document?.layers.last?.effects == nil && !session.isModified)
        }
    }

    /// Commands that build the layers anew, or make pixels of them, end the panel as its Cancel does; copies leave it out.
    @Test func whatIsMadeOfTheLayersHasNoneOfIt() async throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30, emptyLayer: true)
        session.insert(try photo())
        let id = try #require(session.activeLayerID)
        let resized = try await CanvasResizer.shared.resize(try #require(session.projectSnapshot()),
                                                            to: CanvasSizeOptions(width: 60, height: 30, contentOffset: CGPoint(x: 10, y: 0)))
        try tryStroke(20, on: session)
        session.applyDocumentSize(resized, actionName: "Canvas Size")
        #expect(session.effectsEditing == nil && session.document?.width == 60 && session.document?.layers.allSatisfy { $0.effects == nil } == true)
        session.undo()
        #expect(session.document?.width == 40 && session.document?.layers.allSatisfy { $0.effects == nil } == true)

        try tryStroke(20, on: session)
        session.duplicateLayers([id], editName: "Duplicate Layer")
        session.finishEffectsEditing(commit: false)
        #expect(session.document?.layers.count == 3 && session.document?.layers.allSatisfy { $0.effects == nil } == true)
        session.undo()

        session.selectLayer(id)
        let plain = try SnapshotCompositor.composite(try #require(session.projectSnapshot())).dataProvider?.data as Data?
        try tryStroke(20, on: session)
        await session.mergeLayers()
        #expect(session.document?.layers.count == 1 && session.effectsEditing == nil)
        #expect(try SnapshotCompositor.composite(try #require(session.projectSnapshot())).dataProvider?.data as Data? == plain)
    }

    /// The panels that show their result in the layers themselves wait for its OK or Cancel: begun over it, they left it open
    /// over a layer without its effect, its sliders doing nothing.
    @Test(arguments: [false, true]) func anotherPanelWaitsForIt(_ commit: Bool) async throws {
        let session = EditorSession()
        session.createDocument(width: 40, height: 30)
        session.insert(try photo())
        session.selectAll()
        let steps = session.history.undoCount
        try tryStroke(20, on: session)
        session.beginRefineEdge()
        #expect(session.panelEdit == nil && session.effectsEditing != nil && session.document?.layers.contains { $0.effects != nil } == true)
        session.finishEffectsEditing(commit: commit)
        session.beginRefineEdge()
        #expect(session.panelEdit != nil)
        session.cancelRefineEdge()
        #expect(session.panelEdit == nil && session.document?.layers.contains { $0.effects != nil } == commit)
        #expect(session.history.undoCount == steps + (commit ? 1 : 0))
    }

    /// A copy kept against a crash waits for the panel, and never has what it's trying out.
    @Test func aRecoveryCopyWaits() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CompositorEffectsPanelTests-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let workspace = ProjectWorkspace()
        let autosave = workspace.startAutosave(in: RecoveryStore(folder: folder), defaults: try #require(UserDefaults(suiteName: "CompositorEffectsPanelTests")))
        autosave.pointerIsDown = { false }
        let session = workspace.current.session
        session.createDocument(width: 40, height: 30)
        session.insert(try photo())
        session.selectEffect(.stroke, on: try #require(session.activeLayerID))
        try tryStroke(20, on: session)
        session.setLayerBlendMode(.multiply)
        #expect(await autosave.copyChanged() == false, "come back to")
        #expect(session.projectSnapshot()?.manifest.layers.last?.effects == nil)
        session.finishEffectsEditing(commit: false)
        #expect(await autosave.copyChanged())
        autosave.finish()
    }
}
