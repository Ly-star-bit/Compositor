import CoreGraphics
import Foundation

/// Image › Match Color: the light and color of one picture given to another, as a color table a Color Lookup layer holds.
///
/// Both pictures are measured in OkLab: how light they are, the cast their near-grays have in the darks, the middle and
/// the lights, and how colorful they are and which way. The table is then a short, smooth grade from one to the other,
/// each move limited: it has the reference's mood rather than its histogram, which would band skies and crush hair.
nonisolated enum MatchColor {
    /// The panel's sliders that go into the table; Amount is the Color Lookup layer's own.
    struct Tuning: Equatable, Sendable {
        static let brightnessRange: ClosedRange<Double> = -100...100
        static let strengthRange: ClosedRange<Double> = 0...200
        /// Lighter or darker than the match, −100 to 100.
        var brightness = 0.0
        /// How colorful the result is, in percent of the match: 0 is gray.
        var strength = 100.0
        /// How much skin keeps its own color, 0–100. In the table rather than by the layer's Skin Protection, which knows
        /// skin within narrow bounds: against a strong cast it would leave patches on a pale or shiny face.
        var skinProtection = 60.0
    }

    /// What a picture's colors come to.
    struct Measure: Equatable, Sendable {
        /// The lightness that `Measure.shares` of the picture lies under.
        var lightness: [Double]
        static let shares = [0.02, 0.1, 0.5, 0.9, 0.98]
        /// The cast (OkLab a and b) of the near-grays in the darks, the middle and the lights: about zero for a picture
        /// with none, or with nothing gray in it to tell by.
        var casts: [SIMD2<Double>]
        /// How much there was to tell the cast by, 0–1.
        var confidence: Double
        /// How the colors spread about the cast: the variance of a, of b, and the two together.
        var spread: SIMD3<Double>
    }

    /// The centers of the darks, the middle and the lights, in lightness.
    private static let zones = [0.25, 0.55, 0.85]
    /// The longest side a picture is measured at: its colors, not its grain.
    static let measuredSide: CGFloat = 512

    /// `image`'s colors, each pixel counted by its opacity and by `coverage` (gray, white counts, stretched over the
    /// image); nil when nothing counts. With `hasPerson`, skin's colors hardly speak for the light: without anyone in
    /// the picture the same colors are sand and stone, which do.
    static func measure(_ image: CGImage, coverage: [CGImage] = [], hasPerson: Bool = false) throws -> Measure? {
        let factor = min(1, measuredSide / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw ExportError.render }
        context.interpolationQuality = .high
        for mask in coverage { context.clip(to: bounds, mask: mask) }
        context.draw(image, in: bounds)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        var pixels: [SIMD4<Double>] = []
        pixels.reserveCapacity(width * height)
        for i in 0..<(width * height) {
            let alpha = Double(data[i * 4 + 3])
            // A nearly clear pixel's color is mostly rounding.
            guard alpha >= 16 else { continue }
            func channel(_ c: Int) -> Double { linearByte[min(255, Int((Double(data[i * 4 + c]) * 255 / alpha).rounded()))] }
            let lab = ColorLook.oklab(SIMD3(channel(0), channel(1), channel(2)))
            pixels.append(SIMD4(lab.x, lab.y, lab.z, alpha / 255))
        }
        return measure(pixels, hasPerson: hasPerson)
    }

    private static let linearByte = (0...255).map { ColorLook.linear(Double($0) / 255) }

    /// The measure of `pixels`, each an OkLab color and how much it counts.
    private static func measure(_ pixels: [SIMD4<Double>], hasPerson: Bool) -> Measure? {
        let total = pixels.reduce(0) { $0 + $1.w }
        guard total >= 1 else { return nil }
        // Lightness, by a fine histogram.
        let bins = 1024
        var histogram = [Double](repeating: 0, count: bins)
        for p in pixels { histogram[min(bins - 1, max(0, Int(p.x * Double(bins))))] += p.w }
        var lightness: [Double] = [], sum = 0.0, bin = 0
        for share in Measure.shares {
            while bin < bins - 1, sum + histogram[bin] < share * total { sum += histogram[bin]; bin += 1 }
            let within = histogram[bin] > 0 ? min(1, max(0, (share * total - sum) / histogram[bin])) : 0
            lightness.append((Double(bin) + within) / Double(bins))
        }
        // The cast, by the near-grays: a red wall says nothing about the light on it, and skin little. Looked for first
        // about gray and then about what was found there, so in warm light the warmed grays are averaged, not only the
        // ones that happen to be neutral.
        var whole = SIMD2<Double>.zero, casts = [SIMD2<Double>](repeating: .zero, count: zones.count), evidence = 0.0
        for _ in 0..<4 {
            var sums = [SIMD3<Double>](repeating: .zero, count: zones.count), all = SIMD3<Double>.zero
            for p in pixels {
                let about = value(casts, at: p.x), a = p.y - about.x, b = p.z - about.y
                let weight = p.w * exp(-(a * a + b * b) / (0.07 * 0.07) - (p.y * p.y + p.z * p.z) / (0.12 * 0.12))
                    * (hasPerson ? 1 - 0.9 * skinLikeness(p) : 1)
                    // Black has no color to tell by, nor has white blown out.
                    * smoothstep(0.04, 0.14, p.x) * (1 - smoothstep(0.97, 1, p.x))
                let counted = SIMD3(p.y, p.z, 1) * weight
                all += counted
                for (index, share) in shares(of: p.x).enumerated() { sums[index] += counted * share }
            }
            // With few of them, no cast is the likelier answer, and for a zone with few the whole picture's.
            evidence = all.z / total
            whole = SIMD2(all.x, all.y) / (all.z + 0.03 * total)
            casts = sums.map { zone in (SIMD2(zone.x, zone.y) + whole * 0.06 * total) / (zone.z + 0.06 * total) }
        }
        // A faint one is as likely the things' own color, brown hair or gray stone, as the light's.
        casts = casts.map { cast in
            let size = cast.x * cast.x + cast.y * cast.y
            return cast * (size / (size + 0.015 * 0.015))
        }
        var spread = SIMD3<Double>.zero
        for p in pixels {
            let cast = value(casts, at: p.x)
            var a = p.y - cast.x, b = p.z - cast.y
            // No one vivid thing speaks for the whole picture.
            let chroma = (a * a + b * b).squareRoot()
            if chroma > 0.2 { a *= 0.2 / chroma; b *= 0.2 / chroma }
            spread += SIMD3(a * a, b * b, a * b) * p.w
        }
        return Measure(lightness: lightness, casts: casts, confidence: smoothstep(0.02, 0.16, evidence), spread: spread / total)
    }

    /// How much a lightness belongs to the darks, the middle and the lights: one in all, each fading into the next.
    private static func shares(of lightness: Double) -> [Double] {
        let low = smoothstep(zones[0], zones[1], lightness), high = smoothstep(zones[1], zones[2], lightness)
        return [1 - low, low - high, high]
    }

    /// How much a pixel may be skin, 0–1, for telling the cast: a wider window than `ColorLook.skinWeight`'s, taking in
    /// pale and pink skin.
    private static func skinLikeness(_ p: SIMD4<Double>) -> Double {
        let chroma = (p.y * p.y + p.z * p.z).squareRoot(), hue = atan2(p.z, p.y) * 180 / .pi
        return smoothstep(-20, 10, hue) * (1 - smoothstep(80, 100, hue)) * smoothstep(0.004, 0.02, chroma)
            * (1 - smoothstep(0.16, 0.24, chroma)) * smoothstep(0.35, 0.5, p.x)
    }

    private static func value(_ zoned: [SIMD2<Double>], at lightness: Double) -> SIMD2<Double> {
        let share = shares(of: lightness)
        return zoned[0] * share[0] + zoned[1] * share[1] + zoned[2] * share[2]
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    // MARK: The grade

    /// The grade that takes `source`'s look toward `reference`'s.
    struct Grade: Sendable {
        /// The tone curve on lightness: midtones lighter or darker, an S-curve's strength about `pivot`, black raised to
        /// `fade`, white at `white`.
        var gamma = 1.0, contrast = 0.0, pivot = 0.6, fade = 0.0, white = 1.0
        /// The cast it starts from, and what is added to it, in the darks, the middle and the lights.
        var from = [SIMD2<Double>](repeating: .zero, count: 3), shift = [SIMD2<Double>](repeating: .zero, count: 3)
        /// How the colors about the cast are stretched: a symmetric 2 × 2 matrix (aa, bb, ab), so no hue turns far.
        var stretch = SIMD3(1.0, 1.0, 0.0)
        var brightness = 0.0, strength = 1.0, protection = 0.0

        func tone(_ lightness: Double) -> Double {
            var x = pow(min(1, max(0, lightness)), gamma)
            if contrast != 0 { x = curve(x) }
            x = fade + (white - fade) * x
            // Brightness is a bend too, so black and white stay.
            return brightness == 0 ? x : pow(x, pow(2, -brightness))
        }

        /// An S about the pivot: steeper there and flatter at the ends, or the other way for less contrast.
        private func curve(_ x: Double) -> Double {
            let k = pow(2, contrast), toHalf = log(0.5) / log(pivot)
            let y = pow(x, toHalf), p = pow(y, k), q = pow(1 - y, k)
            return p + q > 0 ? pow(p / (p + q), 1 / toHalf) : x
        }

        /// How much a color is spared as skin's, 0–1. It rises slowly from gray, so no two neighboring tones of a face
        /// part: at full protection the longest shift spreads them by less than their own distance.
        private func spared(_ lab: SIMD3<Double>) -> Double {
            guard protection > 0 else { return 0 }
            let chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot(), hue = atan2(lab.z, lab.y) * 180 / .pi
            return protection * MatchColor.smoothstep(-60, 10, hue) * (1 - MatchColor.smoothstep(75, 125, hue))
                * MatchColor.smoothstep(-0.02, 0.07, chroma) * (1 - MatchColor.smoothstep(0.14, 0.26, chroma))
                * MatchColor.smoothstep(0.15, 0.5, lab.x)
        }

        func callAsFunction(_ lab: SIMD3<Double>) -> SIMD3<Double> {
            let cast = MatchColor.value(from, at: lab.x), added = MatchColor.value(shift, at: lab.x)
            let a = lab.y - cast.x, b = lab.z - cast.y
            // Colors already vivid are stretched less, so none is pushed out of what a screen can show.
            let ease = 1 - MatchColor.smoothstep(0.1, 0.26, (a * a + b * b).squareRoot())
            let none = SIMD3(1.0, 1.0, 0.0), kept = 1 - spared(lab)
            let scale = none + (stretch - none) * (stretch.x + stretch.y > 2 ? ease : 1) * kept
            // Black stays black, and white takes no more cast than it can.
            let room = MatchColor.smoothstep(0, 0.2, lab.x) * (1 - 0.6 * MatchColor.smoothstep(0.9, 1, lab.x))
            let light = tone(lab.x)
            // A color made darker is less colorful to the same degree, as in less light; lighter, it keeps what it had.
            let dimmed = min(1, light / max(0.02, lab.x)).squareRoot()
            var out = SIMD2(scale.x * a + scale.z * b, scale.z * a + scale.y * b) * dimmed + cast * dimmed + added * room * kept
            out *= strength
            return SIMD3(light, out.x, out.y)
        }
    }

    static func grade(from source: Measure, to reference: Measure, tuning: Tuning = Tuning()) -> Grade {
        var grade = Grade()
        // Light. The middle goes most of the way: bent, as that leaves black and white, and past what a bend can do without
        // crushing the darks, dimmed whole. Then the contrast, then the ends, a little.
        let s = source.lightness, r = reference.lightness
        let middle = min(0.95, max(0.05, s[2])), wanted = min(0.95, max(0.05, middle + (r[2] - middle) * 0.7))
        grade.gamma = min(1.6, max(0.65, log(wanted) / log(middle)))
        grade.white = min(1, max(0.7, wanted / pow(middle, grade.gamma)))
        let bent = s.map { pow(min(1, max(0, $0)), grade.gamma) * grade.white }
        let own = max(0.08, bent[3] - bent[1]), theirs = max(0.08, r[3] - r[1])
        grade.contrast = min(0.25, max(-0.3, log2(theirs / own) * 0.4))
        grade.pivot = min(0.8, max(0.3, pow(middle, grade.gamma)))
        grade.fade = min(0.05, max(0, r[0] - bent[0]) * 0.5)
        grade.white = max(0.68, grade.white - max(0, bent[4] - r[4]) * 0.4)
        // Color.
        grade.from = source.casts
        grade.shift = zip(source.casts, reference.casts).map { from, to in
            let shift = (to - from) * reference.confidence
            // Eased off past what light does to a gray.
            let size = (shift.x * shift.x + shift.y * shift.y).squareRoot(), most = 0.075
            return size > 1e-9 ? shift * (most * tanh(size / most) / size) : shift
        }
        grade.stretch = stretch(from: source.spread, to: reference.spread)
        grade.brightness = tuning.brightness / 100
        grade.strength = tuning.strength / 100
        grade.protection = tuning.skinProtection / 100
        return grade
    }

    /// The symmetric matrix that takes colors spread as `source` to ones spread as `reference` with the least change
    /// (the optimal transport between two normal distributions), each axis held within what looks natural.
    private static func stretch(from source: SIMD3<Double>, to reference: SIMD3<Double>) -> SIMD3<Double> {
        // Matrices as (aa, bb, ab). A little is added to each, so a gray picture stretches nothing without end.
        let floor = SIMD3(4e-4, 4e-4, 0.0)
        func power(_ m: SIMD3<Double>, _ apply: (Double) -> Double) -> SIMD3<Double> {
            let mean = (m.x + m.y) / 2, half = (m.x - m.y) / 2
            let reach = (half * half + m.z * m.z).squareRoot()
            let high = apply(mean + reach), low = apply(max(0, mean - reach))
            guard reach > 1e-12 else { return SIMD3(high, high, 0) }
            let c = half / reach, d = m.z / reach, middle = (high + low) / 2, apart = (high - low) / 2
            return SIMD3(middle + apart * c, middle - apart * c, apart * d)
        }
        /// `outer` × `inner` × `outer`.
        func around(_ inner: SIMD3<Double>, _ outer: SIMD3<Double>) -> SIMD3<Double> {
            let a = outer.x * inner.x + outer.z * inner.z, b = outer.x * inner.z + outer.z * inner.y
            let c = outer.z * inner.x + outer.y * inner.z, d = outer.z * inner.z + outer.y * inner.y
            return SIMD3(a * outer.x + b * outer.z, c * outer.z + d * outer.y, a * outer.z + b * outer.y)
        }
        let s = source + floor, r = reference + floor
        let root = power(s) { $0.squareRoot() }, inverse = power(s) { 1 / max(1e-9, $0).squareRoot() }
        let full = around(power(around(r, root)) { $0.squareRoot() }, inverse)
        return power(full) { min(1.35, max(0.75, pow($0, 0.6))) }
    }

    /// The color table that gives a picture measured as `source` the look of one measured as `reference`.
    static func table(from source: Measure, to reference: Measure, tuning: Tuning = Tuning()) -> ColorLookTable? {
        let grade = grade(from: source, to: reference, tuning: tuning), n = ColorLook.dimension
        var values = [Float](repeating: 0, count: n * n * n * 3)
        values.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let all = buffer.baseAddress!
            // Each blue plane on a core of its own, into its own part of `values`.
            DispatchQueue.concurrentPerform(iterations: n) { b in
                for g in 0..<n {
                    for r in 0..<n {
                        let input = SIMD3(Double(r), Double(g), Double(b)) / Double(n - 1)
                        let lab = ColorLook.oklab(SIMD3(ColorLook.linear(input.x), ColorLook.linear(input.y), ColorLook.linear(input.z)))
                        let out = ColorLook.inGamut(grade(lab)), o = ((b * n + g) * n + r) * 3
                        for c in 0..<3 { all[o + c] = Float(ColorLook.encoded(out[c])) }
                    }
                }
            }
        }
        return ColorLookTable(values: values)
    }
}
