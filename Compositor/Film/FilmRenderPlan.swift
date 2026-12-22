import CoreGraphics
import Foundation

/// The part of a source handed to the engine, in its pixels from the top left.
nonisolated struct FilmCrop: Equatable, Sendable {
    var x, y, width, height: Int
}

/// What a set of Film settings asks of the engine for one picture: every parameter it should hold, and how the
/// picture is cut first. The settings say only what differs from these defaults, and always win over them.
nonisolated struct FilmRenderPlan {
    /// A unit of the enlarger's yellow and magenta shifts, in CC. The engine's own 1 moves nothing one can see.
    static let filterShiftScale = 40.0
    /// Parameters that describe the pictures passed in and out, which are the renderer's to set.
    static let fixed: Set<String> = ["input_color_space", "input_cctf_decoding", "output_color_space", "output_cctf_encoding"]
    /// The room between the two pictures of a half-frame pair, as the engine lays them out.
    private static let pairAdvanceMM = 19.0

    var params: [String: FilmValue]
    var crop: FilmCrop
    /// The result is a Digital Intermediate in Cineon code, to be viewed through the cube.
    var isCineon: Bool

    var hasFilmEdge: Bool { params["overscan_active"] == .bool(true) }

    /// The renderer's own defaults where they differ from the engine's: a camera RAW is linear light, so it is
    /// metered; a picture that is already developed keeps the exposure it was given.
    static func ownDefaults(isRAW: Bool) -> [String: FilmValue] {
        ["auto_exposure": .bool(isRAW), "filter_shift_scale": .number(filterShiftScale)]
    }

    /// `defaults` are the engine's own, for every parameter; `integers` names those that take whole numbers.
    init(settings: FilmSettings, isRAW: Bool, width: Int, height: Int, catalog: FilmCatalog,
         formats: [FilmEdgeFormat], defaults: [String: FilmValue], integers: Set<String>) {
        var params = defaults.merging(Self.ownDefaults(isRAW: isRAW)) { _, own in own }
        let film = settings.text("film_stock") ?? FilmSettings.defaultFilm
        let stock = catalog.stock(film)
        let paper = settings.text("print_stock") ?? stock?.targetPrint ?? FilmSettings.defaultPaper
        params["film_stock"] = .text(film)
        params["print_stock"] = .text(paper)
        // A slide is the picture itself: it is scanned, not printed.
        if stock?.group == .slide { params["scan_film"] = .bool(true) }
        // The grain's three sublayers are the color films' model.
        if stock?.isBlackAndWhite == true { params["grain_sublayers_active"] = .bool(false) }
        params.merge(settings.values) { _, asked in asked }

        params["input_color_space"] = .text("ProPhoto RGB")
        params["input_cctf_decoding"] = .bool(false)
        params["output_cctf_encoding"] = .bool(true)

        func flag(_ name: String) -> Bool { params[name] == .bool(true) }
        let silver = catalog.stock(paper)?.isBlackAndWhite == true
        // The engine has no extended range for a silver paper and refuses it.
        if silver { params["extended_dynamic_range"] = .bool(false) }

        // The window's own setting, not the engine's. On a multigrade paper the grade is the filter pack, so the
        // shifts that would move it off the grade are left at rest.
        var grade: FilmCatalog.PaperGrade?
        let asked = params.removeValue(forKey: "paper_grade")
        if silver, stock?.isBlackAndWhite == true {
            var name = FilmCatalog.defaultPaperGrade
            if case .text(let value) = asked { name = value }
            grade = FilmCatalog.paperGrades.first { $0.name == name }
                ?? FilmCatalog.paperGrades.first { $0.name == FilmCatalog.defaultPaperGrade }
            params["y_filter_shift"] = .number(0)
            params["m_filter_shift"] = .number(0)
        }
        // A value the engine would refuse is left as it is, for the engine to refuse.
        if let grade, case .number(let exposure) = params["print_exposure"] ?? .number(1), (0.05 ... 20).contains(exposure) {
            params["print_exposure"] = .number(min(20, max(0.05, exposure * grade.exposure)))
        }
        // The Grain amount is a multiple of the film's own.
        if case .number(let strength) = params["grain_amount"] ?? .number(1), (0 ... 2).contains(strength) {
            params["grain_amount"] = .number(min(2, strength * catalog.grainAmount(of: film)))
        }

        // The pair's own filter pack. Sent with every change, since the engine would otherwise keep the last pair's.
        var illuminant = "TH-KG3"
        if case .text(let name) = params["enlarger_illuminant"] { illuminant = name }
        let pack = grade?.pack ?? catalog.neutralPack(film: film, paper: paper, illuminant: illuminant)
        for (name, value) in zip(["c_filter_neutral", "m_filter_neutral", "y_filter_neutral"], pack ?? [])
        where settings.values[name] == nil {
            params[name] = .number(value)
        }

        isCineon = flag("digital_intermediate") && !flag("scan_film") && stock?.group != .slide
        // The cube reads Cineon code in ProPhoto primaries.
        params["output_color_space"] = .text(isCineon ? "ProPhoto RGB" : "sRGB")

        var crop = FilmCrop(x: 0, y: 0, width: width, height: height)
        if flag("overscan_active") {
            var name = "135"
            if case .text(let asked) = params["overscan_format"] { name = asked }
            if let format = formats.first(where: { $0.name == name }) {
                // Cut here, not by the engine: it takes the film's millimeters from the frame it is handed.
                func fraction(_ name: String, _ fallback: Double) -> Double {
                    if case .number(let value) = params[name] { min(max(value, 0), 1) } else { fallback }
                }
                let left = Int((fraction("geometry_crop_x", 0) * Double(width)).rounded())
                let top = Int((fraction("geometry_crop_y", 0) * Double(height)).rounded())
                let region = FilmCrop(x: min(left, width - 1), y: min(top, height - 1),
                                      width: max(1, min(width - left, Int((fraction("geometry_crop_w", 1) * Double(width)).rounded()))),
                                      height: max(1, min(height - top, Int((fraction("geometry_crop_h", 1) * Double(height)).rounded()))))
                crop = Self.gate(format, pair: flag("overscan_pair") && name == "135_half", in: region)
                for (axis, value) in [("x", 0.0), ("y", 0), ("w", 1), ("h", 1)] { params["geometry_crop_\(axis)"] = .number(value) }
            }
            // The edge print names the film, as real stock does.
            if settings.values["overscan_edge_text"] == nil, let stock {
                let name = stock.name.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces)
                params["overscan_edge_text"] = .text(name.uppercased())
            }
        }
        self.crop = crop

        // The engine drops a fraction, which would then look like a change on every render.
        for name in integers {
            if case .number(let value) = params[name], value.isFinite { params[name] = .number(value.rounded(.towardZero)) }
        }
        self.params = params
    }

    /// The largest cut of `region`, centered, with the shape of the gauge's gate, lying the way the region does.
    static func gate(_ format: FilmEdgeFormat, pair: Bool, in region: FilmCrop) -> FilmCrop {
        let long = pair ? format.alongMM + pairAdvanceMM : max(format.alongMM, format.acrossMM)
        let short = pair ? format.acrossMM : min(format.alongMM, format.acrossMM)
        let shape = region.width >= region.height ? long / short : short / long
        var cut = region
        if Double(region.width) > Double(region.height) * shape {
            cut.width = max(1, Int((Double(region.height) * shape).rounded()))
        } else {
            cut.height = max(1, Int((Double(region.width) / shape).rounded()))
        }
        cut.x += (region.width - cut.width) / 2
        cut.y += (region.height - cut.height) / 2
        return cut
    }
}
