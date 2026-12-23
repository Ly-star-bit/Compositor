import Foundation
import Observation
import UniformTypeIdentifiers

/// How big an export comes out, kept as a rule rather than as pixels, so the same choice fits pictures of any size.
nonisolated struct ExportSize: Codable, Equatable, Sendable {
    enum Rule: String, Codable, CaseIterable, Sendable {
        case full = "Full Size", percent = "Percent", longEdge = "Long Edge", shortEdge = "Short Edge"
        case width = "Width", height = "Height"
        var title: String { rawValue.localized }
        /// What the rule starts from when it's chosen: a percentage, or pixels.
        var startingValue: Double { self == .full ? 100 : self == .percent ? 50 : 2048 }
    }
    var rule = Rule.full
    /// Percent, or pixels along the side the rule names. Full Size takes no notice of it.
    var value: Double = 100
    /// Lets a rule asking for more pixels than the picture has enlarge it. Without it the picture goes out as it is.
    var enlarges = false

    /// The size of the file for a picture of `width` × `height`, its proportions kept, within the export limits.
    func pixels(width: Int, height: Int) -> (width: Int, height: Int) {
        let wide = Double(max(1, width)), high = Double(max(1, height))
        let asked: Double = switch rule {
        case .full: 1
        case .percent: value / 100
        case .longEdge: value / max(wide, high)
        case .shortEdge: value / min(wide, high)
        case .width: value / wide
        case .height: value / high
        }
        let side = Double(DocumentLimits.maxSide)
        let largest = min(side / max(wide, high), (Double(DocumentLimits.maxSurfacePixels) / (wide * high)).squareRoot(),
                          enlarges ? .infinity : 1)
        let scale = asked.isFinite && asked > 0 ? min(largest, asked) : min(largest, 1)
        return (max(1, Int((wide * scale).rounded())), max(1, Int((high * scale).rounded())))
    }

    /// The rule in a few words, for a preset's caption: "Long Edge 2048 px".
    var summary: String {
        switch rule {
        case .full: rule.title
        case .percent: "\(Int(value.rounded()))%"
        default: "\(rule.title) \(Int(value.rounded())) px"
        }
    }
}

/// Everything one export is made by: what Export As shows, and what a preset keeps.
nonisolated struct ExportSettings: Codable, Equatable, Sendable {
    var format = ExportFormat.jpeg
    var quality = JPEGOptions().quality
    /// The size the file is to stay under. While it's on, the quality is what that takes.
    var limit = ExportFileLimit()
    /// The color filling transparent areas, for the formats without them.
    var red: Double = 1
    var green: Double = 1
    var blue: Double = 1
    var size = ExportSize()
    /// Put after the document's name: "-web" makes "Portrait-web.jpeg".
    var suffix = ""
    /// A PNG or TIFF at 16 bits a channel, when the document has a 16-bit layer.
    var sixteenBit = false
    /// In a printer's inks, through the profile View › CMYK › Profile is set to.
    var cmyk = false
    /// Where the photo was taken goes in the file with the rest of its camera data.
    var includesLocation = false
    /// Drawn over the file, never in the document.
    var watermark = ExportWatermark()
    var gif = GIFExportOptions()
    /// A Photoshop file gets the adjustment layers Photoshop has too. Without them its layers don't look as they do here.
    var keepsAdjustments = true

    init(format: ExportFormat = .jpeg, quality: Double = JPEGOptions().quality, size: ExportSize = ExportSize(), suffix: String = "") {
        self.format = format
        self.quality = quality
        self.size = size
        self.suffix = suffix
    }

    /// Fields added since a preset was kept take their defaults.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        format = try values.decode(ExportFormat.self, forKey: .format)
        quality = min(1, max(0, try values.decodeIfPresent(Double.self, forKey: .quality) ?? JPEGOptions().quality))
        limit = try values.decodeIfPresent(ExportFileLimit.self, forKey: .limit) ?? ExportFileLimit()
        red = try values.decodeIfPresent(Double.self, forKey: .red) ?? 1
        green = try values.decodeIfPresent(Double.self, forKey: .green) ?? 1
        blue = try values.decodeIfPresent(Double.self, forKey: .blue) ?? 1
        size = try values.decodeIfPresent(ExportSize.self, forKey: .size) ?? ExportSize()
        suffix = try values.decodeIfPresent(String.self, forKey: .suffix) ?? ""
        sixteenBit = try values.decodeIfPresent(Bool.self, forKey: .sixteenBit) ?? false
        cmyk = try values.decodeIfPresent(Bool.self, forKey: .cmyk) ?? false
        includesLocation = try values.decodeIfPresent(Bool.self, forKey: .includesLocation) ?? false
        watermark = try values.decodeIfPresent(ExportWatermark.self, forKey: .watermark) ?? ExportWatermark()
        gif = try values.decodeIfPresent(GIFExportOptions.self, forKey: .gif) ?? GIFExportOptions()
        keepsAdjustments = try values.decodeIfPresent(Bool.self, forKey: .keepsAdjustments) ?? true
    }

    var options: JPEGOptions {
        get { JPEGOptions(quality: quality, red: red, green: green, blue: blue) }
        set { quality = newValue.quality; red = newValue.red; green = newValue.green; blue = newValue.blue }
    }
    /// Whether the file is to have 16 bits a channel: `sixteenBit`, where the format takes it. A printer's inks have 8.
    var writesSixteenBits: Bool { sixteenBit && format.takesSixteenBits && !(cmyk && format.takesCMYK) }
    /// The quality is found rather than chosen.
    var isLimited: Bool { limit.isOn && format.takesLimit }
    /// Whether the file these make is the one `other` make: what the format takes no notice of doesn't count.
    func makesSameFile(as other: Self) -> Bool { meaningful == other.meaningful }
    private var meaningful: Self {
        var result = self
        result.sixteenBit = writesSixteenBits
        if !format.takesCMYK { result.cmyk = false }
        if !format.hasQuality || isLimited { result.quality = 1 }
        if !isLimited { result.limit = ExportFileLimit() }
        if !format.holdsPhotoMetadata { result.includesLocation = false }
        if !format.takesWatermark || !watermark.isShown { result.watermark = ExportWatermark() }
        if format != .gif { result.gif = GIFExportOptions() }
        if !(format == .jpeg || format == .pdf || result.cmyk) { result.options = JPEGOptions(quality: result.quality) }
        if format != .psd { result.keepsAdjustments = true }
        // A Photoshop file is always the document's size.
        if size.rule == .full || format == .psd { result.size = ExportSize() }
        return result
    }

    /// In a few words, for a preset's caption: "JPEG 85% · Long Edge 2048 px", and under it the suffix.
    var summary: String {
        var parts = [isLimited ? "\(format.title) ≤ \(limit.title)" : format.hasQuality ? "\(format.title) \(Int((quality * 100).rounded()))%" : format.title]
        if writesSixteenBits { parts[0] += " · " + String(localized: "16-bit") }
        if cmyk && format.takesCMYK { parts[0] += " · CMYK" }
        if format != .psd { parts.append(size.summary) } else if !keepsAdjustments { parts.append(String(localized: "Without adjustment layers")) }
        if includesLocation && format.holdsPhotoMetadata { parts.append(String(localized: "Location")) }
        if format.takesWatermark && watermark.isShown { parts.append(String(localized: "Watermark")) }
        return parts.joined(separator: " · ") + (suffix.isEmpty ? "" : "\n…" + suffix)
    }
}

nonisolated struct ExportPreset: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var settings: ExportSettings
    init(id: UUID = UUID(), name: String, settings: ExportSettings) {
        self.id = id
        self.name = name
        self.settings = settings
    }

    /// What the app comes with. They can be changed, renamed and deleted like the person's own.
    static let builtIn: [ExportPreset] = [
        ExportPreset(id: UUID(uuidString: "6E0C1B5E-0001-4C6B-9B1E-7C2B6B0F1A01")!, name: "Full-Quality JPEG",
                     settings: ExportSettings(format: .jpeg, quality: 1)),
        ExportPreset(id: UUID(uuidString: "6E0C1B5E-0002-4C6B-9B1E-7C2B6B0F1A02")!, name: "For the Web",
                     settings: ExportSettings(format: .jpeg, quality: 0.85, size: ExportSize(rule: .longEdge, value: 2048), suffix: "-web")),
        ExportPreset(id: UUID(uuidString: "6E0C1B5E-0003-4C6B-9B1E-7C2B6B0F1A03")!, name: "PNG",
                     settings: ExportSettings(format: .png)),
    ]
    /// Its name as shown: one the app came with, in the app's language until it's renamed.
    var title: String { Self.builtIn.contains { $0.id == id && $0.name == name } ? name.localized : name }
}

/// The folder several files are exported to. The sandbox lets go of it when the app quits, so it's kept as a bookmark that
/// brings the permission back; the path alone is where a panel starts when there's none.
nonisolated struct ExportFolder: Codable, Equatable, Sendable {
    let path: String
    private(set) var bookmark: Data?

    init(_ url: URL) {
        path = url.path
        bookmark = (try? url.bookmarkData(options: .withSecurityScope)) ?? (try? url.bookmarkData())
    }
    /// Where it was only named, by a file saved in it: a save panel gives leave for that file and not for the folder.
    init(path: String) { self.path = path }

    /// The folder, wherever it is by now; nil once it's gone.
    var url: URL? {
        var stale = false
        let found = bookmark.flatMap { (try? URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI], bookmarkDataIsStale: &stale))
            ?? (try? URL(resolvingBookmarkData: $0, options: .withoutUI, bookmarkDataIsStale: &stale)) } ?? URL(fileURLWithPath: path, isDirectory: true)
        var isFolder: ObjCBool = false
        // Checked with its permission taken: without it, the sandbox says it isn't there.
        let scoped = found.startAccessingSecurityScopedResource()
        defer { if scoped { found.stopAccessingSecurityScopedResource() } }
        return FileManager.default.fileExists(atPath: found.path, isDirectory: &isFolder) && isFolder.boolValue ? found : nil
    }
}

/// What Export As was last told to do, which it starts from the next time and Export Again repeats.
nonisolated struct LastExport: Codable, Equatable, Sendable {
    var settings: ExportSettings
    /// The settings themselves were exported, and not only presets.
    var includesSettings = true
    var presets: [UUID] = []
    var folder: ExportFolder?
}

/// The person's export presets and last choices, kept between launches and apart from any project.
@MainActor @Observable
final class ExportChoices {
    /// The app's. Tests hosted by it get one that remembers nothing, so none of the person's choices reach a test or
    /// are changed by one.
    static let shared = ExportChoices(defaults: CompositorApplicationDelegate.runsTests ? nil : .standard)

    private(set) var presets: [ExportPreset]
    var last: LastExport? { didSet { if last != oldValue { write(last, Self.lastKey) } } }
    @ObservationIgnored private let defaults: UserDefaults?
    private static let presetsKey = "exportPresets", lastKey = "lastExport"
    /// The quality of the last export. Before presets, it was all that was kept, under a key of its own.
    var quality: Double {
        let kept = last?.settings.quality ?? defaults?.object(forKey: "jpegExportQuality") as? Double ?? JPEGOptions().quality
        return kept.isFinite ? min(1, max(0, kept)) : JPEGOptions().quality
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        // One a later version wrote, with a format this one doesn't know, is left out alone.
        presets = defaults?.data(forKey: Self.presetsKey).flatMap { try? JSONDecoder().decode([Readable<ExportPreset>].self, from: $0) }?
            .compactMap(\.value) ?? ExportPreset.builtIn
        last = defaults?.data(forKey: Self.lastKey).flatMap { try? JSONDecoder().decode(LastExport.self, from: $0) }
    }

    /// Keeps `settings` as a preset, named by what they make until it's given a name of its own.
    @discardableResult func add(_ settings: ExportSettings, name: String? = nil) -> ExportPreset {
        let preset = ExportPreset(name: freeName(name ?? settings.format.title + (settings.format == .psd ? "" : " " + settings.size.summary)), settings: settings)
        presets.append(preset)
        write(presets, Self.presetsKey)
        return preset
    }
    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = presets.firstIndex(where: { $0.id == id }), presets[index].title != name else { return }
        presets[index].name = freeName(name, besides: id)
        write(presets, Self.presetsKey)
    }
    func update(_ id: UUID, to settings: ExportSettings) {
        guard let index = presets.firstIndex(where: { $0.id == id }), presets[index].settings != settings else { return }
        presets[index].settings = settings
        write(presets, Self.presetsKey)
    }
    func delete(_ id: UUID) {
        let kept = presets.filter { $0.id != id }
        guard kept.count != presets.count else { return }
        presets = kept
        write(presets, Self.presetsKey)
    }
    /// Two presets of one name couldn't be told apart: the second is numbered.
    private func freeName(_ name: String, besides id: UUID? = nil) -> String {
        let taken = Set(presets.filter { $0.id != id }.map(\.title))
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name) \($0)" }.first { !taken.contains($0) }!
    }

    /// What an export of `last` writes, in the order the dialog lists them: the settings themselves, then the presets
    /// ticked beside them. Settings that only repeat a ticked preset aren't written twice.
    func outputs(of last: LastExport) -> [ExportSettings] {
        let ticked = presets.filter { last.presets.contains($0.id) }.map(\.settings)
        return (last.includesSettings && !ticked.contains { $0.makesSameFile(as: last.settings) } ? [last.settings] : []) + ticked
    }

    private func write(_ value: some Encodable, _ key: String) {
        guard let defaults, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
    /// A list's item, nil when it can't be read, so the others still are.
    private struct Readable<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }
}

/// The names exports go out under.
nonisolated enum ExportName {
    /// `name` with nothing in it a file's name can't hold.
    static func cleaned(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: "\0", with: "")
            .components(separatedBy: .newlines).joined()
    }
    /// A file for each of `settings`: `stem`, the suffix and the format's extension. Names that meet, each other's or one
    /// `isTaken` says is there already, get a number.
    static func files(_ settings: [ExportSettings], stem: String, isTaken: (String) -> Bool = { _ in false }) -> [String] {
        var used: Set<String> = []
        return settings.map { settings in
            let base = cleaned(stem + settings.suffix), ending = "." + settings.format.fileExtension
            var name = base + ending, number = 2
            // Disks as Macs come don't tell capitals from small letters.
            while used.contains(name.lowercased()) || isTaken(name) { name = "\(base) \(number)\(ending)"; number += 1 }
            used.insert(name.lowercased())
            return name
        }
    }
}

nonisolated extension ExportFormat {
    /// One flat picture, whatever the document holds.
    static let flat: [ExportFormat] = [.jpeg, .png, .webp, .heic, .tiff, .pdf]
    /// The formats a preset can be made of: any document can be written in them.
    var suitsPreset: Bool { Self.flat.contains(self) || self == .psd }
    var hasQuality: Bool { self == .jpeg || self == .webp || self == .heic }
    /// The formats that can be kept under a size.
    var takesLimit: Bool { self == .jpeg || self == .webp }
    /// The formats with a place for the photo's camera data.
    var holdsPhotoMetadata: Bool { hasQuality || self == .png || self == .tiff }
    /// The formats that can be written in a printer's inks.
    var takesSixteenBits: Bool { self == .png || self == .tiff }
    var takesCMYK: Bool { self == .jpeg || self == .tiff || self == .pdf }
    var fileExtension: String { type.preferredFilenameExtension ?? rawValue.lowercased() }
}
