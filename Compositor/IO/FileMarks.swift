import Darwin
import Foundation

/// What the Finder keeps on a file beside its contents: tags, a comment, a custom icon and the date it was made. An atomic
/// write puts a new file in the old one's place, without any of them, so they are read before it and put on again after.
nonisolated struct FileMarks {
    private let created: Date?
    private let attributes: [(name: String, value: [UInt8])]

    /// Nil when there is no file at `url` yet.
    init?(of url: URL) {
        guard let found = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        created = found[.creationDate] as? Date
        attributes = Self.names(at: url.path).compactMap { name in
            // The system says which are the file's own and which belong to the contents being replaced.
            guard xattr_preserve_for_intent(name, xattr_operation_intent_t(XATTR_OPERATION_INTENT_SAVE)) != 0 else { return nil }
            let size = getxattr(url.path, name, nil, 0, 0, 0)
            guard size >= 0 else { return nil }
            var value = [UInt8](repeating: 0, count: size)
            let read = getxattr(url.path, name, &value, size, 0, 0)
            return read == size ? (name, value) : nil
        }
    }

    /// The contents are safely written by now, so a disk that can't keep some of these is no reason to fail the save.
    func put(on url: URL) {
        for (name, value) in attributes { setxattr(url.path, name, value, value.count, 0, 0) }
        if let created { try? FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url.path) }
    }

    private static func names(at path: String) -> [String] {
        let size = listxattr(path, nil, 0, 0)
        guard size > 0 else { return [] }
        var list = [UInt8](repeating: 0, count: size)
        let read = list.withUnsafeMutableBytes { listxattr(path, $0.baseAddress?.assumingMemoryBound(to: CChar.self), size, 0) }
        guard read > 0 else { return [] }
        return list.prefix(read).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }
}
