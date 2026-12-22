import Foundation

nonisolated extension CameraRawPreset {
    /// The looks the app comes with. None holds Light or Color: the exposure and white balance a photo needs are its
    /// own, whether from Auto or by hand, and a look goes on over them. All hold the same sections, so going from one to
    /// another leaves nothing of the first.
    static let builtIn: [CameraRawPreset] = [softPortrait, clearPortrait, goldenHour, vividLandscape, coolTones, matteFilm, tealOrange]

    /// Its name as shown: one the app came with, in the app's language.
    var title: String { isBuiltIn ? name.localized : name }
    var isBuiltIn: Bool { Self.builtIn.contains(self) }

    /// By the mixer's colors, in its order: reds, oranges, yellows, greens, aquas, blues, purples, magentas.
    private static func look(_ name: String, _ set: (inout CameraRawSettings) -> Void) -> CameraRawPreset {
        var settings = CameraRawSettings()
        set(&settings)
        return CameraRawPreset(name: name, sections: [.effects, .curve, .mixer, .grading, .calibration], settings: settings)
    }

    private static func curve(_ points: [(Double, Double)]) -> [CurvePoint] { points.map { CurvePoint(x: $0.0, y: $0.1) } }

    /// Skin a little lighter and smoother, a thin glow, blacks just off the floor.
    private static let softPortrait = look("Soft Portrait") {
        $0.texture = -14; $0.clarity = -10; $0.glow = 12; $0.glowWarmth = 10
        $0.curve.rgb = curve([(0, 0.025), (0.25, 0.265), (0.75, 0.765), (1, 0.99)])
        $0.mixer.saturation = [-4, -6, -6, -8, 0, 0, 0, 0]
        $0.mixer.luminance = [4, 9, 4, 0, 0, 0, 0, 0]
        $0.grading.highlights = CameraRawGradeWheel(hue: 38, saturation: 6)
    }

    /// Bright, clean skin with the yellow taken out of it, and air in the shadows.
    private static let clearPortrait = look("Clear Portrait") {
        $0.texture = 4; $0.clarity = 4
        $0.curve.shadows = 8; $0.curve.lights = 14
        $0.mixer.hue = [0, -4, -6, 0, 0, 0, 0, 0]
        $0.mixer.saturation = [0, -14, -22, -12, 0, 6, 0, 0]
        $0.mixer.luminance = [4, 14, 10, 6, 0, 0, 0, 0]
        $0.grading.shadows = CameraRawGradeWheel(hue: 215, saturation: 6)
    }

    /// Late sun: gold in the lights, a little blue left in the shade.
    private static let goldenHour = look("Golden Hour") {
        $0.glow = 10; $0.glowWarmth = 30; $0.vignetteAmount = -8
        $0.curve.darks = -6; $0.curve.lights = 6
        $0.mixer.hue = [0, 0, -14, -18, 0, 0, 0, 0]
        $0.mixer.saturation = [0, 4, 8, -6, -8, -8, 0, 0]
        $0.grading.highlights = CameraRawGradeWheel(hue: 42, saturation: 21)
        $0.grading.midtones = CameraRawGradeWheel(hue: 34, saturation: 10)
        $0.grading.shadows = CameraRawGradeWheel(hue: 235, saturation: 8)
        $0.grading.balance = 10
    }

    /// Haze cleared, skies deeper, foliage richer without turning neon.
    private static let vividLandscape = look("Vivid Landscape") {
        $0.texture = 10; $0.clarity = 16; $0.dehaze = 14
        $0.curve.shadows = 6; $0.curve.darks = -6; $0.curve.lights = 8
        $0.mixer.saturation = [4, 4, 8, 10, 10, 12, 0, 0]
        $0.mixer.luminance = [0, 0, 0, -4, -8, -14, 0, 0]
        $0.calibration.blueSaturation = 12
    }

    /// Overcast blue-gray, greens and yellows held back.
    private static let coolTones = look("Cool Tones") {
        $0.dehaze = -4; $0.clarity = 4
        $0.curve.rgb = curve([(0, 0.03), (0.25, 0.245), (0.75, 0.765), (1, 0.985)])
        $0.mixer.saturation = [-6, -10, -30, -34, -6, 0, -10, -10]
        $0.mixer.luminance = [0, 6, 0, -4, 0, 0, 0, 0]
        $0.grading.shadows = CameraRawGradeWheel(hue: 215, saturation: 18)
        $0.grading.midtones = CameraRawGradeWheel(hue: 205, saturation: 8)
        $0.grading.highlights = CameraRawGradeWheel(hue: 200, saturation: 5)
    }

    /// Lifted blacks, whites held under paper white, quieter color and a fine grain.
    private static let matteFilm = look("Matte Film") {
        $0.grainAmount = 9; $0.grainSize = 18
        $0.curve.rgb = curve([(0, 0.07), (0.22, 0.22), (0.75, 0.77), (1, 0.955)])
        $0.mixer.saturation = [-6, -6, -14, -24, -16, -16, -10, -10]
        $0.grading.shadows = CameraRawGradeWheel(hue: 195, saturation: 9)
        $0.grading.highlights = CameraRawGradeWheel(hue: 46, saturation: 8)
    }

    /// Shade to teal, skin and light to orange.
    private static let tealOrange = look("Teal & Orange") {
        $0.vignetteAmount = -10
        $0.curve.shadows = -4; $0.curve.darks = -8; $0.curve.lights = 8
        $0.mixer.hue = [6, 0, -16, 20, 0, -12, 0, 0]
        $0.mixer.saturation = [0, 4, -8, -28, 4, 4, -10, -10]
        $0.grading.shadows = CameraRawGradeWheel(hue: 198, saturation: 18)
        $0.grading.midtones = CameraRawGradeWheel(hue: 200, saturation: 4)
        $0.grading.highlights = CameraRawGradeWheel(hue: 36, saturation: 15)
    }
}
