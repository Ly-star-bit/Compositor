import AppKit

nonisolated enum CameraRawCurvePage: String, CaseIterable, Sendable {
    case parametric = "Parametric", point = "Point"
    var title: String { rawValue.localized }
    /// The page the curve was last left on, which the panel opens on while the app stays open.
    @MainActor static var lastUsed = point
}
nonisolated enum CameraRawPointChannel: String, CaseIterable, Sendable {
    case rgb = "RGB", red = "Red", green = "Green", blue = "Blue"
    var title: String { rawValue.localized }
}
nonisolated enum CameraRawMixerPage: String, CaseIterable, Sendable {
    case hsl = "HSL", color = "Color", point = "Point Color"
    var title: String { rawValue.localized }
}
nonisolated enum CameraRawMixerTab: String, CaseIterable, Sendable {
    case hue = "Hue", saturation = "Saturation", luminance = "Luminance"
    var title: String { rawValue.localized }
}
nonisolated enum CameraRawGradePage: String, CaseIterable, Sendable {
    case threeWay = "Three-Way", shadows = "Shadows", midtones = "Midtones", highlights = "Highlights", global = "Global"
    var title: String { rawValue.localized }
}

struct CameraRawDrag {
    var startY: CGFloat
    var settings: CameraRawSettings
    var tone: Double
    var hue: Double
}

/// Parametric regions and point curves. Amounts are −100…100. Curve points use 0…1 on both axes.
nonisolated struct CameraRawCurveSettings: Codable, Equatable, Sendable {
    var shadows: Double = 0
    var darks: Double = 0
    var lights: Double = 0
    var highlights: Double = 0
    /// Dividers, 0…100, kept in order. They set where each parametric slider hands off to the next.
    var shadowSplit: Double = 25
    var darkSplit: Double = 50
    var lightSplit: Double = 75
    var rgb = Self.linear
    var red = Self.linear
    var green = Self.linear
    var blue = Self.linear
    /// How much the composite curve also changes saturation. 0 keeps it to brightness.
    var refineSaturation: Double = 0

    static let linear = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    static let mediumContrast = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.18), CurvePoint(x: 0.75, y: 0.82), CurvePoint(x: 1, y: 1)]
    static let strongContrast = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.10), CurvePoint(x: 0.75, y: 0.90), CurvePoint(x: 1, y: 1)]

    var adjusts: Bool {
        shadows != 0 || darks != 0 || lights != 0 || highlights != 0 || refineSaturation != 0
            || !Self.isLinear(rgb) || !Self.isLinear(red) || !Self.isLinear(green) || !Self.isLinear(blue)
    }

    static func isLinear(_ points: [CurvePoint]) -> Bool {
        points.count == 2 && points[0].x == 0 && points[0].y == 0 && points[1].x == 1 && points[1].y == 1
    }

    /// Camera Raw's parametric curve, matched to Photoshop's: Darks bends the whole range below the middle divider and
    /// Lights the whole range above it, Shadows and Highlights just the ranges past the outer dividers. Each bend is a
    /// gamma curve across its range, which keeps the curve rising however far the sliders go, and the result is run
    /// through the same smooth curve as Image › Curves so the halves meet without a corner. Dividers are percentages.
    func parametric(_ tone: Double) -> Double {
        guard shadows != 0 || darks != 0 || lights != 0 || highlights != 0 else { return tone }
        let anchors = (0...32).map { index -> CurvePoint in
            let x = Double(index) / 32
            return CurvePoint(x: x, y: Self.bend(Self.bend(x, lower: shadowSplit / 100, shadows, upper: lightSplit / 100, highlights),
                                                 lower: darkSplit / 100, darks, upper: darkSplit / 100, lights))
        }
        return point(tone, anchors)
    }

    /// Bends the tones below `lower` by `low` and above `upper` by `high` (−100…100), leaving black, white and the
    /// dividers in place. Fitted to Photoshop: Darks −51 dips the curve about 0.1 at a quarter of the way up.
    private static func bend(_ tone: Double, lower: Double, _ low: Double, upper: Double, _ high: Double) -> Double {
        let strength = 1.66
        if tone < lower, lower > 0 {
            return lower * pow(tone / lower, pow(2, -low / 100 * strength))
        }
        if tone > upper, upper < 1 {
            let rest = 1 - upper
            return 1 - rest * pow((1 - tone) / rest, pow(2, high / 100 * strength))
        }
        return tone
    }

    /// Whether Photoshop's measured tables draw the parametric curve, leaving the curve pass the point curve alone:
    /// while the dividers are where they were measured, 25, 50 and 75, and Refine Saturation (which the curve pass
    /// works into the whole curve) is at zero.
    var hasMeasuredDividers: Bool { shadowSplit == 25 && darkSplit == 50 && lightSplit == 75 && refineSaturation == 0 }

    func toneTable() -> [Float] {
        (0...255).map { Float(point(hasMeasuredDividers ? Double($0) / 255 : parametric(Double($0) / 255), rgb)) }
    }
    func channelTable(_ points: [CurvePoint]) -> [Float] { (0...255).map { Float(point(Double($0) / 255, points)) } }

    subscript(channel: CameraRawPointChannel) -> [CurvePoint] {
        get {
            switch channel {
            case .rgb: return rgb
            case .red: return red
            case .green: return green
            case .blue: return blue
            }
        }
        set {
            switch channel {
            case .rgb: rgb = newValue
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    /// A black or white point moved in from its corner, which bends the curve sharply where it meets the level past it.
    var movesEnds: Bool { [rgb, red, green, blue].contains { $0.first?.x != 0 || $0.last?.x != 1 } }

    /// `channel`'s curve with a point to drag for `tone`, and which one that is: the one near it, or one put there, on the
    /// curve. An end is taken only for a tone at it or past it: lifting a dark tone would otherwise lift black with it.
    func holding(_ channel: CameraRawPointChannel, near tone: Double) -> (points: [CurvePoint], index: Int)? {
        let rule = CurveRule.cameraRaw, points = Self.repair(self[channel])
        guard tone.isFinite, let first = points.first, let last = points.last else { return nil }
        if tone <= first.x + rule.gap * 2 { return (points, 0) }
        if tone >= last.x - rule.gap * 2 { return (points, points.count - 1) }
        let near = points.indices.dropFirst().dropLast().min { abs(points[$0].x - tone) < abs(points[$1].x - tone) }
        if let near, abs(points[near].x - tone) <= rule.gap * 8 { return (points, near) }
        let place = rule.value(atLevel: rule.level(tone))
        if let added = rule.adding(CurvePoint(x: place, y: rule.output(at: place, points)), to: points) { return added }
        // Full, or no room between two neighbors: the nearest there is.
        return points.indices.min { abs(points[$0].x - tone) < abs(points[$1].x - tone) }.map { (points, $0) }
    }

    /// The curve with the point for `tone` (`holding`) raised or lowered by `delta`.
    func nudged(_ channel: CameraRawPointChannel, near tone: Double, by delta: Double) -> Self {
        guard delta.isFinite, let held = holding(channel, near: tone) else { return self }
        let rule = CurveRule.cameraRaw, point = held.points[held.index]
        var result = self
        result[channel] = delta == 0 ? held.points
            : rule.moving(held.index, to: CurvePoint(x: point.x, y: rule.value(atLevel: rule.level(point.y + delta))), in: held.points)
        return result
    }

    /// What comes before `channel`'s point curve: the parametric curve, and for a color the RGB curve too. With only this
    /// on, a picture shows the tones that curve is given.
    func ahead(of channel: CameraRawPointChannel) -> Self {
        var result = self
        if channel == .rgb { result.rgb = Self.linear; result.refineSaturation = 0 }
        result.red = Self.linear; result.green = Self.linear; result.blue = Self.linear
        return result
    }

    /// The region name a tone belongs to, for the targeted adjustment tool.
    func region(for tone: Double) -> WritableKeyPath<Self, Double> {
        if tone < shadowSplit / 100 { return \.shadows }
        if tone < darkSplit / 100 { return \.darks }
        if tone < lightSplit / 100 { return \.lights }
        return \.highlights
    }

    var normalized: Self {
        var result = self
        result.shadows = ImageAdjustmentPixels.clamp(shadows, -100...100, 0)
        result.darks = ImageAdjustmentPixels.clamp(darks, -100...100, 0)
        result.lights = ImageAdjustmentPixels.clamp(lights, -100...100, 0)
        result.highlights = ImageAdjustmentPixels.clamp(highlights, -100...100, 0)
        result.refineSaturation = ImageAdjustmentPixels.clamp(refineSaturation, -100...100, 0)
        result.shadowSplit = ImageAdjustmentPixels.clamp(shadowSplit, 5...90, 25)
        result.darkSplit = ImageAdjustmentPixels.clamp(darkSplit.isFinite ? darkSplit : 50, result.shadowSplit + 2...95, 50)
        result.lightSplit = ImageAdjustmentPixels.clamp(lightSplit.isFinite ? lightSplit : 75, result.darkSplit + 2...98, 75)
        result.rgb = Self.repair(rgb)
        result.red = Self.repair(red)
        result.green = Self.repair(green)
        result.blue = Self.repair(blue)
        return result
    }

    private func point(_ x: Double, _ points: [CurvePoint]) -> Double { CurveRule.cameraRaw.output(at: x, points) }

    private static func repair(_ points: [CurvePoint]) -> [CurvePoint] { CurveRule.cameraRaw.repaired(points) ?? linear }
}

/// Eight color families, each with hue, saturation, and luminance shifts of −100…100.
nonisolated struct CameraRawMixerSettings: Codable, Equatable, Sendable {
    static let names = ["Reds", "Oranges", "Yellows", "Greens", "Aquas", "Blues", "Purples", "Magentas"]
    static let centers = [0.0, 30.0, 60.0, 120.0, 180.0, 240.0, 270.0, 300.0]
    var hue = Array(repeating: 0.0, count: 8)
    var saturation = Array(repeating: 0.0, count: 8)
    var luminance = Array(repeating: 0.0, count: 8)
    var points: [CameraRawPointColor] = []
    /// Skin Tone as a point color ahead of those (`CameraRawSettings.withSkinTone`), only while a picture is made: never kept.
    var skin: CameraRawPointColor?
    /// The same for several people, ahead of those too.
    var skins: DrawnSkinTones?
    /// Those there are to draw, in their order.
    var drawnPoints: [CameraRawPointColor] { (skin.map { [$0] } ?? []) + points }
    /// Whether there is any color to draw that isn't a color's own, which no table holds.
    var drawsPoints: Bool { !points.isEmpty || skin != nil || skins != nil }

    private enum CodingKeys: String, CodingKey { case hue, saturation, luminance, points }

    var adjusts: Bool {
        hue.contains { $0 != 0 } || saturation.contains { $0 != 0 } || luminance.contains { $0 != 0 }
            || drawnPoints.contains { $0.hueShift != 0 || $0.saturationShift != 0 || $0.luminanceShift != 0 || $0.uniformity != 0 }
            || skins != nil
    }

    /// How much each family shares a hue, in degrees. Neighbors overlap.
    static func weights(forHue degrees: Double) -> [Double] {
        centers.map { center in
            var distance = abs(degrees - center)
            if distance > 180 { distance = 360 - distance }
            return max(0, 1 - distance / 40)
        }
    }

    var mixerFloats: [Float] {
        (hue + saturation + luminance).map { Float($0 / 100) }
    }

    /// `CameraRawPointColor.numbers` to a point, as the C kernels and the shader read them.
    var pointFloats: [Float] { Self.floats(of: drawnPoints) }
    static func floats(of points: [CameraRawPointColor]) -> [Float] {
        points.flatMap { point in
            let color = point.color
            return [point.hue / 360, point.saturation, point.luminance,
                    point.hueShift / 100, point.saturationShift / 100, point.luminanceShift / 100,
                    point.hueRange / 360, point.saturationRange, point.luminanceRange,
                    point.uniformity / 100, color.red, color.green, color.blue, point.reachesPick ? 1 : 0].map { Float($0) }
        }
    }

    var normalized: Self {
        var result = self
        // One for each family of hues, however many a file holds.
        func families(_ values: [Double]) -> [Double] {
            Self.names.indices.map { values.indices.contains($0) ? ImageAdjustmentPixels.clamp(values[$0], -100...100, 0) : 0 }
        }
        result.hue = families(hue)
        result.saturation = families(saturation)
        result.luminance = families(luminance)
        result.points = Array(points.prefix(8)).map(\.normalized)
        return result
    }
}

/// One picked color and how far its adjustment reaches.
nonisolated struct CameraRawPointColor: Codable, Equatable, Sendable {
    /// POINT_NUMBERS in AdjustPixels.c.
    static let numbers = 14
    /// Degrees around the color wheel.
    var hue: Double = 0
    /// The share of the brightest channel that is color, as HSB's.
    var saturation: Double = 0
    /// The middle between the brightest and the darkest channel, as HSL's lightness.
    var luminance: Double = 0
    var hueShift: Double = 0
    var saturationShift: Double = 0
    var luminanceShift: Double = 0
    /// 0…100: how far the colors within reach are pulled toward the picked one.
    var uniformity: Double = 0
    var hueRange: Double = 30
    var saturationRange: Double = 0.4
    var luminanceRange: Double = 0.4
    /// Whether its shifts reach what was picked in full, and move light without making color: so for every color picked since
    /// format version 31. One from an older file holds HSB's saturation against the picture's HSL's, which hardly changes bright
    /// skin, and goes on doing so until it's picked anew: what was made with it stays as it was.
    var reachesPick = false
    var visualize = false

    var normalized: Self {
        var result = self
        result.hue = ImageAdjustmentPixels.clamp(hue, 0...360, 0)
        result.saturation = ImageAdjustmentPixels.clamp(saturation, 0...1, 0)
        result.luminance = ImageAdjustmentPixels.clamp(luminance, 0...1, 0)
        result.hueShift = ImageAdjustmentPixels.clamp(hueShift, -100...100, 0)
        result.saturationShift = ImageAdjustmentPixels.clamp(saturationShift, -100...100, 0)
        result.luminanceShift = ImageAdjustmentPixels.clamp(luminanceShift, -100...100, 0)
        result.uniformity = ImageAdjustmentPixels.clamp(uniformity, 0...100, 0)
        result.hueRange = ImageAdjustmentPixels.clamp(hueRange, 5...180, 30)
        result.saturationRange = ImageAdjustmentPixels.clamp(saturationRange, 0.05...1, 0.4)
        result.luminanceRange = ImageAdjustmentPixels.clamp(luminanceRange, 0.05...1, 0.4)
        return result
    }

    /// The picked color, sRGB, 0…1. Its brightest channel follows from the two ways its strength and lightness are kept.
    var color: (red: Double, green: Double, blue: Double) {
        let top = min(1, 2 * luminance / (2 - min(1, saturation))), chroma = top * saturation, turn = hue / 60
        func channel(_ from: Double) -> Double {
            let k = (from + turn).truncatingRemainder(dividingBy: 6)
            return top - chroma * max(0, min(k, 4 - k, 1))
        }
        return (channel(5), channel(3), channel(1))
    }

    /// Takes on `red`, `green` and `blue`, 0…1, as the picked color.
    mutating func pick(red: Double, green: Double, blue: Double) {
        let top = max(red, green, blue), low = min(red, green, blue), chroma = top - low
        var turn = 0.0
        if chroma > 1e-6 {
            turn = top == red ? (green - blue) / chroma : top == green ? 2 + (blue - red) / chroma : 4 + (red - green) / chroma
        }
        hue = (turn < 0 ? turn + 6 : turn) * 60
        saturation = top == 0 ? 0 : chroma / top
        luminance = (top + low) / 2
        reachesPick = true
    }
}

/// Four color wheels plus how the three tonal wheels overlap and which end they favor.
nonisolated struct CameraRawGradingSettings: Codable, Equatable, Sendable {
    var shadows = CameraRawGradeWheel()
    var midtones = CameraRawGradeWheel()
    var highlights = CameraRawGradeWheel()
    var global = CameraRawGradeWheel()
    /// 0…100. Higher values let the three tonal wheels overlap more.
    var blending: Double = 50
    /// −100…100. Negative favors shadows, positive favors highlights.
    var balance: Double = 0

    var wheels: [CameraRawGradeWheel] { [shadows, midtones, highlights, global] }
    var adjusts: Bool { wheels.contains { $0.saturation != 0 || $0.luminance != 0 } }

    var gradeFloats: [Float] {
        wheels.flatMap { [Float($0.hue / 360), Float($0.saturation / 100), Float($0.luminance / 100)] }
    }

    var normalized: Self {
        var result = self
        result.shadows = shadows.normalized
        result.midtones = midtones.normalized
        result.highlights = highlights.normalized
        result.global = global.normalized
        result.blending = ImageAdjustmentPixels.clamp(blending, 0...100, 50)
        result.balance = ImageAdjustmentPixels.clamp(balance, -100...100, 0)
        return result
    }
}

nonisolated struct CameraRawGradeWheel: Codable, Equatable, Sendable {
    var hue: Double = 0
    var saturation: Double = 0
    var luminance: Double = 0
    var normalized: Self {
        Self(hue: ImageAdjustmentPixels.clamp(hue, 0...360, 0),
             saturation: ImageAdjustmentPixels.clamp(saturation, 0...100, 0),
             luminance: ImageAdjustmentPixels.clamp(luminance, -100...100, 0))
    }
}

nonisolated extension CameraRawSettings {
    /// Whether the curve turns too sharply for a composed table: somewhere between the colors `stages`, which run before
    /// it, make of two neighboring grays of the table's grid, it is over a level from the straight line a lookup draws
    /// there. Points of it close together do that, and a black or white point moved in, whose corner is always sharp.
    func curveOutgrowsTable(after stages: [CameraRawStage]) -> Bool {
        let curve = curve.normalized
        guard curve.adjusts else { return false }
        if curve.movesEnds { return true }
        let tone = curve.toneTable(), channels = [curve.red, curve.green, curve.blue]
        let grays = (0..<CameraRawTables.grid).map { index -> [Double] in
            var color = [Double](repeating: Double(index) / Double(CameraRawTables.grid - 1), count: 3)
            for var stage in stages { camera_raw_stage_color(&stage, Int32(CameraRawTables.size), &color) }
            return color
        }
        func looked(_ table: [Float], _ value: Double) -> Double {
            let at = min(1, max(0, value)) * 255, low = min(254, Int(at))
            return Double(table[low]) + Double(table[low + 1] - table[low]) * (at - Double(low))
        }
        for (channel, points) in channels.enumerated() {
            let own = CameraRawCurveSettings.isLinear(points) ? nil : curve.channelTable(points)
            func curved(_ value: Double) -> Double { let toned = looked(tone, value); return own.map { looked($0, toned) } ?? toned }
            for (from, to) in zip(grays, grays.dropFirst()) {
                let low = from[channel], high = to[channel], start = curved(low), end = curved(high)
                for part in 1..<8 {
                    let share = Double(part) / 8
                    if abs(curved(low + (high - low) * share) - (start + (end - start) * share)) > 1 / 255 { return true }
                }
            }
        }
        return false
    }

    /// Curve, Color Mixer and Color Grading run over a composed table (or no change, when there's none yet), so they
    /// cost a pixel nothing more than the lookup it makes already.
    func foldingColor(into composed: [Float]?) -> [Float]? {
        guard var table = composed ?? CameraRawTables.identity() else { return composed }
        let curve = curve.normalized
        if curve.adjusts {
            let tone = curve.toneTable(), red = curve.channelTable(curve.red), green = curve.channelTable(curve.green)
            let blue = curve.channelTable(curve.blue)
            camera_raw_table_curves(&table, Int32(CameraRawTables.grid), tone, red, green, blue)
        }
        let stages = CameraRawTables.mixerStages(for: mixer.normalized) + CameraRawTables.gradingStages(for: grading.normalized)
        stages.withUnsafeBufferPointer {
            camera_raw_compose_onto(&table, Int32(CameraRawTables.grid), $0.baseAddress, Int32($0.count), Int32(CameraRawTables.size))
        }
        return table
    }

    /// Runs `composed`, the grade before them, then Curve, then Color Mixer, then Color Grading. `visualize` dims pixels
    /// outside that point color.
    func applyCurveColor(_ pixels: UnsafeMutablePointer<UInt8>, width: Int, height: Int, stride: Int, after composed: [Float]?,
                         visualize: Int, sixteenBit: Bool = false) {
        let curve = curve.normalized
        let mixer = mixer.normalized
        let grading = grading.normalized
        let tone = curve.toneTable()
        let red = curve.channelTable(curve.red)
        let green = curve.channelTable(curve.green)
        let blue = curve.channelTable(curve.blue)
        // The eight colors' sliders come from Photoshop's measured tables; the formula's are left at zero, for the
        // point colors alone.
        let mixerFloats = [Float](repeating: 0, count: 24)
        let mixerTable = CameraRawTables.compose(CameraRawTables.mixerStages(for: mixer))
        let pointFloats = mixer.pointFloats, skins = mixer.skins
        let owners = skins?.map.owners ?? [], tones = CameraRawMixerSettings.floats(of: skins?.points ?? [])
        let toCells = skins.map { [$0.toCells.a, $0.toCells.b, $0.toCells.c, $0.toCells.d, $0.toCells.tx, $0.toCells.ty].map(Double.init) } ?? []
        // The panel counts the points without Skin Tone.
        let visualized = Int32(visualize < 0 || mixer.skin == nil ? visualize : visualize + 1)
        // Color Grading comes whole from Photoshop's measured tables; the formula's wheels are left at zero.
        let gradeTable = CameraRawTables.compose(CameraRawTables.gradingStages(for: grading))
        let grade = [Float](repeating: 0, count: 12)
        tone.withUnsafeBufferPointer { toneP in
            red.withUnsafeBufferPointer { redP in
                green.withUnsafeBufferPointer { greenP in
                    blue.withUnsafeBufferPointer { blueP in
                        mixerFloats.withUnsafeBufferPointer { mixerP in
                            pointFloats.withUnsafeBufferPointer { pointP in
                                grade.withUnsafeBufferPointer { gradeP in
                                    (sixteenBit ? adjust_camera_raw_curve_color_16 : adjust_camera_raw_curve_color)(
                                                                  pixels, width, height, stride,
                                                                  toneP.baseAddress, redP.baseAddress, greenP.baseAddress, blueP.baseAddress,
                                                                  curve.refineSaturation / 100, mixerP.baseAddress,
                                                                  Int32(mixer.drawnPoints.count), pointP.baseAddress,
                                                                  gradeP.baseAddress, grading.blending / 100, grading.balance / 100, visualized,
                                                                  composed, mixerTable, gradeTable, Int32(CameraRawTables.grid),
                                                                  owners, Int32(skins?.map.width ?? 0), Int32(skins?.map.height ?? 0), toCells,
                                                                  Int32(skins?.points.count ?? 0), tones)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

extension CameraRawCurveSettings {
    /// What isn't named keeps its default, so settings written before a slider existed still read.
    nonisolated init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try values.read(.shadows, into: &shadows)
        try values.read(.darks, into: &darks)
        try values.read(.lights, into: &lights)
        try values.read(.highlights, into: &highlights)
        try values.read(.shadowSplit, into: &shadowSplit)
        try values.read(.darkSplit, into: &darkSplit)
        try values.read(.lightSplit, into: &lightSplit)
        try values.read(.rgb, into: &rgb)
        try values.read(.red, into: &red)
        try values.read(.green, into: &green)
        try values.read(.blue, into: &blue)
        try values.read(.refineSaturation, into: &refineSaturation)
    }
}

extension CameraRawMixerSettings {
    /// What isn't named keeps its default, so settings written before a slider existed still read.
    nonisolated init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try values.read(.hue, into: &hue)
        try values.read(.saturation, into: &saturation)
        try values.read(.luminance, into: &luminance)
        try values.read(.points, into: &points)
    }
}

extension CameraRawPointColor {
    private enum CodingKeys: String, CodingKey {
        case hue, saturation, luminance, hueShift, saturationShift, luminanceShift, uniformity
        case hueRange, saturationRange, luminanceRange, reachesPick, visualize
    }

    /// What isn't named keeps its default, so settings written before a slider existed still read.
    nonisolated init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try values.read(.hue, into: &hue)
        try values.read(.saturation, into: &saturation)
        try values.read(.luminance, into: &luminance)
        try values.read(.hueShift, into: &hueShift)
        try values.read(.saturationShift, into: &saturationShift)
        try values.read(.luminanceShift, into: &luminanceShift)
        try values.read(.uniformity, into: &uniformity)
        try values.read(.hueRange, into: &hueRange)
        try values.read(.saturationRange, into: &saturationRange)
        try values.read(.luminanceRange, into: &luminanceRange)
        try values.read(.reachesPick, into: &reachesPick)
        // `visualize` is the open panel's own, never kept.
    }

    /// Uniformity and `reachesPick` are named only when they do something, so files without them are as they were before there were any.
    nonisolated func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(hue, forKey: .hue)
        try values.encode(saturation, forKey: .saturation)
        try values.encode(luminance, forKey: .luminance)
        try values.encode(hueShift, forKey: .hueShift)
        try values.encode(saturationShift, forKey: .saturationShift)
        try values.encode(luminanceShift, forKey: .luminanceShift)
        if uniformity != 0 { try values.encode(uniformity, forKey: .uniformity) }
        try values.encode(hueRange, forKey: .hueRange)
        try values.encode(saturationRange, forKey: .saturationRange)
        try values.encode(luminanceRange, forKey: .luminanceRange)
        if reachesPick { try values.encode(true, forKey: .reachesPick) }
        try values.encode(visualize, forKey: .visualize)
    }
}

extension CameraRawGradingSettings {
    /// What isn't named keeps its default, so settings written before a slider existed still read.
    nonisolated init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try values.read(.shadows, into: &shadows)
        try values.read(.midtones, into: &midtones)
        try values.read(.highlights, into: &highlights)
        try values.read(.global, into: &global)
        try values.read(.blending, into: &blending)
        try values.read(.balance, into: &balance)
    }
}

extension CameraRawGradeWheel {
    /// What isn't named keeps its default, so settings written before a slider existed still read.
    nonisolated init(from decoder: any Decoder) throws {
        self.init()
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try values.read(.hue, into: &hue)
        try values.read(.saturation, into: &saturation)
        try values.read(.luminance, into: &luminance)
    }
}
