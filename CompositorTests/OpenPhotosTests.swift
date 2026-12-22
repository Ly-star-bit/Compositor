import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// File › Open… with projects and photos picked together: each in a tab of its own, one after another.
@MainActor
struct OpenPhotosTests {
    private func inFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OpenPhotosTests-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }
    private func picture(_ name: String, in folder: URL, width: Int = 30) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.moveItem(at: ImageImportTests().fixture(.png), to: url)
        return url
    }

    @Test func projectsAndPhotosEachGetATab() async throws {
        try await inFolder { folder in
            let session = EditorSession()
            session.createDocument(width: 70, height: 50)
            let project = folder.appendingPathComponent("Saved.comp")
            try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: project)
            let photos = [try picture("One.png", in: folder), try picture("Two.png", in: folder)]
            let raw = folder.appendingPathComponent("Three.dng")
            try SyntheticRAW.write(to: raw)

            let workspace = ProjectWorkspace()
            workspace.current.session.confirmRawDevelop = { _, asShot in asShot }
            await workspace.receive([raw, photos[0], project, photos[1]])
            #expect(workspace.tabs.map(\.title) == ["Three", "One", "Saved", "Two"])
            #expect(workspace.tabs.allSatisfy { $0.session.document != nil && $0.session.importError == nil })
            #expect(workspace.tabs[2].session.projectURL != nil && workspace.tabs[1].session.projectURL == nil)
            #expect(workspace.current === workspace.tabs[3] && !workspace.isManaging)
            #expect(workspace.tabs[0].session.activeLayer?.asset?.deep != nil, "developed, at 16 bits")
        }
    }

    @Test func whatCantBeOpenedLeavesNoEmptyTabAndSaysWhy() async throws {
        try await inFolder { folder in
            let good = try picture("Good.png", in: folder)
            let broken = folder.appendingPathComponent("Broken.png"), worse = folder.appendingPathComponent("Worse.jpg")
            for url in [broken, worse] { try Data("not a picture".utf8).write(to: url) }
            let workspace = ProjectWorkspace()
            await workspace.receive([good, broken, worse])
            #expect(workspace.tabs.map(\.title) == ["Good"])
            let message = try #require(workspace.current.session.importError)
            #expect(message.contains("Broken.png") && message.contains("Worse.jpg"))
            #expect(workspace.current.session.document?.layers.count == 1)

            // With nothing open, the empty tab is all there is, and stays.
            let empty = ProjectWorkspace()
            await empty.receive([broken])
            #expect(empty.tabs.count == 1 && empty.current.session.document == nil && empty.current.session.importError != nil)
        }
    }

    @Test func aPhotoWaitsForCameraRawOpenedOnTheOneBefore() async throws {
        try await inFolder { folder in
            let raw = folder.appendingPathComponent("First.dng"), next = try picture("Next.png", in: folder)
            try SyntheticRAW.write(to: raw)
            let workspace = ProjectWorkspace(), first = workspace.current
            let opening = Task { await workspace.receive([raw, next]) }
            for _ in 0..<1_000 where !first.session.showsRawDevelop { try await Task.sleep(for: .milliseconds(10)) }
            let asShot = try #require(first.session.rawDevelop?.settings)
            first.session.finishRawDevelop(asShot, openingCameraRaw: true)
            for _ in 0..<1_000 where first.session.filterEdit == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(first.session.filterEdit?.kind == .cameraRaw)
            try await Task.sleep(for: .milliseconds(100))
            #expect(workspace.tabs.count == 1 && workspace.current === first, "the next photo doesn't take the panel away")
            first.session.cancelFilter()
            await opening.value
            #expect(workspace.tabs.map(\.title) == ["First", "Next"])
        }
    }

    @Test func aRAWsCameraDataIsKeptToo() async throws {
        try await inFolder { folder in
            let raw = folder.appendingPathComponent("Shot.dng")
            try SyntheticRAW.write(to: raw, artist: "Li Si")
            let session = EditorSession()
            session.confirmRawDevelop = { _, asShot in asShot }
            await session.importImages([raw])
            let photo = try #require(session.document?.photo)
            #expect(photo[.tiff, kCGImagePropertyTIFFModel] == .text("Canon EOS 5D Mark III") && photo[.tiff, kCGImagePropertyTIFFArtist] == .text("Li Si"))
            #expect(photo[.exif, kCGImagePropertyExifLensModel] == .text("Test 85mm F1.8") && photo[.exif, kCGImagePropertyExifFNumber] == .number(2.8))
            let data = try await ImageExporter.shared.pngData(try #require(session.projectSnapshot()))
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let exif = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:05:01 18:30:12")
        }
    }

    /// Open Project's key, remapped before the command opened photos too, still opens.
    @Test func aRemappedOpenKeyIsKept() throws {
        let suite = "OpenPhotosTests-\(UUID())", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let saved = ["Menus:Open Project": ShortcutChord("p", 3)]
        defaults.set(try JSONEncoder().encode(saved), forKey: "keyboardShortcuts.v1")
        #expect(ShortcutSettings(defaults: defaults).menu("o", modifiers: .command) == ShortcutChord("p", 3))
    }
}
