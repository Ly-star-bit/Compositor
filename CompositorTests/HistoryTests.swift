import AppKit
import UniformTypeIdentifiers
import Testing
@testable import Compositor

@MainActor
struct HistoryTests {
    @Test func everyLayerEditRoundTripsWithSelection() throws {
        let session = EditorSession()
        var states: [(CanvasDocument?, UUID?)] = []
        func capture() { states.append((session.document, session.activeLayerID)) }
        session.createDocument(width: 800, height: 600); capture()
        session.addBlankLayer(); capture()
        session.addBlankLayer(); capture()
        let id = try #require(session.activeLayerID)
        session.renameLayer(id, to: "Foreground"); capture()
        session.toggleLayerVisibility(id); capture()
        session.reorderLayers(from: IndexSet(integer: 0), to: 2); capture()
        session.moveActiveLayer(by: 1); capture()
        session.deleteActiveLayer(); capture()
        for expected in states.dropLast().reversed() {
            #expect(session.canUndo)
            session.undo()
            #expect(session.document == expected.0)
            #expect(session.activeLayerID == expected.1)
        }
        #expect(!session.canUndo)
        for expected in states.dropFirst() {
            session.redo()
            #expect(session.document == expected.0)
            #expect(session.activeLayerID == expected.1)
        }
        #expect(!session.canRedo)
    }

    @Test func navigationNoOpsAndSaveRevisionPreserveHistory() throws {
        let session = EditorSession()
        session.createDocument(width: 800, height: 600)
        session.addBlankLayer()
        let id = try #require(session.activeLayerID)
        session.history.markSaved()
        #expect(!session.isModified)
        session.renameLayer(id, to: "Changed")
        #expect(session.isModified)
        session.undo()
        #expect(!session.isModified)
        let count = session.history.undoCount
        session.zoom(to: 2)
        session.renameLayer(id, to: "Layer 1")
        session.renameLayer(id, to: "   ")
        session.reorderLayers(from: IndexSet(integer: 0), to: 1)
        #expect(session.history.undoCount == count)
        #expect(session.canRedo)
        session.redo()
        #expect(session.viewport.zoom == 2)
        #expect(session.isModified)
        session.undo()
        session.addBlankLayer()
        #expect(!session.canRedo)
        #expect(session.isModified)
    }

    @Test func replacementCanvasAndNestedTransactionsUndoAsOne() {
        let session = EditorSession()
        session.createDocument(width: 100, height: 200)
        session.beginEdit("Layer Setup")
        session.addBlankLayer()
        session.addBlankLayer()
        #expect(!session.canUndo)
        session.endEdit()
        #expect(session.history.undoName == "Layer Setup")
        session.undo()
        #expect(session.document?.layers.isEmpty == true)
        session.redo()
        let previous = session.document
        session.createDocument(width: 300, height: 400)
        session.undo()
        #expect(session.document == previous)
        session.redo()
        #expect(session.document?.size == CGSize(width: 300, height: 400))
    }

    @Test func historyBlockedDuringImportsAndDialogs() {
        let session = EditorSession()
        session.createDocument(width: 40, height: 40)
        session.addBlankLayer()
        session.isImporting = true
        session.undo()
        #expect(session.document?.layers.count == 1)
        session.isImporting = false
        session.showsNewDocument = true
        session.undo()
        #expect(session.document?.layers.count == 1)
        session.showsNewDocument = false
        session.undo()
        session.showsImporter = true
        session.redo()
        #expect(session.document?.layers.isEmpty == true)
        session.showsImporter = false
        session.redo()
        #expect(session.document?.layers.count == 1)
    }

    /// Undoing all the way back stops at the image a document was opened from, or the new canvas, rather than closing
    /// it and going back to the welcome screen.
    @Test func undoStopsAtWhatStartedTheDocument() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        await session.importImages([url])
        let opened = try #require(session.document)
        #expect(!session.canUndo)
        session.addBlankLayer()
        session.undo()
        session.undo()
        #expect(session.document == opened)
        session.clearProject()
        session.createDocument(width: 40, height: 40)
        #expect(!session.canUndo && session.document != nil)
    }

    @Test func batchImportIsOneEntryAndFailuresDoNotAddHistory() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let missing = url.appendingPathExtension("missing")
        let session = EditorSession()
        session.createDocument(width: 40, height: 40)
        await session.importImages([url, missing, url])
        #expect(session.history.undoCount == 1)
        let imported = session.document
        let selection = session.activeLayerID
        #expect(imported?.layers.count == 2)
        session.importError = nil
        session.undo()
        #expect(session.document?.layers.isEmpty == true)
        session.redo()
        #expect(session.document == imported)
        #expect(session.activeLayerID == selection)
        let pixels = try #require(imported?.layers.first?.asset?.image)
        #expect(session.document?.layers.first?.asset?.image === pixels)
        await session.importImages([missing])
        #expect(session.history.undoCount == 1)
    }

    @Test func queuedImportsHaveSeparateUndoEntries() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        session.createDocument(width: 40, height: 40)
        async let first: Void = session.importImages([url])
        async let second: Void = session.importImages([url])
        _ = await (first, second)
        #expect(session.history.undoCount == 2)
        session.undo()
        #expect(session.document?.layers.count == 1)
        session.undo()
        #expect(session.document?.layers.isEmpty == true)
    }

    @Test func historyBoundsEntriesAndUniqueRetainedPixels() async throws {
        let url = try ImageImportTests().fixture(.png)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = try await ImageImporter.shared.decode(url)
        let history = DocumentHistory(entryLimit: 2, retainedByteLimit: 0, retainedEntryFloor: 0)
        var doc = CanvasDocument(width: 64, height: 32)
        doc.layers = [ImageLayer(asset: asset, origin: .zero)]
        for name in ["A", "B", "C"] {
            history.begin("Rename", document: doc, selection: doc.layers[0].id)
            doc.layers[0].name = name
            history.end(document: doc, selection: doc.layers[0].id)
        }
        #expect(history.undoCount == 2)
        #expect(history.retainedBytes(current: doc) == 0)
        history.begin("Delete", document: doc, selection: doc.layers[0].id)
        doc.layers.removeAll()
        history.end(document: doc, selection: nil)
        #expect(history.undoCount == 0)
        #expect(history.retainedBytes(current: doc) == 0)
    }

    /// A painted layer's undo entry costs the patches its stroke left, not the whole layer they sit in: charged by
    /// the rows of the view over them, one stroke on a 48 MB layer filled the history's budget and left one step.
    @Test func paintedSnapshotsAreChargedForTheirPatches() throws {
        let whole = CGRect(x: 0, y: 0, width: 4000, height: 3000)
        let baseContext = try BrushRaster.context(width: 4000, height: 3000, mask: false)
        let base = try #require(baseContext.makeImage())
        let tileContext = try BrushRaster.context(width: 256, height: 256, mask: false)
        let tile = try #require(tileContext.makeImage())
        var doc = CanvasDocument(width: 4000, height: 3000)
        doc.layers = [ImageLayer(asset: ImportedImage(image: base, thumbnail: try PixelAdjust.thumbnail(of: base), name: "Photo"),
                                 origin: .zero)]
        let history = DocumentHistory(entryLimit: 100, retainedByteLimit: 64 * 1024 * 1024)
        for index in 0..<10 {
            history.begin("Brush Stroke", document: doc, selection: doc.layers[0].id)
            let raster = RasterSnapshot.replacing(source: doc.layers[0].asset, sourceRect: whole,
                patches: [BrushPatch(rect: CGRect(x: CGFloat(index) * 256, y: 0, width: 256, height: 256), image: tile)], crop: whole)
            doc.layers[0].asset = ImportedImage(image: try raster.makeImage(), thumbnail: try raster.thumbnail(),
                                                name: "Photo", raster: raster)
            history.end(document: doc, selection: doc.layers[0].id)
        }
        #expect(history.undoCount == 10)
        #expect(history.retainedBytes(current: doc) < 8 * 1024 * 1024)
    }

    /// An edit that leaves a whole layer behind costs more than the byte budget holds: the newest step stays undoable,
    /// and the steps before it go, counted as dropped for memory.
    @Test func theNewestStepOutlivesTheByteBudget() throws {
        var doc = CanvasDocument(width: 64, height: 64)
        func asset() throws -> ImportedImage {
            let context = try BrushRaster.context(width: 64, height: 64, mask: false)
            return ImportedImage(image: try #require(context.makeImage()), thumbnail: try #require(context.makeImage()), name: "Photo")
        }
        doc.layers = [ImageLayer(asset: try asset(), origin: .zero)]
        let history = DocumentHistory(entryLimit: 100, retainedByteLimit: 1024, retainedEntryFloor: 1)
        for _ in 0..<3 {
            history.begin("Edit", document: doc, selection: doc.layers[0].id)
            doc.layers[0].asset = try asset()
            history.end(document: doc, selection: doc.layers[0].id)
        }
        #expect(history.undoCount == 1)
        #expect(history.trimmedForMemory == 2)
        #expect(history.canUndo)
        history.undo()
        #expect(!history.canUndo)
        #expect(history.trimmedForMemory == 2)
    }
}
