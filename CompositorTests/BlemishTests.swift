import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What the one-click retouch does to the spots it finds, on the drawn face of `AutoPortraitTests` with a grain on it: they go
/// whole, and what isn't a blemish stays.
@MainActor struct BlemishTests {
    nonisolated static let width = 600, height = 720

    /// The drawn face with a grain of ±5 levels and round marks with a soft edge: where, how wide, and what color. `light` is what
    /// each place is multiplied by, for darker skin and for light that falls away.
    nonisolated static func image(_ marks: [(x: Int, y: Int, radius: Double, color: SIMD3<Double>)] = [],
                                  light: (Int, Int) -> SIMD3<Double> = { _, _ in SIMD3(repeating: 1) }) throws -> CGImage {
        var pixels = try AutoPortraitTests.image(), seed: UInt32 = 7
        // The ones drawn there have a hard edge and are painted over.
        for (cx, cy, r) in [(240, 400, 12), (360, 420, 12), (269, 439, 10)] {
            for y in (cy - r)...(cy + r) { for x in (cx - r)...(cx + r) { for (k, v) in [224, 172, 150].enumerated() { pixels[(y * width + x) * 4 + k] = UInt8(v) } } }
        }
        for mark in marks {
            let reach = Int(mark.radius * 2)
            for y in (mark.y - reach)...(mark.y + reach) {
                for x in (mark.x - reach)...(mark.x + reach) {
                    let far = hypot(Double(x - mark.x), Double(y - mark.y)) / mark.radius, i = (y * width + x) * 4, amount = min(1, max(0, 1.6 - far))
                    for k in 0..<3 { pixels[i + k] = UInt8(Double(pixels[i + k]) * (1 - amount) + mark.color[k] * amount) }
                }
            }
        }
        for i in 0..<(width * height) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let grain = Int(seed >> 24) % 11 - 5
            let shade = light(i % width, i / width)
            for k in 0..<3 { pixels[i * 4 + k] = UInt8(min(255, max(0, Int(Double(pixels[i * 4 + k]) * shade[k]) + grain))) }
        }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    static func options(strength: Double = 60, style: AutoPortraitStyle = .natural) -> AutoPortraitOptions {
        var options = AutoPortraitOptions()
        for (_, path) in AutoRecipe.partKeys { options[keyPath: path] = false }
        options.smoothing = true; options.blemishes = true; options.strength = strength; options.style = style
        return options
    }

    /// The green of `image` as the smoothing and the blemishes' layer over it show it, and the blemishes' mask.
    private func shown(_ image: CGImage, _ options: AutoPortraitOptions, deep: Bool = false) throws -> (green: (Int, Int) -> Double, mask: MaskPlane?) {
        let made = try #require(try AutoPortraitBuild.make(image: image, deep: deep ? DeepLayer.image(image) : nil, options: options, known: [AutoPortraitTests.face()]))
        if deep { #expect(made.spot?.bitsPerComponent == 16) }
        func pixels(_ image: CGImage?) throws -> [UInt8]? { try image.map { try FaceMasks.workingPixels($0, width: Self.width, height: Self.height) } }
        let photo = try #require(try pixels(image)), smooth = try #require(try pixels(made.smooth)), spot = try pixels(made.spot)
        let under = AutoPortraitPart.smoothing.opacity(options), over = AutoPortraitPart.blemishes.opacity(options)
        return ({ x, y in
            let i = y * Self.width + x, k = i * 4 + 1
            var value = Double(photo[k])
            value += (Double(smooth[k]) - value) * under * Double(made.masks.skin.data[i]) / 255
            if let spot, let mask = made.masks.blemishes { value += (Double(spot[k]) - value) * over * Double(mask.data[i]) / 255 }
            return value
        }, made.masks.blemishes)
    }

    /// The mean and the spread of a ring's pixels.
    private func ring(_ green: (Int, Int) -> Double, _ cx: Int, _ cy: Int, _ from: Double, _ to: Double) -> (mean: Double, spread: Double) {
        var values: [Double] = []
        for y in (cy - Int(to))...(cy + Int(to)) {
            for x in (cx - Int(to))...(cx + Int(to)) where (from..<to).contains(hypot(Double(x - cx), Double(y - cy))) { values.append(green(x, y)) }
        }
        let mean = values.reduce(0, +) / Double(values.count)
        return (mean, (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot())
    }

    nonisolated static let red: [(x: Int, y: Int, radius: Double, color: SIMD3<Double>)] =
        [(190, 395, 8, SIMD3(200, 110, 100)), (405, 430, 5, SIMD3(215, 120, 110)), (185, 460, 11, SIMD3(205, 118, 108))]

    @Test(arguments: [(20.0, AutoPortraitStyle.natural, false), (60, .natural, false), (100, .glam, false), (60, .natural, true)])
    func aBlemishGoesWholeAndLeavesNoRing(strength: Double, style: AutoPortraitStyle, deep: Bool) throws {
        let (green, _) = try shown(Self.image(Self.red), Self.options(strength: strength, style: style), deep: deep)
        for spot in Self.red {
            let about = ring(green, spot.x, spot.y, spot.radius * 2.4, spot.radius * 2.4 + 8), r = spot.radius
            for (from, to) in [(0, 0.5 * r), (0.5 * r, r), (r, 1.4 * r), (1.4 * r, 1.8 * r), (1.8 * r, 2.3 * r)] {
                #expect(abs(ring(green, spot.x, spot.y, from, to).mean - about.mean) < 3.5, "\(Int(from))–\(Int(to)) px from \(spot.x), \(spot.y)")
            }
            // The skin's grain is on it as on the skin beside it.
            let grain = ring(green, spot.x, spot.y, 0, r).spread
            #expect(grain > about.spread * 0.6 && grain < about.spread * 1.5, "at \(spot.x), \(spot.y): \(grain), and \(about.spread) beside it")
        }
    }

    /// The smoothing under the healing knows nothing of the spots: the skin round them is as on a face without any, and a spot kept
    /// after all, by hand or with the healing hidden, is as it was.
    @Test(arguments: [false, true]) func theSmoothingLeavesHealedSpotsAlone(deep: Bool) throws {
        func smooth(_ image: CGImage) throws -> (pixels: [UInt8], spots: MaskPlane?) {
            let made = try #require(try AutoPortraitBuild.make(image: image, deep: deep ? DeepLayer.image(image) : nil, options: Self.options(strength: 100, style: .glam),
                                                               known: [AutoPortraitTests.face()]))
            let copy = try #require(made.smooth)
            #expect(copy.bitsPerComponent == (deep ? 16 : 8))
            return (try FaceMasks.workingPixels(copy, width: Self.width, height: Self.height), made.masks.blemishes)
        }
        let image = try Self.image(Self.red), photo = try FaceMasks.workingPixels(image, width: Self.width, height: Self.height)
        let (spotted, found) = try smooth(image), (plain, _) = try smooth(Self.image([])), spots = try #require(found)
        for spot in Self.red {
            func green(_ pixels: [UInt8]) -> (Int, Int) -> Double { { Double(pixels[($1 * Self.width + $0) * 4 + 1]) } }
            let far = spot.radius * 1.9
            #expect(abs(ring(green(spotted), spot.x, spot.y, far, far + 6).mean - ring(green(plain), spot.x, spot.y, far, far + 6).mean) < 1.5, "round \(spot.x), \(spot.y)")
            #expect(spots.data[spot.y * Self.width + spot.x] == 255)
            #expect(abs(ring(green(spotted), spot.x, spot.y, 0, spot.radius * 0.6).mean - ring(green(photo), spot.x, spot.y, 0, spot.radius * 0.6).mean) < 0.5, "at \(spot.x), \(spot.y)")
        }
    }

    @Test func frecklesAndMolesStay() throws {
        // A mole, two freckles, and a red spot among them.
        let brown = [(x: 190, y: 395, radius: 8.0, color: SIMD3(105.0, 70, 52)), (x: 175, y: 445, radius: 6, color: SIMD3(190, 132, 104)),
                     (x: 215, y: 435, radius: 7, color: SIMD3(180, 126, 102))]
        let image = try Self.image(brown + [(x: 405, y: 430, radius: 7, color: SIMD3(205, 115, 105))])
        let (green, mask) = try shown(image, Self.options()), (plain, _) = try shown(image, { var o = Self.options(); o.blemishes = false; return o }())
        let spots = try #require(mask)
        #expect(spots.data[430 * Self.width + 405] > 230)
        for mark in brown {
            #expect(spots.data[mark.y * Self.width + mark.x] == 0, "at \(mark.x), \(mark.y)")
            #expect(abs(ring(green, mark.x, mark.y, 0, mark.radius).mean - ring(plain, mark.x, mark.y, 0, mark.radius).mean) < 0.5)
        }
    }

    /// The blemishes' mask of `image` with the drawn face on it, or another.
    private func found(_ image: CGImage, on face: FaceLandmarks = AutoPortraitTests.face()) throws -> MaskPlane? {
        let pixels = try FaceMasks.workingPixels(image, width: Self.width, height: Self.height)
        return try #require(try FaceMasks.masks(for: face, pixels: pixels, width: Self.width, height: Self.height)).blemishes
    }

    nonisolated static let skin = SIMD3<Double>(224, 172, 150)
    /// Clean places on the cheeks and the chin, off the nose, the lips and the lids.
    nonisolated static let places = [(172, 385), (205, 410), (165, 430), (200, 460), (175, 500), (395, 430), (430, 455), (405, 490), (270, 570), (310, 595), (350, 570), (225, 560)]

    /// Pimples no redder than most are, from under 1 % of the face's width to 3 %, on light skin and on dark, in even light and in
    /// light that falls away.
    @Test(arguments: [(SIMD3<Double>(1, 1, 1), 0.0), (SIMD3(0.6, 0.52, 0.47), 0), (SIMD3(1, 1, 1), 0.5)])
    func ordinaryPimplesAreFound(tint: SIMD3<Double>, fall: Double) throws {
        let radii = [1.7, 2.4, 3.8, 5.7]
        let marks = Self.places.enumerated().map { (x: $1.0, y: $1.1, radius: radii[$0 % 4], color: Self.skin * SIMD3(0.97, 0.82, 0.82)) }
        let spots = try #require(try found(try Self.image(marks) { x, _ in tint * (1 - fall * Double(x) / 600) }))
        let missed = marks.filter { spots.data[$0.y * Self.width + $0.x] < 200 }
        #expect(missed.count <= 1, "missed \(missed.map { ($0.x, $0.y, $0.radius) })")
        // And little but them.
        let area = marks.reduce(0) { $0 + .pi * pow($1.radius * 2 + 7, 2) }
        #expect(spots.data.count { $0 > 0 } < Int(area))
    }

    /// The reddest and largest ones: 4 % of the face's width and up, and so far from the skin's color that they are gaps in its mask. A
    /// turned face has its eyes closer together, and its spots are no smaller for that.
    @Test(arguments: [1, 0.6])
    func theReddestAndLargestPimplesAreFound(eyesApart: Double) throws {
        var face = AutoPortraitTests.face()
        func turned(_ p: CGPoint) -> CGPoint { CGPoint(x: 300 + (p.x - 300) * eyesApart, y: p.y) }
        face.leftEye = face.leftEye.map(turned); face.rightEye = face.rightEye.map(turned)
        face.leftPupil = face.leftPupil.map(turned); face.rightPupil = face.rightPupil.map(turned)
        for radius in [7.6, 13] {
            let marks = [(190, 410), (185, 485), (410, 440)].map { (x: $0.0, y: $0.1, radius: radius, color: Self.skin * SIMD3(0.93, 0.60, 0.56)) }
            let spots = try #require(try found(try Self.image(marks), on: face), "\(radius) px")
            for mark in marks { #expect(spots.data[mark.y * Self.width + mark.x] > 230, "\(radius) px at \(mark.x), \(mark.y)") }
        }
    }

    /// What is redder than skin gets is painted on: a bindi, a smear of lipstick.
    @Test func paintIsLeft() throws {
        for radius in [4.0, 7.6] {
            #expect(try found(try Self.image([(190, 410, radius, Self.skin * SIMD3(0.75, 0.12, 0.18)), (410, 440, radius, Self.skin * SIMD3(0.8, 0.3, 0.3))])) == nil)
        }
    }

    /// The marks a pimple leaves are darker than they are red, on brown skin most of all, but take no more of the blue than of the green.
    /// Moles and freckles beside them do.
    @Test(arguments: [SIMD3<Double>(1, 1, 1), SIMD3(0.72, 0.6, 0.52)])
    func marksLeftByPimplesAreFoundBesideMolesAndFreckles(tint: SIMD3<Double>) throws {
        let marks = [(190, 410, 3.0), (185, 485, 7), (410, 440, 5)].map { (x: $0.0, y: $0.1, radius: $0.2, color: Self.skin * SIMD3(0.876, 0.78, 0.78)) }
        let brown = [(215, 440, 5.0, SIMD3(0.55, 0.47, 0.38)), (400, 490, 3, SIMD3(0.87, 0.785, 0.7)), (290, 580, 6, SIMD3(0.87, 0.785, 0.7))]
            .map { (x: $0.0, y: $0.1, radius: $0.2, color: Self.skin * $0.3) }
        let spots = try #require(try found(try Self.image(marks + brown) { _, _ in tint }))
        for mark in marks { #expect(spots.data[mark.y * Self.width + mark.x] > 200, "at \(mark.x), \(mark.y)") }
        for mark in brown { #expect(spots.data[mark.y * Self.width + mark.x] == 0, "at \(mark.x), \(mark.y)") }
    }

    /// In the bend of a fold the skin is as red by itself as a faint spot, which on even skin is found.
    @Test func aRedPlaceInTheBendOfAFoldIsLeft() throws {
        func fold(_ deep: Double, _ wide: Double, _ off: @escaping (Double, Double) -> Double) -> (Int, Int) -> SIMD3<Double> {
            { x, y in
                let from = off(Double(x) - 190, Double(y) - 430), amount = exp(-from * from / (wide * wide))
                return SIMD3(1 - deep * amount, 1 - (deep + 0.16) * amount, 1 - (deep + 0.16) * amount)
            }
        }
        let bend = fold(0.1, 4) { hypot($0 + 30, $1) - 30 }, end = fold(0.2, 7) { $1 > 0 ? abs($0) : hypot($0, $1) }
        for (green, radius, light) in [(0.86, 3.0, bend), (0.86, 5, bend), (0.9, 3, end)] {
            let mark = (x: 190, y: 430, radius: radius, color: Self.skin * SIMD3(0.98, green, green)), at = 430 * Self.width + 190
            #expect(try #require(try found(try Self.image([mark]))).data[at] > 200)
            #expect((try found(try Self.image([mark], light: light))?.data[at] ?? 0) < 50, "\(green), \(radius) px")
        }
    }

    @Test func cleanSkinInFallingLightHasNoSpots() throws {
        for fall in [0.0, 0.35, 0.7] { #expect(try found(try Self.image { x, y in SIMD3(repeating: 1 - fall * Double(x + y / 2) / 960) }) == nil) }
    }

    /// Stubble, a hair and a red fold are no spots, nor are freckles as many as they come.
    @Test func stubbleLinesAndFrecklesAreLeft() throws {
        var stubble: [(x: Int, y: Int, radius: Double, color: SIMD3<Double>)] = [], lines = stubble
        for (x, y) in Self.places { for (dx, dy) in [(0, 0), (9, 5), (-8, 7), (3, 14), (13, -7)] { stubble.append((x + dx, y + dy, 1.3, SIMD3(120, 108, 104))) } }
        #expect(try found(try Self.image(stubble)) == nil)
        for i in 0..<50 { lines.append((160 + i, 400 + i, 1.2, SIMD3(95, 60, 45))) }
        for i in 0..<60 { lines.append((385 + i / 3, 420 + i, 2.5, SIMD3(205, 130, 115))) }
        #expect(try found(try Self.image(lines)) == nil)
        let freckles = Self.places.enumerated().map { (x: $1.0, y: $1.1, radius: [2.0, 3, 4.5][$0 % 3], color: Self.skin * SIMD3(0.87, 0.785, 0.7)) }
        #expect(try found(try Self.image(freckles)) == nil)
    }

    /// Hairs and freckles beside a spot are not the skin's tone it heals to.
    @Test func whatIsDarkBesideASpotIsNotInItsTone() throws {
        let spot = (x: 190, y: 420, radius: 7.0, color: SIMD3(205.0, 115, 105))
        var hairs: [(x: Int, y: Int, radius: Double, color: SIMD3<Double>)] = []
        for k in 0..<9 {
            let x = 190 + Int(cos(Double(k) * 0.7) * 24), y = 420 + Int(sin(Double(k) * 0.7) * 24)
            for along in -4..<4 { hairs.append((x + along, y, 1, SIMD3(60, 45, 40))) }
        }
        let (green, mask) = try shown(Self.image(hairs + [spot]), Self.options()), healed = ring(green, spot.x, spot.y, 0, 7).mean
        #expect(try #require(mask).data[spot.y * Self.width + spot.x] > 230)
        #expect(abs(healed - 172) < 5, "\(healed)")
    }

    /// `image` healed at a round spot, with `skin` how much each place counts as skin, by how far across and down from the spot it is.
    private func healed(_ image: CGImage, x: Int, y: Int, radius: Double, skin: (Double, Double) -> Double = { _, _ in 1 }) throws -> [UInt8] {
        var spots = MaskPlane(width: Self.width, height: Self.height), plane = spots
        for row in 0..<Self.height { for column in 0..<Self.width {
            let far = hypot(Double(column - x), Double(row - y))
            spots.data[row * Self.width + column] = UInt8(min(1, max(0, (radius - far) / 3 + 0.5)) * 255)
            plane.data[row * Self.width + column] = UInt8(skin(Double(column - x), Double(row - y)) * 255)
        } }
        return try FaceMasks.workingPixels(try BlemishHealing.healed(image, photo: image, smoothed: nil, amount: 0, spots: spots, skin: plane, pore: 4),
                                           width: Self.width, height: Self.height)
    }

    /// A fold goes on across a spot healed on it, without the pale disc the tone from all sides makes there, and the red goes.
    @Test func aFoldGoesOnAcrossAHealedSpot() throws {
        let fold = { (x: Int, y: Int) in let off = Double(x - 190); return SIMD3<Double>(repeating: 1 - 0.3 * exp(-off * off / 36)) }
        let spot = (x: 190, y: 420, radius: 7.0, color: Self.skin * SIMD3(0.95, 0.72, 0.72))
        let clean = try FaceMasks.workingPixels(try Self.image(light: fold), width: Self.width, height: Self.height)
        let healed = try healed(try Self.image([spot], light: fold), x: spot.x, y: spot.y, radius: 14)
        func green(_ pixels: [UInt8], _ x: Int) -> Double { (-5...5).reduce(0.0) { $0 + Double(pixels[((420 + $1) * Self.width + x) * 4 + 1]) } / 11 }
        #expect(abs(green(healed, 190) - green(clean, 190)) < 14, "\(green(healed, 190)), and \(green(clean, 190)) without a spot")
        #expect(abs(green(healed, 200) - green(clean, 200)) < 14, "\(green(healed, 200)), and \(green(clean, 200)) without a spot")
    }

    /// Skin beside a spot so red that it is only half counted as skin is in the tone that side of it heals to all the same: the skin
    /// beyond it is surer.
    @Test func reddenedSkinBesideASpotIsInItsTone() throws {
        let light = { (x: Int, y: Int) -> SIMD3<Double> in
            let red = min(1, max(0, (40 - hypot(Double(x - 190), Double(y - 420))) / 12)) * min(1, max(0, Double(188 - x) / 4))
            return SIMD3(1, 1 - 0.12 * red, 1 - 0.12 * red)
        }
        let spot = (x: 190, y: 420, radius: 7.0, color: Self.skin * SIMD3(0.95, 0.65, 0.62))
        let healed = try healed(try Self.image([spot], light: light), x: spot.x, y: spot.y, radius: 14) { $0 < -4 ? min(1, 0.4 + hypot($0, $1) / 60) : 1 }
        let beside = (-5...5).reduce(0.0) { $0 + Double(healed[((420 + $1) * Self.width + 180) * 4 + 1]) } / 11
        #expect(abs(beside - Self.skin.y * 0.88) < 9, "\(beside)")
    }

    @Test func bloodAndTheSkinsBrownAreToldApart() {
        let skins = [SIMD3<Float>(224, 172, 150), SIMD3(120, 80, 62), SIMD3(245, 200, 150)]
        for skin in skins {
            #expect(!FaceMasks.isBrown(skin * SIMD3(0.95, 0.75, 0.75), on: skin))
            #expect(!FaceMasks.isBrown(skin * SIMD3(1.02, 0.8, 0.78), on: skin))
            #expect(FaceMasks.isBrown(skin * SIMD3(0.86, 0.78, 0.7), on: skin))
        }
        // With the red at its limit the blue tells.
        #expect(FaceMasks.isBrown(SIMD3(255, 170, 110), on: SIMD3(255, 210, 160)) && !FaceMasks.isBrown(SIMD3(255, 165, 126), on: SIMD3(255, 210, 160)))
        // Without color nothing does.
        #expect(!FaceMasks.isBrown(SIMD3(120, 120, 120), on: SIMD3(170, 170, 170)))
    }

    @Test func blemishesGoByTheirOwnAmountAlone() {
        var options = AutoPortraitOptions()
        for style in AutoPortraitStyle.allCases { for strength in [5.0, 60, 100] {
            options.style = style; options.strength = strength; options.amounts[.blemishes] = nil
            #expect(AutoPortraitPart.blemishes.opacity(options) == 1)
            options.amounts[.blemishes] = 40
            #expect(abs(AutoPortraitPart.blemishes.opacity(options) - 0.4) < 1e-9)
        } }
        options.strength = 0
        #expect(AutoPortraitPart.blemishes.opacity(options) == 0)
        options.strength = 60; options.blemishes = false
        #expect(AutoPortraitPart.blemishes.opacity(options) == 0)
    }
}
