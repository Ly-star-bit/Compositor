import AppKit
import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Compositor

/// Lighting Effects as an adjustment layer: it reads the picture under it once, lights what is under it, can be set again,
/// and is kept in the project with what it read. None of it needs the depth model: the subject is a cut-out, whose outline
/// is its own.
@MainActor struct LightingLayerTests {
    /// A gray disc on nothing, `width` × `height`: a cut-out, which the outline is taken from without looking for a subject.
    private func cutOut(_ width: Int = 200, _ height: Int = 150, level: CGFloat = 0.5) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
        let side = CGFloat(min(width, height)) * 0.8
        context.fillEllipse(in: CGRect(x: (CGFloat(width) - side) / 2, y: (CGFloat(height) - side) / 2, width: side, height: side))
        return try #require(context.makeImage())
    }

    private func session(_ width: Int = 200, _ height: Int = 150) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let image = try cutOut(width, height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Disc"))
        return session
    }

    /// Red at a place of `image`, rows top-down.
    private func level(_ image: CGImage, _ x: Int, _ y: Int) throws -> Int {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Int(bytes[y * context.bytesPerRow + x * 4])
    }

    /// The most any byte of two pictures differs by.
    private func most(_ a: CGImage, _ b: CGImage) throws -> Int {
        func bytes(_ image: CGImage) throws -> [UInt8] {
            let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
            let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: data, count: image.height * context.bytesPerRow))
        }
        #expect(a.width == b.width && a.height == b.height)
        return try zip(bytes(a), bytes(b)).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    private func picture(_ session: EditorSession) async throws -> CGImage {
        try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image
    }

    /// Adds a layer, opens its panel as the app does, and waits for the picture to be read.
    private func addLighting(to session: EditorSession) async throws -> FilterEdit {
        session.addAdjustment(.lighting)
        let id = try #require(session.adjustmentEditingID)
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        await edit.lightingTask?.value
        return edit
    }

    @Test func aNewLayerReadsThePictureUnderItAndLightsIt() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try session()
        let before = try await picture(session)
        let edit = try await addLighting(to: session)
        #expect(edit.kind == .relight && !edit.preparing)
        // The lamp starts above and to the left of the disc.
        let position = try #require(edit.settings.relight.position)
        #expect(position.x < 100 && position.y < 75, "\(position)")
        #expect(session.activeLayer?.adjustment?.lighting.analysis != nil)
        await session.commitFilter()
        #expect(session.adjustmentEditingID == nil && session.filterEdit == nil)
        let layer = try #require(session.activeLayer?.adjustment)
        #expect(layer.kind == .lighting && layer.lighting.analysis != nil && layer.isValid)
        let after = try await picture(session)
        // Lit where the lamp faces the disc, shaded across from it, and nothing where there is nothing.
        #expect(try level(after, 60, 45) > level(before, 60, 45) + 8)
        #expect(try level(after, 60, 45) > level(after, 140, 105) + 16)
        #expect(try level(after, 3, 3) == 0)

        // Set again, the lamp on the other side; cancelled, it goes back.
        session.adjustmentEditingID = session.activeLayerID
        await session.beginAdjustmentEditing(try #require(session.activeLayerID))
        let reopened = try #require(session.filterEdit)
        #expect(reopened.lightingTask == nil, "the picture hasn't changed")
        #expect(reopened.settings.relight == layer.lighting.relight)
        session.moveRelightLight(to: CGPoint(x: 180, y: 130))
        let moved = try await picture(session)
        #expect(try level(moved, 140, 105) > level(moved, 60, 45))
        session.cancelFilter()
        #expect(session.activeLayer?.adjustment == layer)

        // Set again and kept; one step of undo brings the first back.
        session.adjustmentEditingID = session.activeLayerID
        await session.beginAdjustmentEditing(try #require(session.activeLayerID))
        session.moveRelightLight(to: CGPoint(x: 180, y: 130))
        await session.commitFilter()
        #expect(session.activeLayer?.adjustment?.lighting.relight.position == CGPoint(x: 180, y: 130))
        session.undo()
        #expect(session.activeLayer?.adjustment == layer)
    }

    /// Its lamp is dragged on the canvas with the panel open, as the filter's is.
    @Test func theLampIsPlacedByAPressOnTheCanvas() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try session()
        let view = CanvasView(session: session)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 150), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = view
        let size = try #require(session.document?.size)
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: size)
        _ = try await addLighting(to: session)
        view.synchronizeDisplay()
        let spot = session.viewport.viewPoint(from: CGPoint(x: 150, y: 110), documentSize: size)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: spot.x, y: view.bounds.height - spot.y),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown))
        view.mouseUp(with: try event(.leftMouseUp))
        let placed = try #require(session.activeLayer?.adjustment?.lighting.relight.position)
        #expect(abs(placed.x - 150) < 0.5 && abs(placed.y - 110) < 0.5, "\(placed)")
        session.cancelFilter()
    }

    @Test func thePictureIsReadAgainWhenItChangedOrTheSettingsAskForMore() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try session()
        let edit = try await addLighting(to: session)
        let first = try #require(edit.lighting?.analysis)
        #expect(first.subjectOnly)
        var settings = edit.settings
        settings.relight.subjectOnly = false
        session.updateFilter(settings, preview: true)
        await edit.lightingTask?.value
        #expect(session.activeLayer?.adjustment?.lighting.analysis?.subjectOnly == false)
        await session.commitFilter()
        let read = try #require(session.activeLayer?.adjustment?.lighting.analysis)

        // Something put above it leaves what it read in place.
        let id = try #require(session.activeLayerID)
        let other = try cutOut(200, 150, level: 0.9)
        session.insert(ImportedImage(image: other, thumbnail: other, name: "Brighter"))
        session.activeLayerID = id
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        #expect(session.filterEdit?.lightingTask == nil)
        session.cancelFilter()

        // The same photo moved under it: the panel reads again as it opens.
        var layers = try #require(session.document?.layers)
        let brighter = layers.removeLast()
        layers.insert(brighter, at: try #require(layers.firstIndex { $0.id == id }))
        session.document?.layers = layers
        session.activeLayerID = id
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let again = try #require(session.filterEdit)
        await again.lightingTask?.value
        #expect(session.activeLayer?.adjustment?.lighting.analysis !== read)
        session.cancelFilter()
        #expect(session.activeLayer?.adjustment?.lighting.analysis === read)
    }

    @Test func theProjectKeepsWhatWasReadAndOpensAlike() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try session()
        _ = try await addLighting(to: session)
        await session.commitFilter()
        let id = try #require(session.activeLayerID)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lighting-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Lit.comp")
        _ = try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        #expect(FileManager.default.fileExists(atPath: url.appendingPathComponent("images/\(id.uuidString).lighting").path))
        let loaded = try await ProjectStore.shared.load(from: url)
        #expect(loaded.manifest.version == 35)
        let kept = try #require(loaded.manifest.layers.first { $0.id == id }?.adjustment?.lightingSettings)
        #expect(kept.analysisFile == "\(id.uuidString).lighting" && kept.analysis != nil)
        #expect(kept.relight == session.activeLayer?.adjustment?.lighting.relight)
        let original = try await picture(session)
        let reopened = try await ImageExporter.shared.render(loaded).image
        #expect(try most(original, reopened) <= 2)

        // Without the layer the project goes on at the version it had.
        session.deleteActiveLayer()
        _ = try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        #expect(try await ProjectStore.shared.load(from: url).manifest.version == ProjectManifest.beforeVersion25)
    }

    @Test func aDamagedFileIsRefused() throws {
        let analysis = try LightingAnalysis.reading(try cutOut(), settings: RelightSettings())
        let data = try analysis.fileData()
        let read = try LightingAnalysis.read(data)
        #expect(read.shape.width == analysis.shape.width && read.shape.height == analysis.shape.height)
        #expect(zip(read.shape.slopes, analysis.shape.slopes).allSatisfy { abs($0 - $1) < 0.01 })
        #expect(read.subject?.width == analysis.subject?.width && read.subjectOnly == analysis.subjectOnly)
        #expect(try read.fileData() == data)
        #expect(throws: (any Error).self) { try LightingAnalysis.read(Data()) }
        #expect(throws: (any Error).self) { try LightingAnalysis.read(Data("CPL1 not one".utf8)) }
        #expect(throws: (any Error).self) { try LightingAnalysis.read(data.prefix(data.count / 2)) }
        var longer = data
        longer.replaceSubrange(4..<8, with: [0xff, 0xff, 0xff, 0x7f])
        #expect(throws: (any Error).self) { try LightingAnalysis.read(longer) }
    }

    /// Written by another program, a layer may give only what differs from the panel's own, and nothing read.
    @Test func aLayerWrittenByHandIsReadWhenItIsMadeOrShown() async throws {
        let json = #"{"relight": {"lamps": [{"position": [20, 20], "strength": 80}], "softness": 30}}"#
        var lighting = try JSONDecoder().decode(LightingLayerSettings.self, from: Data(json.utf8))
        #expect(lighting.relight.lamps.count == 1 && lighting.relight.strength == 80 && lighting.relight.softness == 30)
        #expect(lighting.relight.height == RelightLamp().height && lighting.relight.depth == RelightSettings().depth)
        #expect(lighting.analysis == nil && lighting.place == nil && lighting.isValid)
        let session = try session()
        let before = try await picture(session)
        session.addAdjustment(.lighting, opensEditor: false)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment)
        adjustment.lighting = lighting
        session.updateAdjustment(id, value: adjustment)
        // Made into a picture before anything read it, it is read there.
        #expect(try level(try await picture(session), 60, 45) > level(before, 60, 45) + 8)
        let steps = session.history.undoCount
        await session.readLightingLayers()
        lighting = try #require(session.activeLayer?.adjustment?.lightingSettings)
        #expect(lighting.analysis != nil && session.history.undoCount == steps, "reading is not a step")
    }

    /// The canvas lays its frame out with rows running down, the other way up from the images Core Image is given elsewhere:
    /// the slopes the light falls on turn with it.
    @Test func theCanvasLightsAsTheExportDoes() throws {
        let image = try cutOut()
        var adjustment = LayerAdjustment(kind: .lighting)
        adjustment.lighting = LightingLayerSettings(canvas: CGSize(width: 200, height: 150))
        adjustment.lighting.relight.position = CGPoint(x: 30, y: 20)
        adjustment.lighting.analysis = try LightingAnalysis.reading(image, settings: adjustment.lighting.relight)
        let exported = try adjustment.apply(image, document: CGSize(width: 200, height: 150))
        let turned = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 150)
        let frame = CIImage(cgImage: image).transformed(by: turned)
        let lit = try #require(GPUAdjustment.apply(adjustment, to: frame, scale: 1, mapping: .identity,
                                                   document: CGSize(width: 200, height: 150)))
        let shown = try PixelAdjust.render(lit.transformed(by: turned), width: 200, height: 150, isMask: false)
        #expect(try most(exported, shown) <= 3)
        #expect(try level(exported, 60, 45) > level(exported, 140, 105) + 16)
    }

    @Test func itGoesAlongWithTheCanvasAndToOtherPhotosWithoutWhatWasRead() throws {
        var adjustment = LayerAdjustment(kind: .lighting)
        adjustment.lighting = LightingLayerSettings(canvas: CGSize(width: 200, height: 100))
        adjustment.lighting.relight.position = CGPoint(x: 50, y: 20)
        adjustment.lighting.analysis = try LightingAnalysis.reading(try cutOut(200, 100), settings: adjustment.lighting.relight)
        let moved = adjustment.moved(by: CanvasMove(CGAffineTransform(translationX: 10, y: -5)), canvas: CGSize(width: 200, height: 100))
        #expect(moved.lighting.relight.position == CGPoint(x: 60, y: 15))
        #expect(moved.lighting.place == CGAffineTransform(a: 200, b: 0, c: 0, d: 100, tx: 10, ty: -5))
        #expect(moved.lighting.analysis === adjustment.lighting.analysis && moved.isValid)

        let carried = try #require(ProjectWorkspace.carried(adjustment, from: CGSize(width: 200, height: 100), to: CGSize(width: 100, height: 300)))
        #expect(carried.lighting.analysis == nil && carried.lighting.place == nil && carried.isValid)
        #expect(carried.lighting.relight.position == CGPoint(x: 25, y: 60))
    }

    /// What `get_project` gives and `set_adjustment` takes back.
    @Test func theAutomationSetsItAndKeepsWhatWasRead() throws {
        var adjustment = LayerAdjustment(kind: .lighting)
        adjustment.lighting = LightingLayerSettings(canvas: CGSize(width: 200, height: 150))
        adjustment.lighting.analysis = try LightingAnalysis.reading(try cutOut(), settings: adjustment.lighting.relight)
        let value = try EditorAutomation.mergedAdjustment(adjustment, with: ["lightingSettings": ["relight": ["softness": 70]]])
        #expect(value.lighting.relight.softness == 70)
        #expect(value.lighting.relight.lamps == adjustment.lighting.relight.lamps)
        #expect(value.lighting.analysis === adjustment.lighting.analysis)
        #expect(throws: (any Error).self) {
            try EditorAutomation.mergedAdjustment(adjustment, with: ["lightingSettings": ["relight": ["softness": 700]]])
        }
    }
}
