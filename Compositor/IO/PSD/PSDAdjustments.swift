import Foundation

/// The adjustment layers Photoshop and Compositor both have, as a Photoshop file's additional layer information holds
/// them, both ways. From Adobe's *Photoshop File Formats Specification* (Additional Layer Information and Additional File
/// Formats). Where it says too little — Color Balance's fields, a curves layer's leading byte and wider channel map, the
/// two spare bytes after a gradient's colors — as the files Photoshop itself writes have them.
nonisolated extension PSDAdjustments {
    /// The block for `adjustment`, nil for a kind Photoshop has no layer for.
    static func block(for adjustment: LayerAdjustment) -> (key: String, data: Data)? {
        switch adjustment.kind {
        case .levels: ("levl", levelsData(adjustment.levels))
        case .curves: ("curv", curvesData(adjustment.curves))
        case .hsv: ("hue2", hueData(adjustment.resolvedHSV))
        case .exposure: ("expA", exposureData(adjustment.exposure.normalized))
        case .blackWhite: ("blwh", blackWhiteData(adjustment.blackWhite))
        case .colorBalance: ("blnc", colorBalanceData(adjustment.colorBalance))
        case .invert: ("nvrt", Data())
        case .gradientMap: ("grdm", gradientMapData(adjustment.gradientMap.normalized))
        default: nil
        }
    }

    /// Whether Photoshop shows `adjustment` as it looks here, to within a few levels: as far as the pictures Photoshop
    /// itself flattened with these settings tell. The rest are worked out differently, or there was nothing to compare.
    static func looksTheSame(_ adjustment: LayerAdjustment) -> Bool {
        switch adjustment.kind {
        case .invert, .levels: true
        case .curves: curvesLookTheSame(adjustment.curves)
        case .hsv: adjustment.resolvedHSV.colorize || adjustment.resolvedHSV.isIdentity
        // A gamma over 1 brightens the dark tones more here.
        case .exposure: adjustment.exposure.normalized.gamma <= 1
        case .blackWhite: !adjustment.blackWhite.tint || adjustment.blackWhite.tintSaturation == 0
        default: false
        }
    }

    /// Photoshop joins a curve's points with a natural cubic spline, which swings wider than the curve here does.
    private static func curvesLookTheSame(_ settings: CurvesSettings) -> Bool {
        (0..<4).allSatisfy { channel in
            let points = curvePoints(settings, channel: channel)
            let spline = naturalSpline(points.map { CurvePoint(x: Double($0.input), y: Double($0.output)) })
            return (0...255).allSatisfy { abs(spline(Double($0)) - settings.value(Double($0), channel: channel)) <= 3 }
        }
    }

    private static func naturalSpline(_ p: [CurvePoint]) -> (Double) -> Double {
        // The second derivatives, none at either end, from the tridiagonal system that keeps the slopes continuous.
        var bend = [Double](repeating: 0, count: p.count), carry = bend
        for i in p.indices.dropFirst().dropLast() {
            let before = p[i].x - p[i - 1].x, after = p[i + 1].x - p[i].x
            let share = before / (before + after), pivot = share * bend[i - 1] + 2
            bend[i] = (share - 1) / pivot
            let turn = (p[i + 1].y - p[i].y) / after - (p[i].y - p[i - 1].y) / before
            carry[i] = (6 * turn / (before + after) - share * carry[i - 1]) / pivot
        }
        for i in p.indices.dropFirst().dropLast().reversed() { bend[i] = bend[i] * bend[i + 1] + carry[i] }
        return { place in
            // Level before the first point and after the last, as in Photoshop.
            let x = min(p[p.count - 1].x, max(p[0].x, place))
            let i = min(p.count - 2, max(0, p.lastIndex { $0.x <= x } ?? 0))
            let width = p[i + 1].x - p[i].x, a = (p[i + 1].x - x) / width, b = 1 - a
            let y = a * p[i].y + b * p[i + 1].y + ((a * a * a - a) * bend[i] + (b * b * b - b) * bend[i + 1]) * width * width / 6
            return min(255, max(0, y))
        }
    }

    // MARK: Writing

    /// Short integers, as nearly every setting is kept.
    private static func whole(_ value: Double) -> Int { Int(value.rounded()) }

    private static func levelsData(_ settings: LevelsSettings) -> Data {
        var out = PSDBytes()
        func record(_ range: LevelRange) {
            let black = min(253, whole(range.black)), white = max(black + 2, whole(range.white))
            for value in [black, white, whole(range.outputBlack), whole(range.outputWhite), whole(range.gamma * 100)] { out.u16(value) }
        }
        out.u16(2)
        for index in 0..<29 { record(index < 4 ? settings.ranges[index].normalized : LevelRange()) }
        // Photoshop's own files go on to 62 records, for as many channels.
        out.ascii("Lvls"); out.u16(3); out.u16(62)
        for _ in 29..<62 { record(LevelRange()) }
        out.pad(to: 4)
        return out.bytes
    }

    /// A channel's points as Photoshop keeps them: whole numbers, no two at the same input, and 19 at the most — a curve
    /// with more is followed at as many places.
    private static func curvePoints(_ settings: CurvesSettings, channel: Int) -> [(input: Int, output: Int)] {
        let most = 19
        var curve = settings.channels[channel]
        if curve.count > most {
            let first = curve[0].x, last = curve[curve.count - 1].x
            curve = (0..<most).map { step in
                let x = first + Double(step) * (last - first) / Double(most - 1)
                return CurvePoint(x: x, y: settings.value(x, channel: channel))
            }
        }
        var result: [(input: Int, output: Int)] = []
        for (index, point) in curve.enumerated() {
            let place = (input: whole(point.x), output: min(255, max(0, whole(point.y))))
            guard let last = result.last, last.input >= place.input else { result.append(place); continue }
            // The ends stay where they are, or a level apart where there are only the two.
            guard index == curve.count - 1 else { continue }
            if result.count > 1 {
                result[result.count - 1] = place
            } else {
                result[0].input = min(254, last.input)
                result.append((input: result[0].input + 1, output: place.output))
            }
        }
        return result
    }

    private static func curvesData(_ settings: CurvesSettings) -> Data {
        let curves = (0..<4).map { (channel: $0, points: curvePoints(settings, channel: $0)) }
            .filter { !($0.points.count == 2 && $0.points[0] == (0, 0) && $0.points[1] == (255, 255)) }
        var out = PSDBytes()
        func write(_ points: [(input: Int, output: Int)]) {
            out.u16(points.count)
            for point in points { out.u16(point.output); out.u16(point.input) }
        }
        out.u8(0) // curves of points, not drawn freehand
        out.u16(1)
        out.u32(curves.reduce(0) { $0 | 1 << $1.channel })
        for curve in curves { write(curve.points) }
        out.ascii("Crv "); out.u16(4); out.u32(curves.count)
        for curve in curves { out.u16(curve.channel); write(curve.points) }
        out.pad(to: 4)
        return out.bytes
    }

    private static func hueData(_ settings: HueSaturationSettings) -> Data {
        var out = PSDBytes()
        /// −180…180, as Photoshop keeps a hue.
        func turned(_ hue: Double) -> Int {
            let value = whole(hue) % 360
            return value > 180 ? value - 360 : value < -180 ? value + 360 : value
        }
        func values(_ adjustment: RangeAdjustment) {
            out.i16(turned(adjustment.hue)); out.i16(whole(adjustment.saturation)); out.i16(whole(adjustment.lightness))
        }
        out.u16(2)
        out.u8(settings.colorize ? 1 : 0); out.u8(0)
        let current = RangeAdjustment(hue: settings.hue, saturation: settings.saturation, lightness: settings.lightness)
        values(settings.colorize ? current : RangeAdjustment(hue: 0, saturation: 25, lightness: 0))
        values(settings.colorize ? RangeAdjustment() : settings.adjustments[.master] ?? RangeAdjustment())
        for range in ColorRange.colorRanges {
            let band = settings.bands[range] ?? range.defaultBand
            // Photoshop can't turn a range inside out, but the hues outside one are a range too: from where it has faded
            // out round to where it starts to fade in.
            let isInverted = settings.invertRange && !settings.colorize && range == settings.range
            for degrees in isInverted ? [band.rangeEnd, band.falloffEnd, band.falloffStart, band.rangeStart] : band.handles {
                // Turned back first: a project may hold any number of degrees, and not all of them make a whole number.
                out.i16((whole(degrees.truncatingRemainder(dividingBy: 360)) % 360 + 360) % 360)
            }
            values(settings.colorize ? RangeAdjustment() : settings.adjustments[range] ?? RangeAdjustment())
        }
        return out.bytes
    }

    private static func exposureData(_ settings: ExposureSettings) -> Data {
        var out = PSDBytes()
        out.u16(1)
        for value in [settings.exposure, settings.offset, settings.gamma] { out.u32(Int(Float(value).bitPattern)) }
        out.pad(to: 4)
        return out.bytes
    }

    private static func colorBalanceData(_ settings: ColorBalanceSettings) -> Data {
        var out = PSDBytes()
        for value in [settings.shadowCyanRed, settings.shadowMagentaGreen, settings.shadowYellowBlue,
                      settings.midCyanRed, settings.midMagentaGreen, settings.midYellowBlue,
                      settings.highlightCyanRed, settings.highlightMagentaGreen, settings.highlightYellowBlue] { out.i16(whole(value)) }
        out.u8(settings.preserveLuminosity ? 1 : 0)
        out.pad(to: 4)
        return out.bytes
    }

    private static func blackWhiteData(_ settings: BlackWhiteSettings) -> Data {
        var out = PSDBytes()
        func text(_ text: String) {
            let units = Array(text.utf16) + [0]
            out.u32(units.count)
            for unit in units { out.u16(Int(unit)) }
        }
        /// A descriptor's key, or its class: four characters go without their length.
        func key(_ name: String) { out.u32(name.utf8.count == 4 ? 0 : name.utf8.count); out.ascii(name) }
        out.u32(16)
        text(""); key("null"); out.u32(10)
        for (name, value) in [("Rd  ", settings.reds), ("Yllw", settings.yellows), ("Grn ", settings.greens),
                              ("Cyn ", settings.cyans), ("Bl  ", settings.blues), ("Mgnt", settings.magentas)] {
            key(name); out.ascii("long"); out.i32(whole(value))
        }
        key("useTint"); out.ascii("bool"); out.u8(settings.tint ? 1 : 0)
        key("tintColor"); out.ascii("Objc"); text(""); key("RGBC"); out.u32(3)
        let tint = tintColor(hue: settings.tintHue, saturation: settings.tintSaturation)
        for (name, value) in [("Rd  ", tint.red), ("Grn ", tint.green), ("Bl  ", tint.blue)] {
            key(name); out.ascii("doub")
            let bits = (value * 255).bitPattern
            out.u32(Int(bits >> 32)); out.u32(Int(bits & 0xFFFF_FFFF))
        }
        key("bwPresetKind"); out.ascii("long"); out.i32(4) // settings of its own, no preset's
        key("blackAndWhitePresetFileName"); out.ascii("TEXT"); text("")
        out.pad(to: 4)
        return out.bytes
    }

    /// Photoshop keeps the tint as a color, whose hue and strength it gives each gray. Compositor's saturation is that
    /// strength: how far apart it draws a middle gray's strongest and weakest channels.
    static func tintColor(hue: Double, saturation: Double) -> AdjustmentColor {
        let strength = min(1, max(0, saturation / 100))
        // As light as so strong a color can be, up to the lightness of Photoshop's own.
        let lightness = min(0.8, 1 - strength / 2), sector = (hue / 60).truncatingRemainder(dividingBy: 6)
        let second = strength * (1 - abs(sector.truncatingRemainder(dividingBy: 2) - 1)), base = lightness - strength / 2
        let parts: (Double, Double, Double) = switch Int(sector) {
        case 0: (strength, second, 0)
        case 1: (second, strength, 0)
        case 2: (0, strength, second)
        case 3: (0, second, strength)
        case 4: (second, 0, strength)
        default: (strength, 0, second)
        }
        return AdjustmentColor(red: parts.0 + base, green: parts.1 + base, blue: parts.2 + base).clamped
    }

    private static func tint(of color: AdjustmentColor) -> (hue: Double, saturation: Double) {
        let high = max(color.red, color.green, color.blue), low = min(color.red, color.green, color.blue), strength = high - low
        guard strength > 0 else { return (0, 0) }
        let sector = high == color.red ? (color.green - color.blue) / strength
            : high == color.green ? (color.blue - color.red) / strength + 2 : (color.red - color.green) / strength + 4
        return (sector < 0 ? sector * 60 + 360 : sector * 60, strength * 100)
    }

    private static func gradientMapData(_ settings: GradientMapSettings) -> Data {
        var out = PSDBytes()
        out.u16(1)
        out.u8(settings.reversed ? 1 : 0); out.u8(0) // not dithered
        let name = Array("Compositor".utf16) + [0]
        out.u32(name.count)
        for unit in name { out.u16(Int(unit)) }
        let ends = [(0, settings.shadows), (4096, settings.highlights)]
        out.u16(ends.count)
        for (location, color) in ends {
            out.u32(location); out.u32(50); out.u16(0) // midpoint 50%, an RGB color
            for value in [color.red, color.green, color.blue] { out.u16(whole(value * 65535)) }
            out.zeros(4) // a fourth channel RGB has no use for, and two spare bytes
        }
        out.u16(ends.count)
        for (location, _) in ends { out.u32(location); out.u32(50); out.u16(255) }
        // No smoothness, so colors change evenly from one end to the other, as here.
        out.u16(2); out.u16(0); out.u16(32); out.u16(0)
        // What a gradient of noise would be made with, as Photoshop fills it in for one that isn't.
        out.u32(1); out.u16(0); out.u16(1); out.u32(2048); out.u16(3)
        for value in [0, 0, 0, 0, 32768, 32768, 32768, 32768] { out.u16(value) }
        out.zeros(2)
        out.pad(to: 4)
        return out.bytes
    }

    // MARK: Reading

    static func curves(_ data: Data) -> (adjustment: LayerAdjustment?, note: String?) {
        var reader = PSDDescriptorReader(data: data)
        guard let freehand = reader.u8(), let version = reader.u16(), version == 1 || version == 4, let map = reader.u32() else { return (nil, nil) }
        guard freehand == 0 else { return (nil, String(localized: "A curve drawn freehand isn’t supported, so this layer was skipped.")) }
        // Version 1 says which channels have a curve, a bit for each; version 4 how many of the first do.
        let channels = version == 1 ? (0..<32).filter { map & (1 << UInt32($0)) != 0 } : Array(0..<Int(min(32, map)))
        var settings = CurvesSettings()
        for channel in channels {
            guard let count = reader.u16(), count <= 32 else { return (nil, nil) }
            var curve: [CurvePoint] = []
            for _ in 0..<count {
                guard let output = reader.u16(), let input = reader.u16() else { return (nil, nil) }
                curve.append(CurvePoint(x: Double(min(255, input)), y: Double(min(255, output))))
            }
            // Before its first point and after its last a curve stays level, here as in Photoshop.
            guard channel < 4, let points = CurveRule.curves.repaired(curve) else { continue }
            settings.channels[channel] = points
        }
        return (LayerAdjustment(kind: .curves, curves: settings), nil)
    }

    static func exposure(_ data: Data) -> LayerAdjustment? {
        var reader = PSDDescriptorReader(data: data)
        guard reader.u16() == 1, let exposure = reader.u32(), let offset = reader.u32(), let gamma = reader.u32() else { return nil }
        func number(_ bits: UInt32) -> Double { Double(Float(bitPattern: bits)) }
        return LayerAdjustment(kind: .exposure, exposureSettings: ExposureSettings(exposure: number(exposure), offset: number(offset),
                                                                                   gamma: number(gamma)).normalized)
    }

    static func colorBalance(_ data: Data) -> LayerAdjustment? {
        var reader = PSDDescriptorReader(data: data)
        var values: [Double] = []
        for _ in 0..<9 {
            guard let bits = reader.u16() else { return nil }
            values.append(min(100, max(-100, Double(Int16(bitPattern: bits)))))
        }
        var settings = ColorBalanceSettings()
        (settings.shadowCyanRed, settings.shadowMagentaGreen, settings.shadowYellowBlue) = (values[0], values[1], values[2])
        (settings.midCyanRed, settings.midMagentaGreen, settings.midYellowBlue) = (values[3], values[4], values[5])
        (settings.highlightCyanRed, settings.highlightMagentaGreen, settings.highlightYellowBlue) = (values[6], values[7], values[8])
        settings.preserveLuminosity = reader.u8() != 0
        return LayerAdjustment(kind: .colorBalance, colorBalanceSettings: settings)
    }

    static func blackWhite(_ data: Data) -> LayerAdjustment? {
        var reader = PSDDescriptorReader(data: data)
        guard let root = reader.descriptor(versioned: true) else { return nil }
        func number(_ value: PSDDescriptorValue?) -> Double? {
            if case .number(let number)? = value, number.isFinite { return number }
            return nil
        }
        func percent(_ key: String) -> Double? {
            number(root[key]).map { min(BlackWhiteSettings.range.upperBound, max(BlackWhiteSettings.range.lowerBound, $0)) }
        }
        guard let reds = percent("Rd  "), let yellows = percent("Yllw"), let greens = percent("Grn "),
              let cyans = percent("Cyn "), let blues = percent("Bl  "), let magentas = percent("Mgnt") else { return nil }
        var settings = BlackWhiteSettings(reds: reds, yellows: yellows, greens: greens, cyans: cyans, blues: blues, magentas: magentas)
        settings.tint = number(root["useTint"]) ?? 0 != 0
        if case .descriptor(let color)? = root["tintColor"],
           let red = number(color["Rd  "]), let green = number(color["Grn "]), let blue = number(color["Bl  "]) {
            (settings.tintHue, settings.tintSaturation) = tint(of: AdjustmentColor(red: red / 255, green: green / 255, blue: blue / 255).clamped)
        } else if settings.tint { return nil }
        return LayerAdjustment(kind: .blackWhite, blackWhiteSettings: settings)
    }

    static func gradientMap(_ data: Data) -> (adjustment: LayerAdjustment?, note: String?) {
        var reader = PSDDescriptorReader(data: data)
        guard let version = reader.u16(), version == 1 || version == 3, let reversed = reader.u8(), reader.u8() != nil else { return (nil, nil) }
        // How newer versions of Photoshop mix the colors.
        if version == 3, reader.fourCC() == nil { return (nil, nil) }
        guard reader.unicode() != nil, let count = reader.u16() else { return (nil, nil) }
        /// Two colors, one at each end, changing evenly: what `GradientMapSettings` can hold.
        var fits = count == 2
        var colors: [AdjustmentColor] = []
        for index in 0..<Int(count) {
            guard let location = reader.u32(), let midpoint = reader.u32(), let model = reader.u16(), let red = reader.u16(),
                  let green = reader.u16(), let blue = reader.u16(), reader.u32() != nil else { return (nil, nil) }
            if location != (index == 0 ? 0 : 4096) || midpoint != 50 || model != 0 { fits = false }
            colors.append(AdjustmentColor(red: Double(red) / 65535, green: Double(green) / 65535, blue: Double(blue) / 65535))
        }
        guard let stops = reader.u16() else { return (nil, nil) }
        for _ in 0..<Int(stops) {
            guard reader.u32() != nil, reader.u32() != nil, let opacity = reader.u16() else { return (nil, nil) }
            if opacity != 255 { fits = false }
        }
        guard reader.u16() != nil, reader.u16() != nil, reader.u16() != nil, let noise = reader.u16() else { return (nil, nil) }
        guard fits, noise == 0 else {
            return (nil, String(localized: "Only a gradient map of two solid colors, one at each end, is supported, so this layer was skipped."))
        }
        return (LayerAdjustment(kind: .gradientMap, gradientMapSettings: GradientMapSettings(shadows: colors[0], highlights: colors[1],
                                                                                            reversed: reversed != 0)), nil)
    }
}

nonisolated extension PSDBytes {
    /// Zeros up to a multiple of `count`, which Photoshop ends its settings at.
    mutating func pad(to count: Int) { zeros((count - bytes.count % count) % count) }
}
