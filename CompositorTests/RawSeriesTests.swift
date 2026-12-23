import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Several RAW files opened or imported together: one Develop sheet can settle them all.
@MainActor @Suite(.serialized)
struct RawSeriesTests {
    private func inFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RawSeriesTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }
    /// Shots in different light, so each has a white balance of its own.
    private func shots(_ count: Int, in folder: URL) throws -> [URL] {
        try (1...count).map { number in
            let url = folder.appendingPathComponent("Shot \(number).dng")
            try SyntheticRAW.write(to: url, neutral: (Int32(35 + 10 * number), 100))
            return url
        }
    }
    /// Waits for a sheet on `session`; nil when none comes up before `done` says all is in.
    private func sheet(on session: @MainActor () -> EditorSession, unless done: @MainActor () -> Bool = { false }) async throws
        -> (url: URL, settings: RawDevelopSettings, raws: RawSeries)? {
        for _ in 0..<1_000 {
            if let develop = session().rawDevelop, session().showsRawDevelop, !session().rawImporting { return develop }
            if done() { return nil }
            try await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }
    private func bytes(_ image: CGImage?) -> Data? { image?.dataProvider?.data as Data? }

    @Test func settingsForTheRestLeaveWhatWasAsShot() {
        var shot = RawDevelopSettings(temperature: 5200, tint: 4, noiseReduction: 0.2, asShotTemperature: 5200, asShotTint: 4, asShotNoiseReduction: 0.2,
                                      supportsNoiseReduction: true, supportsLensCorrection: true, supportsHighlightRecovery: true)
        let other = RawDevelopSettings(temperature: 3100, tint: -9, noiseReduction: 0.6, lensCorrection: true, asShotTemperature: 3100, asShotTint: -9,
                                       asShotNoiseReduction: 0.6, asShotLensCorrection: true, supportsNoiseReduction: true, supportsLensCorrection: true)
        shot.exposure = 0.7
        shot.boost = 0.5
        var expected = other
        expected.exposure = 0.7
        expected.boost = 0.5
        #expect(shot.onAnotherPhoto(other) == expected, "its white balance, noise reduction and lens correction are its own")
        // Changed, they go on: the white balance as one, and only what the other file offers.
        shot.tint = 10
        shot.noiseReduction = 0
        shot.highlightRecovery = true
        expected.temperature = 5200
        expected.tint = 10
        expected.noiseReduction = 0
        #expect(shot.onAnotherPhoto(other) == expected)
    }

    @Test func oneSheetSettlesThePhotosOpenedAsTabs() async throws {
        try await inFolder { folder in
            let urls = try shots(3, in: folder)
            let workspace = ProjectWorkspace()
            var isDone = false
            let opening = Task { await workspace.receive(urls); isDone = true }
            let first = try #require(try await sheet(on: { workspace.current.session }))
            #expect(first.url == urls[0] && first.raws.waiting == 2)
            var settings = first.settings
            settings.exposure = 0.7
            workspace.current.session.finishRawDevelop(settings, forTheRest: true)
            let another = try await sheet(on: { workspace.current.session.rawImporting ? EditorSession() : workspace.current.session }, unless: { isDone })
            #expect(another == nil, "no sheet for the others")
            if another != nil { opening.cancel(); workspace.current.session.finishRawDevelop(nil); return }
            await opening.value
            #expect(workspace.tabs.map(\.title) == ["Shot 1", "Shot 2", "Shot 3"])
            #expect(Set(urls.compactMap { RawImporter.asShot($0)?.temperature }).count == 3, "each has a white balance of its own")
            for (tab, url) in zip(workspace.tabs, urls) {
                var expected = try #require(RawImporter.asShot(url))
                expected.exposure = 0.7
                #expect(bytes(tab.session.activeLayer?.asset?.deep) == bytes(try RawImporter.layer(url, settings: expected).deep), "\(tab.title)")
            }
        }
    }

    @Test func aCancelledPhotoLeavesTheRestTheirSheets() async throws {
        try await inFolder { folder in
            _ = try shots(3, in: folder)
            let session = EditorSession()
            var isDone = false
            // A folder of them comes in as layers.
            let importing = Task { await session.importImages([folder]); isDone = true }
            let first = try #require(try await sheet(on: { session }))
            #expect(first.raws.waiting == 2)
            session.finishRawDevelop(nil, forTheRest: true)
            let second = try #require(try await sheet(on: { session }))
            #expect(second.url.lastPathComponent == "Shot 2.dng" && second.raws.waiting == 1)
            #expect(second.settings.isAsShot)
            session.finishRawDevelop(second.settings, forTheRest: true)
            #expect(try await sheet(on: { session }, unless: { isDone }) == nil)
            await importing.value
            #expect(session.document?.layers.map(\.name) == ["Shot 2", "Shot 3"] && session.importError == nil)
        }
    }

    /// Dropped files arrive as an item each.
    @Test func photosDroppedOnTheCanvasKnowOfEachOther() async throws {
        try await inFolder { folder in
            let urls = try shots(2, in: folder)
            let workspace = ProjectWorkspace(), session = workspace.current.session
            session.createDocument(width: 600, height: 400)
            let providers = try urls.map { try #require(NSItemProvider(contentsOf: $0)) }
            var isDone = false
            let importing = Task { await workspace.receiveProviders(providers, into: workspace.current.id); isDone = true }
            let first = try #require(try await sheet(on: { session }))
            #expect(first.raws.waiting == 1)
            session.finishRawDevelop(first.settings, forTheRest: true)
            #expect(try await sheet(on: { session }, unless: { isDone }) == nil)
            await importing.value
            #expect(session.document?.layers.suffix(2).map(\.name) == ["Shot 1", "Shot 2"] && workspace.tabs.count == 1)
        }
    }
}
