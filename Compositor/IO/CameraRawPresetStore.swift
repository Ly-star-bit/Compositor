import Foundation
import Observation

/// The person's Camera Raw presets, a JSON file each in one folder, kept between launches and apart from any project. A
/// file that can't be read is passed over and left as it is.
@MainActor @Observable
final class CameraRawPresetStore {
    /// The app's. Tests hosted by it get a folder of their own, so none of the person's presets reach a test or are
    /// changed by one.
    static let shared = CameraRawPresetStore(folder: CompositorApplicationDelegate.runsTests
        ? FileManager.default.temporaryDirectory.appendingPathComponent("CameraRawPresets-\(UUID().uuidString)", isDirectory: true)
        : URL.applicationSupportDirectory.appendingPathComponent("Compositor/CameraRawPresets", isDirectory: true))

    /// By name, no two alike.
    var saved: [CameraRawPreset] { files.map(\.preset) }
    private var files: [(url: URL, preset: CameraRawPreset)] = []
    @ObservationIgnored private let folder: URL

    init(folder: URL) {
        self.folder = folder
        reload()
    }

    /// Reads the folder again. Two files with one name, as when a copy is put there by hand, show as two presets.
    func reload() {
        let found = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var read: [(url: URL, preset: CameraRawPreset)] = []
        for url in found {
            guard var preset = try? Self.preset(at: url) else { continue }
            preset.name = Self.freeName(preset.name, taken: read.map(\.preset.name))
            read.append((url, preset))
        }
        files = read.sorted { $0.preset.name.localizedStandardCompare($1.preset.name) == .orderedAscending }
    }

    enum StoreError: LocalizedError {
        case emptyName, takenName, builtInName, noSections, unreadable(String), gone
        var errorDescription: String? {
            switch self {
            case .emptyName: String(localized: "Give the preset a name.")
            case .takenName: String(localized: "Another preset has that name.")
            case .builtInName: String(localized: "That name belongs to a built-in preset. Choose another.")
            case .noSections: String(localized: "Choose at least one section to keep.")
            case .unreadable(let file): String(localized: "“\(file)” isn’t a Camera Raw preset, or was made by a later version.")
            case .gone: String(localized: "That preset’s file is no longer there.")
            }
        }
    }

    /// What a name is known by: "Wedding " and "wedding" are one preset.
    private static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private static func freeName(_ name: String, taken: [String]) -> String {
        let taken = Set(taken.map(key))
        guard taken.contains(key(name)) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains(key($0)) }!
    }

    func preset(named name: String) -> CameraRawPreset? { files.first { Self.key($0.preset.name) == Self.key(name) }?.preset }

    /// Why a preset can't be called `name`, leaving out one of the person's own having it.
    private func checked(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoreError.emptyName }
        guard !CameraRawPreset.builtIn.contains(where: { [Self.key($0.name), Self.key($0.title)].contains(Self.key(name)) }) else {
            throw StoreError.builtInName
        }
        return name
    }

    /// Keeps `preset`, in place of the saved one of its name if there is one.
    func save(_ preset: CameraRawPreset) throws {
        var preset = preset
        preset.name = try checked(preset.name)
        guard !preset.sections.isEmpty else { throw StoreError.noSections }
        reload()
        try write(preset, to: files.first { Self.key($0.preset.name) == Self.key(preset.name) }?.url)
    }

    /// Gives a saved preset another name, or the same one written otherwise.
    func rename(_ preset: CameraRawPreset, to name: String) throws {
        let name = try checked(name)
        guard name != preset.name else { return }
        reload()
        guard let file = files.first(where: { Self.key($0.preset.name) == Self.key(preset.name) }) else { throw StoreError.gone }
        guard !files.contains(where: { $0.url != file.url && Self.key($0.preset.name) == Self.key(name) }) else { throw StoreError.takenName }
        var renamed = file.preset
        renamed.name = name
        try write(renamed, to: file.url)
    }

    func delete(_ preset: CameraRawPreset) throws {
        reload()
        guard let file = files.first(where: { Self.key($0.preset.name) == Self.key(preset.name) }) else { return }
        if FileManager.default.fileExists(atPath: file.url.path) { try FileManager.default.removeItem(at: file.url) }
        reload()
    }

    /// Reads a preset from `url` and keeps it, under a number if its name is taken by another. One that is here already
    /// isn't kept twice.
    @discardableResult func importPreset(from url: URL) throws -> CameraRawPreset {
        var preset = try Self.preset(at: url)
        reload()
        if let same = files.first(where: { $0.preset == preset })?.preset { return same }
        let builtIn = CameraRawPreset.builtIn.flatMap { [$0.name, $0.title] }
        preset.name = Self.freeName(preset.name, taken: saved.map(\.name) + builtIn)
        try write(preset, to: nil)
        return preset
    }

    /// Writes `preset` to `url`, anywhere the person chose.
    func export(_ preset: CameraRawPreset, to url: URL) throws { try Self.data(preset).write(to: url, options: .atomic) }

    /// A file name for `name`, without what a file's name can't hold.
    static func fileName(_ name: String) -> String {
        let cleaned = String(ExportName.cleaned(name).prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return (cleaned.isEmpty ? "Preset" : cleaned) + ".json"
    }

    private static func preset(at url: URL) throws -> CameraRawPreset {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size < 256 * 1024, let data = try? Data(contentsOf: url), let preset = try? JSONDecoder().decode(CameraRawPreset.self, from: data) else {
            throw StoreError.unreadable(url.lastPathComponent)
        }
        return preset
    }

    private static func data(_ preset: CameraRawPreset) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(preset)
    }

    /// Writes to the file a preset has, or to a new one that nothing is in: what's already there under its name may be a
    /// file that couldn't be read.
    private func write(_ preset: CameraRawPreset, to url: URL?) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = url
        if target == nil {
            let stem = String(Self.fileName(preset.name).dropLast(5))
            target = ([""] + (2...999).map { " \($0)" }).lazy.map { self.folder.appendingPathComponent(stem + $0 + ".json") }
                .first { !FileManager.default.fileExists(atPath: $0.path) }
        }
        guard let target else { throw CocoaError(.fileWriteFileExists) }
        try Self.data(preset).write(to: target, options: .atomic)
        reload()
    }
}
