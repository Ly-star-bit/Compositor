import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What the one-click retouch does to the spots it finds, on the drawn face of `AutoPortraitTests` with a grain on it: they go
/// whole, and what isn't a blemish stays.
@MainActor struct BlemishTests {
    nonisolated static let width = 600, height = 720

    /// The drawn face with a grain of ±5 levels and round marks with a soft edge: where, how wide, and what color.
    nonisolated static func image(_ marks: [(x: Int, y: Int, radius: Double, color: SIMD3<Double>)] = []) throws -> CGImage {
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
            for k in 0..<3 { pixels[i * 4 + k] = UInt8(min(255, max(0, Int(pixels[i * 4 + k]) + grain))) }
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
