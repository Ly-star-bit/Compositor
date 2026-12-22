import Foundation

/// One value in a choice: what the engine takes, and the English key of its name.
nonisolated struct FilmChoice: Sendable {
    let value: String
    let title: String

    init(_ value: String, _ title: String) {
        self.value = value
        self.title = title
    }
}

/// A slider's reach and feel. The engine's own range still bounds what's typed; `reach` is only where the track ends.
nonisolated struct FilmSlider: Sendable {
    /// In the shown units; nil for the engine's whole range.
    var reach: ClosedRange<Double>?
    var decimals = 2
    /// Equal steps of the track are equal ratios: for scales such as millimeters or a multiplier.
    var logarithmic = false
    /// Above 1, more of the track for the low end.
    var curve = 1.0
    /// A parameter whose value turns the engine's into the shown one: the CC a unit of an enlarger shift is.
    var scaledBy: String?
    /// The track's end on a pair that prints from a measured table, which holds less.
    var tableReach: ClosedRange<Double>?
    /// Named values to pick from beside the slider.
    var presets: [(title: String, value: Double)] = []

    /// Where `value` sits along a track over `range`.
    func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
        let low = range.lowerBound, high = range.upperBound
        guard high > low, value.isFinite else { return 0 }
        let clamped = min(high, max(low, value))
        if logarithmic, low > 0 { return log(clamped / low) / log(high / low) }
        return pow((clamped - low) / (high - low), 1 / curve)
    }

    /// The value at `fraction` along a track over `range`, at the slider's precision.
    func value(at fraction: Double, in range: ClosedRange<Double>) -> Double {
        let low = range.lowerBound, high = range.upperBound
        let position = min(1, max(0, fraction))
        let raw = logarithmic && low > 0 ? low * pow(high / low, position) : low + pow(position, curve) * (high - low)
        let step = pow(10, Double(decimals))
        return min(high, max(low, (raw * step).rounded() / step))
    }
}

nonisolated enum FilmControlKind: Sendable {
    case slider(FilmSlider)
    case toggle
    case choice([FilmChoice])
    /// The film gauges, from the engine's own table.
    case edgeFormat
    case text
    /// A random draw: a button for another one.
    case seed
}

/// What decides whether a control applies: the settings as they stand, and the film and print material they name.
nonisolated struct FilmContext: Sendable {
    var settings = FilmSettings()
    var parameters: [String: FilmParameter] = [:]
    var film: FilmStock?
    var paper: FilmStock?
    var isRAW = false

    /// What a render uses for `name` when the settings don't say. A few follow the film and the source rather than
    /// the schema, as `FilmRendering` renders them: a slide is scanned, a film prints on its own paper, only a RAW
    /// file is metered.
    func defaultValue(_ name: String) -> FilmValue? {
        switch name {
        case "film_stock": .text(FilmSettings.defaultFilm)
        case "print_stock": .text(film?.targetPrint ?? FilmSettings.defaultPaper)
        case "scan_film": .bool(isSlide)
        case "grain_sublayers_active": .bool(film?.isBlackAndWhite != true)
        case "auto_exposure": .bool(isRAW)
        case "paper_grade": .text(FilmCatalog.defaultPaperGrade)
        default: parameters[name]?.defaultValue
        }
    }

    func on(_ name: String) -> Bool {
        if case .bool(let value) = settings.values[name] ?? defaultValue(name) { return value }
        return false
    }
    func number(_ name: String) -> Double {
        if case .number(let value) = settings.values[name] ?? defaultValue(name) { return value }
        return 0
    }
    func text(_ name: String) -> String {
        if case .text(let value) = settings.values[name] ?? defaultValue(name) { return value }
        return ""
    }
    var paperID: String { text("print_stock") }

    var scansFilm: Bool { on("scan_film") }
    var isSlide: Bool { film?.group == .slide }
    /// The digital intermediate replaces the paper, but a scan wins over it and a slide has none.
    var usesDigitalIntermediate: Bool { on("digital_intermediate") && !scansFilm && !isSlide }
    var printsOnPaper: Bool { !scansFilm && !usesDigitalIntermediate }
    var isSilverPaper: Bool { paper?.isBlackAndWhite == true }
    /// The one pair the engine prints from a measured table rather than through the enlarger.
    var printsFromTable: Bool { film?.id == "kodak_portra_400" && paperID == "kodak_portra_endura" }
    var edgeOn: Bool { on("overscan_active") }
    var edgeFormat: String { settings.text("overscan_format") ?? "135" }
    var isHalfFrame: Bool { edgeFormat == "135_half" }
    var is135: Bool { edgeFormat == "135" || edgeFormat == "135_half" }
    var is120: Bool { edgeFormat.hasPrefix("120_") }
    var isPair: Bool { edgeOn && isHalfFrame && on("overscan_pair") }
    /// The date back draws on 135, half frame and 120 up to 6×9 only, once the film edge shows the gauge.
    var takesDate: Bool {
        !edgeOn || is135 || ["120_645", "120_6x6", "120_6x7", "120_6x8", "120_6x9"].contains(edgeFormat)
    }
    /// Whether the engine applies a contrast mask to what's being made.
    var takesMask: Bool { printsOnPaper && !printsFromTable }
    var hasLeak: Bool { text("leak_kind") != "off" && text("leak_kind") != "" }
}

/// One parameter's control in the Film Simulation window.
nonisolated struct FilmControl: Identifiable, Sendable {
    /// The engine's wire name.
    let name: String
    /// English; the window looks it up.
    let title: String
    let kind: FilmControlKind
    var help: String?
    var advanced = false
    var shownWhen: @Sendable (FilmContext) -> Bool = { _ in true }
    var id: String { name }
}

/// A group of controls the window folds away together.
nonisolated struct FilmSection: Identifiable, Sendable {
    let id: String
    let title: String
    let controls: [FilmControl]
    /// Said in place of the controls, or above them, when something about the settings needs saying.
    var note: @Sendable (FilmContext) -> String? = { _ in nil }
    var isShown: @Sendable (FilmContext) -> Bool = { _ in true }
}

private nonisolated func slider(_ name: String, _ title: String, _ reach: ClosedRange<Double>? = nil, decimals: Int = 2,
                                logarithmic: Bool = false, curve: Double = 1, scaledBy: String? = nil,
                                tableReach: ClosedRange<Double>? = nil,
                                presets: [(title: String, value: Double)] = [], help: String? = nil, advanced: Bool = false,
                                when: @escaping @Sendable (FilmContext) -> Bool = { _ in true }) -> FilmControl {
    FilmControl(name: name, title: title,
                kind: .slider(FilmSlider(reach: reach, decimals: decimals, logarithmic: logarithmic, curve: curve,
                                         scaledBy: scaledBy, tableReach: tableReach, presets: presets)),
                help: help, advanced: advanced, shownWhen: when)
}

private nonisolated func toggle(_ name: String, _ title: String, help: String? = nil, advanced: Bool = false,
                                when: @escaping @Sendable (FilmContext) -> Bool = { _ in true }) -> FilmControl {
    FilmControl(name: name, title: title, kind: .toggle, help: help, advanced: advanced, shownWhen: when)
}

private nonisolated func choice(_ name: String, _ title: String, _ choices: [FilmChoice], help: String? = nil,
                                advanced: Bool = false,
                                when: @escaping @Sendable (FilmContext) -> Bool = { _ in true }) -> FilmControl {
    FilmControl(name: name, title: title, kind: .choice(choices), help: help, advanced: advanced, shownWhen: when)
}

private nonisolated func field(_ name: String, _ title: String, help: String? = nil, advanced: Bool = false,
                               when: @escaping @Sendable (FilmContext) -> Bool = { _ in true }) -> FilmControl {
    FilmControl(name: name, title: title, kind: .text, help: help, advanced: advanced, shownWhen: when)
}

private nonisolated func seed(_ name: String, _ title: String, advanced: Bool = false,
                              when: @escaping @Sendable (FilmContext) -> Bool = { _ in true }) -> FilmControl {
    FilmControl(name: name, title: title, kind: .seed, advanced: advanced, shownWhen: when)
}

extension FilmSection {
    /// Every section under the film and the print material, in the order the window lists them. The film, the print
    /// material and `scan_film` have their own controls.
    static let all: [FilmSection] = [exposure, enlarger, grain, halation, color, scanner, diffusion, lens, format,
                                     filmEdge, dateImprint, leaks, contrastMask, latitude, intermediate]

    static let exposure = FilmSection(id: "exposure", title: "Exposure", controls: [
        slider("exposure_compensation_ev", "Exposure (EV)", -5...5),
        toggle("auto_exposure", "Auto exposure", help: "Meters the picture and places it on the film."),
        choice("auto_exposure_method", "Metering", [
            FilmChoice("center_weighted", "Center-weighted"), FilmChoice("balanced", "Balanced"),
            FilmChoice("center", "Central"), FilmChoice("protect_highlights", "Protect highlights"),
            FilmChoice("protect_shadows", "Protect shadows"), FilmChoice("average", "Average"),
            FilmChoice("median", "Median"),
        ], when: { $0.on("auto_exposure") }),
        choice("camera_filter", "Lens color filter", [
            FilmChoice("", "None"), FilmChoice("w8", "Yellow (No. 8)"), FilmChoice("w11", "Yellow-green (No. 11)"),
            FilmChoice("w12", "Deep yellow (No. 12)"), FilmChoice("w15", "Deep yellow (No. 15)"),
            FilmChoice("w21", "Orange (No. 21)"), FilmChoice("w25", "Red (No. 25)"), FilmChoice("w47", "Blue (No. 47)"),
            FilmChoice("w58", "Green (No. 58)"),
        ], help: "A color filter in front of the lens, as black-and-white photographers use."),
    ])

    static let enlarger = FilmSection(id: "enlarger", title: "Printing", controls: [
        slider("print_exposure", "Print exposure (×)", 0.25...4, logarithmic: true,
               help: "More light on the paper prints a negative darker.", when: { $0.printsOnPaper }),
        slider("y_filter_shift", "Yellow filter (CC)", -40...40, decimals: 0, scaledBy: "filter_shift_scale",
               help: "On a negative's print, more yellow filtration makes the print bluer.",
               when: { $0.printsOnPaper && !$0.isSilverPaper }),
        slider("m_filter_shift", "Magenta filter (CC)", -40...40, decimals: 0, scaledBy: "filter_shift_scale",
               help: "On a negative's print, more magenta filtration makes the print greener.",
               when: { $0.printsOnPaper && !$0.isSilverPaper }),
        slider("preflash_exposure", "Preflash", 0...0.5, decimals: 3,
               help: "A faint even exposure on the paper that softens highlights.", when: { $0.printsOnPaper }),
    ], note: {
        $0.scansFilm ? "The film is scanned directly, so there is no print to adjust."
            : $0.usesDigitalIntermediate ? "The digital intermediate takes the paper's place." : nil
    })

    static let grain = FilmSection(id: "grain", title: "Grain", controls: [
        toggle("grain_active", "Film grain"),
        slider("grain_amount", "Grain amount", when: { $0.on("grain_active") }),
        slider("grain_softness_um", "Softness (µm)", decimals: 1, when: { $0.on("grain_active") }),
        toggle("grain_sublayers_active", "Grain in every sublayer", advanced: true, when: { $0.on("grain_active") }),
        seed("grain_seed", "Grain pattern", advanced: true, when: { $0.on("grain_active") }),
    ])

    static let halation = FilmSection(id: "halation", title: "Halation and Scatter", controls: [
        toggle("halation_active", "Halation"),
        slider("halation_amount", "Halation amount", when: { $0.on("halation_active") }),
        slider("halation_scatter_amount", "Scatter in the emulsion", when: { $0.on("halation_active") }),
        slider("halation_boost_ev", "Highlight boost (EV)", when: { $0.on("halation_active") }),
        toggle("antihalation_removed", "Remove the anti-halation layer",
               help: "As on a cine negative with its remjet stripped: strong red halos.", advanced: true,
               when: { $0.on("halation_active") }),
        slider("halation_headroom_ev", "Clipped highlight headroom (EV)", decimals: 1,
               help: "How far above white a clipped highlight is taken to have been.", advanced: true,
               when: { $0.on("halation_active") && ($0.on("antihalation_removed") || $0.film?.id == "cinestill_800t") }),
    ])

    static let color = FilmSection(id: "color", title: "Color and Contrast", controls: [
        slider("density_curve_gamma", "Film contrast", 0.5...2, logarithmic: true, tableReach: 0.5...1.3),
        toggle("dir_couplers_active", "Couplers (DIR)",
               help: "The development inhibitors that give color film its saturation and edge contrast."),
        // Past 1.5 the film's curve stops being monotonic.
        slider("dir_couplers_amount", "Coupler amount", 0...1.5, when: { $0.on("dir_couplers_active") }),
        toggle("extended_dynamic_range", "Extended dynamic range print",
               help: "Holds more of the shadows and highlights on the paper.",
               when: { $0.printsOnPaper && $0.paper?.isBlackAndWhite != true }),
    ])

    static let scanner = FilmSection(id: "scanner", title: "Scanner and Glare", controls: [
        toggle("glare_active", "Print glare", help: "The veil of light off a print's surface."),
        slider("glare_amount", "Glare amount", curve: 2, when: { $0.on("glare_active") }),
        toggle("scanner_white_correction", "Scanner white correction"),
        toggle("scanner_black_correction", "Scanner black correction"),
        slider("scanner_lens_blur", "Scanner lens blur", 0...5),
    ])

    static let diffusion = FilmSection(id: "diffusion", title: "Diffusion Filter", controls: [
        toggle("diffusion_filter_active", "Diffusion filter"),
        choice("diffusion_filter_family", "Filter type", [
            FilmChoice("black_pro_mist", "Black Pro-Mist"), FilmChoice("pro_mist", "Pro-Mist"),
            FilmChoice("glimmerglass", "Glimmerglass"), FilmChoice("cinebloom", "CineBloom"),
        ], when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_strength", "Strength", when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_spatial_scale", "Spread", logarithmic: true, advanced: true,
               when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_halo_warmth", "Halo warmth", advanced: true, when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_core_intensity", "Core intensity", advanced: true, when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_core_size", "Core size", logarithmic: true, advanced: true,
               when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_halo_intensity", "Halo intensity", advanced: true, when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_halo_size", "Halo size", logarithmic: true, advanced: true,
               when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_bloom_intensity", "Bloom intensity", advanced: true,
               when: { $0.on("diffusion_filter_active") }),
        slider("diffusion_filter_bloom_size", "Bloom size", logarithmic: true, advanced: true,
               when: { $0.on("diffusion_filter_active") }),
    ])

    static let lens = FilmSection(id: "lens", title: "Lens", controls: [
        slider("lens_blur_um", "Lens blur (µm)", 0...50, decimals: 1),
        toggle("lens_aberrations_active", "Lens aberrations"),
        slider("lens_field_curvature_um", "Field curvature (µm)", decimals: 0, when: { $0.on("lens_aberrations_active") }),
        slider("lens_astigmatism_um", "Astigmatism (µm)", decimals: 0, when: { $0.on("lens_aberrations_active") }),
        slider("lens_coma_um", "Coma (µm)", decimals: 0, when: { $0.on("lens_aberrations_active") }),
        slider("lens_spherical_amount", "Spherical aberration", when: { $0.on("lens_aberrations_active") }),
        slider("lens_lateral_ca_r", "Color fringing, red", when: { $0.on("lens_aberrations_active") }),
        slider("lens_lateral_ca_b", "Color fringing, blue", when: { $0.on("lens_aberrations_active") }),
        slider("lens_loca_um", "Axial color (µm)", decimals: 1, when: { $0.on("lens_aberrations_active") }),
        choice("lens_loca_sign", "Fringe color", [FilmChoice("purple", "Purple"), FilmChoice("green", "Green")],
               advanced: true, when: { $0.on("lens_aberrations_active") && $0.number("lens_loca_um") > 0 }),
        slider("lens_loca_highlight_gate", "Fringes on highlights only", advanced: true,
               when: { $0.on("lens_aberrations_active") && $0.number("lens_loca_um") > 0 }),
        slider("lens_spherical_um", "Spherical blur (µm)", decimals: 0, advanced: true,
               when: { $0.on("lens_aberrations_active") && $0.number("lens_spherical_amount") > 0 }),
        slider("lens_field_exponent", "Falloff toward the edges", advanced: true, when: { $0.on("lens_aberrations_active") }),
        slider("lens_sharp_radius", "Sharp center radius", advanced: true, when: { $0.on("lens_aberrations_active") }),
    ])

    static let format = FilmSection(id: "format", title: "Film Size", controls: [
        slider("film_format_mm", "Frame's long side (mm)", 3...300, decimals: 1, logarithmic: true,
               presets: [("Super 8 (5.8 mm)", 5.8), ("16 mm (12.4 mm)", 12.4), ("135 half frame (24 mm)", 24),
                         ("135 (35 mm)", 35), ("120 6×4.5 (56 mm)", 56), ("120 6×7 (70 mm)", 70),
                         ("4×5 sheet (127 mm)", 127), ("8×10 sheet (254 mm)", 254)],
               help: "The smaller the film, the larger its grain and blur show.", when: { !$0.edgeOn }),
    ], note: { $0.edgeOn ? "The film edge's gauge sets the film's size." : nil })

    static let filmEdge = FilmSection(id: "edge", title: "Film Edge", controls: [
        toggle("overscan_active", "Show the film edge",
               help: "Scans past the frame: rebate, perforations and edge print. The picture is cropped to the frame's shape."),
        FilmControl(name: "overscan_format", title: "Film gauge", kind: .edgeFormat, shownWhen: { $0.edgeOn }),
        choice("overscan_mode", "Edge view", [FilmChoice("strip", "Whole strip"), FilmChoice("filed", "Filed-out carrier")],
               when: { $0.edgeOn }),
        slider("overscan_frame_number", "Frame number", decimals: 0, help: "0 draws one at random.", when: { $0.edgeOn }),
        field("overscan_edge_text", "Edge text", help: "Empty prints the film's name.", when: { $0.edgeOn }),
        toggle("overscan_pair", "Two half frames on one strip", when: { $0.edgeOn && $0.isHalfFrame }),
        choice("overscan_perforation", "Perforations", [FilmChoice("none", "None"), FilmChoice("ks65", "Cut from 65 mm cine film")],
               when: { $0.edgeOn && $0.is120 }),
        choice("overscan_holes", "Through the holes", [FilmChoice("white", "Lit through"), FilmChoice("black", "Black")],
               when: { $0.edgeOn }),
        choice("overscan_carrier", "Past the film", [FilmChoice("none", "Nothing"), FilmChoice("black", "Black carrier"),
                                                     FilmChoice("open", "Open light")], when: { $0.edgeOn }),
        choice("overscan_gate", "Gate corners", [
            FilmChoice("auto", "Camera's own"), FilmChoice("square", "Square"), FilmChoice("rounded", "Rounded"),
            FilmChoice("eared", "Eared"), FilmChoice("shouldered", "Shouldered"), FilmChoice("kicked", "Kicked"),
        ], advanced: true, when: { $0.edgeOn }),
        slider("overscan_fog", "Edge fog", when: { $0.edgeOn }),
        slider("overscan_leaks", "Edge leaks", when: { $0.edgeOn }),
        slider("overscan_falloff", "Corner falloff", advanced: true, when: { $0.edgeOn }),
        slider("overscan_f_number", "Aperture (f/)", 0...22, decimals: 1,
               help: "Sets how soft the frame's edge is; 0 takes f/5.6.", advanced: true, when: { $0.edgeOn }),
        seed("overscan_camera_seed", "Camera variation", advanced: true, when: { $0.edgeOn }),
        seed("overscan_frame_seed", "Frame variation", advanced: true, when: { $0.edgeOn }),
    ], note: {
        $0.isPair ? "The middle of the picture becomes the gap between the two. To pair two different shots, join them into one picture first." : nil
    })

    static let dateImprint = FilmSection(id: "date", title: "Date Imprint", controls: [
        toggle("date_imprint_active", "Imprint the date", when: { $0.takesDate }),
        choice("date_imprint_style", "Style", [
            FilmChoice("lcd", "LCD digits"), FilmChoice("dots", "Dot matrix"), FilmChoice("data", "Shooting data"),
        ], help: "Shooting data prints only with the film edge on.", when: { $0.takesDate && $0.on("date_imprint_active") }),
        field("date_imprint_text", "Text", when: { $0.takesDate && $0.on("date_imprint_active") }),
        field("date_imprint_text_b", "Second frame's text", when: { $0.on("date_imprint_active") && $0.isPair }),
        choice("date_imprint_corner", "Corner", [
            FilmChoice("br", "Bottom right"), FilmChoice("bl", "Bottom left"),
            FilmChoice("tr", "Top right"), FilmChoice("tl", "Top left"),
        ], when: { $0.takesDate && $0.on("date_imprint_active") }),
        choice("date_imprint_placement", "Placement", [FilmChoice("frame", "In the picture"), FilmChoice("rebate", "On the film edge")],
               when: { $0.takesDate && $0.on("date_imprint_active") && $0.edgeOn }),
        slider("date_imprint_ev", "Brightness (EV)", when: { $0.takesDate && $0.on("date_imprint_active") }),
        slider("date_imprint_size", "Size", when: { $0.takesDate && $0.on("date_imprint_active") }),
        slider("date_imprint_inset_x", "Side margin (mm)", 0...10, decimals: 1, advanced: true,
               when: { $0.takesDate && $0.on("date_imprint_active") }),
        slider("date_imprint_inset_y", "Top or bottom margin (mm)", 0...10, decimals: 1, advanced: true,
               when: { $0.takesDate && $0.on("date_imprint_active") }),
        field("date_imprint_data_text", "Data line", help: "A second line of shooting data beside the frame.",
              advanced: true, when: { $0.takesDate && $0.edgeOn && $0.on("date_imprint_active") }),
        choice("date_imprint_data_placement", "Data line's place", [
            FilmChoice("gap", "Between frames"), FilmChoice("perfs", "Between perforations"),
        ], help: "Between perforations, separate the fields with |.", advanced: true,
               when: { $0.edgeOn && $0.is135 && $0.on("date_imprint_active") }),
        field("date_imprint_data_leader", "Roll leader data", help: "Printed before frame 1 only.", advanced: true,
              when: { $0.edgeOn && $0.is135 && $0.on("date_imprint_active") && $0.text("date_imprint_data_placement") == "perfs" }),
    ], note: { $0.takesDate ? nil : "This film format has no date back." })

    static let leaks = FilmSection(id: "leaks", title: "Light Leaks", controls: [
        choice("leak_kind", "Leak", [
            FilmChoice("off", "Off"), FilmChoice("auto", "Automatic"), FilmChoice("band", "Band"),
            FilmChoice("wash", "Wash"), FilmChoice("spot", "Spot"),
        ]),
        slider("leak_amount", "Strength", when: { $0.hasLeak }),
        slider("leak_edge", "Edge burn", help: "Light creeping in from the film's edge."),
        seed("leak_seed", "Leak pattern", when: { $0.hasLeak || $0.number("leak_edge") > 0 }),
        slider("leak_rate", "Likelihood", advanced: true, when: { $0.hasLeak }),
        slider("leak_front", "Front light share", help: "-1 leaves it to the camera.", advanced: true, when: { $0.hasLeak }),
    ])

    static let contrastMask = FilmSection(id: "mask", title: "Contrast Mask", controls: [
        toggle("contrast_mask_active", "Contrast mask",
               help: "Dodges and burns large areas as a darkroom's unsharp mask does.", when: { $0.takesMask }),
        slider("contrast_mask_highlights", "Highlights", when: { $0.takesMask && $0.on("contrast_mask_active") }),
        slider("contrast_mask_shadows", "Shadows", when: { $0.takesMask && $0.on("contrast_mask_active") }),
        slider("contrast_mask_scale", "Mask radius", decimals: 3, logarithmic: true,
               when: { $0.takesMask && $0.on("contrast_mask_active") }),
        slider("contrast_mask_core", "Untouched midtones (stops)", advanced: true,
               when: { $0.takesMask && $0.on("contrast_mask_active") }),
    ], note: {
        !$0.printsOnPaper ? "Only a print on paper or print film can be masked."
            : $0.printsFromTable ? "Portra 400 on Portra Endura prints from a measured table, which takes no mask." : nil
    })

    static let latitude = FilmSection(id: "latitude", title: "Scene Latitude", controls: [
        toggle("scene_latitude_active", "Fit the scene to the film",
               help: "Compresses highlights and shadows before the film records them."),
        slider("scene_latitude_highlight_room", "Highlight compression (EV)", 0...8, when: { $0.on("scene_latitude_active") }),
        slider("scene_latitude_shadow_room", "Shadow lift (EV)", 0...8, when: { $0.on("scene_latitude_active") }),
        slider("scene_latitude_highlight_knee", "Highlights start at (EV)", -4...8, when: { $0.on("scene_latitude_active") }),
        slider("scene_latitude_shadow_knee", "Shadows start at (EV)", -8...4, when: { $0.on("scene_latitude_active") }),
        slider("scene_latitude_rolloff", "Roll-off", advanced: true, when: { $0.on("scene_latitude_active") }),
        slider("scene_latitude_max_lift", "Most lift (EV)", 0.25...8, advanced: true, when: { $0.on("scene_latitude_active") }),
        choice("scene_latitude_norm", "Measured by", [
            FilmChoice("power", "Power norm"), FilmChoice("y", "Luminance"), FilmChoice("max", "Brightest channel"),
        ], advanced: true, when: { $0.on("scene_latitude_active") }),
        slider("scene_latitude_split", "Second frame starts at", help: "0 uses one curve for both frames.", advanced: true,
               when: { $0.isPair }),
        toggle("scene_latitude_b_active", "Fit the second frame", advanced: true,
               when: { $0.isPair && $0.number("scene_latitude_split") > 0 }),
        slider("scene_latitude_b_highlight_room", "Second: highlight compression (EV)", 0...8, advanced: true,
               when: { $0.isPair && $0.on("scene_latitude_b_active") }),
        slider("scene_latitude_b_shadow_room", "Second: shadow lift (EV)", 0...8, advanced: true,
               when: { $0.isPair && $0.on("scene_latitude_b_active") }),
        slider("scene_latitude_b_highlight_knee", "Second: highlights start at (EV)", -4...8, advanced: true,
               when: { $0.isPair && $0.on("scene_latitude_b_active") }),
        slider("scene_latitude_b_shadow_knee", "Second: shadows start at (EV)", -8...4, advanced: true,
               when: { $0.isPair && $0.on("scene_latitude_b_active") }),
    ])

    static let intermediate = FilmSection(id: "intermediate", title: "Digital Intermediate", controls: [
        toggle("digital_intermediate", "Digital intermediate (Cineon log)",
               help: "Takes the negative to a Cineon intermediate and shows it through a neutral view, without a paper's look.",
               when: { !$0.scansFilm && !$0.isSlide }),
        toggle("digital_intermediate_blue_compensation", "Blue compensation", when: { $0.usesDigitalIntermediate }),
    ], note: { $0.scansFilm || $0.isSlide ? "Only a negative that is printed has a digital intermediate." : nil })
}
