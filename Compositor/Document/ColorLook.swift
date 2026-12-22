import CoreGraphics
import CryptoKit
import Foundation

/// The makers whose cameras' built-in color styles the Camera looks follow, in the order the panel groups them.
nonisolated enum CameraBrand: String, CaseIterable, Sendable {
    case fujifilm = "Fujifilm", sony = "Sony", panasonic = "Panasonic"
    var title: String { rawValue.localized }
}

/// Color Lookup's families of looks, in the order its panel shows them.
nonisolated enum ColorLookCategory: String, CaseIterable, Sendable {
    case skin = "Skin Tone", film = "Film", cinema = "Cinema", camera = "Camera", mono = "Black & White", imported = "Imported"
    var title: String { rawValue.localized }
}

/// A Color Lookup's settings (Photoshop's Color Lookup): a look, built in or imported from a .cube file, how strongly it
/// applies, and how far skin is kept from its color cast.
nonisolated struct ColorLookSettings: Codable, Equatable, Sendable {
    static let range: ClosedRange<Double> = 0...100
    /// A built-in look's id (`ColorLook.Recipe.id`), or `ColorLook.importedID` for `table`.
    var look = ColorLook.defaultID
    /// How much of the look shows, 0–100: at 0 the picture is as it was.
    var amount: Double = 100
    /// How far skin tones keep their own color, 0–100: they still take the look's light and its own skin rendering, but
    /// not the cast it gives everything else. A black-and-white look ignores it.
    var skinProtection: Double = 60
    /// An imported table's name, from its file's title or name.
    var importedName: String?
    /// Where a project keeps an imported table: `<layer UUID>.cube` under `images/`, written on save; none for an imported
    /// look without its table, which changes nothing.
    var tableFile: String?
    /// The imported table, read from `tableFile` on load; never in the manifest itself.
    var table: ColorLookTable?

    private enum CodingKeys: String, CodingKey { case look, amount, skinProtection, importedName, tableFile }

    var isImported: Bool { look == ColorLook.importedID }
    var isValid: Bool {
        amount.isFinite && Self.range.contains(amount) && skinProtection.isFinite && Self.range.contains(skinProtection)
            && (isImported || ColorLook.recipe(look) != nil)
            && importedName.map { $0.count <= 256 } ?? true
    }
    /// The look with nothing applied.
    var isIdentity: Bool { amount == 0 || (isImported && table == nil) }
    /// Within range; an unknown look falls back to the first.
    var normalized: Self {
        var result = self
        result.amount = ImageAdjustmentPixels.clamp(amount, Self.range, 100)
        result.skinProtection = ImageAdjustmentPixels.clamp(skinProtection, Self.range, 60)
        if !isImported, ColorLook.recipe(look) == nil { result.look = ColorLook.defaultID }
        return result
    }
}

/// A 3D color table at `ColorLook.dimension` points a side: red, green and blue out for each lattice point, red changing
/// fastest, then green, then blue, each 0–1.
nonisolated struct ColorLookTable: Equatable, Sendable, CustomStringConvertible {
    let values: [Float]
    /// The same for two tables exactly when their values are: a digest of them, worked out once. A table is compared, and
    /// described among the settings it belongs to, by this rather than by its hundred thousand numbers, which the canvas
    /// would otherwise go through every frame. Never saved.
    let identity: String
    init?(values: [Float]) {
        let n = ColorLook.dimension
        guard values.count == n * n * n * 3, values.allSatisfy(\.isFinite) else { return nil }
        self.values = values
        // Zero has two signs, which are equal.
        identity = values.map { $0 + 0 }.withUnsafeBytes { SHA256.hash(data: $0) }.map { String(format: "%02x", $0) }.joined()
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.identity == rhs.identity }
    var description: String { "table \(identity)" }
}

nonisolated enum ColorLook {
    static let dimension = 33
    static let defaultID = "Creamy Skin"
    static let importedID = "Imported"

    /// A shift in one range of hues (or, for `Recipe.skin`, in skin): degrees around the hue circle, a factor on the
    /// colorfulness, and a change in lightness (OkLab, 0–1), which grays don't take.
    struct Band: Sendable {
        var hue = 0.0, chroma = 1.0, lightness = 0.0
    }
    /// A cast laid over a range of tones: its hue (OkLab degrees) and how strong it is (OkLab chroma).
    struct Tint: Sendable {
        var hue: Double, amount: Double
    }

    /// A built-in look, as a short list of grading moves applied in a perceptual space (OkLab), so a change of tone keeps
    /// each color's hue and a change of hue keeps its lightness. Once shipped, a look's numbers stay as they are: projects
    /// keep only its id, and would change with them.
    struct Recipe: Sendable {
        /// Its id, also its English name, localized for display.
        let id: String
        let category: ColorLookCategory
        /// No longer offered, Film Simulation having taken over the film looks. The recipe stays, so a project that uses
        /// one opens and looks as it did.
        var isRetired: Bool { category == .film }
        /// White balance, −1 to 1: cooler to warmer, greener to more magenta.
        var temperature = 0.0, tint = 0.0
        /// The tone curve, on lightness: midtones lighter or darker, an S-curve's strength, the darks and lights lifted or
        /// lowered, black raised to `fade`, white lowered by `rolloff`.
        var brightness = 0.0, contrast = 0.0, shadows = 0.0, highlights = 0.0, fade = 0.0, rolloff = 0.0
        /// Colorfulness: all of it, and the duller colors more than the vivid (`vibrance`).
        var saturation = 1.0, vibrance = 0.0
        /// Shifts by hue range (`hueCenters`).
        var bands: [Int: Band] = [:]
        /// Casts in the darks and in the lights.
        var shadowTint: Tint?, highlightTint: Tint?
        /// How skin itself is rendered, inside and outside protection.
        var skin = Band()
        /// The skin protection the look starts at, 0–100.
        var protection = 60.0
        /// Black and white: how much each of red, green and blue counts toward the gray, and a tone over it.
        var mono: SIMD3<Double>?
        var monoTint: Tint?
        /// A Camera look's maker, and the built-in style of theirs it follows, by eye, unofficially.
        var brand: CameraBrand?
        var reference: String?
    }

    /// The hue ranges' centers, in OkLab degrees: red, orange, yellow, green, aqua, blue, purple, magenta.
    static let hueCenters: [Double] = [25, 58, 100, 140, 195, 255, 295, 335]
    static let red = 0, orange = 1, yellow = 2, green = 3, aqua = 4, blue = 5, purple = 6, magenta = 7

    private static func make(_ id: String, _ category: ColorLookCategory, _ set: (inout Recipe) -> Void) -> Recipe {
        var recipe = Recipe(id: id, category: category)
        set(&recipe)
        return recipe
    }

    static let recipes: [Recipe] = [
        // Skin.
        make("Creamy Skin", .skin) {
            $0.temperature = 0.06; $0.tint = 0.02; $0.brightness = 0.1; $0.contrast = -0.12; $0.fade = 0.025; $0.rolloff = 0.02
            $0.saturation = 0.92
            $0.bands = [green: Band(hue: -6, chroma: 0.75), yellow: Band(chroma: 0.9, lightness: 0.02), aqua: Band(chroma: 0.85)]
            $0.shadowTint = Tint(hue: 60, amount: 0.01); $0.highlightTint = Tint(hue: 85, amount: 0.012)
            $0.skin = Band(hue: -2, chroma: 0.86, lightness: 0.035); $0.protection = 80
        },
        make("Porcelain", .skin) {
            $0.temperature = -0.1; $0.tint = 0.03; $0.brightness = 0.14; $0.contrast = -0.05; $0.rolloff = 0.015
            $0.saturation = 0.95
            // Yellows held back from the green a cooler light would turn them.
            $0.bands = [yellow: Band(hue: -8, chroma: 0.85), orange: Band(chroma: 0.9), green: Band(chroma: 0.85)]
            $0.shadowTint = Tint(hue: 250, amount: 0.01); $0.highlightTint = Tint(hue: 10, amount: 0.006)
            $0.skin = Band(hue: -8, chroma: 0.78, lightness: 0.06); $0.protection = 85
        },
        make("Clear Glow", .skin) {
            $0.brightness = 0.16; $0.contrast = 0.05; $0.shadows = 0.08; $0.rolloff = 0.015; $0.vibrance = 0.15
            $0.bands = [blue: Band(chroma: 1.1), aqua: Band(chroma: 1.05)]
            $0.skin = Band(hue: -3, chroma: 0.92, lightness: 0.05); $0.protection = 70
        },
        make("Peach Blush", .skin) {
            $0.temperature = 0.04; $0.tint = 0.06; $0.brightness = 0.1; $0.contrast = -0.08; $0.fade = 0.02
            $0.highlightTint = Tint(hue: 20, amount: 0.018)
            $0.skin = Band(hue: -10, chroma: 0.95, lightness: 0.04); $0.protection = 70
        },
        // Film.
        make("Warm Film", .film) {
            $0.temperature = 0.12; $0.contrast = 0.12; $0.fade = 0.045; $0.rolloff = 0.04; $0.saturation = 0.88
            $0.bands = [green: Band(hue: 12, chroma: 0.7), blue: Band(hue: -8, chroma: 0.85), red: Band(chroma: 0.95)]
            $0.shadowTint = Tint(hue: 190, amount: 0.015); $0.highlightTint = Tint(hue: 70, amount: 0.02)
            $0.skin = Band(hue: 2, chroma: 0.92, lightness: 0.015); $0.protection = 50
        },
        make("Retro Hong Kong", .film) {
            $0.temperature = 0.15; $0.tint = -0.02; $0.contrast = 0.22; $0.fade = 0.035; $0.saturation = 1.05
            $0.bands = [red: Band(chroma: 1.15), green: Band(hue: -10, chroma: 0.85), blue: Band(hue: -12, chroma: 0.9),
                        yellow: Band(chroma: 1.1)]
            $0.shadowTint = Tint(hue: 175, amount: 0.03); $0.highlightTint = Tint(hue: 50, amount: 0.03)
            $0.protection = 45
        },
        make("Faded Film", .film) {
            $0.temperature = 0.03; $0.contrast = -0.05; $0.fade = 0.09; $0.rolloff = 0.06; $0.saturation = 0.75
            $0.shadowTint = Tint(hue: 230, amount: 0.022); $0.highlightTint = Tint(hue: 75, amount: 0.015)
            $0.skin = Band(chroma: 0.9); $0.protection = 50
        },
        make("Airy", .film) {
            $0.temperature = -0.05; $0.tint = 0.02; $0.brightness = 0.22; $0.contrast = -0.18; $0.fade = 0.05; $0.saturation = 0.85
            $0.bands = [green: Band(hue: 18, chroma: 0.8), blue: Band(hue: -10, chroma: 0.85), yellow: Band(chroma: 0.8)]
            $0.shadowTint = Tint(hue: 200, amount: 0.02); $0.highlightTint = Tint(hue: 10, amount: 0.004)
            $0.skin = Band(hue: -4, chroma: 0.88, lightness: 0.04); $0.protection = 75
        },
        // Cinema.
        make("Teal & Orange", .cinema) {
            $0.contrast = 0.15
            $0.bands = [blue: Band(hue: -25, chroma: 1.05), aqua: Band(chroma: 1.1), green: Band(hue: 30, chroma: 0.7),
                        yellow: Band(hue: -15), orange: Band(chroma: 1.1), red: Band(hue: 10)]
            $0.shadowTint = Tint(hue: 210, amount: 0.035); $0.highlightTint = Tint(hue: 60, amount: 0.02)
            $0.skin = Band(chroma: 1.02, lightness: 0.01); $0.protection = 60
        },
        make("Cool Cinema", .cinema) {
            $0.temperature = -0.12; $0.contrast = 0.12; $0.fade = 0.03; $0.saturation = 0.8
            $0.bands = [orange: Band(chroma: 0.9), green: Band(hue: 10, chroma: 0.7), yellow: Band(hue: -6, chroma: 0.8)]
            $0.shadowTint = Tint(hue: 240, amount: 0.03); $0.highlightTint = Tint(hue: 210, amount: 0.01)
            $0.skin = Band(chroma: 0.9); $0.protection = 60
        },
        make("Muted Gray", .cinema) {
            $0.contrast = -0.08; $0.fade = 0.05; $0.rolloff = 0.03; $0.saturation = 0.55; $0.vibrance = -0.1
            $0.shadowTint = Tint(hue: 230, amount: 0.008); $0.highlightTint = Tint(hue: 70, amount: 0.006)
            $0.skin = Band(chroma: 0.85); $0.protection = 70
        },
        make("Golden Hour", .cinema) {
            $0.temperature = 0.22; $0.tint = 0.03; $0.contrast = 0.06; $0.brightness = 0.04; $0.saturation = 1.05
            $0.bands = [blue: Band(chroma: 0.8)]
            $0.shadowTint = Tint(hue: 30, amount: 0.01); $0.highlightTint = Tint(hue: 65, amount: 0.03)
            $0.protection = 40
        },
        // Camera: in the spirit of the color styles cameras build in, by what they do rather than whose they are.
        make("Soft Slide", .camera) {
            $0.brand = .fujifilm; $0.reference = "ASTIA"
            $0.brightness = 0.04; $0.contrast = -0.08; $0.highlights = -0.08; $0.saturation = 1.04; $0.vibrance = 0.1
            $0.bands = [blue: Band(chroma: 1.08), green: Band(chroma: 1.05)]
            $0.skin = Band(chroma: 0.95, lightness: 0.02); $0.protection = 70
        },
        make("Vivid Slide", .camera) {
            $0.brand = .fujifilm; $0.reference = "Velvia"
            $0.contrast = 0.2; $0.shadows = -0.05; $0.saturation = 1.22
            $0.bands = [blue: Band(hue: 5, chroma: 1.12), green: Band(hue: -4, chroma: 1.15), magenta: Band(chroma: 1.1), red: Band(chroma: 1.05)]
            $0.skin = Band(chroma: 0.92); $0.protection = 75
        },
        make("Documentary", .camera) {
            $0.brand = .fujifilm; $0.reference = "Classic Chrome"
            $0.contrast = 0.15; $0.shadows = -0.08; $0.highlights = -0.04; $0.saturation = 0.74
            $0.bands = [blue: Band(hue: -12, chroma: 0.78), green: Band(hue: -8, chroma: 0.72), red: Band(hue: 4, chroma: 0.88),
                        yellow: Band(chroma: 0.82)]
            $0.shadowTint = Tint(hue: 200, amount: 0.01); $0.highlightTint = Tint(hue: 75, amount: 0.008)
            $0.skin = Band(chroma: 0.9); $0.protection = 50
        },
        make("Street Negative", .camera) {
            $0.brand = .fujifilm; $0.reference = "Classic Neg."
            $0.contrast = 0.22; $0.shadows = -0.05; $0.saturation = 0.86
            $0.bands = [green: Band(hue: 15, chroma: 0.8), red: Band(hue: -4, chroma: 1.1), yellow: Band(chroma: 0.85),
                        blue: Band(hue: -10, chroma: 0.9)]
            $0.shadowTint = Tint(hue: 175, amount: 0.03); $0.highlightTint = Tint(hue: 350, amount: 0.012)
            $0.skin = Band(hue: -2, chroma: 0.92); $0.protection = 45
        },
        make("Amber Negative", .camera) {
            $0.brand = .fujifilm; $0.reference = "Nostalgic Neg."
            $0.temperature = 0.1; $0.contrast = 0.05; $0.shadows = 0.06; $0.fade = 0.02
            $0.bands = [red: Band(chroma: 1.05), blue: Band(chroma: 0.85)]
            $0.highlightTint = Tint(hue: 70, amount: 0.035)
            $0.protection = 40
        },
        make("Flat Cinema", .camera) {
            $0.brand = .fujifilm; $0.reference = "ETERNA"
            $0.contrast = -0.25; $0.fade = 0.03; $0.rolloff = 0.04; $0.saturation = 0.7
            $0.bands = [green: Band(hue: 12, chroma: 0.7), orange: Band(chroma: 0.9)]
            $0.shadowTint = Tint(hue: 200, amount: 0.02)
            $0.protection = 60
        },
        make("Cool Film", .camera) {
            $0.brand = .sony; $0.reference = "Creative Look FL"
            $0.temperature = -0.04; $0.contrast = 0.12; $0.saturation = 0.8
            $0.bands = [green: Band(hue: 8, chroma: 0.75), yellow: Band(chroma: 0.85)]
            $0.shadowTint = Tint(hue: 205, amount: 0.03); $0.highlightTint = Tint(hue: 75, amount: 0.012)
            $0.protection = 55
        },
        make("Instant", .camera) {
            $0.brand = .sony; $0.reference = "Creative Look IN"
            $0.temperature = 0.06; $0.contrast = -0.1; $0.highlights = -0.05; $0.fade = 0.07; $0.saturation = 0.85
            $0.shadowTint = Tint(hue: 260, amount: 0.01); $0.highlightTint = Tint(hue: 80, amount: 0.01)
            $0.protection = 50
        },
        make("Soft High-Key", .camera) {
            $0.brand = .sony; $0.reference = "Creative Look SH"
            $0.temperature = -0.03; $0.tint = 0.02; $0.brightness = 0.25; $0.contrast = -0.15; $0.shadows = 0.08; $0.rolloff = 0.02
            $0.saturation = 0.9
            $0.skin = Band(chroma: 0.9, lightness: 0.03); $0.protection = 70
        },
        make("Vintage Classic", .camera) {
            $0.brand = .panasonic; $0.reference = "L.ClassicNeo"
            $0.temperature = 0.05; $0.contrast = 0.08; $0.fade = 0.05; $0.saturation = 0.8
            $0.bands = [green: Band(hue: 5, chroma: 0.75)]
            $0.shadowTint = Tint(hue: 120, amount: 0.012); $0.highlightTint = Tint(hue: 70, amount: 0.02)
            $0.protection = 50
        },
        make("Deep Mono", .camera) {
            $0.brand = .panasonic; $0.reference = "L.Monochrome D"
            $0.mono = SIMD3(0.4, 0.5, 0.1); $0.contrast = 0.35; $0.shadows = -0.08; $0.highlights = 0.03
        },
        // Black and white.
        make("Fine Art B&W", .mono) {
            $0.mono = SIMD3(0.42, 0.45, 0.13); $0.contrast = 0.1; $0.brightness = 0.04; $0.fade = 0.02; $0.rolloff = 0.01
        },
        make("High Contrast B&W", .mono) {
            $0.mono = SIMD3(0.35, 0.5, 0.15); $0.contrast = 0.45
        },
        make("Silver Tone", .mono) {
            $0.mono = SIMD3(0.4, 0.45, 0.15); $0.contrast = 0.15; $0.fade = 0.02; $0.monoTint = Tint(hue: 250, amount: 0.012)
        },
        make("Warm Tone B&W", .mono) {
            $0.mono = SIMD3(0.4, 0.45, 0.15); $0.contrast = 0.08; $0.fade = 0.03; $0.monoTint = Tint(hue: 70, amount: 0.02)
        },
    ]

    static func recipe(_ id: String) -> Recipe? { recipes.first { $0.id == id } }

    /// The looks to choose from: the retired ones left out, but for `current`, so a look already chosen is still shown.
    static func offered(keeping current: String) -> [Recipe] { recipes.filter { !$0.isRetired || $0.id == current } }

    // MARK: Color

    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func encoded(_ c: Double) -> Double {
        let c = min(1, max(0, c))
        return c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055
    }

    /// Linear sRGB to OkLab.
    static func oklab(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let l = cbrt(0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z)
        let m = cbrt(0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z)
        let s = cbrt(0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z)
        return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                     1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                     0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    /// OkLab to linear sRGB, unclamped.
    static func linearRGB(_ lab: SIMD3<Double>) -> SIMD3<Double> {
        let l = pow3(lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z)
        let m = pow3(lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z)
        let s = pow3(lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z)
        return SIMD3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                     -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                     -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }
    private static func pow3(_ x: Double) -> Double { x * x * x }

    /// `lab` within sRGB: moved straight toward a gray just far enough, rather than each channel clipped, which would
    /// shift the hue. A vivid light color moves toward middle gray, keeping more of its color for a little of its light,
    /// where holding the light would wash it suddenly pale; a near-gray or a dark color keeps its lightness, so grays stay
    /// in order from black to white.
    static func inGamut(_ lab: SIMD3<Double>) -> SIMD3<Double> {
        let lab = SIMD3(min(1, max(0, lab.x)), lab.y, lab.z)
        func fits(_ c: SIMD3<Double>) -> Bool { c.min() >= -1e-6 && c.max() <= 1 + 1e-6 }
        let full = linearRGB(lab)
        if fits(full) { return full }
        let vivid = smoothstep(0.03, 0.12, hypot(lab.y, lab.z))
        let gray = SIMD3(lab.x + (min(lab.x, 0.5) - lab.x) * vivid, 0.0, 0.0)
        var low = 0.0, high = 1.0
        for _ in 0..<16 {
            let middle = (low + high) / 2
            if fits(linearRGB(gray + (lab - gray) * middle)) { low = middle } else { high = middle }
        }
        let c = linearRGB(gray + (lab - gray) * low)
        return SIMD3(min(1, max(0, c.x)), min(1, max(0, c.y)), min(1, max(0, c.z)))
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    /// How much `lab` looks like skin, 0–1: the warm hues of every skin tone, neither gray nor vivid, neither black nor
    /// white. A hue window, not a face: anything skin-colored counts too, as with any skin protection.
    static func skinWeight(_ lab: SIMD3<Double>) -> Double {
        let chroma = hypot(lab.y, lab.z)
        var hue = atan2(lab.z, lab.y) * 180 / .pi
        if hue < 0 { hue += 360 }
        let hueWeight = smoothstep(18, 36, hue) * (1 - smoothstep(78, 98, hue))
        let chromaWeight = smoothstep(0.012, 0.035, chroma) * (1 - smoothstep(0.16, 0.24, chroma))
        let lightWeight = smoothstep(0.22, 0.4, lab.x) * (1 - smoothstep(0.93, 0.99, lab.x))
        return hueWeight * chromaWeight * lightWeight
    }

    // MARK: Looks

    /// The tone curve on lightness, rising throughout.
    static func tone(_ lightness: Double, _ r: Recipe) -> Double {
        var x = min(1, max(0, lightness))
        if r.brightness != 0 { x = pow(x, pow(2, -r.brightness)) }
        if r.contrast != 0 {
            // An S about middle gray (lightness 0.6, about half the encoded range): moved there, steepened, moved back.
            let pivot = 0.6, k = pow(2, r.contrast * 1.4), toHalf = log(0.5) / log(pivot)
            let y = pow(x, toHalf), p = pow(y, k), q = pow(1 - y, k)
            x = p + q > 0 ? pow(p / (p + q), 1 / toHalf) : x
        }
        x += r.shadows * 2.4 * x * (1 - x) * (1 - x)
        x += r.highlights * 2.4 * x * x * (1 - x)
        return r.fade + (1 - r.fade - r.rolloff) * min(1, max(0, x))
    }

    /// `lab` with `band` applied, by `weight`.
    private static func shifted(_ lab: SIMD3<Double>, _ band: Band, weight: Double) -> SIMD3<Double> {
        guard weight > 0 else { return lab }
        let chroma = hypot(lab.y, lab.z), hue = atan2(lab.z, lab.y) + band.hue * weight * .pi / 180
        let scaled = chroma * (1 + (band.chroma - 1) * weight)
        // Grays have no hue to lighten by.
        let lightness = lab.x + band.lightness * weight * min(1, chroma / 0.04)
        return SIMD3(lightness, scaled * cos(hue), scaled * sin(hue))
    }

    /// A built-in look's color for `color` (encoded sRGB, 0–1), before Amount.
    static func render(_ color: SIMD3<Double>, _ r: Recipe, protection: Double) -> SIMD3<Double> {
        let lin = SIMD3(linear(color.x), linear(color.y), linear(color.z))
        if let weights = r.mono {
            let gray = max(0, (lin * weights).sum() / weights.sum())
            let lightness = tone(cbrt(gray), r)
            var lab = SIMD3(lightness, 0, 0)
            if let tint = r.monoTint {
                // Strongest in the midtones, none at black or white.
                let amount = tint.amount * 4 * lightness * (1 - lightness)
                lab.y = amount * cos(tint.hue * .pi / 180); lab.z = amount * sin(tint.hue * .pi / 180)
            }
            return encodedRGB(inGamut(lab))
        }
        let input = oklab(lin)
        let skin = skinWeight(input)
        // White balance, keeping the luminance.
        var balanced = lin * SIMD3(1 + 0.18 * r.temperature + 0.04 * r.tint, 1 - 0.12 * r.tint, 1 - 0.18 * r.temperature + 0.04 * r.tint)
        let before = 0.2126 * lin.x + 0.7152 * lin.y + 0.0722 * lin.z
        let after = 0.2126 * balanced.x + 0.7152 * balanced.y + 0.0722 * balanced.z
        if after > 1e-9 { balanced *= before / after }
        var lab = oklab(SIMD3(max(0, balanced.x), max(0, balanced.y), max(0, balanced.z)))
        lab.x = tone(lab.x, r)
        // Colorfulness.
        var chroma = hypot(lab.y, lab.z)
        let factor = r.saturation * (1 + r.vibrance * (1 - min(1, chroma / 0.2)))
        lab.y *= factor; lab.z *= factor
        chroma *= factor
        // Hue ranges, each fading into its neighbors.
        if !r.bands.isEmpty, chroma > 1e-5 {
            var hue = atan2(lab.z, lab.y) * 180 / .pi
            if hue < 0 { hue += 360 }
            // In hue order, so a look comes out the same on every run.
            for (index, band) in r.bands.sorted(by: { $0.key < $1.key }) {
                let center = hueCenters[index]
                let previous = hueCenters[(index + 7) % 8], next = hueCenters[(index + 1) % 8]
                var distance = hue - center
                if distance > 180 { distance -= 360 } else if distance < -180 { distance += 360 }
                var reach = distance < 0 ? center - previous : next - center
                if reach < 0 { reach += 360 }
                guard abs(distance) < reach else { continue }
                let weight = 0.5 * (1 + cos(.pi * distance / reach))
                lab = shifted(lab, band, weight: weight)
            }
        }
        // Casts in the darks and the lights.
        if let tint = r.shadowTint {
            let amount = tint.amount * pow(1 - lab.x, 2)
            lab.y += amount * cos(tint.hue * .pi / 180); lab.z += amount * sin(tint.hue * .pi / 180)
        }
        if let tint = r.highlightTint {
            let amount = tint.amount * pow(lab.x, 2)
            lab.y += amount * cos(tint.hue * .pi / 180); lab.z += amount * sin(tint.hue * .pi / 180)
        }
        lab = shifted(lab, r.skin, weight: skin)
        // Protected skin: the look's tone and its skin rendering, without the rest of its color.
        let protected = protection * skin
        if protected > 0 {
            let kept = shifted(SIMD3(tone(input.x, r), input.y, input.z), r.skin, weight: 1)
            lab += (kept - lab) * protected
        }
        return encodedRGB(inGamut(lab))
    }

    private static func encodedRGB(_ lin: SIMD3<Double>) -> SIMD3<Double> { SIMD3(encoded(lin.x), encoded(lin.y), encoded(lin.z)) }

    /// An imported table's color for `color`, read between its points, before Amount; protected skin keeps its own
    /// color at the table's lightness.
    static func render(_ color: SIMD3<Double>, table: ColorLookTable, protection: Double) -> SIMD3<Double> {
        let looked = sample(table, color)
        guard protection > 0 else { return looked }
        let input = oklab(SIMD3(linear(color.x), linear(color.y), linear(color.z)))
        let protected = protection * skinWeight(input)
        guard protected > 0 else { return looked }
        var lab = oklab(SIMD3(linear(looked.x), linear(looked.y), linear(looked.z)))
        lab.y += (input.y - lab.y) * protected
        lab.z += (input.z - lab.z) * protected
        return encodedRGB(inGamut(lab))
    }

    /// `table` read at `color` (0–1 each), between its eight nearest points.
    static func sample(_ table: ColorLookTable, _ color: SIMD3<Double>) -> SIMD3<Double> {
        let n = dimension, top = Double(n - 1)
        let p = SIMD3(min(1, max(0, color.x)), min(1, max(0, color.y)), min(1, max(0, color.z))) * top
        let lo = SIMD3(min(n - 2, Int(p.x)), min(n - 2, Int(p.y)), min(n - 2, Int(p.z)))
        let f = p - SIMD3(Double(lo.x), Double(lo.y), Double(lo.z))
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Double> {
            let i = ((b * n + g) * n + r) * 3
            return SIMD3(Double(table.values[i]), Double(table.values[i + 1]), Double(table.values[i + 2]))
        }
        let c00 = at(lo.x, lo.y, lo.z) * (1 - f.x) + at(lo.x + 1, lo.y, lo.z) * f.x
        let c10 = at(lo.x, lo.y + 1, lo.z) * (1 - f.x) + at(lo.x + 1, lo.y + 1, lo.z) * f.x
        let c01 = at(lo.x, lo.y, lo.z + 1) * (1 - f.x) + at(lo.x + 1, lo.y, lo.z + 1) * f.x
        let c11 = at(lo.x, lo.y + 1, lo.z + 1) * (1 - f.x) + at(lo.x + 1, lo.y + 1, lo.z + 1) * f.x
        let c0 = c00 * (1 - f.y) + c10 * f.y, c1 = c01 * (1 - f.y) + c11 * f.y
        return c0 * (1 - f.z) + c1 * f.z
    }

    // MARK: Tables

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cubes: [(settings: ColorLookSettings, data: Data)] = []
    nonisolated(unsafe) private static var looks: [(settings: ColorLookSettings, values: [Double])] = []

    /// The look as a color cube for Core Image and `cube_apply`: `dimension`³ RGBA entries (alpha 1), red fastest, Amount
    /// and skin protection in it; nil for a look it doesn't know or an imported one without its table. `caches`: kept
    /// for the next call, as the canvas wants; the panel's thumbnails, each wanted once, leave the canvas's in place.
    static func cube(_ settings: ColorLookSettings, caches: Bool = true) -> Data? {
        var key = settings
        key.tableFile = nil
        if let known = lock.withLock({ cubes.first { $0.settings == key }?.data }) { return known }
        guard let looked = lookedValues(settings, caches: caches) else { return nil }
        // Amount only blends each point toward the full look: dragging Strength takes this, not the look again.
        let n = dimension, amount = settings.amount / 100
        var floats = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n {
            for g in 0..<n {
                for r in 0..<n {
                    let i = (b * n + g) * n + r
                    let color = SIMD3(Double(r), Double(g), Double(b)) / Double(n - 1)
                    let out = color + (SIMD3(looked[i * 3], looked[i * 3 + 1], looked[i * 3 + 2]) - color) * amount
                    floats[i * 4] = Float(out.x); floats[i * 4 + 1] = Float(out.y); floats[i * 4 + 2] = Float(out.z)
                }
            }
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        if caches {
            lock.withLock {
                cubes.removeAll { $0.settings == key }
                cubes.insert((key, data), at: 0)
                if cubes.count > 12 { cubes.removeLast() }
            }
        }
        return data
    }

    /// The look at full Amount at each lattice point, RGB with red fastest, as `cube` blends from; nil as for `cube`.
    private static func lookedValues(_ settings: ColorLookSettings, caches: Bool) -> [Double]? {
        var key = settings
        key.tableFile = nil
        key.amount = 100
        if let known = lock.withLock({ looks.first { $0.settings == key }?.values }) { return known }
        let recipe = recipe(settings.look)
        guard settings.isImported ? settings.table != nil : recipe != nil else { return nil }
        let n = dimension, protection = settings.skinProtection / 100
        var values = [Double](repeating: 0, count: n * n * n * 3)
        values.withUnsafeMutableBufferPointer { buffer in
            let all = buffer.baseAddress!
            // Each blue plane on a core of its own, into its own part of `values`.
            DispatchQueue.concurrentPerform(iterations: n) { b in
                for g in 0..<n {
                    for r in 0..<n {
                        let color = SIMD3(Double(r), Double(g), Double(b)) / Double(n - 1)
                        let looked = settings.isImported
                            ? render(color, table: settings.table!, protection: protection)
                            : render(color, recipe!, protection: protection)
                        let o = ((b * n + g) * n + r) * 3
                        all[o] = looked.x; all[o + 1] = looked.y; all[o + 2] = looked.z
                    }
                }
            }
        }
        if caches {
            lock.withLock {
                looks.removeAll { $0.settings == key }
                looks.insert((key, values), at: 0)
                if looks.count > 6 { looks.removeLast() }
            }
        }
        return values
    }
}

/// Why a .cube file couldn't be read.
nonisolated enum ColorLookFileError: LocalizedError, Equatable {
    case notCube, size, count, values, both
    var errorDescription: String? {
        switch self {
        case .notCube: String(localized: "This isn't a .cube color lookup table.")
        case .size: String(localized: "The table's size is missing or out of range (2 to 256 points a side).")
        case .count: String(localized: "The table doesn't have as many colors as its size says.")
        case .values: String(localized: "The table has a value that isn't a number.")
        case .both: String(localized: "Tables with both a 1D and a 3D part aren't supported.")
        }
    }
}

extension ColorLook {
    /// Reads a .cube file (Adobe's and Resolve's format): a 3D table (`LUT_3D_SIZE`, red changing fastest) or a 1D one
    /// (`LUT_1D_SIZE`, a curve per channel), on the input range `DOMAIN_MIN`/`DOMAIN_MAX` (or `LUT_3D_INPUT_RANGE`), read
    /// between its points onto `dimension` a side. Its `TITLE`, if it has one, names it.
    static func readCube(_ data: Data) throws -> (title: String?, table: ColorLookTable) {
        guard data.count <= 64 << 20, var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ColorLookFileError.notCube
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var title: String?, size3: Int?, size1: Int?
        var low = SIMD3<Double>(0, 0, 0), high = SIMD3<Double>(1, 1, 1)
        var values: [Double] = []
        func numbers(_ parts: ArraySlice<Substring>) throws -> [Double] {
            try parts.map { part in
                guard let value = Double(part), value.isFinite else { throw ColorLookFileError.values }
                return value
            }
        }
        // Any line end: "\r\n" is one Character.
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            switch parts[0].uppercased() {
            case "TITLE":
                let rest = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                title = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            case "LUT_3D_SIZE":
                guard parts.count == 2, let n = Int(parts[1]), (2...256).contains(n), size3 == nil else { throw ColorLookFileError.size }
                size3 = n
                values.reserveCapacity(n * n * n * 3)
            case "LUT_1D_SIZE":
                guard parts.count == 2, let n = Int(parts[1]), (2...65536).contains(n), size1 == nil else { throw ColorLookFileError.size }
                size1 = n
            case "DOMAIN_MIN":
                let v = try numbers(parts.dropFirst()); guard v.count == 3 else { throw ColorLookFileError.values }
                low = SIMD3(v[0], v[1], v[2])
            case "DOMAIN_MAX":
                let v = try numbers(parts.dropFirst()); guard v.count == 3 else { throw ColorLookFileError.values }
                high = SIMD3(v[0], v[1], v[2])
            case "LUT_3D_INPUT_RANGE", "LUT_1D_INPUT_RANGE":
                let v = try numbers(parts.dropFirst()); guard v.count == 2 else { throw ColorLookFileError.values }
                low = SIMD3(repeating: v[0]); high = SIMD3(repeating: v[1])
            default:
                guard Double(parts[0]) != nil else {
                    // Keywords this reader doesn't use; anything else isn't a .cube file.
                    if parts[0].allSatisfy({ $0.isLetter || $0 == "_" || $0.isNumber }) { continue }
                    throw ColorLookFileError.notCube
                }
                let v = try numbers(parts[...])
                guard v.count == 3 else { throw ColorLookFileError.values }
                values.append(contentsOf: v)
            }
        }
        if size3 != nil && size1 != nil { throw ColorLookFileError.both }
        guard let points = size3 ?? size1 else { throw ColorLookFileError.size }
        let expected = size3 != nil ? points * points * points * 3 : points * 3
        guard values.count == expected else { throw ColorLookFileError.count }
        guard (0..<3).allSatisfy({ high[$0] > low[$0] }) else { throw ColorLookFileError.values }
        let top = Double(points - 1)
        /// Where `value` (0–1) falls among the source's points along `axis`, as a fractional index.
        func position(_ value: Double, _ axis: Int) -> Double {
            min(top, max(0, (value - low[axis]) / (high[axis] - low[axis]) * top))
        }
        func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        let n = dimension
        var out = [Float](repeating: 0, count: n * n * n * 3)
        if size3 != nil {
            func at(_ r: Int, _ g: Int, _ b: Int, _ c: Int) -> Double { values[((b * points + g) * points + r) * 3 + c] }
            for b in 0..<n { for g in 0..<n { for r in 0..<n {
                let p = [position(Double(r) / Double(n - 1), 0), position(Double(g) / Double(n - 1), 1), position(Double(b) / Double(n - 1), 2)]
                let lo = p.map { min(points - 2, Int($0)) }, f = (0..<3).map { p[$0] - Double(lo[$0]) }
                for c in 0..<3 {
                    let c00 = lerp(at(lo[0], lo[1], lo[2], c), at(lo[0] + 1, lo[1], lo[2], c), f[0])
                    let c10 = lerp(at(lo[0], lo[1] + 1, lo[2], c), at(lo[0] + 1, lo[1] + 1, lo[2], c), f[0])
                    let c01 = lerp(at(lo[0], lo[1], lo[2] + 1, c), at(lo[0] + 1, lo[1], lo[2] + 1, c), f[0])
                    let c11 = lerp(at(lo[0], lo[1] + 1, lo[2] + 1, c), at(lo[0] + 1, lo[1] + 1, lo[2] + 1, c), f[0])
                    let value = lerp(lerp(c00, c10, f[1]), lerp(c01, c11, f[1]), f[2])
                    out[((b * n + g) * n + r) * 3 + c] = Float(min(1, max(0, value)))
                }
            } } }
        } else {
            func curve(_ value: Double, _ c: Int) -> Double {
                let p = position(value, c), lo = min(points - 2, Int(p))
                return lerp(values[lo * 3 + c], values[(lo + 1) * 3 + c], p - Double(lo))
            }
            for b in 0..<n { for g in 0..<n { for r in 0..<n {
                let o = ((b * n + g) * n + r) * 3
                out[o] = Float(min(1, max(0, curve(Double(r) / Double(n - 1), 0))))
                out[o + 1] = Float(min(1, max(0, curve(Double(g) / Double(n - 1), 1))))
                out[o + 2] = Float(min(1, max(0, curve(Double(b) / Double(n - 1), 2))))
            } } }
        }
        guard let table = ColorLookTable(values: out) else { throw ColorLookFileError.values }
        return (title?.isEmpty == false ? title : nil, table)
    }

    /// `table` as a .cube file, as a project keeps an imported table.
    static func cubeFile(_ table: ColorLookTable, title: String?) -> Data {
        var text = ""
        text.reserveCapacity(table.values.count * 10 + 100)
        if let title { text += "TITLE \"\(title.replacingOccurrences(of: "\"", with: "'"))\"\n" }
        text += "LUT_3D_SIZE \(dimension)\n"
        for i in stride(from: 0, to: table.values.count, by: 3) {
            text += String(format: "%.6f %.6f %.6f\n", table.values[i], table.values[i + 1], table.values[i + 2])
        }
        return Data(text.utf8)
    }
}
