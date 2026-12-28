import AppKit
import Testing
@testable import Compositor

/// Frequency Separation seen before it's made.
@MainActor struct FrequencyPreviewTests {
    private func photo() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 300, height: 360)
        let image = try FaceLiquifyTests.photo(width: 300, height: 360)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    private func ready(_ session: EditorSession) async throws -> FrequencyPreviewModel {
        guard case .frequency(let model) = session.panelEdit else { throw ExportError.render }
        for _ in 0..<1000 where model.isPreparing || model.low == nil { try await Task.sleep(for: .milliseconds(10)) }
        return model
    }

    @Test func theLayersAreMadeAtTheRadiusChosen() async throws {
        let session = try photo(), layers = try #require(session.document?.layers.count), steps = session.history.undoCount
        var chosen: (radius: Double, isAuto: Bool)?, isMade = false
        session.beginFrequencyPreview(chosen: { chosen = ($0, $1) }, made: { isMade = true })
        let model = try await ready(session)
        #expect(model.low != nil && model.high != nil && model.error == nil && !session.canEditLayers)
        model.changeRadius(to: 7.5)
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(10)) }
        await session.commitFrequencyPreview()
        #expect(session.panelEdit == nil && session.brushError == nil && isMade)
        #expect(chosen?.radius == 7.5 && chosen?.isAuto == false)
        #expect((session.document?.layers.count ?? 0) > layers && session.retouchLayer(marked: PortraitRetouchNames.frequencyMark) != nil)
        #expect(session.history.undoCount == steps + 1, "one step")
    }

    /// Another layer clicked while the panel is open: the pair is made over the photo it showed.
    @Test func thePairIsForThePhotoInThePreview() async throws {
        let session = try photo(), id = try #require(session.activeLayerID)
        let other = try FaceLiquifyTests.photo(width: 300, height: 360)
        session.insert(ImportedImage(image: other, thumbnail: other, name: "Other"))
        let above = try #require(session.activeLayerID)
        session.selectLayer(id)
        session.beginFrequencyPreview()
        _ = try await ready(session)
        session.selectLayer(above)
        await session.commitFrequencyPreview()
        let layers = try #require(session.document?.layers.map(\.id)), photo = try #require(layers.firstIndex(of: id)), last = try #require(layers.firstIndex(of: above))
        #expect(last > photo + 1 && last == layers.count - 1)
    }

    /// What is in the way is said before a radius is chosen, and what was said before doesn't make a success a failure.
    @Test func whatIsInTheWayIsSaidAtOnce() async throws {
        let session = try photo()
        session.setLayerOpacity(0.5)
        session.beginFrequencyPreview()
        #expect(session.panelEdit == nil && session.brushError != nil)
        session.setLayerOpacity(1)
        var isMade = false
        session.beginFrequencyPreview(made: { isMade = true })
        _ = try await ready(session)
        await session.commitFrequencyPreview()
        #expect(isMade && session.brushError == nil)
        session.beginFrequencyPreview()
        #expect(session.panelEdit == nil && session.notice != nil, "the pair is there already")
    }

    @Test func cancelLeavesNothing() async throws {
        let session = try photo(), layers = session.document?.layers, steps = session.history.undoCount
        session.beginFrequencyPreview()
        let model = try await ready(session)
        // A click in the field and out of it gives back the number it shows.
        model.changeRadius(to: (model.radius * 10).rounded() / 10 + 0.01)
        #expect(!model.isManual)
        session.cancelPanelEdit()
        #expect(session.panelEdit == nil && session.document?.layers == layers && session.history.undoCount == steps && session.canEditLayers)
    }
}
