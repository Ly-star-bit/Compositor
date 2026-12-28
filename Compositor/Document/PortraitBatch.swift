import Combine
import CoreGraphics
import Foundation

/// A recipe on a lot of photos: each opened in a tab of its own, retouched, written to a folder as a new file and closed, a few
/// at once where there is the memory for it. The originals are never touched.
@MainActor final class PortraitBatch: ObservableObject {
    /// What the files are written as: as a batch always could, or as one of the app's export presets says.
    nonisolated struct Format: Equatable, Sendable {
        var settings: ExportSettings
        /// The files' ending.
        var ending: String

        static let jpeg = Format(settings: ExportSettings(format: .jpeg, quality: 0.92), ending: "jpg")
        static let png = Format(settings: ExportSettings(format: .png), ending: "png")

        private init(settings: ExportSettings, ending: String) { self.settings = settings; self.ending = ending }
        init(_ preset: ExportPreset) { self.init(settings: preset.settings, ending: preset.settings.format.fileExtension) }

        /// What follows a photo's name. Without a suffix of the preset's own, the copy would have the original's.
        var suffix: String { settings.suffix.isEmpty ? "-retouched" : settings.suffix }
        /// In a few words, what the files are and are called: "JPEG 85% · Long Edge 2048 px · …-web.jpeg".
        var summary: String {
            var plain = settings
            plain.suffix = ""
            return plain.summary + " · …" + ExportName.cleaned(suffix) + "." + ending
        }
    }

    @Published private(set) var isRunning = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    /// The photos being worked on.
    @Published private(set) var current = ""
    /// Files that didn't come out, each with why, in the order they were chosen in.
    @Published private(set) var failures: [String] = []
    /// What looking at the photos found that the person may want to know (shut eyes, soft focus, blown light), photo by photo.
    /// Only said: every photo is still retouched.
    @Published private(set) var notes: [String] = []
    private var cancelled = false
    /// The tabs of the photos being worked on.
    private var open: Set<UUID> = []
    /// The Mac has run short of memory since the batch began.
    private(set) var isPressed = false

    /// No more photos are begun; those in progress are finished.
    func cancel() { cancelled = true }

    /// From here on one photo at a time.
    func memoryIsShort() { isPressed = true }

    // MARK: Names

    /// How a disk as Macs come takes a name: capitals and small letters, and an accent on its letter or beside it, are one.
    nonisolated static func key(_ url: URL) -> String { url.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased() }

    /// A name in `folder` for `base`'s retouched copy that nothing has yet.
    nonisolated static func destination(for base: String, in folder: URL, format: Format, taken: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        // The photo's own name is one a file has; a suffix is typed in.
        let stem = base + ExportName.cleaned(format.suffix)
        var url = folder.appendingPathComponent("\(stem).\(format.ending)")
        var number = 2
        while taken(url) {
            url = folder.appendingPathComponent("\(stem)-\(number).\(format.ending)")
            number += 1
        }
        return url
    }

    /// A name for each of `files`' copies, kept for it before any is made: whichever is finished first, each has its own, the
    /// same as one at a time.
    nonisolated static func destinations(for files: [URL], in folder: URL, format: Format,
                                         taken: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [URL] {
        var kept: Set<String> = []
        return files.map { file in
            let url = destination(for: file.deletingPathExtension().lastPathComponent, in: folder, format: format) { kept.contains(key($0)) || taken($0) }
            kept.insert(key(url))
            return url
        }
    }

    // MARK: How many at once

    nonisolated static let mostAtOnce = 3
    /// What retouching a photo takes at its height, for each of its pixels: one of 24 megapixels with every part of a recipe on
    /// it came to 2.4 GB, and to 2.8 at 16 bits.
    nonisolated static let bytesPerPixel = 120

    /// Whether a photo of `pixels` can be begun beside those of `busy` pixels: three together at the most, and all of them within
    /// two fifths of the memory there is, so the Mac stays usable meanwhile. One is always worked on, whatever its size.
    nonisolated static func canBegin(_ pixels: Int, beside busy: [Int], isShort: Bool = false, atMost most: Int = mostAtOnce,
                                     memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        guard !busy.isEmpty else { return true }
        guard !isShort, busy.count < most else { return false }
        return (busy + [pixels]).reduce(0.0) { $0 + Double($1) } * Double(bytesPerPixel) <= Double(memory) * 0.4
    }

    /// `everyone` is who the people in the photos are, for a recipe with versions, and `people` who they are in the photos where
    /// that is another; nil, there or here, is the recipe as it is for anyone.
    func run(files: [URL], recipe: PortraitRecipe, into folder: URL, format: Format, everyone: PersonKind? = nil, people: [URL: PersonKind?] = [:],
             atMost most: Int = mostAtOnce, workspace: ProjectWorkspace) async {
        guard !isRunning, workspace.canSwitch, !files.isEmpty else { return }
        isRunning = true; cancelled = false; isPressed = false
        done = 0; total = files.count; failures = []; notes = []
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() }; isRunning = false; current = "" }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.memoryIsShort() } }
        pressure.activate()
        defer { pressure.cancel() }
        let returnTo = workspace.selectedID
        // The document the person was in stays the one in use, the last to give up undo steps, behind the batch's tabs.
        let budget = workspace.undoBudget, inUse = budget.inUse, own = workspace.current.session.history
        budget.inUse = { [weak own] in own }
        defer { budget.inUse = inUse }
        let (sizes, targets) = await Task.detached { [files] in
            // The header alone. One that can't be read is let through by itself, to say what's wrong with it.
            (files.map { RawImporter.pixelSize($0).map { $0.width * $0.height } ?? .max / 1024 }, Self.destinations(for: files, in: folder, format: format))
        }.value
        let kept = Set(targets.map(Self.key))
        var busy: [Int: Int] = [:], next = 0, failed: [Int: String] = [:], noted: [Int: String] = [:]
        func show() { current = busy.keys.sorted().map { files[$0].lastPathComponent }.joined(separator: ", ") }
        await withTaskGroup(of: (index: Int, note: String?, failure: String?).self) { group in
            while true {
                while next < files.count, !cancelled, Self.canBegin(sizes[next], beside: Array(busy.values), isShort: isPressed, atMost: most) {
                    let index = next, file = files[index], who = PortraitPeople(everyone: people[file] ?? everyone)
                    next += 1
                    busy[index] = sizes[index]
                    show()
                    group.addTask { @MainActor in
                        var note: String?
                        do {
                            try await self.retouch(file, recipe: recipe, people: who, to: targets[index], kept: kept, format: format, workspace: workspace) {
                                note = (note.map { $0 + " " } ?? "\(file.lastPathComponent): ") + $0
                            }
                        }
                        catch { return (index, note, "\(file.lastPathComponent): \(error.localizedDescription)") }
                        return (index, note, nil)
                    }
                }
                guard let finished = await group.next() else { break }
                busy[finished.index] = nil
                show()
                noted[finished.index] = finished.note
                failed[finished.index] = finished.failure
                notes = noted.keys.sorted().compactMap { noted[$0] }
                failures = failed.keys.sorted().compactMap { failed[$0] }
                done += 1
            }
        }
        if workspace.canSwitch, workspace.tabs.contains(where: { $0.id == returnTo }) { workspace.select(returnTo) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// `kept` are the names set aside for the batch's files.
    private func retouch(_ file: URL, recipe: PortraitRecipe, people: PortraitPeople, to target: URL, kept: Set<String>, format: Format,
                         workspace: ProjectWorkspace, note: (String) -> Void) async throws {
        // Shown, unless the person has gone back to a document of their own and is in the middle of something there: taken from
        // the screen, a stroke would be given up.
        let tab = workspace.addTab(reuseEmpty: false, inFront: open.contains(workspace.selectedID) || workspace.canSwitch)
        open.insert(tab.id)
        defer { open.remove(tab.id); workspace.removeTab(tab.id) }
        let session = tab.session
        // Its undo steps go with the tab: the open documents give none of theirs up for them.
        session.history.budget = nil
        // Nor are its files among the ones the person opened.
        session.beganFromFile = nil
        // A RAW file is developed as shot, with no Develop sheet to wait on; a Photoshop file's conversion sheet can't be
        // answered in a batch, so it isn't opened.
        if RawImporter.matches(file) {
            if let problem = await session.importRaw(file, overrides: { $0 }) { throw Failure(problem) }
        } else if PSDReader.matches(file) {
            throw Failure(String(localized: "Photoshop files can’t be retouched in a batch. Open it and use the panel instead."))
        } else {
            await session.importImages([file])
        }
        guard session.document != nil else { throw Failure(session.importError ?? String(localized: "Couldn’t open the picture.")) }
        if let image = session.retouchPhotoLayer?.asset?.image {
            let report = await Task.detached(priority: .utility) {
                PhotoCheck.inspect(image, faces: (try? FaceDetection.faces(in: image)) ?? [])
            }.value
            if !report.notes.isEmpty { note(report.notes.joined(separator: " ")) }
        }
        guard await session.applyPortraitRecipe(recipe, people: people) else { throw Failure(session.brushError ?? String(localized: "The recipe couldn’t be applied.")) }
        guard let snapshot = session.projectSnapshot() else { throw Failure(String(localized: "Couldn’t read the retouched picture.")) }
        let settings = format.settings, data: Data
        if settings.format == .psd {
            data = try await ImageExporter.shared.psdData(snapshot, keepsAdjustments: settings.keepsAdjustments).data
        } else {
            let inks = settings.cmyk && settings.format.takesCMYK ? session.proofProfile ?? CMYK.chosen : nil
            let made = try await ImageExporter.shared.file(settings, from: ImageExporter.shared.rasters(snapshot, for: [settings]), cmyk: inks)
            if made.isOverLimit { note(String(localized: "It is over its size limit even at the lowest quality.")) }
            data = made.data
        }
        try await Task.detached {
            var target = target
            // Looked at again only now: something else may have put a file of that name there since.
            if FileManager.default.fileExists(atPath: target.path) {
                target = Self.destination(for: file.deletingPathExtension().lastPathComponent, in: target.deletingLastPathComponent(), format: format) {
                    kept.contains(Self.key($0)) || FileManager.default.fileExists(atPath: $0.path)
                }
            }
            try data.write(to: target, options: .withoutOverwriting)
        }.value
    }
}
