import AppKit
import Testing
@testable import Compositor

/// Where Camera Raw's parts meet: masks on a layer clipped to another, the comparison under a second Camera Raw layer, lens
/// profiles in a layer, and what a layer leaves for the next photo.
@MainActor struct CameraRawTogetherTests {
    /// A photo of 200 × 120 at 60, 40 in a document of 320 × 240: dark on its left, light on its right.
    private static func clipped() async throws -> (EditorSession, layer: UUID) {
        let context = try BrushRaster.context(width: 200, height: 120, mask: false)
        for (x, gray) in [(0, 0.2), (100, 0.8)] {
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 100, height: 120))
        }
        let image = try #require(context.makeImage()), session = EditorSession()
        session.createDocument(width: 320, height: 240)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        let photo = try #require(session.document?.layers.last?.id), index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].transform = LayerTransform(origin: CGPoint(x: 60, y: 40), size: CGSize(width: 200, height: 120))
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let id = try #require(session.activeLayerID)
        session.document?.layers[index + 1].maskSourceID = photo
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        try #require(session.editsCameraRawLayer)
        return (session, id)
    }

    @Test func aRangeMaskOnAClippedLayerLiesWhereThePhotoDoes() async throws {
        let (session, id) = try await Self.clipped()
        // The panel works on the photo's box alone.
        #expect(session.filterEdit?.previewSource.width == 200)
        await session.makeCameraRawMask(.luminance)
        await session.settleCameraRawMask()
        #expect(session.cameraRawMaskEdit?.message == nil)
        let mask = try #require(session.document?.layers.first { $0.id == id }?.mask?.asset.image)
        try #require(mask.width == 320 && mask.height == 240)
        let pixels = try BrushRaster.context(width: 320, height: 240, mask: true)
        BrushRaster.draw(mask, in: CGRect(x: 0, y: 0, width: 320, height: 240), mask: true, context: pixels)
        let data = try #require(pixels.data).assumingMemoryBound(to: UInt8.self)
        func value(_ x: Int, _ y: Int) -> UInt8 { data[y * pixels.bytesPerRow + x] }
        #expect(value(100, 100) == 0 && value(220, 100) == 255, "dark \(value(100, 100)), light \(value(220, 100))")
        #expect(value(220, 20) == 0 && value(220, 200) == 0 && value(300, 100) == 0)
        // A color picked from the canvas is the one under the pointer there.
        await session.makeCameraRawMask(.color)
        session.sampleCameraRawMaskColor(at: CGPoint(x: 220, y: 100))
        for _ in 0..<200 where session.cameraRawMaskEdit?.recipe.shape?.kind != .color { try await Task.sleep(for: .milliseconds(5)) }
        #expect(abs((session.cameraRawMaskEdit?.recipe.shape?.color.red ?? 0) - 0.8) < 0.01)
        session.cancelFilter()
    }

    /// Each side of the split has a second Camera Raw layer over it, worked out for what lies under it there.
    @Test(.enabled(if: GPUCanvasRenderer.shared != nil)) func bothSidesAreExactUnderAnotherCameraRawLayer() async throws {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 500, height: 400), backingScale: 2, documentSize: nil)
        session.createDocument(width: 600, height: 440)
        let image = try CameraRawCompareTests.pattern(600, 440)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let id = try #require(session.activeLayerID)
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let top = try #require(session.document?.layers.indices.last)
        session.document?.layers[top].adjustment?.cameraRaw.contrast = 60
        session.document?.layers[top].adjustment?.cameraRaw.shadows = 70
        session.activeLayerID = id
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit), canvas = CameraRawCompareTests.canvas(session)
        var settings = edit.settings
        settings.cameraRaw.exposure = 1.1
        session.updateFilter(settings, preview: true)
        try await CameraRawCompareTests.settle(edit)
        func settled() async throws -> CameraRawCompareTests.Frame {
            for _ in 0..<300 {
                _ = try CameraRawCompareTests.frame(canvas, gpu: true)
                if canvas.adjustmentsSettled { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(canvas.adjustmentsSettled)
            return try CameraRawCompareTests.frame(canvas, gpu: true)
        }
        let after = try await settled()
        edit.compare.split = .vertical
        let both = try await settled(), line = edit.compare.divider(in: try #require(session.cameraRawCompareArea)) * 2
        // Settled, neither side makes the other work again.
        let made = session.cameraRawPictures.made
        for _ in 0..<20 { _ = try CameraRawCompareTests.frame(canvas, gpu: true); try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.cameraRawPictures.made == made && canvas.adjustmentsSettled)
        edit.compare = CameraRawCompare()
        session.finishAdjustmentEditing(commit: false)
        session.document?.layers.removeAll { $0.id == id }
        let without = try await settled()
        let (first, second) = CGRect(x: 0, y: 0, width: 1000, height: 800).divided(atDistance: line, from: .minXEdge)
        #expect(after.difference(without, in: first) > 40)
        let (one, two) = (both.difference(without, in: first), both.difference(after, in: second))
        #expect(one <= 2 && two <= 2, "before off by \(one), after by \(two)")
    }

    @Test func aLayersLensIsTheSameOnTheCanvasAndInAnExport() async throws {
        let session = EditorSession()
        session.viewport.resize(to: CGSize(width: 300, height: 220), backingScale: 2, documentSize: nil)
        session.createDocument(width: 600, height: 440)
        let image = try CameraRawCompareTests.pattern(600, 440)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let index = try #require(session.document?.layers.indices.last)
        var raw = CameraRawSettings()
        raw.optics.enableLensProfile = true
        raw.optics.lens = CameraRawLensProfile(maker: "A", model: "B", name: "B", focal: 24, aperture: 4, distortion: [0, -0.12, 0, 0], vignetting: [-0.3, 0, 0])
        raw.exposure = 0.4
        session.document?.layers[index].adjustment?.cameraRaw = raw
        #expect(session.document?.layers[index].adjustment?.isValid == true)
        let export = try SnapshotCompositor.composite(try #require(session.projectSnapshot()))
        let filtered = try raw.apply(image)
        let (a, b) = (try BrushRaster.copy(export), try BrushRaster.copy(filtered)), source = try BrushRaster.copy(image)
        func difference(_ one: CGContext, _ two: CGContext) -> Int {
            let (p, q) = (one.data!.assumingMemoryBound(to: UInt8.self), two.data!.assumingMemoryBound(to: UInt8.self))
            return (0..<one.bytesPerRow * one.height).reduce(0) { max($0, abs(Int(p[$1]) - Int(q[$1]))) }
        }
        #expect(difference(a, b) <= 1 && difference(a, source) > 40)
        _ = CanvasView(session: session)
        let saved = try JSONDecoder().decode(LayerAdjustment.self, from: JSONEncoder().encode(session.document!.layers[index].adjustment!))
        #expect(saved.cameraRaw == raw && saved.needsVersion28)
    }

    @Test func aLayersSettingsAreThereForTheNextPhotoButNotForLastFilter() async throws {
        let (session, _) = try await Self.clipped()
        var settings = try #require(session.filterEdit).settings
        settings.cameraRaw.exposure = 0.7
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.filterMemory.lastFilter == nil)
        #expect(session.lastCameraRaw?.exposure == 0.7)
        #expect(session.filterMemory.previousGrade(for: UUID())?.exposure == 0.7)
    }

    /// A lens picked for one photo isn't put on another taken with a different one.
    @Test func aGradeTakesTheLensOfThePhotoItGoesOn() async throws {
        let profiles = try #require(await LensProfiles.load())
        func photo(_ lens: String) -> LensPhoto { LensPhoto(maker: "Canon", model: "Canon EOS 5D Mark II", lens: lens, focal: 50, aperture: 4) }
        let own = photo("EF50mm f/1.8 STM"), measured = try #require(profiles.profile(of: own, profiles.match(own)))
        var raw = CameraRawSettings()
        raw.exposure = 0.5
        raw.optics.enableLensProfile = true
        raw.optics.lens = CameraRawLensProfile(maker: "A", model: "B", name: "B", focal: 24, aperture: 4, distortion: [0, -0.12, 0, 0])
        #expect(raw.withLens(of: own).optics.lens == measured && raw.withLens(of: own).optics.enableLensProfile)
        let unknown = raw.withLens(of: photo("Homemade 51mm f/9"))
        #expect(unknown.optics.lens == nil && !unknown.optics.enableLensProfile && unknown.exposure == 0.5)
        // A camera that says nothing of the lens on it, or no metadata: the one picked by hand stays.
        #expect(raw.withLens(of: photo("")) == raw && raw.withLens(of: nil) == raw)
        // Through the panel: Previous Settings, and a preset that is then the one in use.
        let (session, _) = try await Self.clipped()
        session.document?.photo = PhotoMetadata(properties: [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "Canon EOS 5D Mark II"] as [CFString: Any],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "EF50mm f/1.8 STM", kCGImagePropertyExifFocalLength: 50.0,
                                             kCGImagePropertyExifFNumber: 4.0] as [CFString: Any]])
        session.filterMemory.remember(raw, inLayerOf: UUID())
        session.applyPreviousCameraRaw()
        #expect(session.filterEdit?.settings.cameraRaw.optics.lens?.model == measured.model && session.filterEdit?.settings.cameraRaw.exposure == 0.5)
        let preset = CameraRawPreset(name: "Lens", sections: [.optics], settings: raw)
        session.applyCameraRawPreset(preset)
        #expect(session.filterEdit?.settings.cameraRaw.optics.lens?.model == measured.model)
        #expect(session.cameraRawPresetInUse?.preset.name == "Lens")
        session.cancelFilter()
        #expect(session.filterMemory.repeating(.cameraRaw, FilterSettings(), in: UUID(), photo: own).cameraRaw.optics.lens == nil, "nothing to run again")
    }

    @Test func openingThePanelAndPressingOKIsNoStep() async throws {
        let (session, id) = try await Self.clipped()
        let before = session.document, steps = session.history.undoCount
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.adjustmentEditingID == nil)
        #expect(session.document == before && session.history.undoCount == steps)
        #expect(session.document?.layers.first { $0.id == id }?.adjustment?.cameraRawSettings == nil)
    }
}
