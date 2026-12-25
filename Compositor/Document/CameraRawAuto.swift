import CoreGraphics
import Foundation

/// Camera Raw's Auto: exposure, contrast, highlights, shadows, whites, blacks, vibrance and saturation worked out from the
/// picture. Each slider is set by what it does to a small copy, drawn as the panel draws the picture, so what the tables
/// measured from Photoshop do to this picture is what counts. It always starts from the picture before any of them:
/// pressed twice, it comes to the same.
nonisolated struct CameraRawAuto {
    /// The copy's longer side, in pixels. Percentiles of light and color hardly change with more.
    static let side = 256
    /// The brightest tone Shadows is for.
    private static let dark = 0.16

    private let copy: CGImage
    /// The copy's pixels per pixel of the picture: Shadows goes by the picture's own size.
    private let scale: CGFloat
    /// How much each of the copy's pixels counts, 0…1, by its coverage and the selection's; and the same for those that
    /// hold a tone, neither blown out nor black. When hardly any does, all count as holding one. Those near white in every
    /// channel, a studio's paper, have nothing for Highlights to bring back.
    private let weights: [(whole: Double, held: Double, isPaper: Bool)]
    /// How much of the copy holds a tone, black backdrop and all.
    private let holding: Double
    private let brightness: CameraRawTables.Brightness

    /// `selection` limits what's looked at, as it does what the filter changes; `mapping` takes the picture's pixels to the
    /// document's; `scale` is the picture's own size against the layer's. Nil when nothing of the picture can be seen there.
    init?(_ image: CGImage, scale: CGFloat = 1, selection: SelectionClip? = nil, mapping: CGAffineTransform = .identity) {
        guard let copy = try? Self.small(image) else { return nil }
        self.copy = copy
        self.scale = scale * CGFloat(copy.width) / CGFloat(image.width)
        brightness = CameraRawTables.brightness(of: copy)
        var selected: [UInt8]?
        if let selection {
            let toDocument = CGAffineTransform(scaleX: CGFloat(image.width) / CGFloat(copy.width), y: CGFloat(image.height) / CGFloat(copy.height))
                .concatenating(mapping)
            guard let coverage = try? PixelAdjust.coverage(selection, width: copy.width, height: copy.height, pixelToDocument: toDocument),
                  let context = try? BrushRaster.context(width: copy.width, height: copy.height, mask: true), let data = context.data else { return nil }
            BrushRaster.draw(coverage, in: CGRect(x: 0, y: 0, width: copy.width, height: copy.height), mask: true, context: context)
            selected = Array(UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * copy.height))
        }
        guard let context = try? BrushRaster.copy(copy), let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        // Shade runs on from near black into dark tones. A black backdrop doesn't: it counts for no more than there are of those.
        var pitch = 0.0, deep = 0.0
        var weights = (0..<copy.width * copy.height).map { index -> (whole: Double, held: Double, isPaper: Bool) in
            let pixel = pixels + index * 4, tone = Tone(pixel)
            let whole = Double(pixel[3]) / 255 * (selected.map { Double($0[index]) / 255 } ?? 1)
            guard whole >= 0.02 else { return (0, 0, false) }
            if tone.isBlown || tone.isBlack { return (whole, 0, tone.isBlown) }
            if tone.isPitch { pitch += whole } else if tone.look <= Self.dark { deep += whole }
            return (whole, whole, tone.isPaper)
        }
        let whole = weights.reduce(0) { $0 + $1.whole }
        var held = weights.reduce(0) { $0 + $1.held }
        guard whole > 0 else { return nil }
        if pitch > deep, held - pitch + deep >= whole * 0.02 {
            for index in weights.indices where weights[index].held > 0 && Tone(pixels + index * 4).isPitch { weights[index].held *= deep / pitch }
        } else if held < whole * 0.02 {
            weights = weights.map { ($0.whole, $0.whole, $0.isPaper) }
            held = whole
        }
        self.weights = weights
        holding = held
    }

    /// Averaged down, not sampled, so noise and fine texture don't widen the range of tones.
    static func small(_ image: CGImage, side: Int = Self.side) throws -> CGImage {
        let factor = min(1, CGFloat(side) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * factor).rounded())), height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.interpolationQuality = .medium
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let copy = context.makeImage() else { throw ExportError.render }
        return copy
    }

    /// The copy's tones after some settings, all as sRGB values, 0…1.
    struct Seen {
        /// Pixels by brightness, and by their brightest channel.
        var light = [Double](repeating: 0, count: 256), top = [Double](repeating: 0, count: 256)
        /// By how bright they look, those that held a tone before any settings: not blown out to white in every channel, nor
        /// black.
        var held = [Double](repeating: 0, count: 256)
        var count = 0.0, blown = 0.0, colorfulness = 0.0
        /// The shares Shadows and Highlights are for: the dark ones, and those near the top in some channel without being
        /// blown, or paper.
        var deep = 0.0, high = 0.0

        /// The share of pixels from `low` to `high`.
        static func share(of bins: [Double], from low: Double = 0, to high: Double = 1) -> Double {
            let total = bins.reduce(0, +)
            guard total > 0 else { return 0 }
            return bins[Int(low * 255)...Int(high * 255)].reduce(0, +) / total
        }
        /// The tone `share` of the way up.
        static func percentile(_ bins: [Double], _ share: Double) -> Double {
            let target = bins.reduce(0, +) * share
            var sum = 0.0
            for (level, amount) in bins.enumerated() where amount > 0 {
                if sum + amount >= target { return min(1, max(0, (Double(level) + (target - sum) / amount - 0.5) / 255)) }
                sum += amount
            }
            return 1
        }
        static func mean(_ bins: [Double]) -> Double {
            let total = bins.reduce(0, +)
            return total > 0 ? bins.enumerated().reduce(0) { $0 + Double($1.offset) * $1.element } / total / 255 : 0
        }

        /// How bright the picture is as a whole, leaving out what was plain white or black: a studio's backdrop, a night sky.
        var key: Double { (Self.mean(held) + Self.percentile(held, 0.5)) / 2 }
        /// How far apart the tones that make up most of it are.
        var spread: Double { Self.percentile(held, 0.85) - Self.percentile(held, 0.15) }
        /// The darkest and brightest tones, but for a few pixels.
        var darkest: Double { Self.percentile(light, 0.005) }
        var brightest: Double { Self.percentile(top, 0.995) }
        /// The share of pixels with a channel at the top but some color left: light lost to too much exposure, rather than
        /// a white that's meant.
        var clipped: Double { max(0, atTop - blown) }
        var atTop: Double { Self.share(of: top, from: 0.99) }
    }

    /// The eight sliders for this picture, as settings with nothing else but `whiteBalance`'s, which it's looked at with.
    func solve(whiteBalance base: CameraRawSettings = CameraRawSettings()) -> CameraRawSettings? {
        var raw = CameraRawSettings()
        raw.temperature = base.temperature
        raw.tint = base.tint
        guard let source = measure(raw) else { return nil }
        /// The value furthest from where the slider is, toward `limit`, that still passes.
        func furthest(_ slider: WritableKeyPath<CameraRawSettings, Double>, to limit: Double, while passes: (Seen) -> Bool) -> Double {
            var tried = raw, near = raw[keyPath: slider], far = limit
            tried[keyPath: slider] = limit
            if let seen = measure(tried), passes(seen) { return limit }
            for _ in 0..<6 {
                tried[keyPath: slider] = (near + far) / 2
                if let seen = measure(tried), passes(seen) { near = (near + far) / 2 } else { far = (near + far) / 2 }
            }
            return near
        }
        func fraction(_ value: Double, from low: Double, to high: Double) -> Double { min(1, max(0, (value - low) / (high - low))) }
        func stops(from tone: Double, to other: Double) -> Double { 2.2 * log2(other / max(0.02, tone)) }

        // Exposure. A picture whose tones are in the middle stays as it is. A dark one goes up until they are, or until its
        // lights near white: a night, with its lamps, stays a night. One with nothing near white, snow metered as gray, goes
        // up too. A bright one comes down as far as it has lost light in some channel; snow, or a white room, has not.
        let overexposed = fraction(source.clipped, from: 0.01, to: 0.1)
        if source.key < 0.45 {
            let room = 0.25 + max(0, stops(from: source.brightest, to: 0.95))
            raw.exposure = furthest(\.exposure, to: min(4, room)) { $0.key <= 0.45 && Seen.percentile($0.top, 0.985) <= 0.95 }
        } else if source.key > 0.5, overexposed > 0 {
            let goal = source.key + (max(0.5, 0.33 + 0.3 * source.key) - source.key) * overexposed
            raw.exposure = furthest(\.exposure, to: -2) { $0.key >= goal }
        } else if source.brightest < 0.8 {
            raw.exposure = furthest(\.exposure, to: 1.5) { $0.key <= 0.6 && $0.brightest <= 0.8 }
        }
        raw.exposure = (raw.exposure * 20).rounded() / 20

        // Highlights and Shadows bring back what sits at the ends, Contrast moves what lies between.
        guard var seen = measure(raw) else { return nil }
        let contrasty = fraction(seen.spread, from: 0.45, to: 0.75)
        let lights = Seen.share(of: seen.light, from: 0.75)
        raw.highlights = -min(45, 400 * seen.high + 30 * contrasty * fraction(lights, from: 0, to: 0.12)).rounded()
        raw.shadows = (45 * fraction(seen.deep, from: 0.05, to: 0.45) * max(0.3, fraction(seen.spread, from: 0, to: 0.35))).rounded()
        // How little of the range the picture takes up. A white room or a night takes little and isn't flat for it.
        let flat = (1 - fraction(seen.brightest - seen.darkest, from: 0.3, to: 0.6)) * (1 - fraction(abs(seen.key - 0.5), from: 0.12, to: 0.25))
        raw.contrast = (30 * flat - 12 * fraction(seen.spread, from: 0.6, to: 0.8)).rounded()

        // Whites and Blacks stretch what doesn't reach the ends, and draw back what this has pushed past them.
        seen = measure(raw) ?? seen
        let most = source.atTop + 0.003
        if seen.atTop > most {
            raw.whites = furthest(\.whites, to: -40) { $0.atTop > most }.rounded(.down)
        } else {
            raw.whites = furthest(\.whites, to: 15 + 65 * flat) { $0.brightest <= 0.93 && $0.atTop <= most }.rounded()
        }
        raw.blacks = furthest(\.blacks, to: -12 - 68 * flat) { $0.darkest >= 0.06 }.rounded()
        // Stretching a flat picture can brighten it as a whole.
        let goal = max(0.58, source.key)
        if flat > 0, let stretched = measure(raw), stretched.key > goal + 0.03 {
            raw.exposure = (furthest(\.exposure, to: raw.exposure - 2) { $0.key >= goal } * 20).rounded() / 20
        }

        // Color: Vibrance brings up quiet color, skin last, and holds back what exposure has made garish. A black-and-white
        // picture has none to bring up.
        seen = measure(raw) ?? seen
        let color = seen.colorfulness / max(0.05, Seen.mean(seen.top))
        raw.vibrance = color < 0.36 ? min(20, (0.36 - color) * 70 * fraction(color, from: 0.02, to: 0.08)).rounded()
            : -min(8 + 12 * overexposed, max(0, color - 0.45) * 70).rounded()
        raw.saturation = (raw.vibrance * (raw.vibrance > 0 ? 0.2 : 0.5)).rounded()
        // No slider at minus nothing.
        for slider in Self.sliders where raw[keyPath: slider] == 0 { raw[keyPath: slider] = 0 }
        return raw
    }

    static let sliders: [WritableKeyPath<CameraRawSettings, Double>] = [\.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks,
                                                                        \.vibrance, \.saturation]

    func measure(_ settings: CameraRawSettings) -> Seen? {
        guard let made = try? settings.apply(copy, scale: scale, brightness: brightness), let context = try? BrushRaster.copy(made),
              let data = context.data, made.width * made.height == weights.count else { return nil }
        var seen = Seen()
        let pixels = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow
        for y in 0..<made.height {
            for x in 0..<made.width {
                let counts = weights[y * made.width + x]
                guard counts.whole > 0 else { continue }
                let at = y * row + x * 4, tone = Tone(pixels + at), weight = counts.whole
                let light = Int((tone.light * 255).rounded())
                seen.count += weight
                seen.light[light] += weight
                seen.top[Int((tone.top * 255).rounded())] += weight
                seen.held[Int((tone.look * 255).rounded())] += counts.held
                if tone.look <= Self.dark { seen.deep += counts.held }
                if tone.top >= 0.97, !tone.isBlown, !counts.isPaper { seen.high += weight }
                if tone.isBlown { seen.blown += weight }
                seen.colorfulness += weight * (tone.top - tone.bottom)
            }
        }
        guard seen.count > 0 else { return nil }
        seen.blown /= seen.count
        seen.high /= seen.count
        seen.deep /= holding
        seen.colorfulness /= seen.count
        return seen
    }

    /// One premultiplied pixel's.
    private struct Tone {
        let light: Double, top: Double, bottom: Double
        init(_ pixel: UnsafePointer<UInt8>) {
            let alpha = max(1, Double(pixel[3]))
            let red = min(1, Double(pixel[0]) / alpha), green = min(1, Double(pixel[1]) / alpha), blue = min(1, Double(pixel[2]) / alpha)
            light = min(1, 0.2126 * red + 0.7152 * green + 0.0722 * blue)
            top = max(red, green, blue)
            bottom = min(red, green, blue)
        }
        var isBlown: Bool { bottom >= 0.985 }
        var isBlack: Bool { top <= 0.012 }
        var isPaper: Bool { bottom >= 0.95 }
        var isPitch: Bool { top <= 0.05 }
        /// How bright it looks: a strong color, a blue above all, is brighter to the eye than its luminance alone.
        var look: Double { light + (top - light) / 2 * (top > 0 ? min(1, max(0, ((top - bottom) / top - 0.5) / 0.4)) : 0) }
    }
}

extension EditorSession {
    /// Camera Raw's Auto: works the light and color sliders out from the picture the panel is open on, off the main thread,
    /// and sets them as one step its undo takes back. The white balance is taken as it is, and everything else left alone.
    func applyCameraRawAuto() async {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing else { return }
        let image = edit.previewSource, scale = edit.previewScale, selection = edit.selection, mapping = edit.previewMapping
        let settings = edit.settings.cameraRaw
        let found = await Task.detached(priority: .userInitiated) {
            CameraRawAuto(image, scale: scale, selection: selection, mapping: mapping)?.solve(whiteBalance: settings)
        }.value
        guard filterEdit === edit, !edit.committing else { return }
        guard let found else {
            brushError = String(localized: "There’s nothing in the picture here for Auto to go by.")
            return
        }
        var changed = edit.settings
        for slider in CameraRawAuto.sliders { changed.cameraRaw[keyPath: slider] = found[keyPath: slider] }
        // With an eye closed, what Auto did there wouldn't show.
        for group in [CameraRawGroup.light, .color] { edit.setShows(group, true) }
        updateFilter(changed, preview: edit.preview)
    }
}
