import CoreGraphics
import Foundation

/// White Balance › Auto: the color of the light a picture was most likely taken in, worked out from a small copy of it.
/// Every light there may have been is tried. One speaks for itself when much of the picture would be gray or white in it,
/// and faces would have a skin's color; and most pictures are fine as they are, so it takes that much for another light
/// to be believed. The answer lies between the lights by how likely each is, so a picture with little to go by hardly changes.
///
/// A color is taken without its brightness, as a `Tone`: the natural logarithms of red over green and of blue over green, in
/// linear light. Gray is zero there, and a light moves every color in the picture by its own.
nonisolated struct CameraRawLight {
    typealias Tone = SIMD2<Double>
    /// The tone of a face's skin, and how much that has to say, 0…1.
    typealias Skin = (tone: Tone, say: Double)

    /// The copy's longer side, in pixels: enough to find a face on.
    static let side = 512
    /// The tones are counted in squares this wide, `reach` of them each way from gray.
    private static let step = 0.04, reach = 59
    /// The lights tried, in squares: from a blue shade to a candle, and either side of them.
    private static let reds = -18...26, blues = -40...19
    /// Darker than this in linear light, a color is mostly noise.
    private static let dark = 0.012
    /// Rec. 709's luminance.
    private static let luminance = SIMD3(0.2126, 0.7152, 0.0722)
    /// From daylight toward lamplight, and across that toward magenta: lights differ mostly along the first.
    private static let warm = Tone(0.522, -0.853), magenta = Tone(0.853, 0.522)
    /// Along what people's skins differ by, from pale to deep, and across it from yellow to pink.
    private static let deep = Tone(0.876, -0.482), pink = Tone(0.482, 0.876)

    /// How much each square of tones counts, with its place in squares from gray.
    private var counted: [(red: Int, blue: Int, weight: Double)] = []
    /// How much of the picture has a color to go by, 0…1.
    private var share = 0.0
    /// Each face's skin.
    var skins: [Skin] = []

    /// The light's color, as the tone a gray thing has in it: white when nothing tells of another. Nil for a picture that's all clear.
    static func color(of image: CGImage) -> Tone? {
        guard let light = Self(image) else { return nil }
        // Nothing but white and black; or a black-and-white photo, or one that's as good as gray.
        let colorful = light.counted.reduce(0) { $0 + (abs($1.red) > 1 || abs($1.blue) > 1 ? $1.weight : 0) }
        return colorful < 0.05 ? Tone() : light.likeliest()
    }

    init?(_ image: CGImage) {
        guard let copy = try? CameraRawAuto.small(image, side: Self.side), let context = try? BrushRaster.copy(copy), let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow, width = copy.width, height = copy.height
        let linear = (0...255).map { CameraRawSettings.decode(Double($0) / 255) }
        /// A pixel's color in linear light, when it has one to go by: not blown in any channel, nor all but black.
        func color(_ x: Int, _ y: Int) -> SIMD3<Double>? {
            let pixel = pixels + y * row + x * 4, alpha = Int(pixel[3])
            guard alpha > 127 else { return nil }
            func level(_ value: UInt8) -> Int { alpha == 255 ? Int(value) : min(255, (Int(value) * 255 + alpha / 2) / alpha) }
            let red = level(pixel[0]), green = level(pixel[1]), blue = level(pixel[2])
            guard max(red, green, blue) < 250 else { return nil }
            let color = SIMD3(linear[red], linear[green], linear[blue])
            return color.min() > Self.dark * 0.3 && (color * Self.luminance).sum() > Self.dark ? color : nil
        }

        // The pixels by tone and by which part of the picture they're in, 6 by 6: how many, and how bright in all. The brighter
        // ones say more, being nearer the light's own color.
        var bins: [Int: (count: Int, bright: Double)] = [:], covered = 0, colored = 0
        let wide = 2 * Self.reach + 1, part = Double(max(width, height)) / 6
        for y in 0..<height {
            for x in 0..<width where pixels[y * row + x * 4 + 3] > 127 {
                covered += 1
                guard let color = color(x, y) else { continue }
                colored += 1
                let tone = Self.tone(color) / Self.step, limit = Double(Self.reach)
                let red = Int(min(limit, max(-limit, tone.x.rounded()))) + Self.reach, blue = Int(min(limit, max(-limit, tone.y.rounded()))) + Self.reach
                let light = (color * Self.luminance).sum(), place = Int(Double(y) / part) * 6 + Int(Double(x) / part)
                let bin = bins[(red * wide + blue) * 36 + place] ?? (0, 0)
                bins[(red * wide + blue) * 36 + place] = (bin.count + 1, bin.bright + light * light.squareRoot())
            }
        }
        guard covered > 0 else { return nil }
        share = Double(colored) / Double(covered)
        skins = Self.faces(in: copy).compactMap { face in Self.skin(of: face, width: width, height: height, color: color) }

        // Each counts by less than its number of pixels: a hundred things that agree say more than one wall as large. Skin says
        // nothing here.
        var weights = [Double](repeating: 0, count: wide * wide)
        for (bin, (count, bright)) in bins {
            weights[bin / 36] += pow(Double(count) / Double(covered), 0.6) * bright / Double(count)
        }
        for index in weights.indices where weights[index] > 0 {
            let red = index / wide - Self.reach, blue = index % wide - Self.reach
            for skin in skins {
                let away = Tone(Double(red), Double(blue)) * Self.step - skin.tone
                weights[index] *= 1 - skin.say * exp(-0.5 * (pow((away * Self.deep).sum() / 0.2, 2) + pow((away * Self.pink).sum() / 0.1, 2)))
            }
            counted.append((red, blue, weights[index]))
        }
        let whole = counted.reduce(0) { $0 + $1.weight }
        counted = whole > 0 ? counted.filter { $0.weight > whole * 0.0002 }.map { ($0.red, $0.blue, $0.weight / whole) } : []
    }

    static func tone(_ color: SIMD3<Double>) -> Tone { Tone(log(color.x / color.y), log(color.z / color.y)) }

    /// The faces in the copy, also one that fills it to its edges. Vision looks at a picture this small in a few milliseconds. In a
    /// tiny one it sees a face where there is only a color.
    private static func faces(in copy: CGImage) -> [FaceLandmarks] {
        guard min(copy.width, copy.height) >= 64 else { return [] }
        let found = (try? FaceLiquify.detect(in: copy)) ?? []
        return found.isEmpty ? (try? FaceDetection.closeUp(in: copy)) ?? [] : found
    }

    /// A face's skin: its cheeks' and nose's middle tone, so one of them in deep shade or turned out of sight doesn't matter.
    private static func skin(of face: FaceLandmarks, width: Int, height: Int, color: (Int, Int) -> SIMD3<Double>?) -> Skin? {
        func middle(_ points: [CGPoint]) -> CGPoint {
            CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count), y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
        }
        guard !face.nose.isEmpty, !face.outerLips.isEmpty, !face.leftEye.isEmpty, !face.rightEye.isEmpty else { return nil }
        let nose = middle(face.nose), lips = middle(face.outerLips), half = face.bounds.width * 0.09
        let places = [nose] + [middle(face.leftEye), middle(face.rightEye)].map { eye in
            CGPoint(x: eye.x * 0.45 + (lips.x + eye.x - nose.x) * 0.55, y: eye.y * 0.45 + lips.y * 0.55)
        }
        var tones: [Tone] = []
        for place in places {
            let left = max(0, Int(place.x - half)), top = max(0, Int(place.y - half))
            for y in stride(from: top, to: min(height, Int(place.y + half) + 1), by: 1) {
                for x in stride(from: left, to: min(width, Int(place.x + half) + 1), by: 1) {
                    if let color = color(x, y) { tones.append(tone(color)) }
                }
            }
        }
        return skin(of: tones)
    }

    /// The middle of a face's tones. A pattern can pass for a face that fills the picture, but hardly any of it is the color of its
    /// middle: so it has all its say from nearly half alike, less and less below that, and none from a fifth.
    static func skin(of tones: [Tone]) -> Skin? {
        guard tones.count >= 9 else { return nil }
        let tone = median(tones), alike = tones.count { let away = $0 - tone; return (away * away).sum() < 0.4 * 0.4 }
        let say = min(1, (Double(alike) / Double(tones.count) - 0.2) / 0.25)
        return say > 0 ? (tone, say * say * (3 - 2 * say)) : nil
    }

    static func median(_ tones: [Tone]) -> Tone {
        func middle(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        }
        return Tone(middle(tones.map(\.x)), middle(tones.map(\.y)))
    }

    /// How far a tone is from any a person's skin has in white light: zero for all of those, and more the further off. Skin
    /// can be a good deal deeper than most is, but hardly paler, yellower or pinker.
    private static func strangeness(_ skin: Tone) -> Double {
        let depth = (skin * deep).sum(), hue = (skin * pink).sum()
        func beyond(_ distance: Double, _ width: Double) -> Double { pow(max(0, distance) / width, 2) / 2 }
        return beyond(0.42 - depth, 0.07) + beyond(depth - 1.25, 0.14) + beyond(-0.1 - hue, 0.065) + beyond(hue - 0.12, 0.065)
    }

    /// What a face's tone, as it would be in white light, says against its having been that light: the more, the further it is from what
    /// most people's skins have.
    private static func doubt(_ skin: Tone) -> Double {
        let unusual = (pow(((skin * deep).sum() - 0.7) / 0.25, 2) + pow(((skin * pink).sum() - 0.02) / 0.11, 2)) / 4
        // In a black-and-white photo, or on a statue, a face is gray.
        return -log(exp(-2 * strangeness(skin) - unusual) + 0.02 * exp(-(skin * skin).sum() / (2 * 0.04 * 0.04)) + 1e-300)
    }

    /// How likely it is that a picture was taken in a light, before looking at it: in four of five the light was white, or has
    /// been seen to. The others' run from shade to lamplight, close to that line: were more allowed beside it, a gray wall in
    /// lamplight would pass for a beige one in a greener light, and come out pink. One in seven of them is green or magenta.
    private static func prior(_ light: Tone) -> Double {
        let along = (light * warm).sum(), across = (light * magenta).sum()
        func bell(_ cool: Double, _ warm: Double, _ width: Double) -> Double {
            exp(-(pow(along / (along > 0 ? warm : cool), 2) + pow(across / width, 2)) / 2) / ((cool + warm) / 2 * width)
        }
        return log(4 * bell(0.03, 0.03, 0.03) + 0.85 * bell(0.2, 0.4, 0.05) + 0.15 * bell(0.16, 0.16, 0.15))
    }

    /// The logarithm of how often a tone this far from the light's turns up in a picture: some things are gray, some have a
    /// skin's color or one like it (sand, wood), and the rest have any.
    private static func frequency(_ tone: Tone) -> Double {
        let squared = (tone * tone).sum(), gray = 1 / (1 + squared / (3 * 0.05 * 0.05))
        return log(0.2 / (2 * .pi * 0.05 * 0.05) * gray * gray * gray.squareRoot() + 0.3 / 0.315 * exp(-strangeness(tone))
            + 0.5 / (2 * .pi * 1.5 * 1.5) * exp(-squared / (2 * 1.5 * 1.5)))
    }

    /// The mean of the lights, each by how likely it is with this picture before it.
    func likeliest() -> Tone {
        // The frequency for each step between a tone and a light.
        let far = Self.reach - Self.blues.lowerBound, wide = 2 * far + 1
        let frequencies = (0..<wide * wide).map { Self.frequency(Tone(Double($0 / wide - far), Double($0 % wide - far)) * Self.step) }
        // Less to go by: a picture mostly black or blown, or all of one color, which may well be its own. And with a face to
        // go by, the rest matters a little less: the wall behind it may be beige.
        let things = 1 / counted.reduce(0) { $0 + $1.weight * $1.weight }
        let said = skins.reduce(0) { $0 + $1.say }, evidence = (5 - min(1, said)) * min(1, share / 0.12) * min(1, (1 + things) / 3)
        let lights = Self.reds.flatMap { red in Self.blues.map { (red: red, blue: $0) } }
        let likely = lights.map { light -> Double in
            let tone = Tone(Double(light.red), Double(light.blue)) * Self.step
            var sum = 0.0
            for square in counted { sum += square.weight * frequencies[(square.red - light.red + far) * wide + square.blue - light.blue + far] }
            return Self.prior(tone) + evidence * sum - skins.reduce(0) { $0 + $1.say * Self.doubt($1.tone - tone) } / max(1, said)
        }
        let most = likely.max() ?? 0
        var mean = Tone(), whole = 0.0
        for (light, likely) in zip(lights, likely) {
            let weight = exp(likely - most)
            mean += Tone(Double(light.red), Double(light.blue)) * Self.step * weight
            whole += weight
        }
        return mean / whole
    }
}

nonisolated extension CameraRawSettings {
    /// The Temperature and Tint that make up for the light a picture was most likely taken in, as `CameraRawLight` finds it: none
    /// for a picture that shows no cast, or hasn't any color. Nil when the image has no coverage.
    static func autoBalance(of image: CGImage) -> (temperature: Double, tint: Double)? {
        guard let light = CameraRawLight.color(of: image) else { return nil }
        // A cast that comes to less than a level or two isn't one.
        guard (light * light).sum() > 0.02 * 0.02 else { return (0, 0) }
        // What a middle gray would look like in that light.
        let red = exp(light.x), blue = exp(light.y), scale = 0.2 / (0.2126 * red + 0.7152 + 0.0722 * blue)
        return neutralize(straightRed: encode(min(1, red * scale)), green: encode(scale), blue: encode(min(1, blue * scale)))
    }

    /// The mean color round `point`, 0…1 in sRGB, averaged in linear light: a pixel alone is as much noise as color. The patch grows
    /// with the picture, 3 pixels wide in a small one, 5 at 6 megapixels, 9 at 24, and is cut off at the picture's edges. Clear pixels,
    /// blown ones and those as good as black are left out. Nil outside the picture, on a clear pixel, or where more than three
    /// quarters of the patch is left out: what remains there is the edge of something else. And clicked just beside the edge of
    /// something of another color, that is left out too.
    static func patch(of image: CGImage, round point: CGPoint) throws -> (red: Double, green: Double, blue: Double)? {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height), x = floor(point.x), y = floor(point.y)
        guard x >= 0, y >= 0, x < whole.width, y < whole.height else { return nil }
        let reach = max(1, (Double(image.width) * Double(image.height)).squareRoot() / 1200).rounded()
        let part = CGRect(x: x - reach, y: y - reach, width: 2 * reach + 1, height: 2 * reach + 1).intersection(whole)
        guard let sample = image.cropping(to: part) else { return nil }
        let width = sample.width, height = sample.height
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(sample, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow
        guard pixels[Int(y - part.minY) * row + Int(x - part.minX) * 4 + 3] > 0 else { return nil }
        var found: [(color: SIMD3<Double>, alpha: Double, tone: CameraRawLight.Tone)] = [], covered = 0.0
        for index in 0..<width * height {
            let pixel = pixels + index / width * row + index % width * 4, alpha = Double(pixel[3])
            guard alpha > 0 else { continue }
            covered += alpha
            let color = SIMD3(Double(pixel[0]), Double(pixel[1]), Double(pixel[2])) / alpha
            guard color.max() < 254 / 255, color.max() > 8 / 255 else { continue }
            let linear = SIMD3(decode(color.x), decode(color.y), decode(color.z))
            found.append((linear, alpha, CameraRawLight.tone(pointwiseMax(linear, SIMD3(repeating: 0.002)))))
        }
        guard !found.isEmpty, found.reduce(0, { $0 + $1.alpha }) >= covered / 4 else { return nil }
        // What's another color, and what's only noise, depends on how far from the middle one most pixels are.
        let middle = CameraRawLight.median(found.map(\.tone))
        let away = found.map { (($0.tone - middle) * ($0.tone - middle)).sum().squareRoot() }, near = max(0.2, 3 * away.sorted()[away.count / 2])
        var sum = SIMD3<Double>(), counted = 0.0
        for (pixel, away) in zip(found, away) where away <= near {
            sum += pixel.color * pixel.alpha
            counted += pixel.alpha
        }
        return (encode(sum.x / counted), encode(sum.y / counted), encode(sum.z / counted))
    }
}
