import Foundation

/// The app's own source, for the tests that check what is written in it against a list. Read where the tests were built;
/// run anywhere else, or shut out of it by a sandbox, those tests are skipped.
enum AppSources {
    nonisolated static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Compositor")
    nonisolated static var canRead: Bool { (try? text("CompositorApp.swift")) != nil }
    nonisolated static func text(_ path: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }
    /// The app's Chinese, by its English.
    static func chinese() throws -> [String: String] {
        let data = try Data(contentsOf: folder.appendingPathComponent("Resources/zh-Hans.lproj/Localizable.strings"))
        return try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String] ?? [:]
    }
    /// Every Swift file of the app, by its path.
    static func all() throws -> [(path: String, text: String)] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return try files.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
            .map { (String($0.path.dropFirst(folder.path.count + 1)), try String(contentsOf: $0, encoding: .utf8)) }
    }
}
