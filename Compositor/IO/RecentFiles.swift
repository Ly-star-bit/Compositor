import AppKit
import Observation

/// The projects and photos opened before, newest first, for the window that shows them as pictures
/// (`RecoveredProjectsPanel`). macOS keeps the Open Recent menu's list (`RecentProjects`): projects alone, only a few of
/// them, and with no word of when.
@MainActor @Observable
final class RecentFiles {
    /// Nothing is kept between launches in a process that runs tests.
    static let shared = RecentFiles(defaults: CompositorApplicationDelegate.runsTests ? nil : .standard) {
        NSDocumentController.shared.recentDocumentURLs
    }
    static let key = "recentFiles.v1", limit = 40
    /// Whether the window that shows them comes up as the app opens. A launch argument's value is a string.
    nonisolated static let launchKey = "recentFiles.showsAtLaunch"
    nonisolated static func showsAtLaunch(_ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: launchKey) == nil || defaults.bool(forKey: launchKey) }

    nonisolated struct Entry: Codable, Equatable, Sendable {
        var url: URL
        /// When it was last opened or saved here.
        var date: Date
        /// How a later launch gets at it: the sandbox gives access only through a bookmark.
        var bookmark: Data?
    }
    /// One that is still there, wherever it is now.
    nonisolated struct Found: Identifiable, Equatable, Sendable {
        let url: URL, date: Date
        /// When the file last changed: its picture is read again after that.
        let changed: Date?
        /// Where the list has it, more than once if it was opened again after it moved.
        fileprivate(set) var listed: [URL]
        var id: String { url.path }
        var isProject: Bool { url.pathExtension.lowercased() == "comp" }
    }
    private(set) var entries: [Entry]
    @ObservationIgnored private let defaults: UserDefaults?
    /// What is in here is gone before long, such as a picture dragged from a web page. Set by tests, whose files are there.
    @ObservationIgnored var passingFolder = FileManager.default.temporaryDirectory

    /// `earlier`: what macOS has, for a list that has never been kept.
    init(defaults: UserDefaults?, earlier: () -> [URL] = { [] }) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.key) {
            entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
            // The app was quit before these had theirs.
            for entry in entries where entry.bookmark == nil { keepAccess(to: entry.url) }
        } else {
            entries = []
            guard defaults != nil else { return }
            entries = earlier().map { url in
                Entry(url: url, date: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
            }
            for entry in entries { keepAccess(to: entry.url) }
        }
    }

    /// `url` was opened or saved.
    func note(_ url: URL) {
        guard url.isFileURL, !Self.path(url).hasPrefix(Self.path(passingFolder) + "/") else { return }
        let path = Self.path(url)
        // The bookmark there was holds until the new one is made: the app may be about to quit.
        let bookmark = entries.first { Self.path($0.url) == path }?.bookmark
        entries.removeAll { Self.path($0.url) == path }
        entries.insert(Entry(url: url, date: Date(), bookmark: bookmark), at: 0)
        if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        store()
        keepAccess(to: url)
    }
    /// Takes one off the list. The file stays where it is.
    func remove(_ file: Found) {
        entries.removeAll { file.listed.contains($0.url) }
        store()
    }
    func clear() {
        entries = []
        store()
    }

    /// Those that are still there, looked for away from the main thread: a disk may be slow to answer.
    func found() async -> [Found] {
        let entries = entries
        return await Task.detached(priority: .userInitiated) {
            var found: [Found] = [], places: [String: Int] = [:]
            for entry in entries {
                guard let url = entry.bookmark.flatMap(RecoveryStore.resolve) ?? (Self.isThere(entry.url) ? entry.url : nil) else { continue }
                if let place = places[Self.path(url)] { found[place].listed.append(entry.url); continue }
                places[Self.path(url)] = found.count
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                found.append(Found(url: url, date: entry.date, changed: (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                                   listed: [entry.url]))
            }
            return found
        }.value
    }

    /// The access there is now ends with whoever opened the file, so it's taken up here before the bookmark is made.
    private func keepAccess(to url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        Task {
            let bookmark = await Task.detached(priority: .utility) { RecoveryStore.bookmark(for: url) }.value
            if scoped { url.stopAccessingSecurityScopedResource() }
            guard let bookmark, let index = entries.firstIndex(where: { $0.url == url }) else { return }
            entries[index].bookmark = bookmark
            store()
        }
    }
    private func store() {
        guard let defaults, let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.key)
    }
    private nonisolated static func path(_ url: URL) -> String { url.resolvingSymlinksInPath().path }
    private nonisolated static func isThere(_ url: URL) -> Bool {
        !RecoveryStore.isInTrash(url) && FileManager.default.isReadableFile(atPath: url.path)
    }
}
