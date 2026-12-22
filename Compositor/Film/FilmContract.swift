import CoreGraphics
import Foundation

/// Film simulation: the types the engine bridge, the Film window and the document share.
///
/// The engine is the vendored SpektraEngine (`ThirdParty/SpektraEngine`, GPL-3.0-or-later, derived from spektrafilm
/// by Andrea Volpato); its data is `Resources/SpektraData.bundle`.

/// A film or a print material the engine can use: one of the data bundle's profiles.
nonisolated struct FilmStock: Identifiable, Hashable, Sendable {
    /// What it is, in the order the window lists them.
    enum Group: String, CaseIterable, Sendable {
        case colorNegative, slide, cineNegative, blackAndWhite, paper, printFilm
    }
    /// The profile's name, as the engine takes it: "kodak_portra_400".
    let id: String
    /// "Kodak Portra 400".
    let name: String
    let group: Group
    let isBlackAndWhite: Bool
    /// The print material the profile names, if any.
    let targetPrint: String?
    var isPrintMaterial: Bool { group == .paper || group == .printFilm }
}

/// One value of an engine parameter.
nonisolated enum FilmValue: Codable, Equatable, Sendable {
    case bool(Bool), number(Double), text(String)

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else { self = .text(try container.decode(String.self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }
}

/// The engine parameters that differ from its own defaults, by wire name (the engine's `params_schema`).
nonisolated struct FilmSettings: Codable, Equatable, Sendable {
    static let defaultFilm = "kodak_portra_400"
    static let defaultPaper = "kodak_portra_endura"

    var values: [String: FilmValue] = [:]

    var film: String {
        get { text("film_stock") ?? Self.defaultFilm }
        set { values["film_stock"] = .text(newValue) }
    }
    var paper: String {
        get { text("print_stock") ?? Self.defaultPaper }
        set { values["print_stock"] = .text(newValue) }
    }

    func bool(_ name: String) -> Bool? { if case .bool(let value) = values[name] { value } else { nil } }
    func number(_ name: String) -> Double? { if case .number(let value) = values[name] { value } else { nil } }
    func text(_ name: String) -> String? { if case .text(let value) = values[name] { value } else { nil } }
}

/// One parameter the engine takes, from its `params_schema`.
nonisolated struct FilmParameter: Identifiable, Sendable {
    let name: String
    let defaultValue: FilmValue
    let range: ClosedRange<Double>?
    let isInteger: Bool
    /// The schema's "print" layer: changing it prints the same negative again, which is much faster than developing.
    let isPrintSide: Bool
    var id: String { name }
}

/// A film gauge the film edge can draw, from the engine's own table.
nonisolated struct FilmEdgeFormat: Identifiable, Sendable {
    /// An `overscan_format` value: "135".
    let name: String
    let filmMM: Double
    /// The gate, across the film and along it, in millimeters; a frame must be cropped to this shape.
    let acrossMM: Double
    let alongMM: Double
    var id: String { name }
}

/// How large a render: 1600 or 3400 on the long side, or every pixel of the source.
nonisolated enum FilmTier: String, Sendable { case live, preview, full }

/// What a render is made from.
nonisolated enum FilmSource: Sendable {
    /// A picture already developed: a layer's pixels.
    case picture(CGImage)
    /// A camera RAW file, decoded to linear light so its whole latitude reaches the film.
    case raw(URL)
}

nonisolated struct FilmError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The engine as the window uses it. `open` once, then `render` as often as the settings change.
nonisolated protocol FilmRendering: Sendable {
    func catalog() async throws -> [FilmStock]
    func parameters() async throws -> [FilmParameter]
    func filmEdgeFormats() async throws -> [FilmEdgeFormat]
    /// Reads the source and returns its size in pixels.
    func open(_ source: FilmSource) async throws -> CGSize
    /// The print, as a 16-bit sRGB picture carrying the source's transparency. With the film edge on it is larger than
    /// the source's frame, and opaque.
    func render(_ settings: FilmSettings, tier: FilmTier) async throws -> CGImage
    func close() async
}

/// The layer a render is made from.
nonisolated struct FilmLayerSource: Sendable {
    let layerID: UUID
    let name: String
    /// The layer's own pixels, at full size, untransformed.
    let image: CGImage
}
