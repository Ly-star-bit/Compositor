import AppKit

/// White balance on an already-rendered layer. Raw lighting presets are absent: temperature and tint
/// are relative offsets, not kelvin.
nonisolated enum CameraRawWhiteBalance: String, CaseIterable, Codable, Sendable {
    case custom = "Custom"
    case auto = "Auto"
    var title: String { rawValue.localized }
}

/// Glow's three looks. Warmth tints Diffusion and Bloom from cool to warm; Halation's fringe stays red.
nonisolated enum CameraRawGlowStyle: String, CaseIterable, Codable, Sendable {
    case diffusion = "Diffusion"
    case bloom = "Bloom"
    case halation = "Halation"
    var title: String { rawValue.localized }
    var kernelValue: Int32 {
        switch self {
        case .diffusion: return 0
        case .bloom: return 1
        case .halation: return 2
        }
    }
}

/// Post-crop vignette. Highlight Priority is the style whose Highlights slider protects bright pixels.
nonisolated enum CameraRawVignetteStyle: String, CaseIterable, Codable, Sendable {
    case highlightPriority = "Highlight Priority"
    case colorPriority = "Color Priority"
    case paintOverlay = "Paint Overlay"
    var title: String { rawValue.localized }
    var kernelValue: Int32 {
        switch self {
        case .highlightPriority: return 0
        case .colorPriority: return 1
        case .paintOverlay: return 2
        }
    }
}

/// Temporary clipping view while Option is held on a Light slider. Never written into the layer.
nonisolated enum CameraRawClipping: Int32, Sendable {
    /// Clipped channels lit on black. Exposure, Highlights, and Whites.
    case highlights = 1
    /// Clipped channels dark on white. Shadows and Blacks.
    case shadows = 2
}

/// Camera Raw Filter settings. Defaults leave the image unchanged.
nonisolated struct CameraRawSettings: Codable, Equatable, Sendable {
    static let exposureRange: ClosedRange<Double> = -5...5
    static let toneRange: ClosedRange<Double> = -100...100
    static let unitRange: ClosedRange<Double> = 0...100

    var whiteBalance: CameraRawWhiteBalance = .custom
    /// Relative cool-to-warm, −100…100. Positive is warmer.
    var temperature: Double = 0
    /// Green-to-magenta, −100…100. Positive is magenta.
    var tint: Double = 0
    /// Stops of linear light, −5…5.
    var exposure: Double = 0
    var contrast: Double = 0
    var highlights: Double = 0
    var shadows: Double = 0
    var whites: Double = 0
    var blacks: Double = 0
    var vibrance: Double = 0
    var saturation: Double = 0
    /// Skin drawn together toward one color; nil until it's asked for. Belongs to the photo it was found in, as a mask does.
    var skinTone: CameraRawSkinTone?
    /// Local contrast, −100…100. Texture is the finer band; Clarity is the broader one.
    var texture: Double = 0
    var clarity: Double = 0
    /// −100…100. Positive deepens contrast and saturation; negative lifts shadows and fades color.
    var dehaze: Double = 0
    /// 0…100. Range, spread, and warmth are idle while this stays at zero.
    var glow: Double = 0
    var glowStyle: CameraRawGlowStyle = .diffusion
    var glowRange: Double = 0
    var glowSpread: Double = 0
    var glowWarmth: Double = 0
    /// −100…100. Negative darkens the edges, positive lightens them. The center is left alone.
    var vignetteAmount: Double = 0
    var vignetteStyle: CameraRawVignetteStyle = .highlightPriority
    var vignetteMidpoint: Double = 50
    var vignetteRoundness: Double = 0
    var vignetteFeather: Double = 50
    /// Used only while `vignetteAmount` darkens, and only for Highlight Priority.
    var vignetteHighlights: Double = 0
    /// 0…100. Zero adds no grain. Size is mapped into the shared grain kernel's pixel scale.
    var grainAmount: Double = 0
    var grainSize: Double = 25
    var grainRoughness: Double = 50
    var curve = CameraRawCurveSettings()
    var mixer = CameraRawMixerSettings()
    var grading = CameraRawGradingSettings()
    var detail = CameraRawDetailSettings()
    var optics = CameraRawOpticsSettings()
    var geometry = CameraRawGeometrySettings()
    var calibration = CameraRawCalibrationSettings()

    var adjustsLight: Bool {
        exposure != 0 || contrast != 0 || highlights != 0 || shadows != 0 || whites != 0 || blacks != 0
    }
    var adjustsColor: Bool {
        temperature != 0 || tint != 0 || vibrance != 0 || saturation != 0 || skinTone?.adjusts == true
    }
    var adjustsEffects: Bool {
        texture != 0 || clarity != 0 || dehaze != 0 || glow != 0 || vignetteAmount != 0 || grainAmount != 0
    }
    var adjustsCurve: Bool { curve.adjusts }
    var adjustsMixer: Bool { mixer.adjusts }
    var adjustsGrading: Bool { grading.adjusts }
    var adjustsDetail: Bool { detail.adjusts }
    var adjustsOptics: Bool { optics.adjusts }
    var adjustsGeometry: Bool { geometry.adjusts }
    var adjustsCalibration: Bool { calibration.adjusts }
    var isIdentity: Bool {
        !adjustsLight && !adjustsColor && !adjustsEffects && !adjustsCurve && !adjustsMixer && !adjustsGrading
            && !adjustsDetail && !adjustsOptics && !adjustsGeometry && !adjustsCalibration
    }
    var isValid: Bool {
        Self.exposureRange.contains(exposure) && exposure.isFinite
            && [contrast, highlights, shadows, whites, blacks, temperature, tint, vibrance, saturation,
            texture, clarity, dehaze, glowRange, glowSpread, glowWarmth, vignetteAmount, vignetteRoundness].allSatisfy {
                $0.isFinite && Self.toneRange.contains($0)
            }
        && [glow, vignetteMidpoint, vignetteFeather, vignetteHighlights, grainAmount, grainSize, grainRoughness].allSatisfy {
            $0.isFinite && Self.unitRange.contains($0)
        }
    }
    var normalized: Self {
        var result = self
        result.exposure = ImageAdjustmentPixels.clamp(exposure, Self.exposureRange, 0)
        result.contrast = ImageAdjustmentPixels.clamp(contrast, Self.toneRange, 0)
        result.highlights = ImageAdjustmentPixels.clamp(highlights, Self.toneRange, 0)
        result.shadows = ImageAdjustmentPixels.clamp(shadows, Self.toneRange, 0)
        result.whites = ImageAdjustmentPixels.clamp(whites, Self.toneRange, 0)
        result.blacks = ImageAdjustmentPixels.clamp(blacks, Self.toneRange, 0)
        result.temperature = ImageAdjustmentPixels.clamp(temperature, Self.toneRange, 0)
        result.tint = ImageAdjustmentPixels.clamp(tint, Self.toneRange, 0)
        result.vibrance = ImageAdjustmentPixels.clamp(vibrance, Self.toneRange, 0)
        result.saturation = ImageAdjustmentPixels.clamp(saturation, Self.toneRange, 0)
        result.skinTone = skinTone?.normalized
        result.texture = ImageAdjustmentPixels.clamp(texture, Self.toneRange, 0)
        result.clarity = ImageAdjustmentPixels.clamp(clarity, Self.toneRange, 0)
        result.dehaze = ImageAdjustmentPixels.clamp(dehaze, Self.toneRange, 0)
        result.glow = ImageAdjustmentPixels.clamp(glow, Self.unitRange, 0)
        result.glowRange = ImageAdjustmentPixels.clamp(glowRange, Self.toneRange, 0)
        result.glowSpread = ImageAdjustmentPixels.clamp(glowSpread, Self.toneRange, 0)
        result.glowWarmth = ImageAdjustmentPixels.clamp(glowWarmth, Self.toneRange, 0)
        result.vignetteAmount = ImageAdjustmentPixels.clamp(vignetteAmount, Self.toneRange, 0)
        result.vignetteMidpoint = ImageAdjustmentPixels.clamp(vignetteMidpoint, Self.unitRange, 50)
        result.vignetteRoundness = ImageAdjustmentPixels.clamp(vignetteRoundness, Self.toneRange, 0)
        result.vignetteFeather = ImageAdjustmentPixels.clamp(vignetteFeather, Self.unitRange, 50)
        result.vignetteHighlights = ImageAdjustmentPixels.clamp(vignetteHighlights, Self.unitRange, 0)
        result.grainAmount = ImageAdjustmentPixels.clamp(grainAmount, Self.unitRange, 0)
        result.grainSize = ImageAdjustmentPixels.clamp(grainSize, Self.unitRange, 25)
        result.grainRoughness = ImageAdjustmentPixels.clamp(grainRoughness, Self.unitRange, 50)
        result.curve = curve.normalized
        result.mixer = mixer.normalized
        result.grading = grading.normalized
        result.detail = detail.normalized
        result.optics = optics.normalized
        result.geometry = geometry.normalized
        result.calibration = calibration.normalized
        return result
    }

    /// The grade with a panel's eye turned off: that group's amounts become zero and the rest stay.
    func applying(showsLight: Bool, showsColor: Bool, showsEffects: Bool = true, showsCurve: Bool = true, showsMixer: Bool = true,
                  showsGrading: Bool = true, showsDetail: Bool = true, showsOptics: Bool = true, showsGeometry: Bool = true,
                  showsCalibration: Bool = true) -> Self {
        var result = self
        if !showsLight {
            result.exposure = 0
            result.contrast = 0
            result.highlights = 0
            result.shadows = 0
            result.whites = 0
            result.blacks = 0
        }
        if !showsColor {
            result.temperature = 0
            result.tint = 0
            result.vibrance = 0
            result.saturation = 0
            result.skinTone = nil
        }
        if !showsEffects {
            result.texture = 0
            result.clarity = 0
            result.dehaze = 0
            result.glow = 0
            result.vignetteAmount = 0
            result.grainAmount = 0
        }
        if !showsCurve { result.curve = CameraRawCurveSettings() }
        if !showsMixer { result.mixer = CameraRawMixerSettings() }
        if !showsGrading { result.grading = CameraRawGradingSettings() }
        if !showsDetail { result.detail = CameraRawDetailSettings() }
        if !showsOptics { result.optics = CameraRawOpticsSettings() }
        if !showsGeometry { result.geometry = CameraRawGeometrySettings() }
        if !showsCalibration { result.calibration = CameraRawCalibrationSettings() }
        return result
    }

    /// Camera Raw's 0…100 size, in the pixel scale `adjust_grain` already uses.
    var grainKernelSize: Double { 0.5 + (grainSize / 100) * 19.5 }

    /// Whether a 16-bit layer's pixels go through `apply` as they are.
    var runsAtSixteenBits: Bool { !normalized.adjustsGeometry }

    /// `clipping` draws the Option-drag overlay instead of the grade. Nil renders the image.
    /// `scale` is preview pixels per layer pixel. Grain uses `seed` so the pattern stays put while the panel is open.
    /// `brightness` is what the adaptive sliders read from the picture, when it's known already (a preview's source,
    /// measured once for the session); nil measures it here.
    /// `sixteenBit`: `image` is a 16-bit layer's pixels, and so is the result. Not with `clipping` or `sharpenMask`, the
    /// preview's own views, nor Geometry, which is drawn at 8 bits (`runsAtSixteenBits`).
    /// `place` takes the picture's pixels to where they lie in the document, where Skin Tone finds whose each is.
    func apply(_ image: CGImage, clipping: CameraRawClipping? = nil, scale: CGFloat = 1, seed: UInt32 = 0, visualizePointColor: Int = -1,
               sharpenMask: Bool = false, brightness known: CameraRawTables.Brightness? = nil, usesGPU: Bool = false,
               sixteenBit: Bool = false, place: CGAffineTransform = .identity, lensCache: CameraRawLensCache? = nil) throws -> CGImage {
        // A picked lens's faults come out of the photo first; the rest then works on the picture the lens should have made.
        if optics.normalized.usesLens {
            var straight = image
            if let lens = optics.lensCorrection {
                straight = try lensCache?.corrected(image, by: lens, sixteenBit: sixteenBit) ?? lens.corrected(image, sixteenBit: sixteenBit)
            }
            var rest = self
            rest.optics = optics.withoutLens
            // Still read from the picture before any change, as a session's previews do.
            let known = try known ?? (contrast != 0 || highlights != 0 || skinTone != nil && shadows != 0 ? CameraRawTables.brightness(of: DeepLayer.isHDR(image) ? DeepLayer.dithered(image) : image) : nil)
            return try rest.apply(straight, clipping: clipping, scale: scale, seed: seed, visualizePointColor: visualizePointColor,
                                  sharpenMask: sharpenMask, brightness: known, usesGPU: usesGPU, sixteenBit: sixteenBit, place: place)
        }
        if sixteenBit, DeepLayer.isHDR(image) {
            return try DeepLayer.normalizing(image) {
                try apply($0, scale: scale, seed: seed, visualizePointColor: visualizePointColor, brightness: known, sixteenBit: true, place: place)
            }
        }
        // Skin Tone's color goes through the sliders first, which takes the picture's brightness.
        let known = known ?? (skinTone != nil && (contrast != 0 || highlights != 0 || shadows != 0) ? CameraRawTables.brightness(of: image) : nil)
        let settings = normalized.withSkinTone(brightness: known ?? CameraRawTables.Brightness(),
                                               longSide: Double(max(image.width, image.height)) / (scale > 0 ? scale : 1), place: place)
        if settings.isIdentity && clipping == nil && visualizePointColor < 0 && !sharpenMask { return image }
        guard settings.isValid else { throw ProjectError.invalid }
        let mode = clipping?.rawValue ?? 0
        let pixelScale = scale > 0 ? Double(scale) : 1
        // Masking's view is of the picture the sharpening gets, so every stage before it runs as for the grade.
        let visualizePointColor = sharpenMask ? -1 : visualizePointColor
        // Curve, Color Mixer and Color Grading go into the one composed table with Light and Color, a single lookup a
        // pixel, unless point colors or Refine Saturation (which the curve pass draws) are in play, or the curve turns
        // too sharply for the table's grid.
        let mayFold = visualizePointColor < 0 && !settings.mixer.drawsPoints && settings.curve.refineSaturation == 0
        let colorAdjusts = settings.adjustsCurve || settings.adjustsMixer || settings.adjustsGrading
        let paintColor = clipping == nil && (colorAdjusts || visualizePointColor >= 0)
        let paintEffects = clipping == nil && settings.adjustsEffects
        let paintDetailOptics = clipping == nil && (settings.adjustsDetail || settings.adjustsOptics || sharpenMask)
        var source = image
        if clipping == nil && visualizePointColor < 0 && settings.adjustsGeometry {
            source = try settings.geometry.apply(source)
        }
        func applyTable(_ table: [Float]?, pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, stride: Int, clipping: Int32) {
            if usesGPU, !sixteenBit, clipping == 0, let table,
               MetalCameraRawLookup.shared?.apply(pixels, width: width, height: height, rowBytes: stride,
                                                 table: table, grid: CameraRawTables.grid) == true { return }
            (sixteenBit ? adjust_camera_raw_16 : adjust_camera_raw)(pixels, width, height, stride, table, Int32(CameraRawTables.grid), clipping)
        }
        // Shadows tells smooth areas from textured on the 8-bit picture, as the preview does (see `adjust_camera_raw_shadows`).
        let shown = sixteenBit && settings.shadows != 0 ? try BrushRaster.copy(try DeepLayer.dithered(source)) : nil
        return try (sixteenBit ? DeepLayer.adjusting : ImageAdjustmentPixels.run)(source) { pixels, width, height, stride in
            let adaptive = settings.contrast != 0 || settings.highlights != 0
            let brightness = adaptive
                ? known ?? CameraRawTables.brightness(pixels, width: width, height: height, stride: stride, sixteenBit: sixteenBit) : CameraRawTables.Brightness()
            // Shadows adapts region by region, so it can't join the color table: the stages before it run, then it,
            // then the rest.
            let shadows = settings.shadows != 0 && CameraRawShadows.tables != nil
            let before = shadows
                ? CameraRawTables.compose(CameraRawTables.stages(for: settings, brightness: brightness, part: .beforeShadows)) : nil
            let shownPixels = shown?.data?.assumingMemoryBound(to: UInt8.self)
            if let shownPixels, shadows {
                if settings.adjustsCalibration { settings.applyCalibration(pixels: shownPixels, width: width, height: height, stride: width * 4) }
                if let before { adjust_camera_raw(shownPixels, width, height, width * 4, before, Int32(CameraRawTables.grid), 0) }
            }
            if clipping == nil && settings.adjustsCalibration {
                settings.applyCalibration(pixels: pixels, width: width, height: height, stride: stride, sixteenBit: sixteenBit)
            }
            if shadows {
                if let before { applyTable(before, pixels: pixels, width: width, height: height, stride: stride, clipping: 0) }
                CameraRawShadows.apply(settings.shadows, pixels: pixels, width: width, height: height, stride: stride, scale: pixelScale,
                                       sixteenBit: sixteenBit, shown: shownPixels.map { UnsafePointer($0) }, reference: known?.shadowsReference)
            }
            let stages = CameraRawTables.stages(for: settings, brightness: brightness, part: shadows ? .afterShadows : nil)
            let foldsColor = paintColor && mayFold && !settings.curveOutgrowsTable(after: stages)
            var table = CameraRawTables.compose(stages)
            if foldsColor { table = settings.foldingColor(into: table) }
            if paintColor && !foldsColor {
                settings.applyCurveColor(pixels, width: width, height: height, stride: stride, after: table, visualize: visualizePointColor,
                                         sixteenBit: sixteenBit)
            } else if table != nil || clipping != nil {
                applyTable(table, pixels: pixels, width: width, height: height, stride: stride, clipping: Int32(mode))
            }
            if paintEffects {
                if settings.texture != 0 || settings.clarity != 0 || settings.dehaze != 0 || settings.glow != 0 || settings.vignetteAmount != 0 {
                    (sixteenBit ? adjust_camera_raw_effects_16 : adjust_camera_raw_effects)(
                                              pixels, width, height, stride,
                                              settings.texture, settings.clarity, settings.dehaze,
                                              settings.glow, settings.glowStyle.kernelValue, settings.glowRange,
                                              settings.glowSpread, settings.glowWarmth,
                                              settings.vignetteAmount, settings.vignetteMidpoint, settings.vignetteRoundness,
                                              settings.vignetteFeather, settings.vignetteHighlights, settings.vignetteStyle.kernelValue,
                                              pixelScale)
                }
                if settings.grainAmount > 0 {
                    (sixteenBit ? adjust_grain_16 : adjust_grain)(pixels, width, height, stride, settings.grainAmount, settings.grainKernelSize,
                                 settings.grainRoughness, seed, 0, 0, 1 / pixelScale)
                }
            }
            if paintDetailOptics {
                settings.applyDetailOptics(pixels: pixels, width: width, height: height, stride: stride, scale: pixelScale,
                                           profileStrength: PixelFilter.lensStrength, sharpenMask: sharpenMask, sixteenBit: sixteenBit)
            }
        }
    }

    /// Temperature and tint that turn one straight sRGB color (0…1) as nearly gray as Camera Raw's white balance can.
    /// Nil when a channel is missing.
    static func neutralize(straightRed red: Double, green: Double, blue: Double) -> (temperature: Double, tint: Double)? {
        CameraRawTables.neutralize(red: red, green: green, blue: blue)
    }

    static func encode(_ linear: Double) -> Double {
        linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
    }

    static func decode(_ encoded: Double) -> Double {
        encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
    }
}

/// Histogram or the vectorscope shown in its place.
nonisolated enum CameraRawScopeMode: String, Sendable {
    case histogram = "Histogram"
    case vectorscope = "Vectorscope"
}

/// One RGB histogram and a hue/saturation vectorscope of the same graded pixels.
nonisolated struct CameraRawScope: Equatable, Sendable {
    static let binCount = 256
    static let scopeSide = 64
    var red: [Double]
    var green: [Double]
    var blue: [Double]
    /// Density from the center outward. Index `y * scopeSide + x`.
    var vectorscope: [Double]

    /// Shared vertical scale so the three ribbons stay comparable.
    var peak: Double {
        max(LevelsHistogramDisplay.scale(for: red),
            LevelsHistogramDisplay.scale(for: green),
            LevelsHistogramDisplay.scale(for: blue))
    }

    /// The share of counted pixels at each end of the range, 0…1: the highest of the three channels'. Fully
    /// transparent pixels are not counted, so a picture with nothing in it has none.
    var shadowClipping: Double { clipping(at: 0) }
    var highlightClipping: Double { clipping(at: Self.binCount - 1) }
    private func clipping(at index: Int) -> Double {
        guard red.indices.contains(index), green.indices.contains(index), blue.indices.contains(index) else { return 0 }
        return [red, green, blue].map { bins -> Double in
            let counted = bins.reduce(0, +)
            return counted > 0 ? bins[index] / counted : 0
        }.max() ?? 0
    }

    /// Counts the graded image. Fully transparent pixels are skipped.
    /// Sample every fourth pixel each way up to 4 megapixels, every eighth above that, or every pixel where `step`
    /// says so: a small copy has few enough pixels to count them all, and a quarter of them makes a ragged histogram.
    /// Read straight from the image's bytes when they're already premultiplied RGBA; this does not affect the grade
    /// or clipping paint.
    static func make(_ image: CGImage, step: Int? = nil) -> Self? {
        guard image.width > 0, image.height > 0 else { return nil }
        let step = step ?? (image.width * image.height <= 4_000_000 ? 4 : 8)
        // A step of nought samples nothing and never leaves its row.
        guard step > 0 else { return nil }
        var bins = Array(repeating: 0.0, count: binCount * 3)
        var scope = Array(repeating: 0.0, count: scopeSide * scopeSide)
        func measure(_ bytes: UnsafePointer<UInt8>, _ stride: Int) {
            camera_raw_scope(bytes, image.width, image.height, stride, Int32(step), &bins, &scope, Int32(scopeSide))
        }
        let info = CGBitmapInfo(rawValue: image.bitmapInfo.rawValue)
        if image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.alphaInfo == .premultipliedLast,
           info.intersection(.byteOrderMask).rawValue == 0 || info.contains(.byteOrder32Big),
           let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            // Held to the end: a painted layer's bytes stay only while its data does.
            withExtendedLifetime(data) { measure(bytes, image.bytesPerRow) }
        } else {
            guard let context = try? BrushRaster.context(width: image.width, height: image.height, mask: false),
                  let data = context.data else { return nil }
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
            measure(data.assumingMemoryBound(to: UInt8.self), context.bytesPerRow)
        }
        return Self(red: Array(bins[0..<256]), green: Array(bins[256..<512]), blue: Array(bins[512..<768]), vectorscope: scope)
    }

    /// Paints clipped shadows blue and clipped highlights red. The histogram is counted before this.
    static func overlay(_ image: CGImage, shadows: Bool, highlights: Bool) throws -> CGImage {
        guard shadows || highlights else { return image }
        return try ImageAdjustmentPixels.run(image) { pixels, width, height, stride in
            adjust_camera_raw_clip_overlay(pixels, width, height, stride, shadows ? 1 : 0, highlights ? 1 : 0)
        }
    }

    /// Preview image plus the scope of the grade itself, without Option-drag or indicator paint.
    static func preview(_ job: FilterJob) throws -> (image: CGImage, scope: Self) {
        var grade = job
        grade.cameraRawClipping = nil
        grade.showsShadowClipping = false
        grade.showsHighlightClipping = false
        grade.visualizesPointColor = -1
        grade.showsSharpenMask = false
        let graded = try PixelFilter.run(grade)
        let scope = make(graded) ?? Self(red: Array(repeating: 0, count: binCount), green: Array(repeating: 0, count: binCount),
                                         blue: Array(repeating: 0, count: binCount), vectorscope: Array(repeating: 0, count: scopeSide * scopeSide))
        if job.cameraRawClipping != nil || job.showsSharpenMask { return (try PixelFilter.run(job), scope) }
        if job.showsShadowClipping || job.showsHighlightClipping {
            return (try overlay(graded, shadows: job.showsShadowClipping, highlights: job.showsHighlightClipping), scope)
        }
        return (graded, scope)
    }
}

nonisolated extension CameraRawSettings {
    /// These with only what comes before `channel`'s point curve, or with nil before the parametric curve: the picture they
    /// make has the tones that curve is given.
    func ahead(of channel: CameraRawPointChannel?) -> Self {
        var result = applying(showsLight: true, showsColor: true, showsEffects: false, showsCurve: channel != nil, showsMixer: false,
                              showsGrading: false, showsDetail: false, showsOptics: false, showsGeometry: false)
        if let channel { result.curve = result.curve.ahead(of: channel) }
        result.skinTone = nil
        return result
    }

    /// These with only what comes before the point color at `index`, those ahead of it in the list included, and what moves
    /// the picture's pixels: the picture they make has the colors that point color is given, each where it's seen.
    func ahead(ofPoint index: Int) -> Self {
        var result = applying(showsLight: true, showsColor: true, showsEffects: false, showsGrading: false, showsDetail: false)
        result.mixer.points = Array(mixer.points.prefix(index))
        // Of Optics, what comes first (a picked lens's corrections) or bends the picture.
        result.optics.removeChromaticAberration = false
        result.optics.purpleAmount = 0
        result.optics.greenAmount = 0
        result.optics.vignetteAmount = 0
        if optics.lensCorrection == nil { result.optics.profileVignetting = 0 }
        return result
    }
}

/// What the tones behind a curve's graph are counted from: they change when this does, and not as the curve itself is drawn.
nonisolated struct CameraRawCurveTones: Equatable, Sendable {
    /// Already `ahead(of:)` the curve.
    let settings: CameraRawSettings
    let channel: CameraRawPointChannel?
    let picture: CGImage
    let scale: CGFloat

    static func == (one: Self, other: Self) -> Bool {
        one.picture === other.picture && one.scale == other.scale && one.channel == other.channel && one.settings == other.settings
    }

    /// How many of the picture's pixels have each tone, 0…255, from a small copy of it. RGB is the mean of the three channels.
    @concurrent func count() async -> [Double]? {
        guard let small = try? CameraRawAuto.small(picture),
              let made = try? settings.apply(small, scale: scale * CGFloat(small.width) / CGFloat(picture.width)),
              let scope = CameraRawScope.make(made, step: 1) else { return nil }
        switch channel {
        case .red: return scope.red
        case .green: return scope.green
        case .blue: return scope.blue
        case .rgb, nil: return scope.red.indices.map { (scope.red[$0] + scope.green[$0] + scope.blue[$0]) / 3 }
        }
    }
}

extension FilterEdit {
    /// The tones going into the curve the Curve section shows.
    var curveTones: CameraRawCurveTones {
        let channel = cameraRawCurvePage == .point ? cameraRawPointChannel : nil
        return CameraRawCurveTones(settings: renderSettings().cameraRaw.ahead(of: channel), channel: channel, picture: previewSource,
                                   scale: previewScale)
    }
}

extension EditorSession {
    /// The white-balance eyedropper: what's round the clicked pixel of the original layer becomes neutral. Blown out, or as good
    /// as black, there's no color to go by: nothing changes, and the panel says why.
    func sampleCameraRawWhiteBalance(at point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, edit.samplesWhiteBalance, !edit.committing,
              let document, CGRect(origin: .zero, size: document.size).contains(point) else { return }
        let pixel = point.applying(edit.mapping.inverted())
        do {
            guard let rgb = try CameraRawSettings.patch(of: edit.original.image, round: pixel),
                  let solved = CameraRawSettings.neutralize(straightRed: rgb.red, green: rgb.green, blue: rgb.blue) else {
                edit.whiteBalanceMissed = true
                return
            }
            edit.whiteBalanceMissed = false
            var settings = edit.settings
            settings.cameraRaw.temperature = solved.temperature
            settings.cameraRaw.tint = solved.tint
            settings.cameraRaw.whiteBalance = .custom
            updateFilter(settings, preview: edit.preview)
        } catch { brushError = error.localizedDescription }
    }

    /// White Balance > Auto. The mode is stored before the scan, so the picker moves on the click.
    /// The original layer's light is worked out off the main thread, then made up for only if Auto is still selected.
    func applyCameraRawAutoWhiteBalance() async {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing else { return }
        var settings = edit.settings
        settings.cameraRaw.whiteBalance = .auto
        updateFilter(settings, preview: edit.preview)
        let image = edit.original.image
        let solved = await Task.detached(priority: .userInitiated) {
            CameraRawSettings.autoBalance(of: image)
        }.value
        guard filterEdit === edit, !edit.committing, edit.settings.cameraRaw.whiteBalance == .auto, let solved else { return }
        settings = edit.settings
        settings.cameraRaw.temperature = solved.temperature
        settings.cameraRaw.tint = solved.tint
        updateFilter(settings, preview: edit.preview)
    }

    /// Defringe eyedropper: centers the purple or green hue range on the clicked fringe color.
    func sampleCameraRawDefringe(at point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, edit.samplesDefringe, !edit.committing,
              let document, CGRect(origin: .zero, size: document.size).contains(point) else { return }
        let pixel = point.applying(edit.mapping.inverted())
        let rect = CGRect(x: floor(pixel.x), y: floor(pixel.y), width: 1, height: 1)
        guard pixel.x >= 0, pixel.y >= 0, pixel.x < CGFloat(edit.original.image.width),
              pixel.y < CGFloat(edit.original.image.height), let sample = edit.original.image.cropping(to: rect) else { return }
        do {
            let context = try BrushRaster.context(width: 1, height: 1, mask: false)
            BrushRaster.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1), mask: false, context: context)
            guard let data = context.data else { return }
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            guard bytes[3] > 0 else { return }
            let r = min(1, Double(bytes[0]) / Double(bytes[3]))
            let g = min(1, Double(bytes[1]) / Double(bytes[3]))
            let b = min(1, Double(bytes[2]) / Double(bytes[3]))
            let hue = Self.hueDegrees(red: r, green: g, blue: b)
            var settings = edit.settings
            let purpleCenter = 290.0, greenCenter = 90.0
            let span = 25.0
            if abs(hue - purpleCenter) < abs(hue - greenCenter) {
                settings.cameraRaw.optics.purpleHueLow = hue - span
                settings.cameraRaw.optics.purpleHueHigh = hue + span
                if settings.cameraRaw.optics.purpleAmount == 0 { settings.cameraRaw.optics.purpleAmount = 50 }
            } else {
                settings.cameraRaw.optics.greenHueLow = hue - span
                settings.cameraRaw.optics.greenHueHigh = hue + span
                if settings.cameraRaw.optics.greenAmount == 0 { settings.cameraRaw.optics.greenAmount = 50 }
            }
            settings.cameraRaw.optics = settings.cameraRaw.optics.normalized
            updateFilter(settings, preview: edit.preview)
        } catch { brushError = error.localizedDescription }
    }

    private static func hueDegrees(red: Double, green: Double, blue: Double) -> Double {
        let maxc = max(red, green, blue), minc = min(red, green, blue)
        let chroma = maxc - minc
        guard chroma > 1e-6 else { return 0 }
        let hue: Double
        if maxc == red { hue = (green - blue) / chroma }
        else if maxc == green { hue = 2 + (blue - red) / chroma }
        else { hue = 4 + (red - green) / chroma }
        var degrees = hue * 60
        if degrees < 0 { degrees += 360 }
        return degrees
    }

    /// RGB under the pointer while Camera Raw is open. Outside the layer clears the readout.
    func updateCameraRawReadout(at point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .cameraRaw else { return }
        let image = showsCameraRawBefore(at: point) ? edit.previewSource : edit.lastWholePreview?.image ?? edit.previewSource
        let pixel = point.applying(edit.previewMapping.inverted())
        let rect = CGRect(x: floor(pixel.x), y: floor(pixel.y), width: 1, height: 1)
        guard pixel.x >= 0, pixel.y >= 0, pixel.x < CGFloat(image.width), pixel.y < CGFloat(image.height),
              let sample = image.cropping(to: rect) else {
            clearCameraRawReadout()
            return
        }
        // The pointer moving within one pixel of the same preview reads what it read last: nothing to measure, and
        // nothing for the panel to redraw, which every mouse move over the canvas would otherwise cause.
        if edit.cameraRawReadoutSample?.image === image, edit.cameraRawReadoutSample?.rect == rect { return }
        edit.cameraRawReadoutSample = (image, rect)
        guard let context = try? BrushRaster.context(width: 1, height: 1, mask: false) else { return }
        BrushRaster.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1), mask: false, context: context)
        guard let data = context.data else { return }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        guard bytes[3] > 0 else { clearCameraRawReadout(); return }
        let straight = (0..<3).map { min(255, (Int(bytes[$0]) * 255 + Int(bytes[3]) / 2) / Int(bytes[3])) }
        guard edit.cameraRawReadout?.red != straight[0] || edit.cameraRawReadout?.green != straight[1]
                || edit.cameraRawReadout?.blue != straight[2] else { return }
        edit.cameraRawReadout = (straight[0], straight[1], straight[2])
    }

    /// The pointer left the canvas, or the layer's pixels: nothing under it to read. Clearing what is already clear
    /// would redraw the panel for nothing, so it only writes when there is something to clear.
    func clearCameraRawReadout() {
        guard let edit = filterEdit, edit.cameraRawReadout != nil || edit.cameraRawReadoutSample != nil else { return }
        edit.cameraRawReadout = nil
        edit.cameraRawReadoutSample = nil
    }

    func beginCameraRawDrag(at point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, let sample = cameraRawSample(at: point) else { return }
        let onPoints = edit.targetsCameraRawCurve && edit.cameraRawCurvePage == .point, channel = edit.cameraRawPointChannel
        let tone = onPoints ? cameraRawCurveInput(at: point, channel: channel) : nil
        let drag = CameraRawDrag(startY: point.y, settings: edit.settings.cameraRaw, tone: tone ?? sample.tone, hue: sample.hue)
        edit.cameraRawDrag = drag
        // The point it moves shows in the curve's graph from the press on, added there if there wasn't one near.
        guard onPoints, let held = drag.settings.curve.holding(channel, near: drag.tone) else { return }
        dragCameraRaw(to: point)
        edit.curveEditor.select(held.index, in: held.points)
    }

    /// The tone `channel`'s point curve is given at `point`: the picture there with everything before that curve and
    /// nothing after it, so a tone the curve has already moved is found where it was, not where it went.
    private func cameraRawCurveInput(at point: CGPoint, channel: CameraRawPointChannel) -> Double? {
        guard let edit = filterEdit else { return nil }
        func tone(_ image: CGImage, _ pixel: CGPoint) -> Double? {
            guard let (red, green, blue) = Self.straightColor(of: image, at: pixel) else { return nil }
            switch channel {
            case .rgb: return 0.2126 * red + 0.7152 * green + 0.0722 * blue
            case .red: return red
            case .green: return green
            case .blue: return blue
            }
        }
        let pixel = point.applying(edit.previewMapping.inverted()), shown = edit.renderSettings().cameraRaw
        guard let brightness = edit.previewBrightness, !shown.adjustsOptics, !shown.adjustsGeometry else {
            // Before the first preview, or with the picture's pixels moved from where they were: from the preview, taking
            // the curve it was made with back off.
            guard let preview = edit.lastWholePreview else { return tone(edit.previewSource, pixel) }
            guard let seen = tone(preview.image, pixel) else { return nil }
            let curve = (preview.settings?.cameraRaw ?? shown).curve, curved = curve.channelTable(curve[channel])
            return curved.indices.min { abs(Double(curved[$0]) - seen) < abs(Double(curved[$1]) - seen) }.map { Double($0) / 255 }
        }
        // Some of the picture around it, which Shadows reads.
        let part = CGRect(x: floor(pixel.x) - 64, y: floor(pixel.y) - 64, width: 129, height: 129)
            .intersection(CGRect(x: 0, y: 0, width: edit.previewSource.width, height: edit.previewSource.height))
        let before = shown.ahead(of: channel)
        guard !part.isEmpty, let crop = edit.previewSource.cropping(to: part) else { return nil }
        // Shadows goes by the size of the whole layer, which the part's scale stands for.
        let scale = edit.previewScale * max(part.width, part.height) / CGFloat(max(edit.previewSource.width, edit.previewSource.height))
        guard let graded = try? before.apply(crop, scale: scale, brightness: brightness) else { return nil }
        return tone(graded, CGPoint(x: pixel.x - part.minX, y: pixel.y - part.minY))
    }

    /// The color of the pixel at `pixel` without its coverage, 0…1; nil past the image or where there's nothing.
    private static func straightColor(of image: CGImage, at pixel: CGPoint) -> (red: Double, green: Double, blue: Double)? {
        guard pixel.x >= 0, pixel.y >= 0, pixel.x < CGFloat(image.width), pixel.y < CGFloat(image.height),
              let sample = image.cropping(to: CGRect(x: floor(pixel.x), y: floor(pixel.y), width: 1, height: 1)),
              let context = try? BrushRaster.context(width: 1, height: 1, mask: false) else { return nil }
        BrushRaster.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1), mask: false, context: context)
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        guard bytes[3] > 0 else { return nil }
        func straight(_ channel: Int) -> Double { min(1, Double(bytes[channel]) / Double(bytes[3])) }
        return (straight(0), straight(1), straight(2))
    }

    func dragCameraRaw(to point: CGPoint) {
        guard let edit = filterEdit, let drag = edit.cameraRawDrag else { return }
        let delta = Double(drag.startY - point.y) * 0.35
        var settings = edit.settings
        settings.cameraRaw = drag.settings
        if edit.targetsCameraRawCurve {
            if edit.cameraRawCurvePage == .parametric {
                let key = drag.settings.curve.region(for: drag.tone)
                settings.cameraRaw.curve[keyPath: key] = min(100, max(-100, drag.settings.curve[keyPath: key] + delta))
            } else {
                settings.cameraRaw.curve = drag.settings.curve.nudged(edit.cameraRawPointChannel, near: drag.tone, by: delta / 100)
            }
        } else if edit.targetsCameraRawMixer {
            let weights = CameraRawMixerSettings.weights(forHue: drag.hue)
            for index in 0..<8 where weights[index] > 0 {
                switch edit.cameraRawMixerTab {
                case .hue:
                    settings.cameraRaw.mixer.hue[index] = min(100, max(-100, drag.settings.mixer.hue[index] + delta * weights[index]))
                case .saturation:
                    settings.cameraRaw.mixer.saturation[index] = min(100, max(-100, drag.settings.mixer.saturation[index] + delta * weights[index]))
                case .luminance:
                    settings.cameraRaw.mixer.luminance[index] = min(100, max(-100, drag.settings.mixer.luminance[index] + delta * weights[index]))
                }
            }
        }
        updateFilter(settings, preview: edit.preview)
    }

    func sampleCameraRawPointColor(at point: CGPoint) {
        guard let edit = filterEdit, edit.samplesPointColor else { return }
        var settings = edit.settings
        let count = settings.cameraRaw.mixer.points.count, index = edit.addsPointColor ? count : min(edit.cameraRawPointIndex, count)
        guard index < 8, let sample = cameraRawPointInput(at: point, index: index) else { return }
        // A color picked anew keeps what its sliders say.
        var color = index < count ? settings.cameraRaw.mixer.points[index] : CameraRawPointColor()
        color.pick(red: sample.red, green: sample.green, blue: sample.blue)
        if index < count { settings.cameraRaw.mixer.points[index] = color } else { settings.cameraRaw.mixer.points.append(color) }
        edit.cameraRawPointIndex = index
        edit.addsPointColor = false
        updateFilter(settings, preview: edit.preview)
    }

    /// Point Color's Add: the next click picks one more color, up to eight. Again: it doesn't.
    func addCameraRawPointColor() {
        guard let edit = filterEdit, edit.addsPointColor || edit.settings.cameraRaw.mixer.points.count < 8 else { return }
        edit.addsPointColor.toggle()
        edit.samplesPointColor = edit.addsPointColor
        brushRevision += 1
    }

    /// The point color at `index` is the one to change; a color about to be added no longer is.
    func chooseCameraRawPointColor(_ index: Int) {
        guard let edit = filterEdit else { return }
        edit.cameraRawPointIndex = index
        guard edit.addsPointColor else { return }
        edit.addsPointColor = false
        edit.samplesPointColor = false
        brushRevision += 1
    }

    /// Takes the point color chosen out, with what it does; the one before it is chosen then.
    func removeCameraRawPointColor() {
        guard let edit = filterEdit, !edit.committing, edit.settings.cameraRaw.mixer.points.indices.contains(edit.cameraRawPointIndex) else { return }
        var settings = edit.settings
        settings.cameraRaw.mixer.points.remove(at: edit.cameraRawPointIndex)
        chooseCameraRawPointColor(max(0, min(edit.cameraRawPointIndex, settings.cameraRaw.mixer.points.count - 1)))
        updateFilter(settings, preview: edit.preview)
    }

    /// The color the point color at `index` is given at `point`: the picture there with everything before it and nothing
    /// after it, by the newest settings whatever the preview shows, so a pick stays right with grading on or a grade still on
    /// its way. Taken together over what lies under the pointer's tip, not from one pixel, which noise makes any color.
    private func cameraRawPointInput(at point: CGPoint, index: Int) -> (red: Double, green: Double, blue: Double)? {
        guard let edit = filterEdit else { return nil }
        var before = edit.renderSettings().cameraRaw
        // The Color Mixer as set, also with its eye closed: the point color shows only once that is open.
        before.mixer = edit.settings.cameraRaw.mixer
        before = before.ahead(ofPoint: index)
        var pixel = point.applying(edit.previewMapping.inverted())
        let source = edit.hdrPreviewSource ?? edit.previewSource, whole = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        guard whole.contains(pixel) else { return nil }
        let across = hypot(edit.previewMapping.a, edit.previewMapping.b) * viewport.pointsPerPixel
        var reach = min(24, max(2, 5 / max(across, 0.001))), scale = edit.previewScale, input = source, place = edit.previewMapping
        do {
            if before.keepsPixelsInPlace {
                before.optics = CameraRawOpticsSettings()
                // Some of the picture around it, which Shadows reads, by the size of the whole layer (see `cameraRawCurveInput`).
                let part = CGRect(x: floor(pixel.x) - 64, y: floor(pixel.y) - 64, width: 129, height: 129).intersection(whole)
                guard let crop = source.cropping(to: part) else { return nil }
                scale *= max(part.width, part.height) / max(whole.width, whole.height)
                pixel = CGPoint(x: pixel.x - part.minX, y: pixel.y - part.minY)
                place = CGAffineTransform(translationX: part.minX, y: part.minY).concatenating(place)
                input = crop
            } else if max(whole.width, whole.height) > FilterEdit.previewLimit {
                // With pixels moved from where they were all of it is worked, small enough not to be waited for.
                let factor = FilterEdit.previewLimit / max(whole.width, whole.height)
                let width = max(1, Int(whole.width * factor)), height = max(1, Int(whole.height * factor))
                let context = try DeepLayer.isHDR(source) ? DeepLayer.context(width: width, height: height, hdr: true)
                    : BrushRaster.context(width: width, height: height, mask: false)
                BrushRaster.draw(source, in: CGRect(x: 0, y: 0, width: context.width, height: context.height), mask: false, context: context)
                guard let small = context.makeImage() else { return nil }
                scale *= factor
                reach = max(2, reach * factor)
                let across = whole.width / CGFloat(small.width), down = whole.height / CGFloat(small.height)
                pixel = CGPoint(x: pixel.x / across, y: pixel.y / down)
                place = CGAffineTransform(scaleX: across, y: down).concatenating(place)
                input = small
            }
            let reads = before.contrast != 0 || before.highlights != 0 || before.skinTone != nil && before.shadows != 0
            let brightness = reads ? edit.previewBrightness ?? CameraRawTables.brightness(of: edit.previewSource) : nil
            var made = input
            if DeepLayer.isHDR(input) {
                // A highlight's color is taken as Point Color gets it, brought down to within white.
                _ = try DeepLayer.normalizing(input) {
                    made = try before.apply($0, scale: scale, brightness: brightness, sixteenBit: before.runsAtSixteenBits, place: place)
                    return made
                }
            } else { made = try before.apply(input, scale: scale, brightness: brightness, place: place) }
            return Self.typicalColor(of: made, at: pixel, reach: Int(reach.rounded()))
        } catch { return nil }
    }

    /// The color most of the pixels within `reach` of `pixel` have about in common with it, 0…1. Noise, pores and a lash
    /// or two don't change it, nor does what lies past an edge beside it. Nil past the image or where there's nothing.
    static func typicalColor(of image: CGImage, at pixel: CGPoint, reach: Int) -> (red: Double, green: Double, blue: Double)? {
        let x = Int(floor(pixel.x)), y = Int(floor(pixel.y)), whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let part = CGRect(x: x - reach, y: y - reach, width: reach * 2 + 1, height: reach * 2 + 1).intersection(whole)
        guard whole.contains(pixel), let clicked = straightColor(of: image, at: pixel), let crop = image.cropping(to: part),
              let context = try? BrushRaster.context(width: crop.width, height: crop.height, mask: false) else { return nil }
        BrushRaster.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height), mask: false, context: context)
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var colors: [SIMD3<Double>] = []
        for row in 0..<crop.height {
            for column in 0..<crop.width {
                let at = bytes + row * context.bytesPerRow + column * 4, alpha = Double(at[3])
                guard alpha > 0 else { continue }
                colors.append(pointwiseMin(SIMD3(Double(at[0]), Double(at[1]), Double(at[2])) / alpha, SIMD3(repeating: 1)))
            }
        }
        // From the pixel clicked on to the middle of the colors like it, step by step.
        var color = SIMD3(clicked.red, clicked.green, clicked.blue)
        for alike in [0.2, 0.15, 0.15] {
            var sum = SIMD4<Double>.zero
            for other in colors where ((other - color) * (other - color)).sum() < alike * alike { sum += SIMD4(other, 1) }
            if sum.w > 0 { color = SIMD3(sum.x, sum.y, sum.z) / sum.w }
        }
        return (color.x, color.y, color.z)
    }

    func beginCameraRawGeometryGuide(at point: CGPoint) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, edit.drawingCameraRawGeometryGuide,
              let normalized = cameraRawNormalizedPoint(at: point) else { return }
        edit.cameraRawGuideDraft = (start: normalized, end: normalized)
    }

    func continueCameraRawGeometryGuide(to point: CGPoint) {
        guard let edit = filterEdit, edit.drawingCameraRawGeometryGuide, let normalized = cameraRawNormalizedPoint(at: point) else { return }
        guard var draft = edit.cameraRawGuideDraft else { return }
        draft.end = normalized
        edit.cameraRawGuideDraft = draft
    }

    func commitCameraRawGeometryGuide() {
        guard let edit = filterEdit, let draft = edit.cameraRawGuideDraft else { return }
        var settings = edit.settings
        settings.cameraRaw.geometry.guides.append(CameraRawGeometryGuide(startX: draft.start.x, startY: draft.start.y,
                                                                         endX: draft.end.x, endY: draft.end.y))
        settings.cameraRaw.geometry.upright = .guided
        edit.cameraRawGuideDraft = nil
        updateFilter(settings, preview: edit.preview)
    }

    private func cameraRawNormalizedPoint(at point: CGPoint) -> CGPoint? {
        guard let edit = filterEdit else { return nil }
        let image = edit.previewSource
        let pixel = point.applying(edit.previewMapping.inverted())
        guard pixel.x >= 0, pixel.y >= 0, pixel.x < CGFloat(image.width), pixel.y < CGFloat(image.height) else { return nil }
        return CGPoint(x: pixel.x / CGFloat(image.width), y: pixel.y / CGFloat(image.height))
    }

    private func cameraRawSample(at point: CGPoint) -> (tone: Double, hue: Double, saturation: Double, luminance: Double)? {
        guard let edit = filterEdit else { return nil }
        let image = edit.lastWholePreview?.image ?? edit.previewSource
        guard let (red, green, blue) = Self.straightColor(of: image, at: point.applying(edit.previewMapping.inverted())) else { return nil }
        let maxChannel = max(red, green, blue), minChannel = min(red, green, blue)
        let chroma = maxChannel - minChannel
        var hue = 0.0
        if chroma > 1e-6 {
            if maxChannel == red { hue = (green - blue) / chroma }
            else if maxChannel == green { hue = 2 + (blue - red) / chroma }
            else { hue = 4 + (red - green) / chroma }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        let tone = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let saturation = maxChannel == 0 ? 0 : chroma / maxChannel
        return (tone, hue * 360, saturation, (maxChannel + minChannel) / 2)
    }
}

extension CameraRawSettings {
    /// What isn't named keeps its default, so settings written before a slider existed still read.
    nonisolated init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try values.read(.whiteBalance, into: &whiteBalance)
        try values.read(.temperature, into: &temperature)
        try values.read(.tint, into: &tint)
        try values.read(.exposure, into: &exposure)
        try values.read(.contrast, into: &contrast)
        try values.read(.highlights, into: &highlights)
        try values.read(.shadows, into: &shadows)
        try values.read(.whites, into: &whites)
        try values.read(.blacks, into: &blacks)
        try values.read(.vibrance, into: &vibrance)
        try values.read(.saturation, into: &saturation)
        skinTone = try values.decodeIfPresent(CameraRawSkinTone.self, forKey: .skinTone)
        try values.read(.texture, into: &texture)
        try values.read(.clarity, into: &clarity)
        try values.read(.dehaze, into: &dehaze)
        try values.read(.glow, into: &glow)
        try values.read(.glowStyle, into: &glowStyle)
        try values.read(.glowRange, into: &glowRange)
        try values.read(.glowSpread, into: &glowSpread)
        try values.read(.glowWarmth, into: &glowWarmth)
        try values.read(.vignetteAmount, into: &vignetteAmount)
        try values.read(.vignetteStyle, into: &vignetteStyle)
        try values.read(.vignetteMidpoint, into: &vignetteMidpoint)
        try values.read(.vignetteRoundness, into: &vignetteRoundness)
        try values.read(.vignetteFeather, into: &vignetteFeather)
        try values.read(.vignetteHighlights, into: &vignetteHighlights)
        try values.read(.grainAmount, into: &grainAmount)
        try values.read(.grainSize, into: &grainSize)
        try values.read(.grainRoughness, into: &grainRoughness)
        try values.read(.curve, into: &curve)
        try values.read(.mixer, into: &mixer)
        try values.read(.grading, into: &grading)
        try values.read(.detail, into: &detail)
        try values.read(.optics, into: &optics)
        try values.read(.geometry, into: &geometry)
        try values.read(.calibration, into: &calibration)
    }
}
