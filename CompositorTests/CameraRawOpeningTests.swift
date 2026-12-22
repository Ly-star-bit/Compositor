import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What the Camera Raw Filter opens with on a photo it has been used on: its defaults over a grade that is in the pixels, and
/// the grade itself where it was undone.
@MainActor struct CameraRawOpeningTests {
    private func gray(_ level: CGFloat = 0.4) throws -> CGImage {
        let context = try BrushRaster.context(width: 16, height: 16, mask: false)
        context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        return try #require(context.makeImage())
    }
    private func session() throws -> EditorSession {
        let session = EditorSession(), image = try gray()
        session.createDocument(width: 16, height: 16)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        return session
    }
    private func level(_ session: EditorSession) throws -> Int {
        let context = try BrushRaster.copy(try #require(session.activeLayer?.asset?.image))
        return Int(try #require(context.data).assumingMemoryBound(to: UInt8.self)[0])
    }
    private func apply(_ session: EditorSession, _ change: (inout CameraRawSettings) -> Void = { _ in }) async throws {
        session.beginFilter(.cameraRaw)
        var settings = try #require(session.filterEdit).settings
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: false)
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.brushError == nil)
    }
    private func opened(_ session: EditorSession) throws -> CameraRawSettings {
        session.beginFilter(.cameraRaw)
        defer { session.cancelFilter() }
        return try #require(session.filterEdit).settings.cameraRaw
    }

    /// Exposure +1 and OK, then only OK: each used to put +1 on again, and 102 went to 154, 203, 234.
    @Test func okAgainDoesNotPutTheGradeOnAgain() async throws {
        let session = try session()
        #expect(try level(session) == 102)
        try await apply(session) { $0.exposure = 1 }
        let once = try level(session), steps = session.history.undoCount
        #expect(abs(once - 154) <= 2)
        for _ in 0..<2 {
            try await apply(session)
            #expect(try level(session) == once && session.history.undoCount == steps)
        }
        #expect(session.lastCameraRaw?.exposure == 1, "closing it with nothing set applied nothing")
        #expect(try opened(session) == CameraRawSettings())
    }

    @Test func aGradeThatWasUndoneIsOpenedAgain() async throws {
        let session = try session()
        try await apply(session) { $0.exposure = 1 }
        try await apply(session) { $0.contrast = 40 }
        #expect(try opened(session) == CameraRawSettings())
        // One back: the pixels Contrast was put on.
        session.undo()
        #expect(try opened(session).contrast == 40 && opened(session).exposure == 0)
        // Two back: those Exposure was.
        session.undo()
        #expect(try opened(session).exposure == 1 && opened(session).contrast == 0)
        // And forward again, each is in the pixels.
        session.redo()
        #expect(try opened(session).contrast == 40)
        session.redo()
        #expect(try opened(session) == CameraRawSettings())
    }

    /// The same on a 16-bit layer, which keeps its depth through it.
    @Test func a16BitLayerOpensTheSameWay() async throws {
        let context = try DeepLayer.context(width: 16, height: 16)
        let values = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for at in 0..<16 * 16 * 4 { values[at] = at % 4 == 3 ? 65535 : 26000 + UInt16(at) }
        let session = EditorSession()
        session.createDocument(width: 16, height: 16)
        session.insert(try DeepLayer.wideAsset(try #require(context.makeImage()), name: "Deep"))
        func depth() throws -> Bool { try DeepLayer.flattened(try #require(session.activeLayer?.asset)) != nil }
        #expect(try depth())
        try await apply(session) { $0.exposure = 1 }
        #expect(try depth() && opened(session) == CameraRawSettings())
        session.undo()
        #expect(try depth() && opened(session).exposure == 1)
    }

    @Test func goingOnFromAnUndoneGradeKeepsTheNewOne() async throws {
        let session = try session()
        try await apply(session) { $0.exposure = 1 }
        session.undo()
        try await apply(session) { $0.exposure += 0.5 }
        session.undo()
        #expect(try opened(session).exposure == 1.5)
        // Set back to nothing and closed with OK, there's nothing left to open with.
        try await apply(session) { $0 = CameraRawSettings() }
        #expect(try opened(session) == CameraRawSettings())
    }

    @Test func otherPixelsOpenAtTheDefaults() async throws {
        let session = try session()
        try await apply(session) { $0.exposure = 1 }
        session.undo()
        // Changed since, they aren't the pixels it was put on.
        session.beginFilter(.gaussianBlur)
        await session.commitFilter()
        #expect(try opened(session) == CameraRawSettings())
        session.undo()
        #expect(try opened(session).exposure == 1)
        // Another layer, though it holds the same picture.
        session.duplicateActiveLayer()
        #expect(try opened(session) == CameraRawSettings())
    }

    /// Last Applied puts back, whole, what OK applied here last, as one step the panel can take back.
    @Test func lastAppliedIsOneClickAway() async throws {
        let session = try session()
        #expect(session.lastCameraRaw == nil)
        try await apply(session) { $0.exposure = 1; $0.temperature = 20; $0.geometry.rotate = 3 }
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        edit.setShows(.light, false)
        session.applyLastCameraRaw()
        #expect(edit.settings.cameraRaw.exposure == 1 && edit.settings.cameraRaw.temperature == 20 && edit.settings.cameraRaw.geometry.rotate == 3)
        #expect(edit.shows(.light) && session.previousCameraRaw == nil, "Previous Settings is still another photo's")
        session.undoFilterChange()
        #expect(edit.settings.cameraRaw == CameraRawSettings())
        session.cancelFilter()
    }

    /// Last Filter repeats the grade over the pixels that have it, as it always has.
    @Test func lastFilterStillRepeats() async throws {
        let session = try session()
        try await apply(session) { $0.exposure = 1 }
        await session.repeatLastFilter()
        #expect(abs(try level(session) - 203) <= 2)
    }

    @Test func aLayerOpensWithItsOwnSettings() async throws {
        let session = try session()
        try await apply(session) { $0.exposure = 1 }
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment?.kind == .cameraRaw })
        session.document?.layers[index].adjustment?.cameraRaw.contrast = 35
        let id = try #require(session.document?.layers[index].id)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        let edit = try #require(session.filterEdit)
        #expect(session.editsCameraRawLayer && edit.settings.cameraRaw.contrast == 35 && edit.settings.cameraRaw.exposure == 0)
        session.applyLastCameraRaw()
        #expect(edit.settings.cameraRaw.exposure == 1 && edit.settings.cameraRaw.contrast == 0)
        session.cancelFilter()
        #expect(session.document?.layers[index].adjustment?.cameraRaw.contrast == 35)
    }
}
