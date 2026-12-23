import AppKit
import Compression
import Testing
@testable import Compositor

/// Files made to do harm, the automation's settings for the new layers, and an OK that has to wait.
@Suite(.serialized) @MainActor struct SavedWorkSafetyTests {
    typealias Made = CameraRawLayerRenderingTests

    /// Megabytes this process takes up now, and the most it ever has.
    private nonisolated static func memory() -> (now: Double, most: Double) {
        var info = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return (Double(info.ri_phys_footprint) / 1e6, Double(info.ri_lifetime_max_phys_footprint) / 1e6)
    }

    /// A brush's file of a few hundred kilobytes that says it holds 4 × 4 cells and unpacks to 256 MB: refused for its size,
    /// not after all of it has been unpacked.
    @Test func aFieldFileIsntUnpackedPastItsSize() throws {
        var file = Data("CWF1".utf8)
        for size in [UInt32(4), 4] { withUnsafeBytes(of: size.littleEndian) { file.append(contentsOf: $0) } }
        var stream = Data()
        let filter = try OutputFilter(.compress, using: .zlib) { if let data = $0 { stream.append(data) } }
        let block = Data(count: 1 << 20)
        for _ in 0..<256 { try filter.write(block) }
        try filter.finalize()
        file += stream
        #expect(file.count < 400_000)
        let before = Self.memory()
        #expect(throws: (any Error).self) { try LiquifyField.read(file) }
        let grown = Self.memory().most - max(before.now, before.most)
        #expect(grown < 32, "\(Int(grown)) MB for a file of \(file.count / 1000) kB")
    }

    /// Liquify layers of the largest grid in a manifest of a few kilobytes, 134 MB each and one more than a project may
    /// have: refused before any is made, and said why.
    @Test func fieldsShareABudgetAsPixelsDo() async throws {
        let session = try SavedWorkFuzzTests.everything()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("many.comp"), file = url.appendingPathComponent("manifest.json")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        var manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var layers = try #require(manifest["layers"] as? [[String: Any]])
        var warp = layers.removeLast(), adjustment = try #require(warp["adjustment"] as? [String: Any])
        var settings = try #require(adjustment["liquifySettings"] as? [String: Any])
        settings["columns"] = 4096; settings["rows"] = 4096; settings["fieldFile"] = nil
        adjustment["liquifySettings"] = settings; warp["adjustment"] = adjustment
        let count = DocumentLimits.liquifyCellBudget / (4096 * 4096) + 1
        for _ in 0..<count { warp["id"] = UUID().uuidString; layers.append(warp) }
        manifest["layers"] = layers; manifest["activeLayerID"] = layers[0]["id"]
        try JSONSerialization.data(withJSONObject: manifest).write(to: file)
        let before = Self.memory()
        do {
            _ = try await ProjectStore.shared.load(from: url)
            Issue.record("opened")
        } catch ProjectError.liquifyTooLarge(let cells) {
            #expect(cells == count * 4096 * 4096)
        }
        let grown = Self.memory().most - max(before.now, before.most)
        #expect(grown < 64, "\(Int(grown)) MB for a 96 × 72 project")
    }

    /// A field is compressed for the first save it's in, not for those after it, and what is kept for them goes with it.
    @Test func aFieldIsCompressedOnce() throws {
        var values = [Float](repeating: 0, count: 300 * 200 * 2)
        for index in 9_000..<30_000 { values[index] = Float(index % 97) / 7 }
        var field: LiquifyField? = LiquifyField(columns: 300, rows: 200, values: values)
        func place(_ data: Data) -> UnsafeRawPointer? { data.withUnsafeBytes(\.baseAddress) }
        let first = try #require(field).fileData(), second = try #require(field).fileData()
        #expect(place(first) == place(second), "the same bytes, not made again")
        #expect(try LiquifyField.read(second).values == values)
        weak let left = field
        field = nil
        #expect(left == nil)
    }

    /// The largest grid the app makes, on as many layers as fit: the edit that adds one more says so, and only from then on
    /// does a save refuse, so what the app saves it can open.
    @Test func theAppWarnsWhereASaveWouldRefuse() async throws {
        let session = EditorSession()
        session.createDocument(width: 4000, height: 4000)
        var warp = LiquifyLayerSettings(canvas: CGSize(width: 4000, height: 4000)), adjustment = LayerAdjustment(kind: .liquify)
        #expect(warp.columns == 2048 && warp.rows == 2048)
        var moves = [Float](repeating: 0, count: 2048 * 2048 * 2)
        moves[4096] = 3
        warp.setBrush(LiquifyField(columns: 2048, rows: 2048, values: moves))
        #expect(warp.cells == 2048 * 2048)
        // Without its brush a layer read from a file has no more file, and counts nothing.
        var cleared = warp
        cleared.fieldFile = "a.liquify"
        cleared.setBrush(nil)
        #expect(cleared.cells == 0 && cleared.fieldFile == nil)
        adjustment.liquifySettings = warp
        let most = DocumentLimits.liquifyCellBudget / warp.cells
        session.beginEdit("Add")
        for number in 0..<most {
            var layer = ImageLayer(name: "Liquify \(number + 1)", blankSize: CGSize(width: 4000, height: 4000))
            layer.adjustment = adjustment
            session.document?.layers.append(layer)
        }
        session.endEdit()
        #expect(session.sizeWarning == nil && session.document?.liquifyCells == most * warp.cells)
        _ = try await ProjectStore().package(try #require(session.projectSnapshot()))
        session.activeLayerID = session.document?.layers.last?.id
        session.duplicateActiveLayer()
        #expect(session.document?.liquifyCells == (most + 1) * warp.cells && session.sizeWarning?.contains("Liquify") == true)
        await #expect(throws: ProjectError.self) { _ = try await ProjectStore().package(try #require(session.projectSnapshot())) }
    }

    /// A project refused for one value of one layer says which; for anything else, what it said before.
    @Test func aRefusedProjectNamesTheLayerAndItsValue() async throws {
        let session = try SavedWorkFuzzTests.everything()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("a.comp"), file = url.appendingPathComponent("manifest.json")
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
        session.renameLayer(try #require(session.document?.layers[index].id), to: "Evening")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary)
        /// What opening says with `value` at `path`.
        func refusal(_ path: String, _ value: Any) async throws -> ProjectError? {
            let manifest = try #require(CFPropertyListCreateDeepCopy(nil, saved, CFPropertyListMutabilityOptions.mutableContainersAndLeaves.rawValue) as? NSMutableDictionary)
            if path.hasPrefix("layer.") {
                try #require((manifest["layers"] as? NSArray)?[index] as? NSMutableDictionary).setValue(value, forKeyPath: String(path.dropFirst(6)))
            } else { manifest.setValue(value, forKeyPath: path) }
            try JSONSerialization.data(withJSONObject: manifest).write(to: file)
            do { _ = try await ProjectStore.shared.load(from: url); return nil } catch { return try #require(error as? ProjectError) }
        }
        for (field, value) in [("cameraRawSettings.exposure", 99), ("cameraRawSettings.exposure", "bright"), ("cameraRawSettings.curve.darkSplit", 3),
                               ("cameraRawMask.kind", "Moon"), ("hue", 4000)] as [(String, Any)] {
            let error = try #require(try await refusal("layer.adjustment." + field, value))
            guard case .invalidValue(let layer, let named) = error else { Issue.record("\(field): \(error)"); continue }
            #expect(layer == "Evening" && (named == "adjustment." + field || named == "adjustment.cameraRawMask"), "\(field): \(named)")
            #expect(error.localizedDescription.contains("Evening") && error.localizedDescription.contains(named))
        }
        guard case .invalidValue("Evening", "blendMode") = try await refusal("layer.blendMode", "Foggy") else { Issue.record("blendMode"); return }
        for (path, value) in [("width", "wide"), ("colorSpace", "P3"), ("layer.imageFile", "../../a.png")] as [(String, Any)] {
            guard case .invalid = try await refusal(path, value) else { Issue.record("\(path)"); continue }
        }
        #expect(try await refusal("layer.isVisible", true) == nil, "as it was, it opens")
    }

    /// `set_adjustment` with another shape in `cameraRawMask`, which the mask isn't drawn from here: refused, saying what to
    /// do instead. The layer would hold a shape its mask isn't, and the panel would redraw it from that.
    @Test func theAutomationDoesntTakeAMaskShapeItDoesntDraw() throws {
        let session = try SavedWorkFuzzTests.everything()
        let layer = try #require(session.document?.layers.first { $0.adjustment?.kind == .cameraRaw }), old = try #require(layer.adjustment)
        #expect(old.cameraRawMask != nil)
        for shape: Any in [["center": [5, 5], "radiusX": 3], NSNull()] {
            let error = #expect(throws: (any Error).self) { try EditorAutomation.mergedAdjustment(old, with: ["cameraRawMask": shape]) }
            #expect(error?.localizedDescription.contains("cameraRawMask") == true && error?.localizedDescription.contains("add_mask") == true)
        }
        // Read, and sent back as it was with something else changed.
        let read = try #require(EditorAutomation.encoded(old) as? [String: Any]), shape = try #require(read["cameraRawMask"])
        let sent = try EditorAutomation.mergedAdjustment(old, with: ["cameraRawMask": shape, "cameraRawSettings": ["exposure": 1.5]])
        #expect(sent.cameraRawMask == old.cameraRawMask && sent.cameraRaw.exposure == 1.5)
        // Whatever the mask was made from, with numbers no decimal is exact for, it stands in nothing else's way.
        var random = SavedWorkFuzzTests.Seeded(state: 9), any = old
        for kind in CameraRawMaskSource.Kind.allCases {
            for _ in 0..<50 {
                func number(_ range: ClosedRange<Double>) -> Double { Double.random(in: range, using: &random) }
                var source = CameraRawMaskSource.starting(kind, on: CGSize(width: number(1...9000), height: number(1...9000)))
                source.start = CGPoint(x: number(-900...900), y: number(-1...1)); source.center = CGPoint(x: number(-900...900), y: number(-1e-7...1e-7))
                source.radiusX = number(1...4000); source.rotation = number(-360...360); source.feather = number(0...100)
                source.tolerance = number(0...100); source.color = AdjustmentColor(red: number(0...1), green: number(0...1), blue: number(0...1))
                if kind.readsPicture { source.picture = Data((0..<CameraRawMaskPicture.sampleLength).map { _ in UInt8.random(in: 0...255, using: &random) }) }
                any.cameraRawMask = source
                let taken = try EditorAutomation.mergedAdjustment(any, with: ["cameraRawSettings": ["exposure": 1.5]])
                #expect(taken.cameraRawMask == source && taken.cameraRaw.exposure == 1.5)
            }
        }
    }

    /// Another grid size for a Liquify layer's field, which its brush's moves don't fit: they mustn't go without a word.
    @Test func theAutomationDoesntDropBrushMovesSilently() throws {
        let session = try SavedWorkFuzzTests.everything()
        let old = try #require(session.document?.layers.first(where: \.isLiquifyLayer)?.adjustment)
        #expect(old.liquifySettings?.brush != nil)
        for side in ["columns", "rows"] {
            let error = #expect(throws: (any Error).self) { try EditorAutomation.mergedAdjustment(old, with: ["liquifySettings": [side: 50]]) }
            #expect(error?.localizedDescription.contains("liquifySettings.\(side)") == true)
        }
        #expect(throws: (any Error).self) { try EditorAutomation.mergedAdjustment(old, with: ["liquifySettings": NSNull()]) }
        // Its faces go without a word, as asked; the brush stays. Without a brush the grid is free, and what's drawn made anew.
        let faceless = try EditorAutomation.mergedAdjustment(old, with: ["liquifySettings": ["face": NSNull()]])
        #expect(faceless.liquifySettings?.brush === old.liquifySettings?.brush && faceless.liquifySettings?.face == nil)
        var brushless = old
        brushless.liquifySettings?.setBrush(nil)
        #expect(brushless.liquifySettings?.drawn != nil)
        let coarse = try EditorAutomation.mergedAdjustment(brushless, with: ["liquifySettings": ["columns": 50, "rows": 40]])
        #expect(coarse.liquifySettings?.drawn?.columns == 50)
    }

    /// OK waits for a mask still being found; the panel is closed meanwhile and another filter opened: that one is left open,
    /// not applied as though it had been OK'd.
    @Test func anOKThatWaitedAppliesNoOtherPanel() async throws {
        let session = try Made.session()
        try Made.addRaw(Made.grades[0].raw, to: session)
        let id = try #require(session.activeLayerID)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let masks = try #require(session.cameraRawMaskEdit)
        masks.search = Task { try? await Task.sleep(for: .milliseconds(400)) }
        let ok = Task { await session.commitFilter() }
        try await Task.sleep(for: .milliseconds(100))
        session.cancelFilter()
        let photo = try #require(session.document?.layers.first)
        session.selectLayer(photo.id)
        session.beginFilter(.gaussianBlur)
        #expect(session.filterEdit?.kind == .gaussianBlur)
        await ok.value
        #expect(session.filterEdit?.kind == .gaussianBlur, "still open")
        #expect(session.document?.layers.first?.asset?.image === photo.asset?.image, "the photo as it was")
        #expect(session.history.undoName != "Gaussian Blur")
        session.cancelFilter()
    }

    /// A saved project with a Camera Raw layer in the first tab, the panel open on it and set to `exposure`.
    private func workspaceWithPanel(in folder: URL, exposure: Double) async throws -> (workspace: ProjectWorkspace, tab: ProjectTab, layer: UUID) {
        let made = try Made.session()
        let id = try Made.addRaw(Made.grades[0].raw, to: made), url = folder.appendingPathComponent("a.comp")
        try await ProjectStore.shared.save(try #require(made.projectSnapshot()), to: url)
        let workspace = ProjectWorkspace()
        #expect(await workspace.open(url))
        let tab = workspace.current, session = tab.session
        #expect(session.projectURL == url && !session.isModified)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw.exposure = exposure
        session.updateFilter(settings, preview: true)
        return (workspace, tab, id)
    }
    private func exposure(_ session: EditorSession, _ id: UUID) -> Double? { session.document?.layers.first { $0.id == id }?.adjustment?.cameraRaw.exposure }

    /// Quit, or the window's close button, with a layer's Camera Raw panel open: what it holds is asked about as any unsaved
    /// work, once. Cancel leaves the panel as it was.
    @Test func quittingAsksAboutAnOpenPanel() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (workspace, tab, id) = try await workspaceWithPanel(in: folder, exposure: 2), session = tab.session
        let edit = try #require(session.filterEdit), steps = session.history.undoCount
        var asked = 0, answer = NSApplication.ModalResponse.alertSecondButtonReturn
        tab.controller.answersSaving = { asked += 1; return answer }
        #expect(await workspace.confirmQuit() == false)
        #expect(asked == 1 && session.filterEdit === edit && session.adjustmentEditingID == id && edit.settings.cameraRaw.exposure == 2)
        #expect(session.history.undoCount == steps && session.history.isEditing && !workspace.isManaging, "still open, nothing done")
        // Closing the tab, a new one and opening another project all wait for the panel, as before.
        await workspace.close(tab.id)
        workspace.newCanvas()
        #expect(await workspace.open(try #require(session.projectURL)) == false)
        #expect(asked == 1 && workspace.tabs.count == 1 && workspace.current === tab && session.filterEdit === edit)

        answer = .alertFirstButtonReturn
        #expect(await workspace.confirmQuit())
        #expect(asked == 2 && session.filterEdit == nil && !session.isModified && session.history.undoCount == steps + 1)
        let saved = try await ProjectStore.shared.load(from: try #require(session.projectURL))
        #expect(saved.manifest.layers.first { $0.id == id }?.adjustment?.cameraRaw.exposure == 2)
        await tab.controller.finishWriting()
    }

    /// Don't Save, and then another project's question is canceled: the app stays, and so does the grade, unsaved.
    @Test func aQuitCalledOffLaterKeepsThePanelsWork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (workspace, tab, id) = try await workspaceWithPanel(in: folder, exposure: 2), session = tab.session
        // Another tab with unsaved work, behind this one: no tab is chosen while a panel is open.
        session.cancelFilter()
        let other = workspace.addTab()
        other.session.createDocument(width: 40, height: 30)
        other.session.addBlankLayer()
        workspace.select(tab.id)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        var settings = try #require(session.filterEdit).settings
        #expect(!session.holdsCameraRawWork, "opened, nothing changed")
        settings.cameraRaw.exposure = 1
        session.updateFilter(settings, preview: false)
        #expect(session.holdsCameraRawWork, "the preview's checkbox is off")
        var asked: [String] = []
        tab.controller.answersSaving = { asked.append("panel"); return .alertThirdButtonReturn }
        other.controller.answersSaving = { asked.append("other"); return .alertSecondButtonReturn }
        #expect(await workspace.confirmQuit() == false)
        #expect(asked == ["panel", "other"] && session.isModified && exposure(session, id) == 1)
        session.undo()
        #expect(exposure(session, id) == Made.grades[0].raw.exposure && !session.isModified)
    }

    /// Something else writes the project while the panel is open: the document is read again only once the panel is closed.
    @Test func anOutsideChangeWaitsForThePanel() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, tab, id) = try await workspaceWithPanel(in: folder, exposure: 2), session = tab.session
        let edit = try #require(session.filterEdit), url = try #require(session.projectURL)
        let read = try await ProjectStore.shared.load(from: url)
        var manifest = read.manifest
        let index = try #require(manifest.layers.firstIndex { $0.id == id })
        manifest.layers[index].adjustment?.cameraRawSettings?.exposure = -1
        try await ProjectStore.shared.save(ProjectSnapshot(manifest: manifest, images: read.images, masks: read.masks), to: url)
        try await Task.sleep(for: .milliseconds(1200))
        #expect(session.filterEdit === edit && exposure(session, id) == 2 && tab.controller.externalChanges.reloadCount == 0)
        session.cancelFilter()
        for _ in 0..<160 where tab.controller.externalChanges.reloadCount == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(exposure(session, id) == -1 && !session.isModified)
        tab.controller.stopWatchingProject()
    }

    /// An open panel nothing was changed in holds nothing up and asks nothing.
    @Test func anUntouchedPanelAsksNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (workspace, tab, _) = try await workspaceWithPanel(in: folder, exposure: Made.grades[0].raw.exposure)
        tab.controller.answersSaving = { Issue.record("asked"); return .alertSecondButtonReturn }
        #expect(await workspace.confirmQuit() && !tab.session.isModified)
        // Whatever the layer holds.
        var auto = CameraRawSettings(), lens = CameraRawSettings()
        auto.whiteBalance = .auto; auto.temperature = 12.5
        lens.optics.enableLensProfile = true
        for raw in Made.grades.map(\.raw) + [auto, lens, CameraRawSettings()] {
            let session = try Made.session(), id = try Made.addRaw(raw, to: session)
            session.adjustmentEditingID = id
            await session.beginAdjustmentEditing(id)
            #expect(session.filterEdit != nil && !session.holdsCameraRawWork && session.cameraRawWork == nil)
            session.cancelFilter()
        }
    }

    /// The question is up and the panel still live: closed there, and another filter opened, neither answer applies that one.
    @Test func theAnswerIsForThePanelItAskedAbout() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (workspace, tab, id) = try await workspaceWithPanel(in: folder, exposure: 2), session = tab.session
        let photo = try #require(session.document?.layers.first), grade = Made.grades[0].raw.exposure
        tab.controller.answersSaving = {
            session.cancelFilter()
            session.selectLayer(photo.id)
            session.beginFilter(.gaussianBlur)
            #expect(session.filterEdit?.kind == .gaussianBlur)
            return .alertFirstButtonReturn
        }
        #expect(await workspace.confirmQuit())
        #expect(session.filterEdit == nil && !session.isModified && !session.canUndo)
        #expect(session.document?.layers.first?.asset?.image === photo.asset?.image && exposure(session, id) == grade)
    }

    /// A name with a character no file name can hold, as an imported preset may have, is kept under one without it.
    @Test func aPresetsNameWithANulIsKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("presets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CameraRawPresetStore(folder: folder)
        try store.save(CameraRawPreset(name: "Dusk\0Blue", sections: [.light], settings: CameraRawSettings()))
        #expect(store.saved.count == 1 && FileManager.default.fileExists(atPath: folder.appendingPathComponent("DuskBlue.json").path))
    }

    /// The preset's file was replaced by another preset since the list was read, as a synced folder does: Delete looks first.
    @Test func deletingAPresetLeavesAnotherInItsFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("presets-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var raw = CameraRawSettings()
        raw.exposure = 1
        let store = CameraRawPresetStore(folder: folder)
        try store.save(CameraRawPreset(name: "Mine", sections: [.light], settings: raw))
        let mine = try #require(store.preset(named: "Mine")), file = folder.appendingPathComponent("Mine.json")
        try store.export(CameraRawPreset(name: "Another", sections: [.light], settings: raw), to: file)
        try? store.delete(mine)
        #expect(FileManager.default.fileExists(atPath: file.path) && store.preset(named: "Another") != nil)
    }
}
