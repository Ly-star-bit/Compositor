import CoreGraphics
import CoreImage
import Testing
@testable import Compositor

/// Filter › Lens Effects, on a dark picture with one small white light in the middle.
struct LensEffectsTests {
    private let width = 400, height = 240

    private func night() throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(red: 0.05, green: 0.06, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 190, y: 110, width: 20, height: 20))
        return try #require(context.makeImage())
    }

    private func run(_ change: (inout LensEffectSettings) -> Void) throws -> CGImage {
        var settings = FilterSettings()
        change(&settings.lens)
        return try PixelFilter.run(FilterJob(kind: .lensEffects, image: try night(), settings: settings, scale: 1,
                                           selection: nil, mapping: .identity))
    }

    /// Red, green and blue at a pixel, rows top-down.
    private func color(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let at = y * context.bytesPerRow + x * 4
        return [Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2])]
    }

    /// On an HDR layer an effect adds its light and takes none away: what is brighter than white stays so, both where a
    /// light flares and in a wide bright area, and the light still reaches the dark beside it.
    @Test(arguments: LensEffect.allCases) func lightBrighterThanWhiteStays(_ effect: LensEffect) throws {
        let context = try DeepLayer.context(width: width, height: height, hdr: true)
        func fill(_ level: CGFloat, _ rect: CGRect) {
            context.setFillColor(CGColor(colorSpace: DeepLayer.hdrSpace, components: [level, level, level, 1])!)
            context.fill(rect)
        }
        fill(0.1, CGRect(x: 0, y: 0, width: width, height: height))
        fill(1.8, CGRect(x: 40, y: 60, width: 120, height: 120))
        let bright = try #require(context.makeImage())
        for amount in [1.0, 50] {
            var settings = FilterSettings()
            settings.lens.effect = effect
            settings.lens.flareAmount = amount; settings.lens.starAmount = amount
            settings.lens.mistStrength = amount; settings.lens.prismAmount = amount
            settings.lens.bokehRadius = 0.5
            var job = FilterJob(kind: .lensEffects, image: bright, settings: settings, scale: 1, selection: nil, mapping: .identity)
            job.sixteenBit = true
            let made = try PixelFilter.run(job)
            #expect(DeepLayer.isHDR(made))
            let out = try DeepLayer.context(width: width, height: height, hdr: true)
            BrushRaster.draw(made, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: out)
            let values = try #require(out.data).assumingMemoryBound(to: Float16.self)
            let middle = Float(values[120 * out.bytesPerRow / 2 + 100 * 4])
            #expect(middle > 1.75 && middle < 2.6, "\(effect) at \(amount): \(middle)")
        }
    }

    @Test func anamorphicFlareStreaksSidewaysInBlue() throws {
        let original = try night(), flared = try run { $0.effect = .anamorphicFlare; $0.flareAmount = 80 }
        let beside = try color(flared, 300, 120), above = try color(flared, 200, 30)
        #expect(beside[2] > (try color(original, 300, 120))[2] + 10, "the streak reaches across: \(beside)")
        #expect(beside[2] > beside[0], "and is blue: \(beside)")
        #expect(above == (try color(original, 200, 30)), "but not up: \(above)")
    }

    @Test func anamorphicFlareKeepsTheLightsColorWithoutBlue() throws {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A light just short of white, red-tinged, as a hot tail light is.
        context.setFillColor(CGColor(red: 1, green: 0.95, blue: 0.95, alpha: 1))
        context.fill(CGRect(x: 192, y: 112, width: 16, height: 16))
        let light = try #require(context.makeImage())
        var settings = FilterSettings()
        settings.lens.effect = .anamorphicFlare
        settings.lens.flareBlue = 0
        settings.lens.flareAmount = 80
        let flared = try PixelFilter.run(FilterJob(kind: .lensEffects, image: light, settings: settings, scale: 1, selection: nil, mapping: .identity))
        let beside = try color(flared, 280, 120)
        #expect(beside[0] > 20 && beside[0] >= beside[2], "a streak the light's color, not blue: \(beside)")
    }

    @Test func anamorphicThresholdDecidesWhichLightsFlare() throws {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A light short of white, as a backlight or a bulb in daylight is.
        context.setFillColor(CGColor(red: 0.85, green: 0.85, blue: 0.85, alpha: 1))
        context.fill(CGRect(x: 192, y: 112, width: 16, height: 16))
        let light = try #require(context.makeImage())
        func streak(_ threshold: Double) throws -> Int {
            var settings = FilterSettings()
            settings.lens.effect = .anamorphicFlare
            settings.lens.threshold = threshold
            let flared = try PixelFilter.run(FilterJob(kind: .lensEffects, image: light, settings: settings, scale: 1, selection: nil, mapping: .identity))
            return (try color(flared, 280, 120))[2] - (try color(light, 280, 120))[2]
        }
        #expect(try streak(75) > 8, "below the light: it flares")
        #expect(try streak(95) <= 1, "above it: nothing")
    }

    @Test func starburstSpikesAlongItsAngle() throws {
        let original = try night(), starred = try run { $0.effect = .starburst; $0.starAngle = 0; $0.starPoints = 4; $0.starAmount = 100 }
        // Four points at 0°: spikes left, right, up and down; none on the diagonal.
        #expect((try color(starred, 240, 120))[1] > (try color(original, 240, 120))[1] + 10)
        #expect((try color(starred, 200, 70))[1] > (try color(original, 200, 70))[1] + 10)
        #expect((try color(starred, 240, 70))[1] <= (try color(original, 240, 70))[1] + 2)
    }

    @Test func mistGlowsAroundTheLightWithoutBrighteningThePicture() throws {
        let original = try night(), misted = try run { $0.effect = .mist; $0.mistStrength = 80 }
        #expect((try color(misted, 225, 120))[1] > (try color(original, 225, 120))[1] + 5, "a halo beside the light")
        #expect((try color(misted, 10, 10))[1] <= (try color(original, 10, 10))[1] + 3, "far corners barely lift")
    }

    @Test func prismGhostsASharpCopy() throws {
        let original = try night()
        // Pushed left by a quarter of the width: the light's copy lands 100 pixels left of it, and stays crisp.
        let ghosted = try run { $0.effect = .prism; $0.prismAngle = 180; $0.prismOffset = 25; $0.prismCopies = 1; $0.prismAmount = 100 }
        #expect((try color(ghosted, 100, 120))[1] > (try color(original, 100, 120))[1] + 20)
        #expect((try color(ghosted, 70, 120)) == (try color(original, 70, 120)), "a sharp copy, not a smear")
        #expect((try color(ghosted, 300, 120)) == (try color(original, 300, 120)), "the other side is untouched")
    }

    @Test func prismBothWaysEchoesOnEachSide() throws {
        let original = try night()
        func echo(_ bothWays: Bool) throws -> (left: Int, right: Int) {
            let image = try run { $0.effect = .prism; $0.prismAngle = 180; $0.prismOffset = 25; $0.prismCopies = 1; $0.prismAmount = 100; $0.prismBothWays = bothWays }
            return ((try color(image, 100, 120))[1] - (try color(original, 100, 120))[1],
                    (try color(image, 300, 120))[1] - (try color(original, 300, 120))[1])
        }
        let one = try echo(false), both = try echo(true)
        #expect(one.left > 20 && one.right == 0)
        #expect(both.left > 20 && both.right > 20)
    }

    @Test func prismFringeSplitsTheCopysColorsOrKeepsThemCrisp() throws {
        let original = try night()
        // The copy lands 100 pixels left, at 90–110: how many pixels across its red and its blue land apart.
        func split(_ fringe: Double) throws -> Int {
            let image = try run { $0.effect = .prism; $0.prismAngle = 180; $0.prismOffset = 25; $0.prismCopies = 1; $0.prismAmount = 100; $0.prismFringe = fringe }
            var apart = 0
            for x in 80...120 {
                let now = try color(image, x, 120)
                if (now[0] > 128) != (now[2] > 128) { apart += 1 }
            }
            return apart
        }
        #expect(try split(0) == 0, "crisp")
        #expect(try split(100) >= 4, "fringed")
    }

    @Test func prismCopiesEchoFartherOut() throws {
        let original = try night()
        // Copies 40 pixels apart, leftwards from the light at 190–210: the third lands around 80–90.
        func echo(_ copies: Double) throws -> Int {
            let image = try run { $0.effect = .prism; $0.prismCopies = copies; $0.prismOffset = 10; $0.prismAmount = 100 }
            return (try color(image, 85, 120))[1] - (try color(original, 85, 120))[1]
        }
        #expect(try echo(1) <= 2)
        #expect(try echo(3) > 10)
    }

    @Test func bokehOpensTheLightIntoABrightDisc() throws {
        let original = try night()
        // A radius of 3% of 400 pixels, 12: inside it the light spreads evenly; well past it, nothing.
        let blurred = try run { $0.effect = .bokeh; $0.bokehRadius = 3; $0.bokehRing = 0 }
        #expect((try color(blurred, 200, 135))[1] > (try color(original, 200, 135))[1] + 40, "the disc reaches past the light")
        #expect((try color(blurred, 200, 160))[1] <= (try color(original, 200, 160))[1] + 2, "but not far past its radius")
    }

    @Test func ovalBokehIsTallerThanWide() throws {
        let original = try night()
        let oval = try run { $0.effect = .bokeh; $0.bokehRadius = 4; $0.bokehShape = .oval }
        // Radius 16 from a 20-pixel light at 190–210, 110–130: 34 pixels out sideways is past it, but not upwards.
        let up = (try color(oval, 200, 120 - 34))[1] - (try color(original, 200, 120 - 34))[1]
        let side = (try color(oval, 200 + 34, 120))[1] - (try color(original, 200 + 34, 120))[1]
        #expect(up > side + 10, "up \(up), sideways \(side)")
    }

    @Test func prismWithoutOffsetStillApplies() {
        var settings = LensEffectSettings()
        settings.effect = .prism
        settings.prismOffset = 0
        // Its copies still fringe the picture, as the preview shows, so OK has to keep them.
        #expect(!settings.isIdentity)
    }

    @Test func noAmountIsNothingToDo() {
        for effect in LensEffect.allCases {
            var settings = LensEffectSettings()
            settings.effect = effect
            settings.flareAmount = 0; settings.starAmount = 0; settings.mistStrength = 0; settings.prismAmount = 0
            #expect(settings.isIdentity == (effect != .bokeh), "Bokeh is always a full lens blur")
            settings.flareAmount = 50; settings.starAmount = 50; settings.mistStrength = 50; settings.prismAmount = 50
            #expect(!settings.isIdentity)
        }
    }

    /// Sizes only, worked out and never drawn: a 2 × 20,000 px picture's streaks once jammed the GPU for the whole Mac.
    @Test func bigPicturesAreWorkedOnSmaller() {
        for (width, height) in [(1080, 20_000), (1290, 28_000), (2, 30_000), (1, 20_000), (30_000, 30), (30_000, 6_600), (14_204, 10_652), (12_000, 12_000)] {
            let picture = CGSize(width: width, height: height), size = LensSize(picture, side: CGFloat(max(width, height)))
            #expect(size.scale < 1 && max(size.width, size.height) <= 12_000 && min(size.width, size.height) >= 2, "\(width) × \(height): \(size)")
            #expect(hypot(Double(size.width), Double(size.height)) <= 16_000, "turned, too: \(size)")
            #expect(CGFloat(max(width, height)) * size.scale <= LensSize.longestSide)
            // The copy keeps the picture's proportions, but for one too thin to.
            if min(width, height) > 100 {
                #expect(abs(Double(size.width) / Double(size.height) * Double(height) / Double(width) - 1) < 0.01, "\(width) × \(height): \(size)")
            }
            for length in [width, height] {
                let parts = LensSize.parts(of: length)
                #expect(parts.allSatisfy { $0.count <= 12_000 } && parts.map(\.count).reduce(0, +) == length, "\(parts)")
                #expect(parts.first?.lowerBound == 0 && zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
            }
        }
        // A part of a big document, or the canvas zoomed far in: small itself, its sizes a big picture's.
        let part = LensSize(CGSize(width: 1600, height: 900), side: 64_000)
        #expect(part.scale == 0.1875 && part.width == 300 && part.height == 168)
    }

    @Test func ordinaryPicturesAreWorkedOnAsTheyAre() {
        for (width, height) in [(6000, 4000), (4000, 6000), (8256, 5504), (11_648, 8736), (1080, 2400), (1290, 11_000), (300, 200), (12_000, 3000), (2, 12_000), (1, 1)] {
            let size = LensSize(CGSize(width: width, height: height), side: CGFloat(max(width, height)))
            #expect(size == LensSize(CGSize(width: width, height: height), side: 1) && size.scale == 1 && size.width == width && size.height == height)
        }
        // Nor does any streak of theirs, however long, meet the least width: from square to 1:4, at any size.
        for side in stride(from: CGFloat(16), through: 12_000, by: 61) {
            for proportion in [CGFloat(0.25), 0.45, 0.6667, 1] {
                for (along, across) in [(side, side * 0.0008), (side * 0.4, side * 0.0006)] {
                    let across = max(0.5, across), squeeze = LensSize.squeeze(width: side * proportion, along: along, across: across)
                    #expect(squeeze.by == max(1, along / across) && squeeze.strength == 1, "\(side) at \(proportion): \(squeeze)")
                }
            }
        }
    }

    @Test func noStreakIsSqueezedToNothing() {
        for width in [CGFloat(1), 2, 30, 648] {
            for side in [CGFloat(3000), 12_000] {
                let along = side * 0.6, across = side * 0.0008
                let (by, strength) = LensSize.squeeze(width: width, along: along, across: across)
                #expect(by >= 1 && width / by >= min(width, 0.125), "\(width) wide: \(by)")
                // As much light on the picture as the whole streak would leave there.
                #expect(abs(by * across / along - strength) < 1e-9 && strength <= 1)
            }
        }
        // No opening reaches farther than on the longest side worked at.
        #expect(LensSize.opening(0) == 3 && LensSize.opening(144) == 145 && LensSize.opening(1_000_000) == 301)
        #expect(LensSize.gather(side: 12_000, density: 1) == 360 && LensSize.gather(side: 64_000, density: 1) == 360)
        #expect(LensSize.gather(side: 4000, density: 0.5) == 60)
    }

    /// A big picture's way, on one small enough to draw both ways: the same light, and the picture's own pixels sharp.
    @Test(arguments: LensEffect.allCases) func aBigPicturesLightIsTheSame(_ effect: LensEffect) throws {
        var settings = LensEffectSettings()
        settings.effect = effect
        for deep in [false, true] {
            // A hairline, which a smaller copy would smear, and clear on the right.
            let context = try deep ? DeepLayer.context(width: width, height: height) : BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(try night(), in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
            context.setFillColor(CGColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 60, y: 0, width: 1, height: height))
            context.clear(CGRect(x: 380, y: 0, width: 20, height: height))
            let picture = try #require(context.makeImage())
            func draw(longest: CGFloat) throws -> CGImage {
                try settings.apply(to: picture, side: CGFloat(width), longest: longest) {
                    #expect(max($1, $2) <= Int(longest), "drawn a part at a time")
                    return try deep ? DeepLayer.render($0, width: $1, height: $2) : PixelAdjust.render($0, width: $1, height: $2, isMask: false)
                }
            }
            let whole = try draw(longest: 400), parts = try draw(longest: 210)
            #expect(parts.width == width && parts.height == height && parts.bitsPerComponent == (deep ? 16 : 8))
            var worst = 0
            for (x, y) in [(200, 120), (300, 120), (100, 120), (200, 160), (30, 30), (120, 200), (220, 100), (60, 40), (199, 60), (201, 60)] {
                let one = try color(whole, x, y), other = try color(parts, x, y)
                worst = max(worst, zip(one, other).map { abs($0 - $1) }.max()!)
            }
            // A spike is never thinner than half a pixel, so on a copy this small it's thicker.
            #expect(worst <= (effect == .starburst ? 30 : 12), "\(effect.rawValue): \(worst) levels apart")
            #expect(try color(parts, 390, 120) == [0, 0, 0])
            if effect != .bokeh {
                let line = try color(parts, 60, 40)[0] - color(parts, 62, 40)[0]
                #expect(line > 90, "the hairline stays one: \(line)")
            }
        }
    }

    /// The canvas zoomed far in makes the light of a smaller copy too, within the frame's own drawing.
    @Test(arguments: LensEffect.allCases) func theCanvasZoomedInHasTheSameLight(_ effect: LensEffect) throws {
        var settings = LensEffectSettings()
        settings.effect = effect
        // Off the origin, as the frame has it.
        let picture = CIImage(cgImage: try night()).transformed(by: CGAffineTransform(translationX: 37, y: -21)), side = CGFloat(width)
        func draw(longest: CGFloat) throws -> CGImage {
            let made = try settings.apply(to: picture, side: side, size: LensSize(picture.extent.size, side: side, longest: longest))
            #expect(made.extent == picture.extent)
            return try PixelAdjust.render(made.transformed(by: CGAffineTransform(translationX: -37, y: 21)), width: width, height: height, isMask: false)
        }
        let whole = try draw(longest: 400), shown = try draw(longest: 210)
        for (x, y) in [(200, 120), (300, 120), (100, 120), (200, 160), (30, 30), (220, 100), (199, 60), (5, 120)] {
            let one = try color(whole, x, y), other = try color(shown, x, y)
            #expect(zip(one, other).allSatisfy { abs($0 - $1) <= (effect == .starburst ? 30 : 12) }, "\(x), \(y): \(one), \(other)")
        }
    }
}
