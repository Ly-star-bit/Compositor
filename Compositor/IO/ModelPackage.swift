import CoreML
import CryptoKit
import Foundation

/// A Core ML package published as the files it is made of, each with the fingerprint it must have.
nonisolated struct ModelPackage: Sendable {
    struct File: Sendable {
        /// What it is called where it's published, and where it belongs in the package.
        let name: String, path: String
        let sha256: String
    }
    let files: [File]

    /// The model, compiled, in a temporary folder that is the caller's to move or remove: its files fetched together from the
    /// folder `source`, each checked, and put together. `progress` is told how many bytes of them have come.
    func compiled(from source: URL, progress: (@Sendable (Int64) -> Void)? = nil) async throws -> URL {
        let package = FileManager.default.temporaryDirectory.appendingPathComponent("Model-\(UUID().uuidString).mlpackage")
        defer { try? FileManager.default.removeItem(at: package) }
        let count = progress.map(ByteCount.init)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, file) in files.enumerated() {
                group.addTask {
                    let counting = count.map { count in Counting { count.set($0, of: index) } }
                    // Never from the cache: what came wrong once would be given again.
                    let request = URLRequest(url: source.appendingPathComponent(file.name), cachePolicy: .reloadIgnoringLocalCacheData)
                    let (data, response) = try await URLSession.shared.data(for: request, delegate: counting)
                    if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard digest == file.sha256 else { throw URLError(.cannotDecodeContentData) }
                    let destination = package.appendingPathComponent(file.path)
                    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: destination)
                }
            }
            try await group.waitForAll()
        }
        return try await MLModel.compileModel(at: package)
    }

    /// Puts `built` where `compiled` says, in the place of what is there.
    static func keep(_ built: URL, at compiled: URL) throws {
        try FileManager.default.createDirectory(at: compiled.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: compiled)
        try FileManager.default.moveItem(at: built, to: compiled)
    }

    /// The bytes that have come of all the files together.
    private final class ByteCount: @unchecked Sendable {
        private let lock = NSLock()
        private var received: [Int: Int64] = [:]
        private let progress: @Sendable (Int64) -> Void
        init(_ progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }
        func set(_ bytes: Int64, of file: Int) {
            progress(lock.withLock { received[file] = bytes; return received.values.reduce(0, +) })
        }
    }
    /// Follows how much of one file has come.
    private final class Counting: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let received: @Sendable (Int64) -> Void
        private var watching: NSKeyValueObservation?
        init(_ received: @escaping @Sendable (Int64) -> Void) { self.received = received }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            let received = received
            watching = task.observe(\.countOfBytesReceived) { task, _ in received(task.countOfBytesReceived) }
        }
    }
}
