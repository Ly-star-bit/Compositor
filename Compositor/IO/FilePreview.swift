import CoreGraphics
import Foundation
import ImageIO
import Observation
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// A small picture of a project or a photo on the disk, to know it by.
nonisolated struct FilePreview: @unchecked Sendable {
    let image: CGImage
    /// The size of the whole picture in pixels, zero when the file doesn't say.
    var width = 0, height = 0

    /// Twice as large as it's shown, for a Retina screen.
    static let side = 512

    /// Nil when there's nothing in it to show, or it can't be read.
    static func read(_ url: URL) async -> FilePreview? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let isProject = url.pathExtension.lowercased() == "comp"
        // A few at a time, on threads of their own: a file on a slow disk keeps nothing else waiting.
        if let preview = await withCheckedContinuation({ continuation in
            readers.addOperation { continuation.resume(returning: autoreleasepool { isProject ? project(url) : picture(at: url, isRaw: isRaw(url)) }) }
        }) { return preview }
        guard !isProject else { return nil }
        // A movie or a drawing, which ImageIO doesn't read, or a photo that is in iCloud alone.
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
        return (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)).map { FilePreview(image: $0.cgImage) }
    }
    private static let readers: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// The picture saved with it. One saved without, by an earlier version or another program, shows the photo it's built on.
    private static func project(_ url: URL) -> FilePreview? {
        guard isHere(url), isHere(url.appendingPathComponent("manifest.json")), let data = try? Data(contentsOf: url.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(ProjectManifest.self, from: data) else { return nil }
        let saved = picture(at: url.appendingPathComponent(QuickLookImages.path))
        guard let image = saved ?? base(of: manifest).flatMap({ picture(at: url.appendingPathComponent("images").appendingPathComponent($0)) }) else { return nil }
        return FilePreview(image: image.image, width: manifest.width, height: manifest.height)
    }

    /// The file of the largest layer that shows; of several as large, the lowest: those over it are what was done to it.
    static func base(of manifest: ProjectManifest) -> String? {
        var largest: (file: String, area: CGFloat)?
        for layer in LayerHierarchy.visibleLayers(manifest.layers) {
            guard let file = layer.imageFile, !file.contains("/") else { continue }
            let area = layer.transform.size.width * layer.transform.size.height
            if area > (largest?.area ?? 0) { largest = (file, area) }
        }
        return largest?.file
    }

    private static func isRaw(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true }

    /// Whether a file's contents are on this Mac. One moved to iCloud to make room would be brought back whole by reading it.
    private static func isHere(_ url: URL) -> Bool {
        var status = stat()
        return stat(url.path, &status) == 0 && status.st_flags & UInt32(SF_DATALESS) == 0
    }

    private static func picture(at url: URL, isRaw: Bool = false) -> FilePreview? {
        guard isHere(url), let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        func small(_ how: CFString) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, index, [how: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
        }
        // The camera's own picture in a RAW file is there at once; developing it takes a second.
        var image = isRaw ? small(kCGImageSourceCreateThumbnailFromImageIfAbsent) : nil
        if image.map({ max($0.width, $0.height) < side / 2 }) ?? true { image = small(kCGImageSourceCreateThumbnailFromImageAlways) ?? image }
        guard let image else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0, height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let isTurned = (5...8).contains(properties?[kCGImagePropertyOrientation] as? Int ?? 1)
        return FilePreview(image: image, width: isTurned ? height : width, height: isTurned ? width : height)
    }
}

/// The pictures a window shows, each read once it's in sight and again when its file has changed.
@MainActor @Observable
final class FilePreviews {
    private struct Made {
        let changed: Date?
        let preview: FilePreview?
    }
    /// By path: a project's address may end in a slash or not.
    private var made: [String: Made] = [:]

    subscript(url: URL) -> FilePreview? { made[url.path]?.preview }
    /// Whether it has been looked at, and there may be no picture to be had.
    func isRead(_ url: URL) -> Bool { made[url.path] != nil }
    func read(_ url: URL, changed: Date?) async {
        guard made[url.path] == nil || made[url.path]?.changed != changed else { return }
        let preview = await FilePreview.read(url)
        guard !Task.isCancelled else { return }
        made[url.path] = Made(changed: changed, preview: preview)
    }
    /// Lets go of the pictures once the window is closed.
    func forget() { made = [:] }
}
