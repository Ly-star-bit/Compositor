import Foundation
import Testing
@testable import Compositor

/// The skin smoothing engine by itself (`SkinEvening.c`), on drawn skin with a grain on it: what is uneven goes, and what makes a
/// face stays.
struct SkinEveningTests {
    typealias Color = SIMD3<Double>
    static let skin = Color(214, 160, 134), size = 480, face: Float = 480

    /// Straight RGBA, drawn in full precision and rounded once.
    struct Picture {
        let width: Int, height: Int
        var colors: [Color], alpha: [Double]

        init(width: Int = size, height: Int = size, color: Color = skin) {
            (self.width, self.height) = (width, height)
            colors = Array(repeating: color, count: width * height)
            alpha = Array(repeating: 1, count: width * height)
        }

        /// Every color passed through `change`, with its place.
        func drawn(_ change: (Int, Int, Color) -> Color) -> Picture {
            var other = self
            for y in 0..<height { for x in 0..<width { other.colors[y * width + x] = change(x, y, colors[y * width + x]) } }
            return other
        }

        /// A round mark with a soft edge that lets through this share of each channel.
        func spot(_ cx: Int, _ cy: Int, radius: Double = 6, _ share: Color) -> Picture {
            drawn { x, y, color in
                let amount = min(1, max(0, 1.5 - hypot(Double(x - cx), Double(y - cy)) / radius))
                return color * (Color(repeating: 1 - amount) + share * amount)
            }
        }

        func grain(_ size: Int = 4) -> Picture {
            var seed: UInt32 = 7
            return drawn { _, _, color in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return color + Double(Int(seed >> 24) % (2 * size + 1) - size)
            }
        }

        /// Premultiplied, as the app's bitmaps are; `white` is a channel's largest value.
        func pixels<T: FixedWidthInteger & UnsignedInteger>(_ white: Double) -> [T] {
            var bytes = [T](repeating: 0, count: width * height * 4)
            for i in 0..<colors.count {
                let a = (alpha[i] * white).rounded()
                for k in 0..<3 { bytes[i * 4 + k] = T((min(255, max(0, colors[i][k])) / 255 * a).rounded()) }
                bytes[i * 4 + 3] = T(a)
            }
            return bytes
        }
        var bytes: [UInt8] { pixels(255) }
        var words: [UInt16] { pixels(65535) }

        /// A channel's mean about a place: the green, if none is named, which every kind of mark darkens.
        static func mean(_ bytes: [UInt8], _ cx: Int, _ cy: Int, from inner: Double = 0, to outer: Double, channel: Int = 1, width: Int = size) -> Double {
            var sum = 0.0, count = 0.0
            for y in (cy - Int(outer))...(cy + Int(outer)) {
                for x in (cx - Int(outer))...(cx + Int(outer)) where (inner...outer).contains(hypot(Double(x - cx), Double(y - cy))) {
                    sum += Double(bytes[(y * width + x) * 4 + channel]); count += 1
                }
            }
            return sum / count
        }
        /// How much darker a mark is than its surroundings.
        static func contrast(_ bytes: [UInt8], _ x: Int, _ y: Int) -> Double { mean(bytes, x, y, from: 14, to: 20) - mean(bytes, x, y, to: 3) }
    }

    static func evened(_ pixels: [UInt8], width: Int = size, height: Int = size, face: Float = face, _ settings: [SkinEvening]) -> [[UInt8]] {
        var results = settings.map { _ in [UInt8](repeating: 0, count: pixels.count) }
        let targets = results.indices.map { _ in UnsafeMutablePointer<UInt8>.allocate(capacity: pixels.count) }
        defer { targets.forEach { $0.deallocate() } }
        #expect(skin_even8(pixels, width * 4, Int32(width), Int32(height), face, settings, Int32(settings.count), targets.map { Optional($0) }, nil))
        for i in results.indices { results[i] = Array(UnsafeBufferPointer(start: targets[i], count: pixels.count)) }
        return results
    }
    static func evened(_ pixels: [UInt8], width: Int = size, height: Int = size, face: Float = face,
                       amount: Float = 1, texture: Float = 1, edges: Float = 1) -> [UInt8] {
        evened(pixels, width: width, height: height, face: face, [SkinEvening(amount: amount, texture: texture, edges: edges)])[0]
    }

    @Test func redAndDarkSpotsGoAndABrownOneStays() {
        // Blood leaves the red, a dark mark takes all three alike, brown takes some red and the most blue.
        let drawn = Picture().spot(120, 120, Color(0.98, 0.84, 0.84)).spot(360, 120, Color(0.91, 0.91, 0.91)).spot(240, 360, Color(0.93, 0.82, 0.73))
        let before = drawn.grain().bytes, after = Self.evened(before)
        #expect(Picture.contrast(after, 120, 120) < 0.5 * Picture.contrast(before, 120, 120))
        #expect(Picture.contrast(after, 360, 120) < 0.5 * Picture.contrast(before, 360, 120))
        #expect(Picture.contrast(after, 240, 360) > 0.85 * Picture.contrast(before, 240, 360))
    }

    @Test func spotsGoInDeepShadeAsWell() {
        let drawn = Picture(color: Self.skin * 0.3).spot(120, 120, Color(0.97, 0.8, 0.8)).spot(360, 120, Color(0.9, 0.9, 0.9))
        let before = drawn.grain(1).bytes, after = Self.evened(before)
        #expect(Picture.contrast(after, 120, 120) < 0.55 * Picture.contrast(before, 120, 120))
        #expect(Picture.contrast(after, 360, 120) < 0.55 * Picture.contrast(before, 360, 120))
    }

    @Test func anEdgeStaysAsSteepAsItWas() {
        // A lip's edge, three pixels wide.
        let before = Picture().drawn { x, _, color in color + (Color(168, 88, 84) - color) * min(1, max(0, Double(x - 239) / 3)) }.grain().bytes
        let after = Self.evened(before)
        func step(_ bytes: [UInt8], _ far: Int) -> Double {
            (100..<380).reduce(0.0) { $0 + Double(bytes[($1 * Self.size + 240 - far) * 4 + 1]) - Double(bytes[($1 * Self.size + 241 + far) * 4 + 1]) } / 280
        }
        #expect(step(after, 1) > 0.95 * step(before, 1))
        // No bright or dark seam along it.
        for far in [4, 8, 16, 32] { #expect(abs(step(after, far) - step(before, far)) < 3) }
    }

    @Test func strandsKeepTheirDetail() {
        // Slanted dark hairs over the upper half, thinner and thicker ones.
        let before = Picture().drawn { x, y, color in
            guard y < 240 else { return color }
            let across = Double(x) + Double(y) * 0.5, wave = sin(across * 1.1) + 0.7 * sin(across * 0.47)
            return color * (0.62 + 0.16 * wave)
        }.grain().bytes
        let after = Self.evened(before, texture: 0)
        func detail(_ bytes: [UInt8]) -> Double {
            var sum = 0.0
            for y in 80..<160 { for x in 80..<400 { sum += abs(Double(bytes[(y * Self.size + x) * 4 + 1]) - Double(bytes[(y * Self.size + x + 3) * 4 + 1])) } }
            return sum
        }
        #expect(detail(after) > 0.95 * detail(before))
    }

    @Test func aHighlightKeepsItsColorAndAWhiteWallStaysWhite() {
        let before = Picture().drawn { x, y, color in
            if x > 400 { return Color(243, 243, 243) }
            let far = hypot(Double(x - 200), Double(y - 240)) / 14
            return color + (Color(250, 247, 244) - color) * exp(-far * far)
        }.grain(2).bytes
        let after = Self.evened(before)
        func color(_ bytes: [UInt8], _ x: Int, _ y: Int) -> Color { Color(Picture.mean(bytes, x, y, to: 4, channel: 0), Picture.mean(bytes, x, y, to: 4), Picture.mean(bytes, x, y, to: 4, channel: 2)) }
        let shine = color(before, 200, 240), left = color(after, 200, 240)
        #expect(shine.x - left.x < 8 && shine.x - left.x > -1)
        // As far from red and from yellow as it was.
        #expect(abs((left.x - left.y) - (shine.x - shine.y)) < 3)
        #expect(abs((left.x - left.z) - (shine.x - shine.z)) < 4)
        let wall = color(after, 445, 240)
        #expect(abs(wall.x - 243) < 1.5 && abs(wall.y - 243) < 1.5 && abs(wall.z - 243) < 1.5)
    }

    /// How far each channel is from what it was in the columns `xs`, over the middle rows.
    static func shift(_ after: [UInt8], _ before: [UInt8], _ xs: some Sequence<Int>) -> [Color] {
        xs.map { x in
            var sum = Color()
            for y in 100..<380 { for k in 0..<3 { sum[k] += Double(after[(y * size + x) * 4 + k]) - Double(before[(y * size + x) * 4 + k]) } }
            return sum / 280
        }
    }

    /// Backdrops as light as the skin, the second one with more yellow alone, then a slightly darker and a slightly lighter one.
    @Test(arguments: [Color(130, 190, 197), Color(214, 172, 60), Color(140, 172, 160), Color(150, 200, 195)])
    func noRimRunsAlongAFaceBeforeABackdropAsLightAsIt(backdrop: Color) {
        let before = Picture().drawn { x, _, color in color + (backdrop - color) * min(1, max(0, Double(x - 239) / 3)) }.grain(2).bytes
        let after = Self.evened(before)
        #expect(Self.shift(after, before, (200..<238)).allSatisfy { abs($0.x) < 1 && abs($0.y) < 1 && abs($0.z) < 1 })
        #expect(Self.shift(after, before, (245..<280)).allSatisfy { abs($0.x) < 1 && abs($0.y) < 1 && abs($0.z) < 1 })
    }

    @Test func nearBlackNoColorComesIn() {
        // Skin going down into a shadow in which only the blue has anything left.
        let before = Picture().drawn { x, _, _ in
            let dark = min(1, max(0, Double(x - 225) / 30))
            return Color(30, 20, 16) * (1 - dark) + Color(0, 0, 10) * dark
        }.grain(2).bytes
        for change in Self.shift(Self.evened(before), before, 242..<470) {
            #expect(max(change.x, change.y, change.z) - min(change.x, change.y, change.z) < 2.5)
        }
    }

    /// Many small spots, none in line with the next: brown ones, and ones in the colors of a faded, filmlike picture.
    @Test(arguments: [Color(0.93, 0.82, 0.73), Color(0.95, 0.88, 0.86)], [4, 14])
    func frecklesStayOverAnyGrain(freckle: Color, grain: Int) {
        var drawn = Picture(), places: [(x: Int, y: Int)] = []
        for row in 0..<9 { for column in 0..<9 {
            places.append((40 + column * 50 + (row * 37 + column * 13) % 17 - 8, 40 + row * 50 + (column * 29 + row * 11) % 17 - 8))
        } }
        for place in places { drawn = drawn.spot(place.x, place.y, radius: 4, freckle) }
        let before = drawn.grain(grain).bytes, after = Self.evened(before)
        func contrast(_ bytes: [UInt8]) -> Double {
            var sum = 0.0
            for (x, y) in places { sum += Picture.mean(bytes, x, y, from: 9, to: 13) - Picture.mean(bytes, x, y, to: 2) }
            return sum
        }
        #expect(contrast(after) > 0.8 * contrast(before))
    }

    @Test func inBlackAndWhiteDarkSpotsFadeByHalf() {
        // A freckle and a blemish look alike there, so neither is wiped out nor left as it was.
        let places: [(x: Int, y: Int, share: Double)] = [(120, 120, 0.9), (360, 120, 0.85), (240, 360, 0.8)]
        var drawn = Picture(color: Color(170, 170, 170))
        for place in places { drawn = drawn.spot(place.x, place.y, Color(repeating: place.share)) }
        let before = drawn.grain().bytes, after = Self.evened(before)
        for place in places {
            let left = Picture.contrast(after, place.x, place.y) / Picture.contrast(before, place.x, place.y)
            #expect(left > 0.4 && left < 0.7)
        }
        // And it stays black and white, but for the last level, which a channel by itself may round the other way.
        var tint = 0
        for i in stride(from: 0, to: after.count, by: 4) {
            tint = max(tint, abs(Int(after[i]) - Int(after[i + 1])), abs(Int(after[i + 2]) - Int(after[i + 1])))
        }
        #expect(tint <= 1)
    }

    @Test func amountScalesTheChangeAndNoneChangesNothing() {
        let before = Picture().spot(120, 120, Color(0.98, 0.84, 0.84)).spot(300, 300, radius: 20, Color(0.95, 0.9, 0.9)).grain().bytes
        let all = Self.evened(before, [0, 0.5, 1].map { SkinEvening(amount: $0, texture: 0.5, edges: 1) })
        #expect(all[0] == before)
        #expect(all[2] != before)
        var farthest = 0.0
        for i in before.indices { farthest = max(farthest, abs(Double(all[1][i]) - (Double(before[i]) + Double(all[2][i])) / 2)) }
        #expect(farthest <= 1)
        // Side by side with others or by itself, a setting gives the same.
        #expect(Self.evened(before, amount: 0.5, texture: 0.5) == all[1])
    }

    @Test func textureIsKeptUnlessAskedFor() {
        let before = Picture().grain().bytes
        func roughness(_ bytes: [UInt8]) -> Double {
            var sum = 0.0
            for y in 100..<380 { for x in 100..<380 { sum += abs(Double(bytes[(y * Self.size + x) * 4 + 1]) - Double(bytes[(y * Self.size + x + 1) * 4 + 1])) } }
            return sum
        }
        let whole = roughness(before)
        #expect(roughness(Self.evened(before)) > 0.93 * whole)
        #expect(roughness(Self.evened(before, texture: 0)) < 0.3 * whole)
    }

    @Test func fainterEdgesStayWithEdgesDown() {
        // A soft step of 28 levels, which is half shade and half unevenness as tuned.
        let before = Picture().drawn { x, _, color in color - 28 * min(1, max(0, Double(x - 232) / 16)) }.grain(2).bytes
        func step(_ bytes: [UInt8]) -> Double {
            (100..<380).reduce(0.0) { $0 + Double(bytes[($1 * Self.size + 230) * 4 + 1]) - Double(bytes[($1 * Self.size + 250) * 4 + 1]) } / 280
        }
        let results = Self.evened(before, [1 / 3, 1, 3].map { SkinEvening(amount: 1, texture: 1, edges: $0) }).map(step)
        #expect(results[0] > 0.85 * step(before))
        #expect(results[0] > results[1] + 3 && results[1] > results[2] + 1)
    }

    @Test func alphaStaysAndColorNeverGoesOverIt() {
        var drawn = Picture().spot(200, 240, Color(0.9, 0.9, 0.9)).grain()
        for y in 0..<Self.size { for x in 0..<Self.size { drawn.alpha[y * Self.size + x] = min(1, max(0, Double(300 - x) / 40)) } }
        let before = drawn.bytes, after = Self.evened(before)
        var wrong = 0
        for i in stride(from: 0, to: before.count, by: 4) {
            if after[i + 3] != before[i + 3] || (0..<3).contains(where: { after[i + $0] > after[i + 3] }) { wrong += 1 }
        }
        #expect(wrong == 0)
        #expect(Picture.contrast(after, 200, 240) < 0.6 * Picture.contrast(before, 200, 240))
        // No dark or light seam comes in from the clear side: the skin has its color up to the rim.
        for x in [255, 262, 280] {
            let i = { (y: Int) in (y * Self.size + x) * 4 }
            let green = (100..<180).reduce(0.0) { $0 + Double(after[i($1) + 1]) * 255 / Double(after[i($1) + 3]) } / 80
            #expect(abs(green - Self.skin.y) < 2)
        }
    }

    @Test(arguments: [(1, 1), (3, 400), (400, 3), (65, 33)], [Float(0), 1, 40, 5000])
    func anySizeWorks(size: (Int, Int), face: Float) {
        let before = Picture(width: size.0, height: size.1).bytes
        #expect(Self.evened(before, width: size.0, height: size.1, face: face) == before)
        let rough = Picture(width: size.0, height: size.1).grain(20).bytes
        let after = Self.evened(rough, width: size.0, height: size.1, face: face)
        #expect(zip(rough, after).allSatisfy { abs(Int($0) - Int($1)) < 60 })
    }

    @Test func sixteenBitsAgreeWithEight() {
        let bytes = Picture().spot(120, 120, Color(0.98, 0.84, 0.84)).spot(240, 360, Color(0.93, 0.82, 0.73)).grain().bytes
        let words = bytes.map { UInt16($0) * 257 }, eight = Self.evened(bytes, texture: 0.6)
        var sixteen = [UInt16](repeating: 0, count: words.count), settings = SkinEvening(amount: 1, texture: 0.6, edges: 1)
        let done = sixteen.withUnsafeMutableBufferPointer { buffer in
            skin_even16(words, Self.size * 8, Int32(Self.size), Int32(Self.size), Self.face, &settings, 1, [buffer.baseAddress], nil)
        }
        #expect(done)
        #expect(zip(eight, sixteen).allSatisfy { abs(Double($0) - Double($1) / 257) <= 1 })
        // And the finer steps are used.
        #expect(sixteen.contains { $0 % 257 != 0 })
    }
}
