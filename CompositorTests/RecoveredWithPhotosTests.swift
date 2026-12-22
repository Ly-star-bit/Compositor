import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// Recovered work and photos opened together share the row of tabs: neither may take the other's place, and no copy is
/// written while a photo's sheet is up.
@MainActor
struct RecoveredWithPhotosTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RecoveredWithPhotosTests-\(UUID())", isDirectory: true)

    private func run() throws -> (ProjectWorkspace, ProjectAutosave) {
        let workspace = ProjectWorkspace()
        let store = RecoveryStore(folder: folder.appendingPathComponent("Recovery", isDirectory: true), availableSpace: { _ in .max })
        let autosave = workspace.startAutosave(in: store, defaults: try #require(UserDefaults(suiteName: "CompositorRecoveredWithPhotosTests")))
        autosave.pointerIsDown = { false }
        return (workspace, autosave)
    }
    private func picture(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.moveItem(at: ImageImportTests().fixture(.png), to: url)
        return url
    }
    private func broken() throws -> URL {
        let url = folder.appendingPathComponent("Broken.png")
        try Data("not a picture".utf8).write(to: url)
        return url
    }
    /// A run that ended with a photo changed and not saved.
    private func leaveWorkBehind() async throws {
        let (workspace, autosave) = try run()
        await workspace.receive([try picture("Lost.png")])
        workspace.current.session.document?.photo = PhotoMetadata(properties: [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "X100"]])
        workspace.current.session.addBlankLayer()
        #expect(await autosave.copyChanged())
    }

    @Test func recoveredWorkAndOpenedPhotosKeepTheirOwnTabs() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await leaveWorkBehind()
        let (workspace, autosave) = try run()
        await autosave.findLeftBehind()
        #expect(await autosave.recover(try #require(autosave.recovered.first)) == nil)
        #expect(workspace.tabs.map(\.title) == ["Lost"], "in place of the empty tab")
        let recovered = workspace.current
        // Opened after it: a photo, and a file that leaves no tab.
        await workspace.receive([try broken(), try picture("New.png")])
        #expect(workspace.tabs.map(\.title) == ["Lost", "New"])
        #expect(workspace.tabs[0] === recovered && recovered.session.document?.layers.count == 2 && recovered.session.isModified)
        #expect(recovered.session.document?.photo?.summary.contains("X100") == true, "the camera data came back too")
        #expect(recovered.session.filterMemory === workspace.tabs[1].session.filterMemory, "and filter settings go on from one to the other")
    }

    @Test func aPhotoOpenedFirstStaysBesideWhatIsRecovered() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await leaveWorkBehind()
        let (workspace, autosave) = try run()
        await autosave.findLeftBehind()
        await workspace.receive([try picture("New.png")])
        #expect(await autosave.recover(try #require(autosave.recovered.first)) == nil)
        #expect(workspace.tabs.map(\.title) == ["New", "Lost"] && workspace.tabs[0].session.document != nil)
    }

    /// Camera Raw, opened on the first of two photos, holds the second back; recovering and copying wait for it as well.
    @Test func nothingIsCopiedOrRecoveredUnderCameraRaw() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await leaveWorkBehind()
        let (workspace, autosave) = try run()
        await autosave.findLeftBehind()
        await workspace.receive([try picture("New.png")])
        let session = workspace.current.session
        session.beginFilter(.cameraRaw)
        #expect(session.filterEdit != nil && !session.isBetweenEdits)
        let copy = try #require(autosave.recovered.first)
        #expect(await autosave.recover(copy) != nil && workspace.tabs.count == 1)
        session.cancelFilter()
        #expect(session.isBetweenEdits)
        #expect(await autosave.recover(copy) == nil && workspace.tabs.count == 2)
        // The export dialog and the files it writes hold copies back as any project operation does.
        session.isProjectBusy = true
        #expect(!session.isBetweenEdits)
        session.isProjectBusy = false
    }
}
