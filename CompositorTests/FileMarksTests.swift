import AppKit
import Testing
@testable import Compositor

@MainActor
struct FileMarksTests {
    private let made = Date(timeIntervalSince1970: 1_500_000_000)
    private let tags = "com.apple.metadata:_kMDItemUserTags", comment = "com.apple.metadata:kMDItemFinderComment"

    private func inFolder(_ perform: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FileMarks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await perform(folder)
    }

    private func mark(_ url: URL) throws {
        for name in [tags, comment] {
            let value = Array(name.utf8)
            try #require(setxattr(url.path, name, value, value.count, 0, 0) == 0)
        }
        try FileManager.default.setAttributes([.creationDate: made], ofItemAtPath: url.path)
    }

    private func expectMarked(_ url: URL, sourceLocation: SourceLocation = #_sourceLocation) throws {
        for name in [tags, comment] {
            var value = [UInt8](repeating: 0, count: 256)
            let size = getxattr(url.path, name, &value, value.count, 0, 0)
            #expect(size >= 0 && Array(value.prefix(max(0, size))) == Array(name.utf8), "\(name)", sourceLocation: sourceLocation)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.creationDate] as? Date == made, sourceLocation: sourceLocation)
        // When it was changed is another matter.
        #expect(try #require(attributes[.modificationDate] as? Date) > made.addingTimeInterval(1000), sourceLocation: sourceLocation)
    }

    private func snapshot(gray: CGFloat) throws -> ProjectSnapshot {
        let context = try BrushRaster.context(width: 8, height: 8, mask: false)
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage()), id = UUID()
        let layer = ProjectLayerRecord(id: id, name: "Layer 1", isVisible: true,
                                       transform: LayerTransform(origin: .zero, size: CGSize(width: 8, height: 8)), imageFile: "\(id).png")
        return ProjectSnapshot(manifest: ProjectManifest(documentID: UUID(), width: 8, height: 8, activeLayerID: id, layers: [layer]),
                               images: [id: ImportedImage(image: image, thumbnail: image, name: "Layer 1")])
    }

    @Test func aProjectSavedAgainKeepsItsTagsCommentAndDate() async throws {
        try await inFolder { folder in
            let url = folder.appendingPathComponent("Tagged.comp")
            try await ProjectStore.shared.save(snapshot(gray: 0), to: url)
            try mark(url)
            let next = try snapshot(gray: 1)
            for _ in 0..<2 {
                try await ProjectStore.shared.save(next, to: url)
                try expectMarked(url)
            }
            #expect(try await ProjectStore.shared.load(from: url).manifest.documentID == next.manifest.documentID)
        }
    }

    @Test func aPictureWrittenOverKeepsItsTagsCommentAndDate() async throws {
        try await inFolder { folder in
            let url = folder.appendingPathComponent("Tagged.jpg")
            try Data("old".utf8).write(to: url)
            try mark(url)
            try await ImageExporter.shared.write(Data("new".utf8), to: url)
            #expect(try Data(contentsOf: url) == Data("new".utf8))
            try expectMarked(url)
        }
    }

    @Test func aNewFileHasNoneOfItsOwn() async throws {
        try await inFolder { folder in
            let url = folder.appendingPathComponent("New.jpg")
            try await ImageExporter.shared.write(Data("new".utf8), to: url)
            #expect(getxattr(url.path, tags, nil, 0, 0, 0) == -1)
            let created = try #require(FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date)
            #expect(abs(created.timeIntervalSinceNow) < 60)
        }
    }
}
