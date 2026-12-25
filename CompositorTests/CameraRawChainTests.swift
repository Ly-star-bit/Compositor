import Accelerate
import AppKit
import Metal
import Synchronization
import Testing
@testable import Compositor

/// Camera Raw's chain on the GPU (`MetalCameraRawChain`) against `CameraRawSettings.apply`, whose C code is the reference. The two are
/// separate copies of the same math: when a stage here fails, CameraRawKernels.h was changed and its shader in
/// MetalCameraRawShaders.swift wasn't, or the other way round, and the failure says which function and which shader.
@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) == true))
nonisolated struct CameraRawChainTests {
    typealias Chain = MetalCameraRawChain
    typealias Settings = CameraRawSettings

    /// Settings to compare, with where to look when they differ.
    struct Case: Sendable, CustomTestStringConvertible {
        let name: String, code: String, shader: String, most: (Double, Double), set: @Sendable (inout Settings) -> Void
        /// `code` and `shader`: the C function, or the Swift one, and what copies it. `most`: how far apart a value may be, in levels of
        /// 255, at 8 bits and at 16.
        init(_ name: String, _ code: String, _ shader: String, most: (Double, Double) = (1, 0.25),
             _ set: @escaping @Sendable (inout Settings) -> Void) {
            self.name = name; self.code = code; self.shader = shader; self.most = most; self.set = set
        }
        var testDescription: String { name }
        var settings: Settings { var s = Settings(); set(&s); return s }
    }

    /// Five people in slanting stripes on the usual picture: one with an amount of their own, one left out, one with no color to go by.
    static let people: SkinToneGroup? = {
        let colors: [AdjustmentColor?] = [AdjustmentColor(red: 0.8, green: 0.58, blue: 0.48), AdjustmentColor(red: 0.55, green: 0.36, blue: 0.27),
                                          AdjustmentColor(red: 0.9, green: 0.75, blue: 0.7), AdjustmentColor(red: 0.4, green: 0.25, blue: 0.3), nil]
        var people: [SkinToneGroup.Person] = [], owners: [UInt8] = []
        for (index, color) in colors.enumerated() {
            people.append(SkinToneGroup.Person(point: CGPoint(x: 9 * index + 4, y: 0), color: color, uniformity: index == 1 ? 100 : nil, isLeftOut: index == 2))
        }
        for y in 0..<61 { for x in 0..<97 { owners.append(UInt8((x + y / 2) / 9 % 5)) } }
        guard let map = try? PeopleMap(width: 97, height: 61, owners: owners) else { return nil }
        return SkinToneGroup(people: people, map: map, place: CGAffineTransform(scaleX: 603 / 97, y: 401 / 61))
    }()

    /// Two stages may be further off at single pixels of other pictures, which nobody sees: Defringe where a hue lies right on a range's
    /// end (the C code tells by a double's last digit), and Luminance Noise Reduction at a pixel unlike everything around it.
    static let stages: [Case] = {
        let effects = "adjust_camera_raw_effects", table = "camera_raw_compose and composed_lookup"
        return [
            Case("Exposure and Temperature", table, "cr_compose and cr_color") { $0.exposure = 0.4; $0.temperature = 12 },
            Case("Contrast and Highlights", table, "cr_compose and cr_color") { $0.contrast = 20; $0.highlights = -30 },
            Case("Shadows up", "adjust_camera_raw_shadows", "cr_shadow_cells, _reference, _terms and _apply") { $0.shadows = 40 },
            Case("Shadows all the way up", "lift_within_white in adjust_camera_raw_shadows", "cr_shadow_apply") { $0.shadows = 100 },
            Case("Shadows down", "adjust_camera_raw_shadows", "cr_shadow_cells, _reference, _terms and _apply") { $0.shadows = -50 },
            Case("Shadows Tint", "adjust_camera_raw_calibration", "cr_color") { $0.calibration.shadowTint = 40 },
            Case("Calibration", "CameraRawTables.stages and camera_raw_compose", "cr_compose") { $0.calibration.redHue = 20 },
            Case("A curve too steep for the table", "adjust_camera_raw_curve_color", "cr_color") {
                $0.curve.rgb = [CurvePoint(x: 0.08, y: 0), CurvePoint(x: 0.45, y: 0.55), CurvePoint(x: 0.92, y: 1)]
            },
            Case("Refine Saturation", "adjust_camera_raw_curve_color", "cr_color") {
                $0.curve.shadows = 40; $0.curve.refineSaturation = 60
            },
            Case("Curve and Color Grading", "camera_raw_table_curves and camera_raw_compose_onto", "cr_compose") {
                $0.curve.shadows = 20; $0.curve.lights = 15; $0.curve.red = [CurvePoint(x: 0, y: 0.05), CurvePoint(x: 1, y: 0.95)]
                $0.grading.shadows.hue = 220; $0.grading.shadows.saturation = 25
                $0.grading.highlights.hue = 40; $0.grading.highlights.saturation = 20
            },
            Case("Color Mixer", "camera_raw_compose_onto", "cr_compose") { $0.mixer.saturation[1] = -20; $0.mixer.luminance[1] = 20 },
            Case("Point color", "adjust_camera_raw_curve_color", "cr_color's points") {
                $0.mixer.points = [CameraRawPointColor()]; $0.mixer.points[0].hue = 20; $0.mixer.points[0].saturation = 0.4
                $0.mixer.points[0].luminance = 0.5; $0.mixer.points[0].hueShift = 20
                $0.mixer.points[0].saturationShift = 30; $0.mixer.points[0].luminanceShift = 40
            },
            Case("Uniformity", "point_gather in adjust_camera_raw_curve_color", "cr_color's gathered") {
                $0.mixer.points = [CameraRawPointColor(hue: 20, saturation: 0.4, luminance: 0.5, uniformity: 100)]
            },
            Case("Skin Tone", "point_gather in adjust_camera_raw_curve_color", "cr_color's gathered") {
                $0.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.58, blue: 0.48), uniformity: 100)
            },
            Case("Skin Tone and eight point colors after other sliders", "CameraRawSettings.withSkinTone", "cr_color's points, nine of them") {
                $0.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.58, blue: 0.48), uniformity: 60)
                $0.temperature = 25; $0.curve.lights = 10
                $0.mixer.points = (0..<8).map { CameraRawPointColor(hue: Double($0) * 45, saturation: 0.4, luminance: 0.5, saturationShift: $0 == 7 ? 60 : 5, reachesPick: true) }
            },
            Case("Skin Tone for several people", "people_gather in adjust_camera_raw_curve_color", "cr_color's evened") {
                $0.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.58, blue: 0.48), uniformity: 90, group: people)
                $0.temperature = 10
            },
            Case("Uniformity for a gray", "point_gather in adjust_camera_raw_curve_color", "cr_color's gathered") {
                // Of several lightnesses, as a float's last digit told the shader that some of these grays have a color.
                $0.mixer.points = [0.57, 0.7, 0.71, 0.76, 0.82, 0.85, 0.96, 0.9932118397816442].map {
                    CameraRawPointColor(luminance: $0, uniformity: 100, hueRange: 180, saturationRange: 1, luminanceRange: 1)
                }
            },
            Case("Point color, as picked now", "point_weight and point_light in adjust_camera_raw_curve_color", "cr_color's weighed and lighter") {
                $0.mixer.points = [CameraRawPointColor(hue: 20, saturation: 0.35, luminance: 0.8, saturationShift: 20, luminanceShift: -70, reachesPick: true),
                                   CameraRawPointColor(hue: 210, saturation: 0.5, luminance: 0.3, hueShift: -30, luminanceShift: 80, reachesPick: true)]
            },
            Case("Point colors either side of red", "adjust_camera_raw_curve_color", "cr_color's points") {
                $0.mixer.points = [CameraRawPointColor(hue: 350, saturation: 0.3, luminance: 0.7, hueShift: 60, uniformity: 70, saturationRange: 0.9, reachesPick: true),
                                   CameraRawPointColor(hue: 8, saturation: 0.5, luminance: 0.4, hueShift: -80, luminanceShift: 40, hueRange: 60, reachesPick: true),
                                   CameraRawPointColor(hue: 210, saturation: 0.02, luminance: 0.9, uniformity: 50, hueRange: 180, luminanceRange: 1)]
            },
            Case("Texture up", "guided_filter_plane in \(effects)", "cr_box and cr_effects") { $0.texture = 30 },
            Case("Texture down", "color_follow in \(effects)", "cr_follow_sums, cr_follow_fit and cr_effects") { $0.texture = -100 },
            Case("Clarity up", "guided_filter_plane in \(effects)", "cr_box and cr_effects") { $0.clarity = 30 },
            Case("Clarity down", "color_follow in \(effects)", "cr_follow_sums, cr_follow_fit and cr_effects") { $0.clarity = -100 },
            Case("Dehaze up", "dehaze_haze and effects_dehaze", "cr_haze_levels, _threshold and _sums, and cr_effects' dehazed") {
                $0.dehaze = 20
            },
            Case("Dehaze down", "dehaze_haze and effects_dehaze", "cr_haze_levels, _threshold and _sums, and cr_effects' dehazed") {
                $0.dehaze = -30
            },
            Case("Glow", "the glow of \(effects)", "cr_box and cr_effects") { $0.glow = 40 },
            Case("Bloom", "the glow of \(effects)", "cr_box and cr_effects") { $0.glow = 60; $0.glowStyle = .bloom; $0.glowSpread = 50 },
            Case("Halation", "the glow of \(effects)", "cr_box and cr_effects") {
                $0.glow = 60; $0.glowStyle = .halation; $0.glowSpread = 80; $0.glowWarmth = 40
            },
            Case("Vignette, Highlight Priority", "effects_vignette and vignette_gain", "cr_effects' vignetted") {
                $0.vignetteAmount = -40; $0.vignetteHighlights = 50
            },
            Case("Vignette lighter", "effects_vignette and vignette_gain", "cr_effects' vignetted") {
                $0.vignetteAmount = 40; $0.vignetteRoundness = 50
            },
            Case("Vignette, Color Priority", "effects_vignette", "cr_effects' vignetted") {
                $0.vignetteAmount = -40; $0.vignetteStyle = .colorPriority
            },
            Case("Vignette, Paint Overlay", "effects_vignette", "cr_effects' vignetted") {
                $0.vignetteAmount = -40; $0.vignetteStyle = .paintOverlay
            },
            Case("Grain", "adjust_grain", "cr_grain") { $0.grainAmount = 25 },
            Case("Coarse, rough grain", "adjust_grain", "cr_grain") { $0.grainAmount = 70; $0.grainSize = 60; $0.grainRoughness = 100 },
            Case("Distortion", "adjust_camera_raw_optics", "cr_distort") { $0.optics.distortion = 20 },
            Case("Remove Chromatic Aberration", "adjust_camera_raw_optics", "cr_chromatic") { $0.optics.removeChromaticAberration = true },
            Case("Defringe", "adjust_camera_raw_optics", "cr_fringes", most: (2, 0.5)) {
                $0.optics.purpleAmount = 60; $0.optics.greenAmount = 60
            },
            Case("Lens Vignetting", "adjust_camera_raw_optics", "cr_fringes") { $0.optics.vignetteAmount = 40 },
            Case("Luminance Noise Reduction", "noise_sigma and nonlocal_means", "cr_noise_sums and cr_nonlocal", most: (2, 0.5)) {
                $0.detail.noiseLuminance = 40
            },
            Case("Its Contrast", "adjust_camera_raw_detail", "cr_noise_apply", most: (2, 0.5)) {
                $0.detail.noiseLuminance = 60; $0.detail.noiseLuminanceContrast = 50
            },
            Case("Color Noise Reduction", "adjust_camera_raw_detail", "cr_color_planes and cr_color_noise") { $0.detail.noiseColor = 25 },
            Case("Sharpening", "adjust_camera_raw_detail", "cr_sharpen") { $0.detail.sharpenAmount = 40 },
            Case("Sharpening, some Masking", "sharpen_mask", "cr_gauss, cr_slopes and cr_sharpen") {
                $0.detail.sharpenAmount = 80; $0.detail.sharpenMasking = 5
            },
            Case("Sharpening, more Masking", "sharpen_mask", "cr_gauss, cr_slopes and cr_sharpen") {
                $0.detail.sharpenAmount = 100; $0.detail.sharpenMasking = 60
            },
            // Distortion below 0 leaves clear corners in a photo that had none.
            Case("Masking past clear corners", "sharpen_mask", "MetalCameraRawChain.Job.isOpaque") {
                $0.optics.distortion = -10; $0.detail.sharpenAmount = 60; $0.detail.sharpenMasking = 50
            },
            Case("Color Noise Reduction past clear corners", "adjust_camera_raw_detail", "MetalCameraRawChain.Job.isOpaque") {
                $0.optics.distortion = -10; $0.detail.noiseColor = 25
            }]
            // The older processes weaken it, each by a share of its own.
            + CameraRawProcessVersion.allCases.map { process in
                Case("Shadows Tint, \(process.rawValue)", "adjust_camera_raw_calibration", "MetalCameraRawChain.tint") {
                    $0.calibration.shadowTint = 80; $0.calibration.process = process
                }
            }
    }()

    static func portrait(_ s: inout Settings) {
        s.exposure = 0.4; s.temperature = 12; s.contrast = 20; s.highlights = -30; s.shadows = 40; s.texture = -30; s.clarity = 30
        s.vignetteAmount = -25; s.detail.sharpenAmount = 40; s.detail.noiseColor = 25
    }
    /// Whole grades, a rounding of each stage carried on into the next.
    static let grades = [
        Case("A portrait's grade", "the order of the stages in CameraRawSettings.apply", "MetalCameraRawChain.Job") { portrait(&$0) },
        Case("Soft skin", "the order of the stages in CameraRawSettings.apply", "MetalCameraRawChain.Job") {
            portrait(&$0); $0.texture = -40; $0.clarity = -25; $0.detail.sharpenMasking = 50
        },
        Case("Nearly every slider", "the order of the stages in CameraRawSettings.apply", "MetalCameraRawChain.Job") {
            portrait(&$0); $0.whites = 10; $0.vibrance = 10; $0.dehaze = 10; $0.glow = 15; $0.grainAmount = 15
            $0.detail.sharpenMasking = 20
            $0.calibration.shadowTint = 10; $0.grading.shadows.hue = 220; $0.grading.shadows.saturation = 15
            $0.optics.removeChromaticAberration = true; $0.optics.distortion = 5; $0.optics.purpleAmount = 20
        }]
    static let noisy = Case("Nearly every slider, and Luminance Noise Reduction",
                            "the order of the stages in CameraRawSettings.apply", "MetalCameraRawChain.Job") {
        grades[2].set(&$0); $0.detail.noiseLuminance = 20
    }

    // MARK: Pictures

    /// Gray, color and hue ramps, checks, fine noise and light tones in eight bands, the last partly clear and with holes in it unless `opaque`.
    static func ramps(_ width: Int, _ height: Int, deep: Bool, opaque: Bool = false) throws -> CGImage {
        let context = try deep ? DeepLayer.context(width: width, height: height)
            : BrushRaster.context(width: width, height: height, mask: false)
        let full: Float = deep ? 65535 : 255, row = context.bytesPerRow, data = try #require(context.data), high = max(1, height / 8)
        for y in 0..<height {
            for x in 0..<width {
                let u = Float(x) / Float(width - 1), v = Float(y % high) / Float(max(1, high - 1)), band = min(7, y / high)
                var c: SIMD3<Float>
                switch band {
                case 0: c = SIMD3(u, u, u)
                case 1: c = SIMD3(u, v, 1 - u)
                case 2: c = SIMD3(1, u, v)
                case 3: c = SIMD3(u, v, u * v) * 0.2
                case 4:
                    // Once round the hues.
                    let away = (SIMD3(u, u + 2 / 3, u + 1 / 3) - (SIMD3(u, u + 2 / 3, u + 1 / 3)).rounded(.down)) * 6 - 3
                    c = pointwiseMin(pointwiseMax(pointwiseMax(away, -away) - 1, SIMD3(repeating: 0)), SIMD3(repeating: 1)) * v
                case 5: c = SIMD3(1, 0.9, 0.7) * ((x / 40 + y / 40) % 2 == 0 ? 0.8 : 0.15) + SIMD3(0, 0, 0.1 * u)
                case 6: c = SIMD3(0.5, 0.4, 0.3) * u + Float((x &* 7919 &+ y &* 104_729) % 97) / 970
                default: c = SIMD3(0.75 + 0.25 * u, 0.7 + 0.3 * u, 0.6 + 0.4 * v)
                }
                let alpha = (band == 7 && !opaque ? x / 50 % 3 == 0 ? 0 : 0.2 + 0.8 * v : 1) * full
                let pixel = (SIMD4(pointwiseMin(c, SIMD3(repeating: 1)), 1) * alpha).rounded(.toNearestOrAwayFromZero)
                if deep { data.storeBytes(of: SIMD4<UInt16>(pixel), toByteOffset: y * row + x * 8, as: SIMD4<UInt16>.self) }
                else { data.storeBytes(of: SIMD4<UInt8>(pixel), toByteOffset: y * row + x * 4, as: SIMD4<UInt8>.self) }
            }
        }
        return try #require(context.makeImage())
    }
    /// The picture most tests use, at 8 and at 16 bits, and without a clear pixel, which some stages take another way: an odd size, and
    /// room for the squares colors are followed by.
    static let pictures = [(false, false), (true, false), (false, true)].map { deep, opaque in
        Result { try ramps(603, 401, deep: deep, opaque: opaque) }
    }

    /// A picture on the GPU, with what the adaptive sliders read from it.
    struct Photo {
        let chain: Chain, image: CGImage, source: Chain.Source, known: CameraRawTables.Brightness
        init(_ image: CGImage, chain: Chain? = nil) throws {
            self.chain = try chain ?? #require(Chain.shared); self.image = image
            source = try self.chain.source(image, deep: image.bitsPerComponent == 16)
            known = CameraRawTables.brightness(of: image)
        }
        /// The usual picture.
        init(deep: Bool = false) throws { try self.init(CameraRawChainTests.pictures[deep ? 1 : 0].get()) }

        func picture(_ settings: Settings, scale: Double = 1, part: Chain.Region? = nil,
                     keepsNoiseLevel: Bool = false) throws -> Chain.Picture {
            try chain.picture(settings, of: source, brightness: known, scale: scale, seed: 7, part: part, keepsNoiseLevel: keepsNoiseLevel)
        }
        func levels(_ settings: Settings, scale: Double = 1, part: Chain.Region? = nil, keepsNoiseLevel: Bool = false) throws -> [Float] {
            try CameraRawChainTests.levels(try picture(settings, scale: scale, part: part, keepsNoiseLevel: keepsNoiseLevel).image)
        }
    }

    /// `region` of an image's values, in levels of 255.
    static func levels(_ image: CGImage, _ region: Chain.Region? = nil) throws -> [Float] {
        let data = try #require(image.dataProvider?.data) as Data, deep = image.bitsPerComponent == 16, row = image.bytesPerRow
        let r = region ?? Chain.Region(x: 0, y: 0, width: image.width, height: image.height)
        return data.withUnsafeBytes { bytes in
            [Float](unsafeUninitializedCapacity: r.width * r.height * 4) { out, count in
                count = r.width * r.height * 4
                guard let from = bytes.baseAddress, let to = out.baseAddress else { return }
                for y in 0..<r.height {
                    let start = from + (r.y + y) * row + r.x * (deep ? 8 : 4), values = vDSP_Length(r.width * 4), into = to + y * r.width * 4
                    if deep { vDSP_vfltu16(start.assumingMemoryBound(to: UInt16.self), 1, into, 1, values) }
                    else { vDSP_vfltu8(start.assumingMemoryBound(to: UInt8.self), 1, into, 1, values) }
                }
                if deep { vDSP_vsdiv(to, 1, [257], to, 1, vDSP_Length(count)) }
            }
        }
    }
    struct Difference { var largest = 0.0, share = 0.0, x = 0, y = 0, mean = 0.0 }
    /// How far apart two pictures are: the largest difference and where, and the share of values more than one level apart, in percent.
    static func difference(_ a: [Float], _ b: [Float], width: Int) -> Difference {
        guard a.count == b.count, !a.isEmpty else { return Difference(largest: .infinity) }
        let apart = vDSP.absolute(vDSP.subtract(a, b)), (place, most) = vDSP.indexOfMaximum(apart), count = Double(a.count)
        // One for each that is over, less one for each that isn't.
        let over = Double(vDSP.sum(vDSP.threshold(apart, to: 1.01, with: .signedConstant(1))))
        return Difference(largest: Double(most), share: (over + count) / 2 / count * 100, x: Int(place) / 4 % width, y: Int(place) / 4 / width,
                          mean: Double(vDSP.mean(apart)))
    }

    /// Both ways of working `test` on `image`: how far apart they are, and how much it changes at all.
    static func compare(_ test: Case, on image: CGImage, scale: Double = 1) throws -> (difference: Difference, changed: Double) {
        let photo = try Photo(image), made = try photo.levels(test.settings, scale: scale)
        let wanted = try levels(try test.settings.apply(image, scale: scale, seed: 7, brightness: photo.known, usesGPU: false,
                                                        sixteenBit: photo.source.deep))
        return (difference(made, wanted, width: image.width), difference(try levels(image), wanted, width: image.width).mean)
    }
    static func explained(_ test: Case, _ d: Difference, _ image: CGImage) -> Comment {
        """
        \(test.name), \(image.bitsPerComponent) bits, \(image.width) x \(image.height): \(d.largest) levels apart at \(d.x), \(d.y), and \(d.share) % of values over one \
        level. The reference is \(test.code), and \(test.shader) copies it (MetalCameraRawShaders.swift). Whoever changes \
        one changes the other.
        """
    }

    // MARK: Against the C code

    @Test(arguments: stages) func eachStageAgreesWithTheCCode(_ test: Case) async throws {
        for picture in Self.pictures {
            let image = try picture.get(), found = try Self.compare(test, on: image)
            let most = image.bitsPerComponent == 16 ? test.most.1 : test.most.0
            #expect(found.changed > 0.004, "\(test.name) should do something to this picture")
            #expect(found.difference.largest <= most, Self.explained(test, found.difference, image))
        }
    }

    /// Small differences grow from stage to stage at 8 bits: a dark, saturated color is only a few levels bright, so one level's
    /// rounding there moves its channels by many. That may be a few values in a thousand. At 16 bits nothing hides behind the rounding.
    @Test(arguments: grades + [noisy]) func gradesAgreeWithTheCCode(_ test: Case) async throws {
        for picture in Self.pictures {
            let image = try picture.get(), found = try Self.compare(test, on: image).difference
            #expect(found.share <= 0.2 && found.mean < 0.02, Self.explained(test, found, image))
            guard image.bitsPerComponent == 16, test.name != Self.noisy.name else { continue }
            #expect(found.largest <= 3 && found.share <= 0.005, Self.explained(test, found, image))
        }
    }

    /// Radii go with the size of the picture and with the scale it is shown at; one is large enough for Texture's own small copy.
    @Test(arguments: [(603, 401, 0.35), (401, 603, 2.2), (1501, 397, 1), (397, 1501, 0.5), (32, 32, 1), (33, 129, 1)])
    func agreesAtOtherSizesAndScales(width: Int, height: Int, scale: Double) async throws {
        let image = try Self.ramps(width, height, deep: false)
        for test in Self.grades {
            let found = try Self.compare(test, on: image, scale: scale).difference
            #expect(found.share <= 0.2 && found.mean < 0.02, Self.explained(test, found, image))
        }
    }

    /// Fewer patches are matched for the noise reduction on a copy at under half size.
    @Test(arguments: [0.35, 0.55]) func noiseReductionAgreesAtOtherScales(_ scale: Double) async throws {
        let image = try Self.pictures[2].get(), found = try Self.compare(Self.noisy, on: image, scale: scale).difference
        #expect(found.share <= 0.2 && found.mean < 0.02, Self.explained(Self.noisy, found, image))
    }

    /// Distortion above 0, and the built-in lens profile, push the photo's edges out of view: less than the whole photo makes the whole
    /// picture. What the stages ahead of it measure is still measured of all of it, the first time and once a slider before them has moved.
    @Test(arguments: [(603, 401, false, 25.0, false), (603, 401, true, 25, false), (603, 401, false, 0, true), (1501, 997, false, 5, false)])
    func distortionLeavesTheMeasuresWhole(width: Int, height: Int, deep: Bool, distortion: Double, profile: Bool) async throws {
        let image = try Self.ramps(width, height, deep: deep, opaque: true), part = Chain.Region(x: 101, y: 53, width: 199, height: 201)
        // Not at half a stop, where many colors come out right between two levels and each code rounds them its own way: which of these
        // ramps count as smooth then differs, and with it how bright Shadows takes the picture to be.
        let grades: [(String, @Sendable (inout Settings) -> Void)] = [
            ("Shadows after Exposure", { $0.exposure = 0.4; $0.shadows = 40 }), ("Dehaze after Contrast", { $0.contrast = 10; $0.dehaze = 25 }),
            (Self.noisy.name, Self.noisy.set)]
        for (name, set) in grades {
            let test = Case("\(name), under Distortion", "the order of the stages in CameraRawSettings.apply", "MetalCameraRawChain.work") {
                set(&$0); $0.optics.distortion = distortion; $0.optics.enableLensProfile = profile
            }
            let s = test.settings, found = try Self.compare(test, on: image).difference
            #expect(found.share <= 0.2 && found.mean < 0.02, Self.explained(test, found, image))
            let used = try Photo(image)
            var before = s
            before.exposure -= 1.5
            for part in [nil, part] {
                _ = try used.picture(before, part: part)
                #expect(try used.levels(s, part: part) == Photo(image).levels(s, part: part), "\(name), the part \(part != nil)")
            }
        }
    }

    /// Whose skin is where goes by the document, wherever the picture lies in it, also turned and at another size.
    @Test(arguments: [false, true]) func peopleAreFoundWhereThePictureLies(deep: Bool) async throws {
        let photo = try Photo(deep: deep), group = try #require(Self.people)
        #expect(group.people.count == 5)
        var settings = Settings(), seen: [[Float]] = []
        settings.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.58, blue: 0.48), uniformity: 100, group: group)
        for place in [CGAffineTransform.identity, CGAffineTransform(translationX: 40, y: -25), CGAffineTransform(scaleX: 0.31, y: 0.31),
                      CGAffineTransform(translationX: 500, y: 90).rotated(by: 2.1).scaledBy(x: -1.4, y: 0.8), CGAffineTransform(translationX: -9000, y: 9000)] {
            let made = try Self.levels(try photo.chain.picture(settings, of: photo.source, brightness: photo.known, scale: 1, seed: 7, place: place).image)
            let wanted = try Self.levels(try settings.apply(photo.image, seed: 7, brightness: photo.known, sixteenBit: deep, place: place))
            let off = Self.difference(made, wanted, width: photo.image.width)
            #expect(off.largest <= (deep ? 0.25 : 1), "\(place): \(off)")
            #expect(!seen.contains(wanted), "\(place)")
            seen.append(wanted)
        }
    }

    /// The photo goes to the GPU after a picked lens's correction and Geometry, which `apply` works first too.
    @Test func lensAndGeometryAreWorkedIntoThePhoto() async throws {
        let plain = try Photo(), image = plain.image
        var s = Self.grades[0].settings
        s.optics.enableLensProfile = true
        s.optics.lens = CameraRawLensProfile(maker: "A", model: "B", name: "B", focal: 24, aperture: 4, distortion: [0, -0.12, 0, 0],
                                             vignetting: [-0.3, 0, 0])
        #expect(!plain.source.fits(s) && plain.source.fits(Settings()))
        #expect(throws: Chain.Failure.unsupported) { try plain.picture(s) }
        for turned in [false, true] {
            if turned { s.geometry.vertical = 20; s.geometry.rotate = 3 }
            let wanted = try Self.levels(try s.apply(image, scale: 1, seed: 7, brightness: plain.known, usesGPU: false))
            let source = try plain.chain.source(image, deep: false, for: s)
            let made = try plain.chain.picture(s, of: source, brightness: plain.known, scale: 1, seed: 7)
            let found = Self.difference(try Self.levels(made.image), wanted, width: image.width)
            #expect(source.fits(s) && found.share <= 0.2 && found.mean < 0.02, "\(found)")
        }
    }

    // MARK: Parts

    /// A part has the pixels the whole has there, at the corners and from odd places, with everything measured and with nothing.
    @Test(arguments: stages + grades + [noisy]) func partsMatchTheWhole(_ test: Case) async throws {
        let photo = try Photo(), w = photo.image.width, h = photo.image.height, whole = try photo.picture(test.settings).image
        let parts = [(0, 0, 201, 133), (w - 187, 0, 187, 101), (0, h - 97, 99, 97), (w - 133, h - 141, 133, 141), (211, 87, 173, 149),
                     (301, 0, 37, h), (0, 201, w, 41)].map { Chain.Region(x: $0.0, y: $0.1, width: $0.2, height: $0.3) }
        let most = Self.stages.contains { $0.name == test.name } ? 1.0 : test.name == Self.noisy.name ? 16 : 4
        var over = 0.0, count = 0.0
        for (index, part) in parts.enumerated() {
            let made = try (index % 2 == 0 ? Photo() : photo).picture(test.settings, part: part)
            let found = Self.difference(try Self.levels(made.image), try Self.levels(whole, part), width: part.width)
            #expect(made.region == part && made.image.width == part.width && made.image.height == part.height)
            #expect(found.largest <= most, """
                \(test.name): the part \(part) is \(found.largest) levels from the whole at \(found.x), \(found.y) of it. \(test.shader) \
                may read more around it than MetalCameraRawChain.read(by:for:) says.
                """)
            over += found.share * Double(part.width * part.height); count += Double(part.width * part.height)
        }
        #expect(over / count <= 0.05, "\(test.name): \(over / count) % of the values are over one level from the whole's")
    }

    /// What was measured of the whole photo is measured again when a slider ahead of it moves: a source used before gives what a new
    /// one does.
    @Test func measuresFollowTheSlidersAheadOfThem() async throws {
        let changes: [(String, (inout Settings) -> Void)] = [
            ("Exposure", { $0.exposure += 0.5 }), ("Temperature", { $0.temperature -= 30 }), ("Contrast", { $0.contrast -= 40 }),
            ("Highlights", { $0.highlights -= 40 }), ("Shadows", { $0.shadows -= 30 }), ("Whites", { $0.whites += 40 }),
            ("Blacks", { $0.blacks -= 40 }), ("Vibrance", { $0.vibrance += 60 }), ("Saturation", { $0.saturation -= 60 }),
            ("Curve", { $0.curve.lights = 60 }), ("Mixer", { $0.mixer.luminance[4] = 60 }),
            ("Grading", { $0.grading.midtones.luminance = 40 }), ("Calibration", { $0.calibration.greenHue = 60 }),
            ("Shadows Tint", { $0.calibration.shadowTint = 80 }), ("Texture", { $0.texture = 60 }), ("Clarity", { $0.clarity = -60 }),
            ("Dehaze", { $0.dehaze = 60 }), ("Glow", { $0.glow = 70 }), ("Vignette", { $0.vignetteAmount = -90 }),
            ("Grain", { $0.grainAmount = 90 }), ("Distortion", { $0.optics.distortion = -40 }),
            ("Defringe", { $0.optics.purpleAmount = 90 }), ("Lens Vignetting", { $0.optics.vignetteAmount = 80 })]
        let used = try Photo(), part = Chain.Region(x: 101, y: 53, width: 199, height: 201)
        var s = Self.noisy.settings
        _ = try used.picture(s, part: part)
        for (name, change) in changes {
            change(&s)
            #expect(try used.levels(s, part: part) == Photo().levels(s, part: part), "after \(name)")
        }
        #expect(try used.levels(s, scale: 0.5, part: part) == Photo().levels(s, scale: 0.5, part: part), "at another scale")
        let other = CameraRawTables.Brightness()
        func measuredOtherwise(_ photo: Photo) throws -> [Float] {
            try Self.levels(try photo.chain.picture(s, of: photo.source, brightness: other, scale: 1, seed: 7, part: part).image)
        }
        #expect(try measuredOtherwise(used) == measuredOtherwise(Photo()), "with another brightness")
        // A slider being held may keep the noise level it began with, and nothing else.
        let before = try used.levels(s, part: part)
        s.exposure -= 1.5
        let held = try used.levels(s, part: part, keepsNoiseLevel: true), again = try used.levels(s, part: part)
        #expect(held != before && Self.difference(held, again, width: part.width).mean < 0.5)
    }

    // MARK: Memory, errors and the canvas

    @Test func theSameSettingsGiveTheSamePicture() async throws {
        for deep in [false, true] {
            let photo = try Photo(deep: deep), first = try photo.levels(Self.noisy.settings)
            // Smaller and larger textures, and others' leftovers in them.
            _ = try Photo(Self.ramps(733, 509, deep: deep)).picture(Self.grades[1].settings)
            for test in Self.stages.prefix(12) { _ = try photo.picture(test.settings) }
            #expect(try photo.levels(Self.noisy.settings) == first && photo.levels(Self.noisy.settings) == first)
            // Without anything to do, the photo.
            #expect(try photo.levels(Settings()) == Self.levels(photo.image))
        }
    }

    /// A drag asks for picture after picture; their memory goes round. One still held keeps its pixels.
    @Test func finishedPicturesShareTheirMemory() async throws {
        let photo = try Photo(), chain = photo.chain
        var s = Self.grades[0].settings, shown: CGImage?
        func more() throws {
            for turn in 0..<5 {
                try autoreleasepool {
                    s.exposure = -Double(turn)
                    _ = try photo.picture(s)
                }
            }
        }
        chain.empty()
        for turn in 0..<100 {
            try autoreleasepool {
                s.exposure = Double(turn) / 100
                shown = try photo.picture(s).image
            }
            #expect(chain.kept.pictures <= 3)
        }
        let held = try #require(shown), pixels = try Self.levels(held)
        try more()
        chain.empty()
        #expect(chain.kept.textures == 0 && chain.kept.pictures == 1)
        try more()
        #expect(try Self.levels(held) == pixels)
        shown = nil
    }

    /// Nobody touching the panel, the textures between the stages are let go of, and made again for the next picture.
    @Test func texturesGoWhenNobodyDraws() async throws {
        let photo = try Photo(), first = try photo.levels(Self.grades[0].settings)
        #expect(photo.chain.kept.textures > 0)
        for _ in 0..<100 where photo.chain.kept.textures > 0 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(photo.chain.kept.textures == 0)
        #expect(try photo.levels(Self.grades[0].settings) == first)
    }

    /// `handles` goes by an estimate: it has to cover what the stages really take, for a cut picture, the worst.
    @Test(arguments: [false, true]) func theMemoryRuleCoversWhatIsTaken(deep: Bool) async throws {
        let photo = try Photo(Self.ramps(1501, 997, deep: deep)), width = photo.image.width, height = photo.image.height
        for test in Self.stages + Self.grades + [Self.noisy] {
            for part in [nil, Chain.Region(x: 301, y: 201, width: 511, height: 409)] {
                photo.chain.empty()
                let made = try photo.picture(test.settings, part: part), pixels = width * height + made.region.width * made.region.height
                let taken = photo.chain.kept.textures + pixels * (deep ? 8 : 4)
                let told = Chain.bytes(test.settings.normalized, width: width, height: height, deep: deep, part: part)
                // Textures are rounded up to whole tiles.
                #expect(Double(taken) <= Double(told) * 1.1 + 4e6, "\(test.name), part \(part != nil): \(taken) taken, \(told) told")
            }
        }
    }

    @Test func leavesTheRestToTheCCode() async throws {
        let chain = try #require(Chain.shared), grade = Self.grades[0].settings
        var turned = grade
        turned.geometry.rotate = 3
        #expect(chain.handles(grade, width: 4000, height: 3000, deep: true))
        #expect(chain.handles(turned, width: 4000, height: 3000, deep: false))
        // Geometry is drawn at 8 bits.
        #expect(!chain.handles(turned, width: 4000, height: 3000, deep: true))
        for (width, height) in [(16_385, 3000), (3000, 16_385), (20, 20)] {
            #expect(!chain.handles(grade, width: width, height: height, deep: false), "\(width) x \(height)")
        }
        // The memory rule goes by the part shown.
        let whole = Chain.bytes(turned, width: 16_000, height: 12_000, deep: false, part: nil)
        let shown = Chain.Region(x: 0, y: 0, width: 2000, height: 1500)
        let part = Chain.bytes(turned, width: 16_000, height: 12_000, deep: false, part: shown)
        #expect(whole > 6_000_000_000 && part < whole / 3)
    }

    @Test func errorsAreThrownAndTheNextPictureWorks() async throws {
        let photo = try Photo(), settings = Self.noisy.settings, first = try photo.levels(settings)
        await MainActor.run {
            #expect(throws: Chain.Failure.mainThread) { try photo.picture(settings) }
            #expect(throws: Chain.Failure.mainThread) { try photo.chain.source(photo.image, deep: false) }
        }
        for failure in [Chain.Failure.command, .tooSlow, .outOfMemory] {
            photo.chain.failsNext.withLock { $0 = failure }
            #expect(throws: failure) { try photo.picture(settings) }
            #expect(try photo.levels(settings) == first)
        }
        for (x, width) in [(500, 200), (-1, 200), (0, 0)] {
            let outside = Chain.Region(x: x, y: 0, width: width, height: 100)
            #expect(throws: Chain.Failure.unsupported) { try photo.picture(settings, part: outside) }
        }
    }

    /// The GPU not answering in time, the picture is given up with an error, not waited for. Nothing it may still write to is used
    /// again, and once the GPU is through with it the chain works as before.
    @Test func aPictureThatTakesTooLongIsGivenUp() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), queue = try #require(device.makeCommandQueue())
        let chain = Chain(device: device, queue: queue), photo = try Photo(Self.ramps(1501, 997, deep: false), chain: chain)
        let settings = Self.noisy.settings, first = try photo.levels(settings), patience = chain.patience
        chain.patience = 0
        #expect(throws: Chain.Failure.tooSlow) { try photo.picture(settings) }
        // The GPU may still hold the picture it was writing.
        #expect(chain.kept.textures == 0 && chain.kept.pictures <= 1)
        chain.patience = patience
        var next: [Float]?
        for _ in 0..<200 where next == nil {
            do { next = try photo.levels(settings) } catch {
                #expect(error as? Chain.Failure == .tooSlow)
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(next == first)
    }

    /// A queue keeps whoever asks it for one command too many waiting. With the GPU stuck, a picture of many commands is given up as soon
    /// as one of a few.
    @Test func aPictureOfManyCommandsIsGivenUpAsSoon() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), queue = try #require(device.makeCommandQueue())
        let chain = Chain(device: device, queue: queue), photo = try Photo(Self.pictures[0].get(), chain: chain)
        let settings = Self.noisy.settings, first = try photo.levels(settings), patience = chain.patience
        chain.pixelsPerCommand = 50_000
        #expect(try photo.levels(settings) == first, "how much a command covers shouldn't matter")
        // Holds up everything sent to the queue after it.
        let event = try #require(device.makeSharedEvent()), stuck = try #require(queue.makeCommandBuffer())
        stuck.encodeWaitForEvent(event, value: 1)
        stuck.commit()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { event.signaledValue = 1 }
        chain.patience = 0.1
        let start = ContinuousClock.now
        #expect(throws: Chain.Failure.tooSlow) { try photo.picture(settings) }
        #expect(start.duration(to: .now) < .seconds(2))
        event.signaledValue = 1
        await stuck.completed()
        chain.patience = patience
        for _ in 0..<200 {
            guard (try? photo.picture(settings)) == nil else { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try photo.levels(settings) == first)
    }

    /// Several threads at once wait for each other.
    @Test func threadsTakeTurns() async throws {
        let photo = try Photo()
        try await withThrowingTaskGroup(of: (Int, [Float]).self) { group in
            for turn in 0..<24 {
                group.addTask {
                    if turn % 5 == 4 { photo.chain.empty() }
                    return (turn % 3, try photo.levels(Self.grades[turn % 3].settings))
                }
            }
            var first: [Int: [Float]] = [:]
            for try await (grade, pixels) in group {
                if let known = first[grade] { #expect(known == pixels, "\(Self.grades[grade].name)") } else { first[grade] = pixels }
            }
        }
    }

    /// Every shader is compiled by `warmUp`, so the first touch of a slider doesn't wait for one.
    @Test func warmingUpCompilesEveryShader() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice()), queue = try #require(device.makeCommandQueue())
        let chain = Chain(device: device, queue: queue)
        chain.warmUp()
        let shaders = chain.kept.shaders
        #expect(shaders > 20)
        for picture in Self.pictures {
            let photo = try Photo(picture.get(), chain: chain)
            for test in Self.stages + Self.grades + [Self.noisy] {
                _ = try photo.picture(test.settings)
                #expect(chain.kept.shaders == shaders, "\(test.name) compiles one that CameraRawSettings.everyStage leaves out")
            }
        }
    }

    /// The canvas draws a finished picture straight from the chain's memory just as it draws it uploaded.
    @MainActor @Test(arguments: [1.0, 0.4], [false, true])
    func theCanvasDrawsItWithoutAnUpload(zoom: CGFloat, deep: Bool) async throws {
        let renderer = try #require(GPUCanvasRenderer.shared)
        let picture = try await Task.detached { try Photo(deep: deep).picture(Self.grades[0].settings) }.value, image = picture.image
        let size = CGSize(width: Int(CGFloat(image.width) * zoom), height: Int(CGFloat(image.height) * zoom))
        func frame() throws -> [UInt8] {
            let session = EditorSession()
            session.createDocument(width: image.width, height: image.height)
            session.document!.layers = [ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "Picture"), origin: .zero)]
            session.selectLayer(nil)
            let canvas = CanvasView(session: session)
            canvas.frame = CGRect(origin: .zero, size: size)
            session.viewport.resize(to: size, backingScale: 1, documentSize: session.document?.size)
            session.zoom(to: zoom)
            let drawn = try #require(canvas.gpuFrame(size: size))
            let made = try #require(renderer.context.createCGImage(drawn, from: canvas.frame, format: .RGBA8, colorSpace: renderer.space))
            return [UInt8](try #require(made.dataProvider?.data) as Data)
        }
        let level = zoom < 0.5 ? 1 : 0
        #expect(!renderer.holds(image, level: level))
        let uploaded = try frame()
        renderer.release(image)
        renderer.take(try #require(await Task.detached { renderer.ready(picture.texture, for: image, level: level) }.value))
        #expect(renderer.holds(image, level: level))
        let handed = try frame()
        #expect(Set(uploaded).count > 20 && handed == uploaded)
        renderer.release(image)
        // Another picture's texture is refused.
        let other = try Self.ramps(100, 100, deep: deep)
        #expect(renderer.ready(picture.texture, for: other, level: 0) == nil)
    }
}
