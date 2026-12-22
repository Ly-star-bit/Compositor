import Foundation

/// The data bundle's film and print profiles as the Film window lists them, and the enlarger's neutral filter packs.
nonisolated struct FilmCatalog: Sendable {
    /// A multigrade paper's filter grade: the enlarger's magenta and yellow, and the print exposure, as a multiple of
    /// grade 2's, that holds mid gray.
    struct PaperGrade: Sendable {
        let name: String
        let magenta, yellow, exposure: Double
        /// Cyan, magenta, yellow.
        var pack: [Double] { [0, magenta, yellow] }
    }

    /// The multigrade paper's grades, softest first, from the engine's `paper_grades.json`. The engine's filter table
    /// has no row for a silver paper, so whoever hosts it sends the pack; without one a black-and-white film prints
    /// with whatever pack came before.
    static let paperGrades = [
        PaperGrade(name: "00", magenta: 0, yellow: 199, exposure: 0.5323),
        PaperGrade(name: "0", magenta: 0, yellow: 137.9, exposure: 0.6642),
        PaperGrade(name: "1", magenta: 0, yellow: 99.8, exposure: 0.8257),
        PaperGrade(name: "2", magenta: 0, yellow: 68, exposure: 1),
        PaperGrade(name: "3", magenta: 0, yellow: 34.1, exposure: 1.159),
        PaperGrade(name: "4", magenta: 39.1, yellow: 0, exposure: 1.334),
        PaperGrade(name: "5", magenta: 151.7, yellow: 0, exposure: 1.3507),
    ]
    static let defaultPaperGrade = "2"

    /// Every profile, grouped in `FilmStock.Group`'s order and by name inside a group.
    let stocks: [FilmStock]
    private let byID: [String: FilmStock]
    /// A derived profile's base: the engine loads the base's curves and overrides its name.
    private let bases: [String: String]
    /// Paper → enlarger illuminant → film → (cyan, magenta, yellow).
    private let packs: [String: [String: [String: [Double]]]]
    /// Film → its own grain: the `grain_amount` at which the engine renders the granularity its maker publishes.
    private let grain: [String: Double]

    /// The engine's data, in the app's resources.
    static func dataDirectory() throws -> URL {
        guard let url = Bundle.main.url(forResource: "SpektraData", withExtension: "bundle") else {
            throw FilmError(message: String(localized: "The film data is missing from the app."))
        }
        return url
    }

    init(data: URL) throws {
        let folder = data.appendingPathComponent("profiles", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        var info: [String: [String: Any]] = [:]
        var bases: [String: String] = [:]
        for file in files {
            let id = file.deletingPathExtension().lastPathComponent
            guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else {
                throw FilmError(message: String(localized: "A film profile can’t be read: \(id)"))
            }
            info[id] = root["info"] as? [String: Any] ?? [:]
            if let base = root["derived_from"] as? String { bases[id] = base }
        }

        // What a derived profile doesn't say, its base does.
        let merged = info.reduce(into: [String: [String: Any]]()) { merged, entry in
            let base = bases[entry.key].flatMap { info[$0] } ?? [:]
            merged[entry.key] = base.merging(entry.value) { _, own in own }
        }
        let stocks = merged.map { id, values -> FilmStock in
            func text(_ key: String) -> String? { (values[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            let target = text("target_print")
            let monochrome = text("channel_model") == "bw"
            let group: FilmStock.Group
            if text("stage") == "printing" {
                group = text("support") == "paper" ? .paper : .printFilm
            } else if monochrome {
                group = .blackAndWhite
            } else if text("type") == "positive" {
                group = .slide
            } else if target.flatMap({ merged[$0]?["support"] as? String }) == "film",
                      // A cine negative sold for still cameras (CineStill) says so over its base.
                      !(bases[id] != nil && info[id]?["use"] as? String == "still") {
                group = .cineNegative
            } else {
                group = .colorNegative
            }
            return FilmStock(id: id, name: text("name") ?? id, group: group, isBlackAndWhite: monochrome, targetPrint: target)
        }
        let order = FilmStock.Group.allCases
        self.stocks = stocks.sorted {
            let first = order.firstIndex(of: $0.group)!, second = order.firstIndex(of: $1.group)!
            return first != second ? first < second : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        byID = Dictionary(uniqueKeysWithValues: stocks.map { ($0.id, $0) })
        self.bases = bases
        packs = try Self.packs(data: data)
        grain = try JSONDecoder().decode([String: Double].self,
                                         from: Data(contentsOf: data.appendingPathComponent("film_grain.json")))
    }

    /// What a Grain amount of 1 is on this film; 1 for one with no figure of its own.
    func grainAmount(of film: String) -> Double { grain[film] ?? bases[film].flatMap { grain[$0] } ?? 1 }

    func stock(_ id: String) -> FilmStock? { byID[id] }

    /// The enlarger's neutral filtration for a film on a paper, as the engine's own table has it. A derived film
    /// uses its base's row. Nil where neither has one: slides are scanned, and silver paper has no table.
    func neutralPack(film: String, paper: String, illuminant: String) -> [Double]? {
        let rows = packs[paper]?[illuminant]
        return rows?[film] ?? bases[film].flatMap { rows?[$0] }
    }

    /// The engine's two tables, merged as it merges them: the second only fills films the first doesn't name.
    private static func packs(data: URL) throws -> [String: [String: [String: [Double]]]] {
        var result: [String: [String: [String: [Double]]]] = [:]
        for name in ["neutral_print_filters.json", "neutral_print_filters_colour.json"] {
            let file = data.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            let table = try JSONDecoder().decode([String: [String: [String: [Double]]]].self, from: Data(contentsOf: file))
            for (paper, illuminants) in table {
                for (illuminant, films) in illuminants {
                    for (film, pack) in films where pack.count == 3 && result[paper]?[illuminant]?[film] == nil {
                        result[paper, default: [:]][illuminant, default: [:]][film] = pack
                    }
                }
            }
        }
        return result
    }
}
