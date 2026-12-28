import CryptoKit
import Darwin
import Foundation

/// What a recovery copy is of, kept beside it.
nonisolated struct RecoveryRecord: Codable, Sendable {
    /// The name its tab showed.
    var name: String
    var date = Date()
    var width = 0, height = 0, layerCount = 0
    /// The project file the document was opened from or last saved to, if any, and what that file held then.
    var original: URL?
    var originalDigest: Data?
    /// How a later launch gets at that file: the sandbox gives access only through a bookmark.
    var originalBookmark: Data?
    /// The image the document began as, which a first save is named after.
    var source: URL?
}

/// A copy another run of the app left behind.
nonisolated struct RecoveredCopy: Identifiable, Sendable {
    let id: UUID
    let run: UUID
    let package: URL
    let record: RecoveryRecord
    /// Those that runs before that one left of the same document, newest first: not listed while this one is.
    var earlier: [RecoveredCopy] = []

    /// The one to offer once this one is deleted.
    var next: RecoveredCopy? {
        guard var next = earlier.first else { return nil }
        next.earlier = Array(earlier.dropFirst())
        return next
    }
}

/// Why a copy couldn't be written.
nonisolated enum RecoveryProblem: Error, Equatable {
    /// `invalid`: a save would refuse the project as it stands, for the reason given.
    case diskFull, folderFull, tooLarge, invalid(String), unwritable(String)

    init(_ error: Error) {
        switch error {
        case let problem as RecoveryProblem: self = problem
        case ProjectError.tooLarge: self = .tooLarge
        case let error as ProjectError: self = .invalid(error.localizedDescription)
        default:
            let codes = sequence(first: error as NSError) { $0.userInfo[NSUnderlyingErrorKey] as? NSError }
            let isFull = codes.contains { ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError)
                || ($0.domain == NSPOSIXErrorDomain && [ENOSPC, EDQUOT].contains(Int32($0.code))) }
            self = isFull ? .diskFull : .unwritable(error.localizedDescription)
        }
    }
}

/// Autosave's folder of recovery copies, and the only code that writes or deletes there. It never touches a project file.
///
///     Recovery/<run>/lock                       held locked for as long as that run of the app lasts
///     Recovery/<run>/<tab>/<number>/info.json   what the copy is of (`RecoveryRecord`)
///     Recovery/<run>/<tab>/<number>/copy.comp   the copy, an ordinary project package, with a preview to know it by
///
/// A copy is written as `<number>.writing` and takes its own name once it's complete; only then does the one before it go,
/// so there is always a whole one. A run whose lock can be taken has ended without quitting, and what it left is offered.
actor RecoveryStore {
    nonisolated let folder: URL
    /// The most the folder may take up, and the room always left on the disk.
    private let limit: Int, reserve: Int
    private let availableSpace: @Sendable (URL) -> Int?
    /// A store of its own: the app's writes one project at a time, and Save would wait for a copy to be written.
    private let projects = ProjectStore()
    private nonisolated let run = Run()
    /// The last copy written for each tab, so the files that haven't changed since are linked, not written again. It
    /// speaks only of files in this folder: what a save writes is `ProjectStore.shared`'s own business.
    private var written: [UUID: WrittenCopy] = [:]
    /// Counts up as a tab's copy is begun or discarded, so a write overtaken by either leaves nothing.
    private var turns: [UUID: Int] = [:]
    /// The locks taken on runs that have ended, held so that another copy of the app doesn't offer the same work.
    private var claimed: [UUID: Lock] = [:]

    static let defaultLimit = 20_000_000_000
    static let defaultReserve = 2_000_000_000

    init(folder: URL, limit: Int = defaultLimit, reserve: Int = defaultReserve,
         availableSpace: @escaping @Sendable (URL) -> Int? = RecoveryStore.availableSpace) {
        self.folder = folder
        self.limit = limit
        self.reserve = reserve
        self.availableSpace = availableSpace
    }

    static func availableSpace(at url: URL) -> Int? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first counts what macOS would clear away, and is 0 on volumes that don't keep track of it.
        if let bytes = values?.volumeAvailableCapacityForImportantUsage, bytes > 0 { return Int(bytes) }
        return values?.volumeAvailableCapacity
    }

    private struct WrittenCopy {
        let folder: URL
        var layers: [String: (pixels: ProjectStore.PixelIdentity, size: Int)] = [:]
        var others: [String: (digest: SHA256.Digest, size: Int)] = [:]
    }

    /// A lock file, held until this is let go of. The system lets go of it too when the app ends, however it ends.
    private nonisolated final class Lock: Sendable {
        let descriptor: Int32
        init?(_ url: URL, creating: Bool = false) {
            let flags = O_RDWR | O_CLOEXEC | O_NOFOLLOW | (creating ? O_CREAT | O_EXCL : 0)
            let descriptor = open(url.path, flags, 0o600)
            guard descriptor >= 0 else { return nil }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(descriptor); return nil }
            self.descriptor = descriptor
        }
        deinit { Darwin.close(descriptor) }
    }

    /// This run of the app, whose folder is made with its first copy.
    private nonisolated final class Run: @unchecked Sendable {
        let id = UUID()
        private let guarding = NSLock()
        private var lock: Lock?
        private var closed = false
        var isClosed: Bool { guarding.withLock { closed } }
        var isOpen: Bool { guarding.withLock { lock != nil } }
        func open(_ lock: Lock) { guarding.withLock { self.lock = lock } }
        func close() { guarding.withLock { closed = true; lock = nil } }
    }

    // MARK: Writing

    /// Writes `snapshot` as the tab's copy. `mayGoOn` is asked before each file, and holds the write up while the person
    /// is in the middle of something; false gives it up, as canceling the task does.
    func write(_ snapshot: ProjectSnapshot, _ record: RecoveryRecord, for tab: UUID, mayGoOn: @MainActor @Sendable () async -> Bool = { true }) async throws {
        let turn = turns[tab, default: 0] + 1
        turns[tab] = turn
        var staging: URL?
        do {
            let project = try await projects.package(snapshot)
            func check() throws {
                guard !run.isClosed, !Task.isCancelled, turns[tab] == turn else { throw CancellationError() }
            }
            try check()
            let home = try openRun().appendingPathComponent(tab.uuidString, isDirectory: true)
            let last = written[tab]
            let name = String((numbers(in: home).max() ?? 0) + 1)
            let folder = home.appendingPathComponent(name + ".writing", isDirectory: true)
            // Left by a write that was cut off.
            try? remove(folder)
            staging = folder
            let images = folder.appendingPathComponent("copy.comp/images", isDirectory: true)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            var copy = WrittenCopy(folder: home.appendingPathComponent(name, isDirectory: true))
            // The copy this one replaces isn't counted: it goes.
            let elsewhere = Self.size(of: self.folder, leavingOut: home)
            let space = availableSpace(self.folder) ?? .max
            var total = 0, new = 0
            func store(_ data: Data, in file: URL) throws {
                guard elsewhere + total + data.count <= limit else { throw RecoveryProblem.folderFull }
                guard space - new - data.count >= reserve else { throw RecoveryProblem.diskFull }
                try Self.write(data, to: file)
                total += data.count
                new += data.count
            }
            /// The file as the last copy has it, shared between the two until that one goes.
            func reuse(_ file: String, size: Int) throws -> Bool {
                guard let last, Self.link(last.folder.appendingPathComponent("copy.comp/images/\(file)"),
                                          to: images.appendingPathComponent(file), size: size) else { return false }
                total += size
                guard elsewhere + total <= limit else { throw RecoveryProblem.folderFull }
                return true
            }
            for file in project.layerFiles {
                guard await mayGoOn() else { throw CancellationError() }
                // Said to be the main actor's, or this would go on, and compress the layer, there.
                assertIsolated()
                try check()
                if let known = last?.layers[file.name], known.pixels.matches(file.asset), try reuse(file.name, size: known.size) {
                    copy.layers[file.name] = known
                    continue
                }
                try autoreleasepool {
                    let data = try file.encoded()
                    try check()
                    try store(data, in: images.appendingPathComponent(file.name))
                    copy.layers[file.name] = (ProjectStore.PixelIdentity(file.asset), data.count)
                }
            }
            for (file, data) in project.others {
                guard await mayGoOn() else { throw CancellationError() }
                assertIsolated()
                try check()
                let digest = SHA256.hash(data: data)
                if let known = last?.others[file], known.digest == digest, try reuse(file, size: known.size) {
                    copy.others[file] = known
                    continue
                }
                try store(data, in: images.appendingPathComponent(file))
                copy.others[file] = (digest, data.count)
            }
            guard await mayGoOn() else { throw CancellationError() }
            let look = await ImageExporter.previews.smallQuickLookImages(snapshot)
            assertIsolated()
            try check()
            // The copy is as good without it, so no room for it, or anything else, stops nothing.
            if let look {
                let preview = folder.appendingPathComponent("copy.comp/" + QuickLookImages.path)
                try? FileManager.default.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: false)
                if (try? store(look.preview, in: preview)) == nil { try? FileManager.default.removeItem(at: preview.deletingLastPathComponent()) }
            }
            try store(project.metadata, in: folder.appendingPathComponent("copy.comp/manifest.json"))
            var record = record
            record.originalBookmark = record.original.flatMap(Self.bookmark)
            try store(JSONEncoder().encode(record), in: folder.appendingPathComponent("info.json"))
            // From here to the end nothing is awaited, so a discard comes either before, and stops this, or after.
            try check()
            guard rename(folder.path, copy.folder.path) == 0 else { throw Self.posixError() }
            staging = nil
            written[tab] = copy
            for entry in Self.contents(of: home) where entry.lastPathComponent != name { try? remove(entry) }
        } catch {
            if let staging { try? remove(staging) }
            if error is CancellationError { throw error }
            throw RecoveryProblem(error)
        }
    }

    /// Forgets a tab's copy: its document was saved, closed, or is as its file has it. A write under way leaves nothing.
    func discard(_ tab: UUID) {
        turns[tab, default: 0] += 1
        written[tab] = nil
        try? remove(runFolder.appendingPathComponent(tab.uuidString, isDirectory: true))
    }

    /// The app is quitting and everything open was saved or let go. At once, from the main thread, however busy the store
    /// is: a write under way finds its folder gone.
    nonisolated func close() {
        let hadFolder = run.isOpen
        run.close()
        guard hadFolder else { return }
        // A file being written as its folder is emptied can get in the way once.
        for _ in 0..<3 where Self.exists(runFolder) { try? remove(runFolder) }
    }

    private nonisolated var runFolder: URL { folder.appendingPathComponent(run.id.uuidString, isDirectory: true) }

    /// This run's folder, made and locked under another name first, so nobody finds it without its lock.
    private func openRun() throws -> URL {
        let lock = runFolder.appendingPathComponent("lock")
        if run.isOpen, Self.exists(lock) { return runFolder }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var whole = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? whole.setResourceValues(values)
        // The folder was taken away while the app was running: what it held is gone.
        written = [:]
        try? remove(runFolder)
        let new = folder.appendingPathComponent(run.id.uuidString + ".new", isDirectory: true)
        try? remove(new)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        guard let held = Lock(new.appendingPathComponent("lock"), creating: true) else { throw Self.posixError() }
        guard rename(new.path, runFolder.path) == 0 else { throw Self.posixError() }
        run.open(held)
        return runFolder
    }

    // MARK: What was left behind

    /// The copies of runs that ended without quitting, newest first, each run locked so only this one offers them.
    /// Clears away what those runs left half written.
    func leftBehind() -> [RecoveredCopy] {
        var found: [RecoveredCopy] = []
        for entry in Self.contents(of: folder) {
            let name = entry.lastPathComponent
            if name.hasSuffix(".new"), UUID(uuidString: String(name.dropLast(4))) != nil {
                // Cut off as it was being made. Another copy of the app may be making one now, so only an old one goes.
                let made = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let made, made < Date(timeIntervalSinceNow: -3600) { try? remove(entry) }
                continue
            }
            guard let id = UUID(uuidString: name), id != run.id, Self.isFolder(entry) else { continue }
            if claimed[id] == nil {
                let lock = entry.appendingPathComponent("lock")
                if let held = Lock(lock) { claimed[id] = held }
                else if Self.exists(lock) { continue }
            }
            for home in Self.contents(of: entry) where Self.isFolder(home) {
                guard let tab = UUID(uuidString: home.lastPathComponent) else { continue }
                if let copy = newestCopy(in: home, tab: tab, run: id) { found.append(copy) }
                // Only what this store names can be in it, and none of that is whole.
                else if Self.contents(of: home).allSatisfy({ $0.pathExtension == "writing" }) { try? remove(home) }
            }
            removeIfEmpty(id)
        }
        // The same photo or project left by several runs would be a list of look-alikes: only the newest run's is offered, with
        // the earlier ones behind it. None is deleted, as an earlier one may have the more work in it. Two tabs of one run are
        // two pieces of work, and what has no known source is each its own.
        var offered: [RecoveredCopy] = []
        var newest: [String: (run: UUID, index: Int)] = [:]
        for copy in found.sorted(by: { $0.record.date > $1.record.date }) {
            if let key = Self.identity(of: copy.record) {
                if let first = newest[key], first.run != copy.run { offered[first.index].earlier.append(copy); continue }
                if newest[key] == nil { newest[key] = (copy.run, offered.count) }
            }
            offered.append(copy)
        }
        return offered
    }

    /// What makes two recovery copies the same unsaved document: the project file it was saved to, or the photo it
    /// began as. Nil when neither is known, so different untitled documents are never folded together.
    private static func identity(of record: RecoveryRecord) -> String? {
        if let original = record.original {
            return "project:\(original.standardizedFileURL.path)|\(record.width)x\(record.height)"
        }
        guard let source = record.source else { return nil }
        let url = source.standardizedFileURL, path = url.path
        // A photo the app copied into its own temporary folder gets a new path each time it is opened.
        if path.contains("/Data/tmp/") || path.contains("/TemporaryItems/") || path.contains("/var/folders/") {
            return "photo-temp:\(url.lastPathComponent)|\(record.name)|\(record.width)x\(record.height)"
        }
        return "photo:\(path)|\(record.width)x\(record.height)"
    }

    private func newestCopy(in home: URL, tab: UUID, run: UUID) -> RecoveredCopy? {
        for number in numbers(in: home).sorted(by: >) {
            let folder = home.appendingPathComponent(String(number), isDirectory: true)
            let package = folder.appendingPathComponent("copy.comp", isDirectory: true)
            guard Self.exists(package.appendingPathComponent("manifest.json")) else { continue }
            // Without its record the work is still worth offering.
            let record = (try? Data(contentsOf: folder.appendingPathComponent("info.json")))
                .flatMap { try? JSONDecoder().decode(RecoveryRecord.self, from: $0) }
                ?? RecoveryRecord(name: DefaultName.untitled,
                                  date: (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date())
            return RecoveredCopy(id: tab, run: run, package: package, record: record)
        }
        return nil
    }

    func load(_ copy: RecoveredCopy) async throws -> ProjectSnapshot { try await projects.load(from: copy.package) }

    /// A copy that was opened is this run's from now on, kept until its document is saved or closed.
    func adopt(_ copy: RecoveredCopy, as tab: UUID) throws {
        let home = home(of: copy), new = try openRun().appendingPathComponent(tab.uuidString, isDirectory: true)
        guard rename(home.path, new.path) == 0 else { throw Self.posixError() }
        removeIfEmpty(copy.run)
    }

    func delete(_ copy: RecoveredCopy) throws {
        try remove(home(of: copy))
        removeIfEmpty(copy.run)
    }

    private func home(of copy: RecoveredCopy) -> URL {
        folder.appendingPathComponent(copy.run.uuidString, isDirectory: true).appendingPathComponent(copy.id.uuidString, isDirectory: true)
    }

    /// Takes away a run that ended once nothing but its lock is left in it.
    private func removeIfEmpty(_ id: UUID) {
        let entry = folder.appendingPathComponent(id.uuidString, isDirectory: true)
        guard Self.contents(of: entry).allSatisfy({ $0.lastPathComponent == "lock" }) else { return }
        try? remove(entry)
        claimed[id] = nil
    }

    // MARK: Files

    /// The only way anything is deleted: a run's folder, a tab's in it or a copy's in that, by the names this store gives
    /// them, and never through a symbolic link.
    private nonisolated func remove(_ url: URL) throws {
        let root = folder.pathComponents, path = url.pathComponents
        let inside = Array(path.dropFirst(root.count))
        func isID(_ name: String) -> Bool { UUID(uuidString: name) != nil }
        guard path.starts(with: root), (1...3).contains(inside.count),
              isID(inside[0]) || (inside.count == 1 && inside[0].hasSuffix(".new") && isID(String(inside[0].dropLast(4)))),
              inside.count < 2 || isID(inside[1]),
              inside.count < 3 || Int(inside[2].hasSuffix(".writing") ? String(inside[2].dropLast(8)) : inside[2]) != nil else {
            throw CocoaError(.fileWriteNoPermission)
        }
        var parent = folder
        for name in inside.dropLast() {
            parent.appendPathComponent(name, isDirectory: true)
            guard Self.isFolder(parent) else { throw CocoaError(.fileWriteNoPermission) }
        }
        try FileManager.default.removeItem(at: parent.appendingPathComponent(inside[inside.count - 1]))
    }

    /// The whole copies in a tab's folder.
    private func numbers(in home: URL) -> [Int] {
        Self.contents(of: home).filter(Self.isFolder).compactMap { Int($0.lastPathComponent) }
    }

    private static nonisolated func contents(of folder: URL) -> [URL] {
        guard isFolder(folder) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { folder.appendingPathComponent($0) }
    }

    private static nonisolated func status(_ url: URL) -> stat? {
        var status = stat()
        return lstat(url.path, &status) == 0 ? status : nil
    }
    private static nonisolated func exists(_ url: URL) -> Bool { status(url) != nil }
    /// A folder itself, not a link to one.
    private static nonisolated func isFolder(_ url: URL) -> Bool { status(url).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false }

    /// What the files in `folder` take up, one shared by two copies counted once.
    private static func size(of folder: URL, leavingOut left: URL? = nil) -> Int {
        var bytes = 0
        var shared = Set<UInt64>()
        var folders = [folder]
        while let next = folders.popLast() {
            for entry in contents(of: next) {
                guard entry.path != left?.path, let status = status(entry) else { continue }
                if status.st_mode & S_IFMT == S_IFDIR { folders.append(entry); continue }
                if status.st_nlink > 1, !shared.insert(status.st_ino).inserted { continue }
                bytes += Int(status.st_size)
            }
        }
        return bytes
    }

    /// Writes a new file, handed to the disk before anything written after it, so a copy can't take its name with a file
    /// in it still unwritten should the power go.
    private static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .withoutOverwriting)
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError() }
        defer { Darwin.close(descriptor) }
        if fcntl(descriptor, F_BARRIERFSYNC) != 0, fsync(descriptor) != 0 { throw posixError() }
    }

    /// `file` under a second name, if it's still the one that was written.
    private static func link(_ file: URL, to other: URL, size: Int) -> Bool {
        guard let status = status(file), status.st_mode & S_IFMT == S_IFREG, Int(status.st_size) == size else { return false }
        return Darwin.link(file.path, other.path) == 0
    }

    private static func posixError() -> Error { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

    // MARK: The original

    static nonisolated func bookmark(for url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return (try? url.bookmarkData(options: .withSecurityScope)) ?? (try? url.bookmarkData())
    }

    /// The file a bookmark was made for, wherever it is now; nil when it's gone, in the Trash or on a disk that isn't there.
    static nonisolated func resolve(_ bookmark: Data) -> URL? {
        for options in [[.withSecurityScope, .withoutUI, .withoutMounting], [.withoutUI, .withoutMounting]] as [URL.BookmarkResolutionOptions] {
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &isStale),
               !isInTrash(url) { return url }
        }
        return nil
    }
    /// In the Trash of this Mac, or of another disk.
    static nonisolated func isInTrash(_ url: URL) -> Bool { url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } }

    /// The project file a copy belongs to, wherever it is now; nil when it's gone or out of reach.
    static nonisolated func original(of record: RecoveryRecord) -> URL? {
        if let url = record.originalBookmark.flatMap(resolve) { return url }
        guard let url = record.original, FileManager.default.isReadableFile(atPath: url.appendingPathComponent("manifest.json").path) else { return nil }
        return url
    }
}
