import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// Filter › Lighting Effects: a lamp standing in the picture lights a surface — a dome, a slope — against the light it gives
/// the surface on average: what gets more brightens, what gets less darkens; its rays fan out from where it stands and fall
/// off with distance. The surfaces here are made up, so nothing waits on the depth model.
struct RelightTests {
    private let side = 128
    /// A lamp at the picture's edge, level with the thing lit, and one above it: close to the picture (Height 0) its
    /// rays spread wide.
    private let fromLeft = CGPoint(x: 0.02, y: 0.45)
    private let fromRight = CGPoint(x: 0.98, y: 0.45)
    private let fromAbove = CGPoint(x: 0.48, y: 0.02)

    /// A gray square `side` across, as Core Image sees it.
    private func gray(_ level: CGFloat = 0.5, side: Int? = nil) -> CIImage {
        let side = side ?? self.side
        return CIImage(color: CIColor(red: level, green: level, blue: level)).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
    }

    /// A disc in the middle of a `width`-square grid, 0–1, rows top-down.
    private func disc(_ width: Int) -> [Float] {
        (0..<(width * width)).map { index in
            let x = Float(index % width) + 0.5 - Float(width) / 2, y = Float(index / width) + 0.5 - Float(width) / 2
            return hypot(x, y) < Float(width) * 0.3 ? 1 : 0
        }
    }

    /// The gray levels of `image` drawn `side` square, rows top-down, 0–255.
    private func levels(_ image: CIImage, side: Int? = nil) throws -> [Float] {
        let side = side ?? self.side
        let rendered = try PixelAdjust.render(image, width: side, height: side, isMask: false)
        return try GuidedMatte.levels(of: rendered, width: side, height: side).map { $0 * 255 }
    }

    /// The mean level over a square of `levels`, given as fractions of the side, rows top-down.
    private func mean(_ levels: [Float], x: Double, y: Double, size: Double = 0.1, side: Int? = nil) -> Float {
        let side = side ?? self.side
        let x0 = Int(x * Double(side)), y0 = Int(y * Double(side)), span = max(1, Int(size * Double(side)))
        var sum: Float = 0
        for row in y0..<(y0 + span) { for column in x0..<(x0 + span) { sum += levels[row * side + column] } }
        return sum / Float(span * span)
    }

    /// Settings with the lamp standing right at the picture (Height 0) and lighting evenly (no falloff), unless said;
    /// none of the realism (cast shadows, skin, catch lights, ambient, evening out) unless said, so each test sees the
    /// light it is about.
    private func settings(height: Double = 0, falloff: Double = 0, depth: Double = 50, roundness: Double = 50,
                          strength: Double = 50, shadows: Double = 50, castShadows: Double = 0, ambient: Double = 0,
                          flatten: Double = 0) -> RelightSettings {
        var settings = RelightSettings()
        settings.height = height
        settings.falloff = falloff
        settings.depth = depth
        settings.roundness = roundness
        settings.strength = strength
        settings.shadows = shadows
        settings.castShadows = castShadows
        settings.skin = 0
        settings.catchLights = 0
        settings.ambient = ambient
        settings.flatten = flatten
        return settings
    }

    /// Red, green and blue at a unit point of `image` drawn `side` square, 0–255.
    private func color(_ image: CIImage, x: Double, y: Double, side: Int? = nil) throws -> [Float] {
        let side = side ?? self.side
        let rendered = try PixelAdjust.render(image, width: side, height: side, isMask: false)
        let context = try BrushRaster.context(width: side, height: side, mask: false)
        BrushRaster.draw(rendered, in: CGRect(x: 0, y: 0, width: side, height: side), mask: false, context: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let at = Int(y * Double(side)) * context.bytesPerRow + Int(x * Double(side)) * 4
        return [Float(bytes[at]), Float(bytes[at + 1]), Float(bytes[at + 2])]
    }

    /// What stands out casts its shadow on what lies behind it, on the side away from the lamp: a block standing out of
    /// a flat scene darkens the ground just past it, and not the ground between it and the lamp; with Cast Shadows at 0
    /// nothing is darkened there.
    @Test func whatStandsOutCastsAShadowAwayFromTheLamp() throws {
        let width = 64
        let block = (0..<(width * width)).map { index -> Float in
            let x = index % width, y = index / width
            return (19..<45).contains(x) && (19..<45).contains(y) ? 1 : 0
        }
        let shape = Relighting.surface(width: width, height: width, depth: block, subject: nil, faces: [], subjectOnly: false)
        let lamp = CGPoint(x: 0.02, y: 0.5)
        let plain = try levels(gray())
        let shadowed = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(castShadows: 100), light: lamp))
        let open = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(castShadows: 0), light: lamp))
        // Past the block's own slope, which the depth's smoothing spreads a few places out.
        let behind = (x: 0.8, y: 0.46)
        #expect(mean(shadowed, x: behind.x, y: behind.y, size: 0.06) < mean(plain, x: behind.x, y: behind.y, size: 0.06) - 15,
                "behind the block: \(mean(shadowed, x: behind.x, y: behind.y, size: 0.06)), unlit \(mean(plain, x: behind.x, y: behind.y, size: 0.06))")
        #expect(mean(open, x: behind.x, y: behind.y, size: 0.06) > mean(plain, x: behind.x, y: behind.y, size: 0.06) - 2, "no cast shadow at 0")
        #expect(abs(mean(shadowed, x: 0.12, y: 0.46, size: 0.06) - mean(open, x: 0.12, y: 0.46, size: 0.06)) < 1, "between it and the lamp")
    }

    /// How soft a cast shadow's edge is goes by Softness: crisp at 0, and at the panel's own setting spread over many times
    /// that, rather than a patch cut out of the picture.
    @Test func softnessSpreadsACastShadowsEdge() throws {
        let width = 128
        let block = (0..<(width * width)).map { index -> Float in
            let x = index % width, y = index / width
            return (30..<60).contains(x) && (30..<98).contains(y) ? 1 : 0
        }
        let shape = Relighting.surface(width: width, height: width, depth: block, subject: nil, faces: [], subjectOnly: false)
        let grid = CGRect(x: 0, y: 0, width: width, height: width)
        let fields = shape.fields.withUnsafeBufferPointer { Data(buffer: $0) }
        let heights = CIImage(bitmapData: fields, bytesPerRow: width * 16, size: grid.size, format: .RGBAf, colorSpace: nil)
        /// How many places past the block, along its middle row, are neither in full shadow nor in full light.
        func edge(_ softness: Double) throws -> Int {
            var settings = RelightSettings()
            settings.softness = softness
            let seen = try MetalRelight.visibility(of: heights, lights: [CGPoint(x: 0.02, y: 0.5)], settings: settings.normalized)
            var row = [Float](repeating: 0, count: width * 4)
            PixelAdjust.ciContext.render(seen, toBitmap: &row, rowBytes: width * 16, bounds: CGRect(x: 0, y: width / 2, width: width, height: 1),
                                         format: .RGBAf, colorSpace: nil)
            return (66..<width).count { row[$0 * 4] > 0.05 && row[$0 * 4] < 0.95 }
        }
        let crisp = try edge(0), usual = try edge(RelightSettings().softness)
        // Flat ground, a low lamp at its far end and the broadest light: nothing stands on it to shade it.
        var broad = RelightSettings()
        broad.softness = 100; broad.height = 0
        let flat = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: grid)
        let open = try MetalRelight.visibility(of: flat, lights: [CGPoint(x: 0.02, y: 0.5)], settings: broad.normalized)
        var far = [Float](repeating: 0, count: 4)
        PixelAdjust.ciContext.render(open, toBitmap: &far, rowBytes: 16, bounds: CGRect(x: width - 2, y: width / 2, width: 1, height: 1),
                                     format: .RGBAf, colorSpace: nil)
        #expect(far[0] == 1, "open ground: \(far[0])")
        #expect(crisp <= 6, "Softness 0: \(crisp)")
        #expect(usual >= max(12, crisp * 3), "as the panel opens: \(usual), against \(crisp)")
    }

    /// Evening out takes the photo's own broad light off before the new light goes on: a subject lit brighter on one
    /// side comes out nearer even.
    @Test func evenOutOriginalLightTakesTheBroadLightOff() throws {
        let width = 64
        // Linear colors, the left half in shade and the right in light.
        let colors = (0..<(width * width)).flatMap { index -> [Float] in
            let level: Float = index % width < width / 2 ? 0.08 : 0.32
            return [level, level, level]
        }
        let shape = Relighting.surface(width: width, height: width, depth: nil, subject: nil, faces: [], subjectOnly: false, colors: colors)
        func toned(_ level: Float) -> CGFloat {
            CGFloat(level <= 0.0031308 ? level * 12.92 : 1.055 * pow(level, 1 / 2.4) - 0.055)
        }
        let image = CIImage(color: CIColor(red: toned(0.08), green: toned(0.08), blue: toned(0.08)))
            .cropped(to: CGRect(x: 0, y: 0, width: side / 2, height: side))
            .composited(over: CIImage(color: CIColor(red: toned(0.32), green: toned(0.32), blue: toned(0.32)))
                .cropped(to: CGRect(x: 0, y: 0, width: side, height: side)))
        let before = try levels(image)
        let after = try levels(Relighting.lit(image, coverage: nil, shape: shape, settings: settings(strength: 0, shadows: 0, flatten: 100),
                                              light: CGPoint(x: 0.5, y: 0.5)))
        // Either side of where the light changes, where the broad light is all the photo's own.
        let gapBefore = mean(before, x: 0.58, y: 0.45, size: 0.04) - mean(before, x: 0.38, y: 0.45, size: 0.04)
        let gapAfter = mean(after, x: 0.58, y: 0.45, size: 0.04) - mean(after, x: 0.38, y: 0.45, size: 0.04)
        #expect(gapAfter < gapBefore * 0.6, "the halves' difference: \(gapBefore) before, \(gapAfter) after")
        #expect(gapAfter > -gapBefore * 0.1, "evened out, not turned over: \(gapBefore) before, \(gapAfter) after")
        // Up to the edge of the shade and no further: no glow or bruise runs along it.
        let shaded = mean(after, x: 0.2, y: 0.45, size: 0.04), beside = mean(after, x: 0.45, y: 0.45, size: 0.03)
        #expect(abs(beside - shaded) < gapBefore * 0.2, "beside the edge \(beside), far from it \(shaded)")
        var nothing = settings(strength: 0, shadows: 0, flatten: 10)
        #expect(!nothing.isIdentity, "evening out is a change of its own")
        nothing.flatten = 0
        #expect(nothing.isIdentity)
    }

    /// The shade is given back a little in the colors round the subject: with a green scene round it, a dome's shadowed
    /// side comes out greener with Ambient than without, and lighter.
    @Test func theShadeIsGivenBackInTheColorsRoundTheSubject() throws {
        let width = 64
        let disc = self.disc(width)
        let colors = (0..<(width * width)).flatMap { index -> [Float] in disc[index] > 0 ? [0.2, 0.2, 0.2] : [0.05, 0.4, 0.05] }
        let shape = Relighting.surface(width: width, height: width, depth: nil, subject: disc,
                                       faces: [CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)], subjectOnly: true, colors: colors)
        let lamp = CGPoint(x: 0.02, y: 0.45)
        let without = try color(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(shadows: 100, ambient: 0), light: lamp),
                                x: 0.7, y: 0.5)
        let with = try color(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(shadows: 100, ambient: 100), light: lamp),
                             x: 0.7, y: 0.5)
        #expect(with[1] > without[1] + 3 && with[1] - with[0] > without[1] - without[0] + 2, "without \(without), with \(with)")
    }

    /// Each open eye's catch light lands in its iris on the side toward the lamp; a closed eye has none.
    @Test func catchLightsGoTowardTheLampInOpenEyesOnly() throws {
        let image = gray(0.3)
        let eyes = [Relighting.Features.Eye(center: CGPoint(x: 0.3, y: 0.5), radius: 0.08, open: true),
                    Relighting.Features.Eye(center: CGPoint(x: 0.7, y: 0.5), radius: 0.08, open: false)]
        let caught = try levels(Relighting.caughtLights(in: image, eyes: eyes, light: CGPoint(x: 0, y: 0.5), amount: 1))
        let plain = try levels(image)
        // The iris spans 0.22–0.38 across; toward the lamp is its left.
        let toward = mean(caught, x: 0.26, y: 0.49, size: 0.02), away = mean(caught, x: 0.33, y: 0.49, size: 0.02)
        #expect(toward > mean(plain, x: 0.26, y: 0.49, size: 0.02) + 30, "toward the lamp: \(toward)")
        #expect(away < toward - 20, "away from it: \(away), toward \(toward)")
        #expect(abs(mean(caught, x: 0.66, y: 0.49, size: 0.08) - mean(plain, x: 0.66, y: 0.49, size: 0.08)) < 1, "the closed eye")
    }

    /// The spot stays between the lids and where the iris shows, near white and with a clear edge rather than a gray dot; an
    /// eye that lies in the dark, or has a catch light of its own, takes none.
    @Test func aCatchLightStaysInTheVisibleIrisOfAnEyeWithoutOne() throws {
        let image = gray(0.2)
        // Lit from above, under a lid that comes down close to the pupil.
        let eye = Relighting.Features.Eye(center: CGPoint(x: 0.5, y: 0.5), radius: 0.2, open: true, above: 0.05, below: 0.15)
        let caught = try levels(Relighting.caughtLights(in: image, eyes: [eye], light: CGPoint(x: 0.5, y: 0), amount: 0.6))
        let spot = caught.indices.filter { caught[$0] > 80 }
        #expect((spot.map { $0 / side }.min() ?? 0) >= Int(0.44 * Double(side)), "above the lid")
        #expect((caught.max() ?? 0) > 200, "a gray dot: \(caught.max() ?? 0)")
        let hidden = try #require(try BrushRaster.context(width: 8, height: 8, mask: true).makeImage())
        let covered = try levels(Relighting.caughtLights(in: image, eyes: [eye], irises: hidden, light: CGPoint(x: 0.5, y: 0), amount: 1))
        #expect(covered == (try levels(image)), "nothing of the iris shows")
        func wants(white: CGFloat, spot: Bool) throws -> Bool {
            let context = try BrushRaster.context(width: 200, height: 100, mask: false)
            context.setFillColor(CGColor(srgbRed: white, green: white, blue: white, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
            context.setFillColor(CGColor(srgbRed: white * 0.3, green: white * 0.2, blue: white * 0.1, alpha: 1))
            context.fillEllipse(in: CGRect(x: 80, y: 30, width: 40, height: 40))
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            if spot { context.fillEllipse(in: CGRect(x: 90, y: 38, width: 8, height: 8)) }
            return Relighting.wantsLight(try #require(context.makeImage()), pupil: CGPoint(x: 100, y: 50), width: 100, lids: 30...70)
        }
        #expect(try wants(white: 0.8, spot: false), "a plain eye")
        #expect(try !wants(white: 0.8, spot: true), "one with a catch light already")
        #expect(try !wants(white: 0.15, spot: false), "one in the dark")
    }

    /// The shape model's normals make the slopes, as it gives them (x right, y down, z away from the camera): the side of a
    /// ridge it finds turned to the left is brightened by a lamp on the left and darkened by one on the right, and
    /// Roundness, with nothing of its own to round, changes nothing.
    @Test func theShapeModelsNormalsTurnTheSurface() throws {
        let width = 32
        let normals: [Float] = (0..<(width * width)).flatMap { index -> [Float] in [index % width < width / 2 ? -0.6 : 0.6, 0, -0.8] }
        let shape = Relighting.surface(width: width, height: width, depth: nil, subject: nil,
                                       faces: [CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)], subjectOnly: true, normals: normals)
        #expect(shape.hasNormals)
        let plain = mean(try levels(gray()), x: 0.25, y: 0.45)
        let left = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromLeft)), x: 0.25, y: 0.45)
        let right = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromRight)), x: 0.25, y: 0.45)
        #expect(left > plain + 8 && right < plain - 8, "left \(left), right \(right), unlit \(plain)")
        let unrounded = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(roundness: 0), light: fromLeft))
        let rounded = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(roundness: 100), light: fromLeft))
        #expect(unrounded == rounded, "the faces' domes give way to the model's shape")
    }

    @Test func settingsAreKeptInRangeAndNothingLitIsNothingChanged() throws {
        var settings = RelightSettings()
        settings.height = 400
        settings.falloff = -5
        settings.strength = -5
        settings.color = AdjustmentColor(red: 2, green: -1, blue: .nan)
        settings.edge = 400
        let normal = settings.normalized
        #expect(normal.height == 100 && normal.falloff == 0 && normal.strength == 0 && normal.edge == 100)
        #expect(normal.color == AdjustmentColor(red: 1, green: 0, blue: 0))
        settings = RelightSettings()
        settings.strength = 0
        settings.shadows = 0
        #expect(settings.isIdentity)
        // The light's sums still run, and come out where they started.
        let shape = Relighting.surface(width: 32, height: 32, depth: nil, subject: disc(32), faces: [], subjectOnly: true)
        let lit = try Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings)
        #expect(try levels(lit) == levels(gray()))
    }

    /// A dome — a face's — over the middle of a `width`-square grid.
    private func dome(_ width: Int = 64) -> Relighting.Shape {
        Relighting.surface(width: width, height: width, depth: nil, subject: nil, faces: [CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)],
                           subjectOnly: true)
    }

    /// A dome lit by a lamp to its left is brighter on its left and darker on its right; its top, facing the camera, lies
    /// between them. With the lamp above, its top half is the brighter: the slopes' rows run down, and up is up. What is
    /// flat round the dome takes about the light it has.
    @Test func aDomeIsLitOnTheSideTheLampStandsOn() throws {
        let shape = dome()
        let plain = mean(try levels(gray()), x: 0.45, y: 0.45)
        let litFromLeft = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromLeft))
        let left = mean(litFromLeft, x: 0.22, y: 0.45), right = mean(litFromLeft, x: 0.68, y: 0.45)
        #expect(left > plain + 8 && right < plain - 8, "left \(left), right \(right), unlit \(plain)")
        let summit = mean(litFromLeft, x: 0.48, y: 0.48, size: 0.04)
        #expect(summit < left - 5 && summit > right + 5, "the top of the dome faces the camera: \(summit), left \(left), right \(right)")
        let litFromAbove = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromAbove))
        let top = mean(litFromAbove, x: 0.45, y: 0.22), bottom = mean(litFromAbove, x: 0.45, y: 0.68)
        #expect(top > plain + 8 && bottom < plain - 8, "top \(top), bottom \(bottom)")
        let far = mean(litFromLeft, x: 0.9, y: 0.05, size: 0.05)
        #expect(abs(far - plain) < 20, "far from the dome, where nothing slopes: \(far), unlit \(plain)")
    }

    /// A lamp gives about as much as it takes, or a little more, wherever it stands: at the side, on the dome itself, close or
    /// far off, falling off or not, the dome as a whole is hardly darker for it, and at least as much of it brightens as darkens.
    @Test func aLampNeverDarkensWhatItLightsAsAWhole() throws {
        let shape = dome(), plain = try levels(gray())
        for (place, height, falloff) in [(fromLeft, 15.0, 20.0), (fromRight, 0, 0), (fromAbove, 15, 100), (CGPoint(x: 0.5, y: 0.5), 0, 20),
                                         (CGPoint(x: 0.4, y: 0.45), 15, 65), (fromLeft, 100, 20), (CGPoint(x: 0.9, y: 0.9), 40, 0)] {
            var lamp = settings(height: height, falloff: falloff, strength: 65, shadows: 65)
            lamp.castShadows = 60
            let lit = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: lamp, light: place))
            let change = mean(lit, x: 0.2, y: 0.2, size: 0.6) - mean(plain, x: 0.2, y: 0.2, size: 0.6)
            let gained = zip(lit, plain).filter { $0 > $1 + 3 }.count, lost = zip(lit, plain).filter { $0 < $1 - 3 }.count
            #expect(change > -3 && gained >= lost, "at \(place), Height \(height), Falloff \(falloff): \(change), \(gained) up, \(lost) down")
        }
    }

    /// Strength is how much brighter what faces the lamp gets and Shadows how much darker what turns away gets, each on its
    /// own: with Shadows at 0 nothing darkens, and with Strength at 0 nothing brightens.
    @Test func strengthOnlyBrightensAndShadowsOnlyDarken() throws {
        let shape = dome(), plain = try levels(gray())
        let strength = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(strength: 100, shadows: 0), light: fromLeft))
        let shadows = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(strength: 0, shadows: 100), light: fromLeft))
        #expect(zip(strength, plain).allSatisfy { $0 > $1 - 1.5 } && mean(strength, x: 0.22, y: 0.45) > mean(plain, x: 0.22, y: 0.45) + 20)
        #expect(zip(shadows, plain).allSatisfy { $0 < $1 + 1.5 } && mean(shadows, x: 0.68, y: 0.45) < mean(plain, x: 0.68, y: 0.45) - 20)
    }

    /// Lamps add up: a second one, on the shaded side, lights the shade the first one left as a fill light does, and makes no
    /// place darker than the first alone did.
    @Test func aSecondLampFillsTheFirstOnesShade() throws {
        let shape = dome()
        var two = settings(strength: 65, shadows: 65)
        let one = two
        two.lamps.append(two.lamps[0])
        two.lamps[1].id = UUID()
        let alone = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: one, lights: [fromLeft]))
        let both = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: two, lights: [fromLeft, fromRight]))
        let shade = mean(alone, x: 0.68, y: 0.45), filled = mean(both, x: 0.68, y: 0.45)
        #expect(filled > shade + 30, "the shaded side: \(shade) with one, \(filled) with two")
        let most = zip(alone, both).map { $0 - $1 }.max() ?? 0
        #expect(most < 6, "darker by up to \(most) somewhere")
    }

    /// The level a lamp's light and shade part at moves with the lamp, little by little, so the picture doesn't jump as it is
    /// dragged.
    @Test func theLevelMovesSmoothlyWithTheLamp() {
        let shape = dome(128)
        let levels = (0...200).map { step -> Float in
            Relighting.levels(of: shape, settings: settings(height: 0, falloff: 20), lights: [CGPoint(x: Double(step) / 200, y: 0.4)])[0]
        }
        let steps = zip(levels, levels.dropFirst()).map { abs($0 - $1) }
        #expect((steps.max() ?? 1) < 0.01 && levels.allSatisfy { $0 > 0.05 && $0 <= 1 }, "by up to \(steps.max() ?? 1), \(levels.min() ?? 0) to \(levels.max() ?? 0)")
    }

    /// Skin near white, its red close to the top, keeps its color under one lamp and two: every channel nears white without
    /// passing it, in the order it had, and a brighter place stays the brighter.
    @Test func lightNearWhiteKeepsItsHueAndItsOrder() throws {
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        // A flat surface and skin that brightens from left to right, up to where its red is blown.
        let flat = Relighting.surface(width: 32, height: 32, depth: nil, subject: nil, faces: [], subjectOnly: false)
        let skin = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: CGFloat(side), y: 0),
            "inputColor0": CIColor(red: 0.62, green: 0.46, blue: 0.38), "inputColor1": CIColor(red: 1, green: 0.94, blue: 0.86)])!.outputImage!.cropped(to: extent)
        var lamps = settings(strength: 100, shadows: 65)
        for count in 1...2 {
            if count == 2 { lamps.lamps.append(lamps.lamps[0]); lamps.lamps[1].id = UUID() }
            let lit = try Relighting.lit(skin, coverage: nil, shape: flat, settings: lamps, lights: [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.5)])
            var row = [Float](repeating: 0, count: side * 4)
            DeepLayer.ciContext.render(lit, toBitmap: &row, rowBytes: side * 16, bounds: CGRect(x: 0, y: side / 2, width: side, height: 1), format: .RGBAf, colorSpace: nil)
            let pixels = (4..<(side - 4)).map { SIMD3(row[$0 * 4], row[$0 * 4 + 1], row[$0 * 4 + 2]) }
            #expect(pixels.allSatisfy { $0.x >= $0.y - 0.001 && $0.y >= $0.z - 0.001 && $0.x <= 1.001 }, "\(count) lamps: red over green over blue")
            #expect(zip(pixels, pixels.dropFirst()).allSatisfy { $1.x >= $0.x - 0.002 && $1.y >= $0.y - 0.002 && $1.z >= $0.z - 0.002 }, "\(count) lamps: in order")
            #expect(pixels[10].x - pixels[10].z > 0.15, "\(count) lamps: still skin, \(pixels[10])")
        }
    }

    /// Red, green and blue of skin at `color` on a dome lit by one lamp of the color `lamp`, a pixel at a time, 0–1; and by how
    /// much a white lamp in its place brightens a gray there.
    private func skin(_ color: CIColor, under lamp: AdjustmentColor, strength: Double) throws -> [(color: SIMD3<Float>, light: Float)] {
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        func pixels(_ color: CIColor, _ lamp: AdjustmentColor) throws -> [SIMD3<Float>] {
            var look = settings(strength: strength, shadows: 65)
            look.color = lamp
            let lit = try Relighting.lit(CIImage(color: color).cropped(to: extent), coverage: nil, shape: dome(), settings: look, light: fromLeft)
            var values = [Float](repeating: 0, count: side * side * 4)
            DeepLayer.ciContext.render(lit, toBitmap: &values, rowBytes: side * 16, bounds: extent, format: .RGBAf, colorSpace: nil)
            return stride(from: 0, to: values.count, by: 4).map { SIMD3(values[$0], values[$0 + 1], values[$0 + 2]) }
        }
        let plain = try pixels(CIColor(red: 0.5, green: 0.5, blue: 0.5), AdjustmentColor(red: 1, green: 1, blue: 1))
        return zip(try pixels(color, lamp), plain).map { ($0, $1.x - 0.5) }
    }

    /// Bright skin takes a colored lamp's own hue, though it nears white: a blue lamp's light stays blue and doesn't turn cyan, an
    /// orange one's doesn't turn yellow, and the purest blue still lights the skin rather than painting it dark.
    @Test func aColoredLampKeepsItsHueOnBrightSkin() throws {
        let bright = CIColor(red: 0.94, green: 0.79, blue: 0.7)
        func lit(_ lamp: AdjustmentColor) throws -> SIMD3<Float> {
            let facing = try skin(bright, under: lamp, strength: 90).sorted { $0.light > $1.light }.prefix(side)
            return facing.map(\.color).reduce(.zero, +) / Float(side)
        }
        let blue = try lit(AdjustmentColor(red: 0.15, green: 0.35, blue: 1))
        #expect(blue.z > 0.95 && blue.z - blue.y > 2 * (blue.y - blue.x), "a blue lamp: \(blue)")
        let orange = try lit(AdjustmentColor(red: 1, green: 0.55, blue: 0.15))
        #expect(orange.x > 0.95 && orange.x - orange.y > orange.y - orange.z, "an orange lamp: \(orange)")
        let pure = try lit(AdjustmentColor(red: 0, green: 0, blue: 1))
        #expect(pure.z > 0.95 && min(pure.x, pure.y) > 0.4, "the purest blue: \(pure)")
    }

    /// The more of a cool lamp's light falls on skin the cooler it gets, nearly blown skin too: where most of it falls the skin
    /// doesn't come back to its own warm color.
    @Test func aCoolLampNeverWarmsSkinAsItsLightGrows() throws {
        for color in [CIColor(red: 0.8, green: 0.62, blue: 0.52), CIColor(red: 0.98, green: 0.9, blue: 0.82)] {
            // From what the lamp hardly brightens to what it brightens most, in eight steps.
            let growing = try skin(color, under: AdjustmentColor(red: 0.55, green: 0.7, blue: 1), strength: 65)
                .filter { $0.light > 0.005 }.sorted { $0.light < $1.light }
            let step = growing.count / 8
            let cool = (0..<8).map { part in
                growing[(part * step)..<((part + 1) * step)].map { $0.color.z - $0.color.x }.reduce(0, +) / Float(step)
            }
            #expect(zip(cool, cool.dropFirst()).allSatisfy { $1 > $0 - 0.004 }, "blue over red, as the light grows: \(cool)")
        }
    }

    /// Skin that is pale only for being so bright doesn't go gray where the shade falls on it, and a black-and-white photo's
    /// stays without a color.
    @Test func paleSkinKeepsItsColorInDeepShade() throws {
        let extent = CGRect(x: 0, y: 0, width: side, height: side), mask = CIImage(color: .white).cropped(to: extent)
        /// How much more red than blue there is, against the red, in the darkest places.
        func color(_ skin: CIColor) throws -> Float {
            var look = settings(shadows: 100)
            look.skin = 35
            let lit = try Relighting.lit(CIImage(color: skin).cropped(to: extent), coverage: nil, shape: dome(), settings: look, lights: [fromLeft], skin: mask)
            var values = [Float](repeating: 0, count: side * side * 4)
            DeepLayer.ciContext.render(lit, toBitmap: &values, rowBytes: side * 16, bounds: extent, format: .RGBAf, colorSpace: nil)
            let darkest = stride(from: 0, to: values.count, by: 4).sorted { values[$0 + 1] < values[$1 + 1] }.prefix(side)
            #expect(values[darkest[0] + 1] < 0.5, "the shade is deep")
            return darkest.map { (values[$0] - values[$0 + 2]) / max(values[$0], 0.01) }.reduce(0, +) / Float(side)
        }
        let pale = try color(CIColor(red: 0.92, green: 0.86, blue: 0.84)), gray = try color(CIColor(red: 0.88, green: 0.88, blue: 0.88))
        #expect(pale > 0.17, "red over blue in the shade \(pale), 0.09 in the light")
        #expect(abs(gray) < 0.005, "a gray face's shade: \(gray)")
    }

    /// Light past white, as an HDR layer holds it, is lit and shaded as the light below it is: from one to the other there
    /// is no step, and the brighter stays the brighter.
    @Test func lightPastWhiteJoinsWhatIsBelowItWithoutAStep() throws {
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let space = CGColorSpace(name: CGColorSpace.extendedSRGB)!
        let ramp = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: CGFloat(side), y: 0),
            "inputColor0": CIColor(red: 0.7, green: 0.7, blue: 0.7, colorSpace: space)!,
            "inputColor1": CIColor(red: 1.6, green: 1.6, blue: 1.6, colorSpace: space)!])!.outputImage!.cropped(to: extent)
        for (strength, shadows) in [(100.0, 0.0), (0, 100)] {
            let lit = try Relighting.lit(ramp, coverage: nil, shape: dome(), settings: settings(strength: strength, shadows: shadows), light: fromAbove)
            var row = [Float](repeating: 0, count: side * 4)
            // Below the dome's middle for the shade, above it for the light, where the light changes little along a row.
            DeepLayer.ciContext.render(lit, toBitmap: &row, rowBytes: side * 16, bounds: CGRect(x: 0, y: strength > 0 ? side * 3 / 4 : side / 4, width: side, height: 1),
                                       format: .RGBAf, colorSpace: nil)
            let steps = (30..<98).map { row[($0 + 1) * 4] - row[$0 * 4] }
            #expect((steps.max() ?? 1) < 0.08 && (steps.min() ?? -1) > -0.02, "Strength \(strength): steps \(steps.min() ?? 0) to \(steps.max() ?? 0)")
        }
    }

    /// What is blown to white in the photo was brighter than white where it was lit: in the shade it stays light, rather than
    /// as gray as the shade makes everything else.
    @Test func whatIsBlownStaysLightInTheShade() throws {
        let shape = dome(), shade = settings(strength: 0, shadows: 100)
        let white = mean(try levels(Relighting.lit(gray(1), coverage: nil, shape: shape, settings: shade, light: fromLeft)), x: 0.68, y: 0.45) / 255
        let middle = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: shade, light: fromLeft)), x: 0.68, y: 0.45) / 127.5
        #expect(white > middle * 1.4, "white keeps \(white) of its light, gray \(middle)")
    }

    /// Between loose hairs, and in its soft edge, the subject's mask holds some of the scene behind them: near its outline what is
    /// of that scene's color is left unlit, and hair of another color is lit. Where the hair is of the scene's color itself it is lit
    /// too, but for dark hair before a dark scene, which would end in the light where the mask does.
    @Test func theSceneBetweenHairsIsNotLit() throws {
        let width = 64, disc = disc(64), extent = CGRect(x: 0, y: 0, width: side, height: side)
        /// How much brighter what is at `level` gets, where the mask covers it as much as `covered`, near the outline of hair at
        /// `hair` against a scene as bright as `scene`; nothing, for a cut-out.
        func change(_ level: CGFloat, hair: Float, against scene: Float, covered: CGFloat = 1) throws -> Float {
            let colors = disc.flatMap { [Float](repeating: pow($0 > 0 ? hair : scene, 2.2), count: 3) }
            let shape = Relighting.surface(width: width, height: width, depth: nil, subject: disc, faces: [], subjectOnly: true, colors: colors)
            let image = gray(level), mask = CIImage(color: CIColor(red: covered, green: covered, blue: covered)).cropped(to: extent)
            let lit = try levels(Relighting.lit(image, coverage: mask, shape: shape, settings: settings(strength: 100), light: fromLeft))
            return mean(lit, x: 0.2, y: 0.47, size: 0.04) - mean(try levels(image), x: 0.2, y: 0.47, size: 0.04)
        }
        let behind = try change(0.2, hair: 0.4, against: 0.2), hair = try change(0.4, hair: 0.4, against: 0.2)
        #expect(behind < 4 && hair > 15, "the scene by \(behind), hair by \(hair)")
        let same = try change(0.4, hair: 0.4, against: 0.4)
        #expect(same > hair - 3, "hair of the scene's color by \(same), of another by \(hair)")
        let hazy = try change(0.4, hair: 0.4, against: 0.4, covered: 0.5), clear = try change(0.4, hair: 0.4, against: 0, covered: 0.5)
        #expect(hazy < clear / 3, "in the mask's soft edge by \(hazy), with nothing behind it by \(clear)")
        let dark = try change(0.04, hair: 0.04, against: 0.04), cutOut = try change(0.04, hair: 0.04, against: 0)
        #expect(cutOut > dark + 1.5, "dark hair with nothing behind it by \(cutOut), against a dark scene by \(dark)")
    }

    /// A face, and a coat, of the color of the wall behind it takes a colored lamp's light as it does before any other wall, up to
    /// its outline: it isn't left in patches of its own color.
    @Test func aColoredLampLightsWhatIsTheColorOfTheWallBehindIt() throws {
        let width = 64, disc = disc(64), extent = CGRect(x: 0, y: 0, width: side, height: side)
        let skin = SIMD3<Float>(0.72, 0.6, 0.52)
        func lit(wall: SIMD3<Float>, faces: [CGRect]) throws -> [Float] {
            let colors = disc.flatMap { covered -> [Float] in
                let color = covered > 0 ? skin : wall
                return [pow(color.x, 2.2), pow(color.y, 2.2), pow(color.z, 2.2)]
            }
            let shape = Relighting.surface(width: width, height: width, depth: nil, subject: disc, faces: faces, subjectOnly: true, colors: colors)
            var look = settings(strength: 90)
            look.color = AdjustmentColor(red: 0.15, green: 0.35, blue: 1)
            let image = CIImage(color: CIColor(red: CGFloat(skin.x), green: CGFloat(skin.y), blue: CGFloat(skin.z))).cropped(to: extent)
            var values = [Float](repeating: 0, count: side * side * 4)
            DeepLayer.ciContext.render(try Relighting.lit(image, coverage: nil, shape: shape, settings: look, light: fromLeft),
                                       toBitmap: &values, rowBytes: side * 16, bounds: extent, format: .RGBAf, colorSpace: nil)
            // What lies inside the outline.
            return values.indices.filter { index in
                let x = Float(index / 4 % side) + 0.5 - Float(side) / 2, y = Float(index / 4 / side) + 0.5 - Float(side) / 2
                return index % 4 < 3 && hypot(x, y) < Float(side) * 0.28
            }.map { values[$0] * 255 }
        }
        for faces in [[CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)], []] {
            let other = try lit(wall: SIMD3(0.2, 0.35, 0.25), faces: faces), same = try lit(wall: skin, faces: faces)
            let most = zip(other, same).map { abs($0 - $1) }.max() ?? 255
            #expect(most < 3, "\(faces.count) faces: up to \(most) levels apart")
        }
    }

    /// Two lamps, a warm one on the left and a cool one on the right, each tint the side facing it; the middle sees both.
    @Test func eachLampLightsAndTintsTheSideFacingIt() throws {
        let shape = dome()
        var both = settings()
        both.lamps = [RelightLamp(height: 0, falloff: 0, strength: 65, shadows: 65, color: AdjustmentColor(red: 1, green: 0.45, blue: 0.12)),
                      RelightLamp(height: 0, falloff: 0, strength: 65, shadows: 65, color: AdjustmentColor(red: 0.2, green: 0.5, blue: 1))]
        let lit = try Relighting.lit(gray(), coverage: nil, shape: shape, settings: both, lights: [fromLeft, fromRight])
        let image = try PixelAdjust.render(lit, width: side, height: side, isMask: false)
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func channel(_ index: Int, _ x: Double) -> Float {
            let x0 = Int(x * Double(side)), y0 = Int(0.45 * Double(side)), span = max(1, Int(10.0))
            var sum: Float = 0
            for row in y0..<(y0 + span) { for column in x0..<(x0 + span) { sum += Float(bytes[(row * side + column) * 4 + index]) } }
            return sum / Float(span * span)
        }
        #expect(channel(0, 0.22) > channel(2, 0.22) + 3, "left flank, facing the warm lamp: red \(channel(0, 0.22)), blue \(channel(2, 0.22))")
        #expect(channel(2, 0.68) > channel(0, 0.68) + 3, "right flank, facing the cool lamp: red \(channel(0, 0.68)), blue \(channel(2, 0.68))")
    }

    /// Where no lamp reaches, the picture darkens to what the darkest lamp's Shadows says and no further: three lamps on
    /// one side don't add their shadows up past black.
    @Test func lampsTogetherDarkenNoFurtherThanTheDarkestOne() throws {
        let shape = dome()
        var three = settings(strength: 0, shadows: 100)
        three.lamps = [three.lamps[0], three.lamps[0], three.lamps[0]]
        for index in three.lamps.indices { three.lamps[index].id = UUID() }
        let lit = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: three, lights: [fromLeft, fromLeft, fromLeft]))
        let plain = try levels(gray())
        let floor = (plain.min() ?? 0) * Float(1 - Relighting.fullShadow)
        #expect((lit.min() ?? 0) > floor - 1.5, "darkest \(lit.min() ?? 0), Shadows 100 leaves \(floor)")
        #expect(mean(lit, x: 0.68, y: 0.45) < mean(plain, x: 0.68, y: 0.45) - 30, "still in shadow")
    }

    /// A lamp with neither Strength nor Shadows lights nothing, skin included: adding one leaves the picture as it was.
    @Test func aLampTurnedAllTheWayDownChangesNothing() throws {
        let shape = dome(), skin = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
        var one = settings()
        one.skin = 100
        var two = one
        two.lamps.append(RelightLamp(height: 0, falloff: 0, strength: 0, shadows: 0))
        let alone = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: one, lights: [fromLeft], skin: skin))
        let both = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: two, lights: [fromLeft, fromRight], skin: skin))
        let most = zip(alone, both).map { abs($0 - $1) }.max() ?? 0
        #expect(most < 1, "differs by up to \(most)")
    }

    /// There is always a lamp, as the panel and the light itself count on.
    @Test func settingsKeepAtLeastOneLamp() {
        var none = RelightSettings()
        none.lamps = []
        none.flatten = 50
        #expect(none.normalized.lamps.count == 1)
    }

    /// Up to three lamps light at once; a fourth is dropped, and a new one starts across from the last in a cool color
    /// with no place yet.
    @Test func settingsKeepUpToThreeLampsAndAddThemCool() {
        var limited = RelightSettings()
        limited.lamps = [RelightLamp(), RelightLamp(), RelightLamp(), RelightLamp()]
        #expect(limited.normalized.lamps.count == 3)
        var one = RelightSettings()
        one.lamps[0].position = CGPoint(x: 10, y: 20)
        let fresh = one.nextLamp
        #expect(fresh.position == nil && fresh.id != one.lamps[0].id)
        #expect(fresh.color.blue > fresh.color.red, "a cool light: \(fresh.color)")
        #expect(fresh.strength == one.lamps[0].strength)
        one.lamps.append(fresh)
        let warm = one.applying(.warm)
        #expect(warm.lamps.count == 2 && warm.lamps.allSatisfy { $0.color.red > $0.color.blue }, "every lamp takes the preset")
        #expect(warm.lamps[0].position == CGPoint(x: 10, y: 20), "the lamps keep their places")
    }

    /// The light's color is the light's own: a warm one leaves what faces it, and the top of the dome that faces the
    /// camera, redder than blue; a white one leaves the gray as it was.
    @Test func theLightsColorTintsWhatItLights() throws {
        let shape = dome()
        func rendered(_ settings: RelightSettings) throws -> (Int, Double, Double) -> Float {
            let lit = try Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings, light: fromLeft)
            let image = try PixelAdjust.render(lit, width: side, height: side, isMask: false)
            let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            let pixels = Array(UnsafeBufferPointer(start: bytes, count: self.side * self.side * 4))
            return { index, x, y in
                let x0 = Int(x * Double(self.side)), y0 = Int(y * Double(self.side)), span = max(1, Int(10.0))
                var sum: Float = 0
                for row in y0..<(y0 + span) { for column in x0..<(x0 + span) { sum += Float(pixels[(row * self.side + column) * 4 + index]) } }
                return sum / Float(span * span)
            }
        }
        var warm = settings()
        warm.color = AdjustmentColor(red: 1, green: 0.45, blue: 0.12)
        let tinted = try rendered(warm)
        let white = try rendered(settings())
        let litRed = tinted(0, 0.22, 0.45), litBlue = tinted(2, 0.22, 0.45)
        #expect(litRed > litBlue + 6, "warm light on the lit flank: red \(litRed), blue \(litBlue)")
        let topRed = tinted(0, 0.45, 0.45), topBlue = tinted(2, 0.45, 0.45)
        #expect(topRed > topBlue + 6, "warm light on the camera-facing top: red \(topRed), blue \(topBlue)")
        let whiteRed = white(0, 0.45, 0.45), whiteBlue = white(2, 0.45, 0.45)
        #expect(abs(whiteRed - whiteBlue) < 1.5, "a white light leaves it gray: red \(whiteRed), blue \(whiteBlue)")
    }

    /// The lamp's rays fan out from where it stands: a lamp close to the picture (Height 0) throws them wide, so the
    /// far side of the dome turns away from it, while one far off (Height 100) lights almost evenly.
    @Test func aLampCloseToThePictureFansItsRaysWiderThanOneFarOff() throws {
        let shape = dome()
        let lamp = CGPoint(x: 0.15, y: 0.45)
        let near = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(height: 0), light: lamp)), x: 0.72, y: 0.45)
        let far = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(height: 100), light: lamp)), x: 0.72, y: 0.45)
        #expect(near < far - 6, "near \(near), far \(far)")
    }

    /// Falloff fades the light's change with distance across the picture: what is far from the lamp brightens and
    /// darkens less, nearer to how it was, while what is right under it changes as it did; and it never darkens the
    /// picture as a whole, so a flat place far from the lamp stays about as it was.
    @Test func aLightThatFallsOffChangesWhatIsFarFromItLess() throws {
        let shape = dome()
        let lamp = CGPoint(x: 0.15, y: 0.45)
        let plain = try levels(gray())
        let even = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(height: 30, falloff: 0, shadows: 100), light: lamp))
        let falling = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(height: 30, falloff: 100, shadows: 100), light: lamp))
        let nearEven = mean(even, x: 0.2, y: 0.45), nearFalling = mean(falling, x: 0.2, y: 0.45)
        #expect(abs(nearEven - nearFalling) < 10, "under the lamp: \(nearEven) even, \(nearFalling) falling")
        // The dome's far side, turned away from the lamp: darkened with no falloff, much less with it.
        let unlit = mean(plain, x: 0.75, y: 0.45), farEven = mean(even, x: 0.75, y: 0.45), farFalling = mean(falling, x: 0.75, y: 0.45)
        #expect(farEven < unlit - 10, "turned away, with no falloff: \(farEven), unlit \(unlit)")
        #expect(abs(farFalling - unlit) < abs(farEven - unlit) - 10, "far from it: \(farEven) even, \(farFalling) falling, unlit \(unlit)")
        // Flat and far from the lamp: about as it was.
        let flatEven = mean(even, x: 0.9, y: 0.9, size: 0.05), flatFalling = mean(falling, x: 0.9, y: 0.9, size: 0.05)
        #expect(abs(flatFalling - mean(plain, x: 0.9, y: 0.9, size: 0.05)) < 4, "flat and far: \(flatEven) even, \(flatFalling) falling")
    }

    /// The lamp starts above and to the left of the subject, `startReach` longer sides from its middle (further for a
    /// subject bigger than that), inside the picture; without a subject it stands at `defaultLight`.
    @Test func theLampStartsAboveAndToTheLeftOfTheSubject() {
        let bounds = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.3)
        let light = Relighting.startingLight(subject: bounds, width: 600, height: 400)
        #expect(light.x < bounds.midX && light.y < bounds.midY, "up and to the left: \(light)")
        let across = bounds.midX - light.x, along = (bounds.midY - light.y) * (400.0 / 600)
        #expect(abs(hypot(across, along) - Relighting.startReach) < 0.01, "reach \(hypot(across, along))")
        #expect(light.x >= 0.03 && light.x <= 0.97 && light.y >= 0.03 && light.y <= 0.97)
        let big = Relighting.startingLight(subject: CGRect(x: 0.1, y: 0.1, width: 0.9, height: 0.9), width: 600, height: 400)
        #expect(big.x < 0.55 && big.y < 0.55, "a big subject: still up and to the left: \(big)")
        #expect(hypot(0.55 - big.x, (0.55 - big.y) * (400.0 / 600)) > Relighting.startReach + 0.1, "pushed further out: \(big)")
        #expect(Relighting.startingLight(subject: nil, width: 600, height: 400) == Relighting.defaultLight)
    }

    /// The subject's bounds are read from its mask as a unit rect, rows running down; a mask with nothing lit has none.
    @Test func theSubjectBoundsAreReadFromItsMask() throws {
        let width = 100, height = 80
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        // Drawn from the bottom: rows 50..69 of 80, which are rows 10..29 running down.
        context.fill(CGRect(x: 20, y: 50, width: 30, height: 20))
        let mask = try #require(context.makeImage())
        let bounds = try #require(Relighting.subjectBounds(of: mask))
        #expect(abs(bounds.minX - 0.20) < 0.011 && abs(bounds.maxX - 0.50) < 0.011, "across: \(bounds)")
        #expect(abs(bounds.minY - 0.125) < 0.013 && abs(bounds.maxY - 0.375) < 0.013, "down: \(bounds)")
        let empty = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        empty.setFillColor(gray: 0, alpha: 1)
        empty.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let emptyMask = try #require(empty.makeImage())
        #expect(Relighting.subjectBounds(of: emptyMask) == nil)
        // Of a layer ten times the mask, reaching past a 400 × 300 canvas on every side, with the subject's middle on it:
        // the lamp starts on the canvas, not up and to the left of it where the layer goes on.
        let canvas = CGRect(x: 0, y: 0, width: 400, height: 300)
        let mapping = CGAffineTransform(a: 10, b: 0, c: 0, d: 10, tx: -150, ty: -50)
        let place = try #require(Relighting.startingPlace(beside: mask, width: width, height: height, mapping: mapping, in: canvas))
        #expect(canvas.insetBy(dx: 8, dy: 8).contains(place), "\(place)")
        #expect(Relighting.startingPlace(beside: emptyMask, width: 8, height: 8, mapping: .identity, in: canvas) == nil)
    }

    /// The presets are looks the sliders start from: each is already normalized, keeps the lamp where it stands, and reads
    /// back as that preset until something else is changed; Warm Light is warm, and Sculpted Portrait darkens more than
    /// the plain light.
    @Test func thePresetsSetTheSlidersAndKeepTheLampWhereItIs() {
        let lamp = CGPoint(x: 120, y: 80)
        var settings = RelightSettings()
        settings.position = lamp
        for preset in RelightSettings.Preset.allCases {
            let applied = settings.applying(preset)
            #expect(applied == applied.normalized)
            #expect(applied.position == lamp, "\(preset) moved the lamp")
            #expect(applied.preset == preset, "\(preset) read back as \(String(describing: applied.preset))")
        }
        #expect(settings.applying(.natural) == settings.normalized, "the plain look is the defaults")
        #expect(settings.applying(.warm).color.red > settings.applying(.warm).color.blue, "warm light is warm")
        #expect(settings.applying(.sculpted).shadows > settings.applying(.natural).shadows)
        #expect(settings.applying(.subjectOnly).subjectOnly && settings.applying(.subjectOnly).falloff > settings.applying(.natural).falloff)
        var changed = settings.applying(.sculpted)
        changed.strength += 1
        #expect(changed.preset == nil, "something else changed: no preset")
    }

    /// Sculpted Portrait looks its name beside the plain light, not only by its numbers: with the lamp in the same place, the
    /// side turned from it is far darker, and the side facing it no darker.
    @Test func sculptedPortraitShadesTheFarSideFarMore() throws {
        let shape = dome()
        func flanks(_ preset: RelightSettings.Preset) throws -> (near: Float, far: Float) {
            var look = settings().applying(preset)
            look.skin = 0
            let lit = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: look, light: CGPoint(x: 0.15, y: 0.15)))
            return (mean(lit, x: 0.27, y: 0.27), mean(lit, x: 0.63, y: 0.63))
        }
        let natural = try flanks(.natural), sculpted = try flanks(.sculpted)
        #expect(sculpted.far < natural.far - 25 && sculpted.near > natural.near - 2, "natural \(natural), sculpted \(sculpted)")
    }

    /// The Edge control grows or shrinks the subject's mask past its outline and softens the boundary as it moves; at 0
    /// the mask is the one the subject mask made.
    @Test func theEdgeGrowsOrShrinksTheSubjectMask() throws {
        let width = 512
        let context = try #require(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8, bytesPerRow: width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: width))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 192, y: 192, width: 128, height: 128))
        let mask = try #require(context.makeImage())
        let extent = CGRect(x: 0, y: 0, width: width, height: width)
        func coverage(_ edge: Double) throws -> [Float] {
            let rendered = try PixelAdjust.render(Relighting.coverage(of: mask, in: extent, edge: edge), width: width, height: width, isMask: true)
            return try GuidedMatte.levels(of: rendered, width: width, height: width)
        }
        func at(_ levels: [Float], _ x: Int, _ y: Int) -> Float { levels[y * width + x] }
        let plain = try coverage(0)
        let grown = try coverage(100)
        let shrunk = try coverage(-100)
        #expect(at(plain, 188, 256) < 0.01 && at(plain, 256, 256) > 0.99, "the mask as it was: \(at(plain, 188, 256)), \(at(plain, 256, 256))")
        #expect(at(grown, 188, 256) > 0.2, "grown past the outline: \(at(grown, 188, 256))")
        #expect(at(grown, 8, 8) < 0.02, "far from the subject: \(at(grown, 8, 8))")
        #expect(at(shrunk, 196, 256) < 0.6, "pulled in from the outline: \(at(shrunk, 196, 256))")
        #expect(at(shrunk, 256, 256) > 0.95, "its middle stands: \(at(shrunk, 256, 256))")
        #expect(grown.reduce(0, +) > plain.reduce(0, +) && shrunk.reduce(0, +) < plain.reduce(0, +))
    }

    /// The panel's Direction turns the lamp round the middle of the picture at the radius it stands at, and reads back
    /// the same angle: 0° to the right, 90° above (rows run down), 180° to the left.
    @Test func theDirectionTurnsTheLampRoundTheMiddle() {
        let center = CGPoint(x: 200, y: 150)
        let right = Relighting.light(degrees: 0, around: center, radius: 80)
        #expect(abs(right.x - 280) < 0.001 && abs(right.y - 150) < 0.001)
        let above = Relighting.light(degrees: 90, around: center, radius: 80)
        #expect(abs(above.x - 200) < 0.001 && abs(above.y - 70) < 0.001, "above is up, rows running down: \(above)")
        let left = Relighting.light(degrees: 180, around: center, radius: 80)
        #expect(abs(left.x - 120) < 0.001 && abs(left.y - 150) < 0.001)
        for degrees in [-150.0, -20, 0, 35, 90, 135, 180] {
            let light = Relighting.light(degrees: degrees, around: center, radius: 80)
            let back = Relighting.degrees(of: light, around: center)
            #expect(abs(back - degrees) < 0.001, "\(degrees) came back \(back)")
            #expect(abs(hypot(light.x - center.x, light.y - center.y) - 80) < 0.001)
        }
        #expect(Relighting.degrees(of: center, around: center) == 135 && Relighting.degrees(of: nil, around: center) == 135)
    }

    /// The depth's slopes turn the surface as much as Depth says: the side of a ridge coming nearer to the right faces left,
    /// so a lamp on the left brightens it and one on the right darkens it; at Depth 0 it lies flat.
    @Test func theDepthTurnsTheSurface() throws {
        let width = 32
        let ridge = (0..<(width * width)).map { 1 - abs(Float($0 % width) / Float(width - 1) - 0.5) * 2 }
        let shape = Relighting.surface(width: width, height: width, depth: ridge, subject: nil, faces: [], subjectOnly: false)
        let level = Relighting.surface(width: width, height: width, depth: nil, subject: nil, faces: [], subjectOnly: false)
        func lit(_ shape: Relighting.Shape, depth: Double, _ light: CGPoint) throws -> Float {
            mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(depth: depth), light: light)), x: 0.25, y: 0.45)
        }
        let plain = mean(try levels(gray()), x: 0.25, y: 0.45)
        let litLeft = try lit(shape, depth: 100, fromLeft), litRight = try lit(shape, depth: 100, fromRight)
        #expect(litLeft > plain + 3 && litRight < plain - 3, "from the left \(litLeft), from the right \(litRight), unlit \(plain)")
        let flat = try lit(shape, depth: 0, fromLeft), bare = try lit(level, depth: 0, fromLeft)
        #expect(abs(flat - bare) < 0.5, "Depth 0: \(flat), with nothing there \(bare)")
    }

    /// Each face is a dome of its own, rising toward its middle; with no face and no subject, nothing is rounded.
    @Test func facesAreRounded() {
        let width = 64
        let face = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let shape = Relighting.surface(width: width, height: width, depth: nil, subject: nil, faces: [face], subjectOnly: true)
        func slope(_ x: Int, _ y: Int) -> (Float, Float) { (shape.slopes[(y * width + x) * 4 + 2], shape.slopes[(y * width + x) * 4 + 3]) }
        #expect(slope(20, 32).0 > 0.1 && slope(44, 32).0 < -0.1, "rising toward the middle across: \(slope(20, 32)), \(slope(44, 32))")
        #expect(slope(32, 18).1 > 0.1 && slope(32, 46).1 < -0.1, "and down, rows running down: \(slope(32, 18)), \(slope(32, 46))")
        let bare = Relighting.surface(width: width, height: width, depth: nil, subject: nil, faces: [], subjectOnly: true)
        #expect(bare.slopes.allSatisfy { $0 == 0 })
        // Cheek to cheek, two faces meet without a crease that the light would show as a line.
        let pair = Relighting.surface(width: 128, height: 128, depth: nil, subject: nil,
                                      faces: [CGRect(x: 0.1, y: 0.3, width: 0.4, height: 0.4), CGRect(x: 0.5, y: 0.3, width: 0.4, height: 0.4)], subjectOnly: true)
        let across = (0..<128).map { pair.slopes[(64 * 128 + $0) * 4 + 2] }, turns = zip(across, across.dropFirst()).map { abs($0 - $1) }
        #expect((turns[54..<74].max() ?? 1) <= (turns.max() ?? 0) * 0.8, "\(turns[54..<74].max() ?? 1) between them, \(turns.max() ?? 0) at most")
    }

    /// What the depth gets wrong on a face doesn't leave a dark smudge on it: neither an ear lobe taken for nearer than the
    /// cheek beside it, nor a small hole in the cheek itself, which the drawing out of the face's features would deepen. What
    /// is as wide as a nose still turns the light.
    @Test func aStepOrAHoleInTheDepthOfAFaceLeavesNoSmudge() throws {
        let width = 160, face = CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6)
        /// How light a head turned halfway from its lamp is, with a round part of it `nearer` than the rest: at `at`, `reach`
        /// from its middle to its rim.
        func lit(nearer: Float, at: SIMD2<Float> = SIMD2(0.25, 0.55), reach: Float = 0.04) throws -> [Float] {
            let head = (0..<(width * width)).map { index -> Float in
                let x = (Float(index % width) + 0.5) / Float(width) - 0.5, y = (Float(index / width) + 0.5) / Float(width) - 0.5
                return hypot(x / 0.3, y / 0.42) < 1 ? 1 : 0
            }
            let depth = (0..<(width * width)).map { index -> Float in
                let x = Float(index % width) / Float(width), y = Float(index / width) / Float(width)
                return head[index] * (0.75 + (hypot(x - at.x, y - at.y) < reach ? nearer : 0))
            }
            let shape = Relighting.surface(width: width, height: width, depth: depth, subject: head, faces: [face], subjectOnly: true)
            return try levels(Relighting.lit(gray(0.7, side: width), coverage: nil, shape: shape,
                                             settings: settings(height: 15, falloff: 20, depth: 60, roundness: 60, strength: 65, shadows: 65), light: CGPoint(x: 0.1, y: 0.1)), side: width)
        }
        let even = try lit(nearer: 0)
        /// By how many levels the light is lower than on the same head without that part, where it is so most.
        func darkest(_ lit: [Float]) -> Float { zip(even, lit).map { $0 - $1 }.max() ?? 0 }
        let lobe = try darkest(lit(nearer: 0.15))
        #expect(lobe < 32, "\(lobe) levels darker beside the lobe")
        let hole = try darkest(lit(nearer: -0.16, at: SIMD2(0.6, 0.56), reach: 0.02))
        #expect(hole < 4, "\(hole) levels darker at the hole")
        let nose = try darkest(lit(nearer: 0.1, at: SIMD2(0.5, 0.52), reach: 0.06))
        #expect(nose > 8, "\(nose) levels darker on a nose's far side")
    }

    /// A head seen from the front, 160 places wide, as the depth has it: nearest at its middle and falling away all round. `sunk`,
    /// how much deeper it is at the mouth, whose outline is `lips`.
    private static let headWidth = 160, headFace = CGRect(x: 0.28, y: 0.25, width: 0.44, height: 0.5)
    private static let lips = (0..<14).map { index -> CGPoint in
        let turn = Double(index) / 14 * 2 * .pi
        return CGPoint(x: 0.5 + 0.1 * cos(turn), y: 0.66 + 0.045 * sin(turn))
    }
    private func head(sunk: Float = 0) -> (depth: [Float], subject: [Float]) {
        let places = (0..<(Self.headWidth * Self.headWidth)).map {
            SIMD2((Float($0 % Self.headWidth) + 0.5) / Float(Self.headWidth), (Float($0 / Self.headWidth) + 0.5) / Float(Self.headWidth))
        }
        let round = places.map { place -> Float in
            let x = (place.x - 0.5) / 0.3, y = (place.y - 0.5) / 0.4
            return x * x + y * y
        }
        let depth = zip(places, round).map { place, r -> Float in
            let x = (place.x - 0.5) / 0.1, y = (place.y - 0.66) / 0.045
            return max(0, 1 - r).squareRoot() * 0.6 + 0.2 - sunk * min(1, max(0, 1.3 - x * x - y * y))
        }
        return (depth, round.map { $0 < 1 ? 1 : 0 })
    }
    /// How light the gray head over `shape` is under Sculpted Portrait, its lamp above and to the left.
    private func sculpted(_ shape: Relighting.Shape) throws -> [Float] {
        var look = settings().applying(.sculpted)
        look.skin = 0
        return try levels(Relighting.lit(gray(0.7, side: Self.headWidth), coverage: nil, shape: shape, settings: look, light: CGPoint(x: 0.1, y: 0.1)),
                          side: Self.headWidth)
    }
    /// The levels of the places within `reach` lip widths and heights of the mouth's middle.
    private func atTheMouth(_ lit: [Float], reach: Float = 0.9) -> [Float] {
        lit.indices.filter {
            let x = ((Float($0 % Self.headWidth) + 0.5) / Float(Self.headWidth) - 0.5) / 0.1
            let y = ((Float($0 / Self.headWidth) + 0.5) / Float(Self.headWidth) - 0.66) / 0.045
            return x * x + y * y < reach * reach
        }.map { lit[$0] }
    }

    /// An open mouth, which the depth sees as a hole in the face, isn't lit as one: next to none of its teeth and lips lie in deep
    /// shade, and each stays near the light it has on the same head with its mouth closed.
    @Test func anOpenMouthIsNotLitAsAHole() throws {
        func mouth(_ sunk: Float) throws -> [Float] {
            let head = head(sunk: sunk)
            return atTheMouth(try sculpted(Relighting.surface(width: Self.headWidth, height: Self.headWidth, depth: head.depth, subject: head.subject,
                                                              faces: [Self.headFace], mouths: [Self.lips], subjectOnly: true)))
        }
        let closed = try mouth(0), deep = Float(0.7 * 255 * 2 / 3)
        for sunk in [0.1, 0.2] as [Float] {
            let open = try mouth(sunk)
            let shaded = Float(open.filter { $0 < deep }.count) / Float(open.count)
            #expect(shaded < 0.1, "\(sunk) deep: \(shaded) of the mouth in deep shade")
            let darker = zip(closed, open).map { $0 - $1 }.max() ?? 0
            #expect(darker < 50, "\(sunk) deep: up to \(darker) levels darker than closed")
        }
    }

    /// Lips face about where the face does: a lamp above leaves them light, though the depth and the dome under the face both fall
    /// away toward the chin, while the cheek turned from the lamp stays dark.
    @Test func aMouthIsNotTurnedFromALampAbove() throws {
        let head = head()
        let lit = try sculpted(Relighting.surface(width: Self.headWidth, height: Self.headWidth, depth: head.depth, subject: head.subject,
                                                  faces: [Self.headFace], mouths: [Self.lips], subjectOnly: true))
        let mouth = mean(lit, x: 0.48, y: 0.64, size: 0.04, side: Self.headWidth), cheek = mean(lit, x: 0.66, y: 0.56, size: 0.04, side: Self.headWidth)
        let unlit = Float(0.7 * 255)
        #expect(mouth > unlit - 25, "mouth \(mouth), unlit \(unlit)")
        #expect(cheek < unlit - 45, "far cheek \(cheek), unlit \(unlit)")
    }

    /// Hair that hangs beside a cheek may be loose, as near the face's middle as it is; the cheek, and a brow with skin all round
    /// it, aren't hair.
    @Test func hairBesideACheekMayBeLooseAndTheFaceIsNot() {
        let width = 100, disc = disc(100), face = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        /// How loose the hair at (`x`, `y`) may be, with skin where `isSkin` says.
        func looseness(_ x: Float, _ y: Float, _ isSkin: (Float, Float) -> Bool) -> Float {
            let skin = disc.indices.map { i -> Float in
                disc[i] > 0 && isSkin((Float(i % width) + 0.5) / Float(width), (Float(i / width) + 0.5) / Float(width)) ? 1 : 0
            }
            let shape = Relighting.surface(width: width, height: width, depth: nil, subject: disc, faces: [face], skin: skin, subjectOnly: true,
                                           colors: disc.flatMap { [Float](repeating: $0 > 0 ? 0.1 : 0.4, count: 3) })
            return shape.hair[(Int(y * Float(width)) * width + Int(x * Float(width))) * 4 + 3]
        }
        let hair = looseness(0.22, 0.5) { x, _ in x > 0.35 }, cheek = looseness(0.22, 0.5) { _, _ in true }
        let brow = looseness(0.75, 0.5) { x, y in !(abs(x - 0.72) < 0.06 && abs(y - 0.5) < 0.03) }
        #expect(hair > 0.5 && cheek == 0 && brow < hair / 3, "hair \(hair), cheek \(cheek), brow \(brow)")
    }

    /// Without a depth the dome alone doesn't leave the lips and the chin in the shade of a lamp above either: it falls away toward
    /// the chin half as much as it rises to the brow, and less at the mouth, while it turns as much to either side.
    @Test func withoutADepthAFaceFallsLittleTowardItsChin() throws {
        let width = Self.headWidth, subject = head().subject
        func surface(_ mouths: [[CGPoint]]) -> Relighting.Shape {
            Relighting.surface(width: width, height: width, depth: nil, subject: nil, faces: [Self.headFace], mouths: mouths, subjectOnly: true)
        }
        let shape = surface([]), eased = surface([Self.lips])
        func slope(_ shape: Relighting.Shape, _ x: Float, _ y: Float) -> SIMD2<Float> {
            let at = (Int(y * Float(width)) * width + Int(x * Float(width))) * 4
            return SIMD2(shape.slopes[at + 2], shape.slopes[at + 3])
        }
        let brow = slope(shape, 0.5, 0.36).y, chin = slope(shape, 0.5, 0.64).y
        #expect(brow > 0.1 && chin < 0 && -chin < brow * 0.6, "up to the brow \(brow), down to the chin \(chin)")
        #expect(abs(slope(shape, 0.36, 0.5).x + slope(shape, 0.64, 0.5).x) < 0.03, "as far to either side")
        #expect(slope(eased, 0.5, 0.66).y > slope(shape, 0.5, 0.66).y * 0.7, "the mouth turns less")
        let lit = try sculpted(Relighting.surface(width: width, height: width, depth: nil, subject: subject, faces: [Self.headFace],
                                                  mouths: [Self.lips], subjectOnly: true))
        let mouth = mean(lit, x: 0.48, y: 0.64, size: 0.04, side: width), cheek = mean(lit, x: 0.66, y: 0.56, size: 0.04, side: width)
        #expect(mouth > Float(0.7 * 255) - 25 && cheek < mouth - 20, "mouth \(mouth), far cheek \(cheek)")
    }

    /// The faces the surface is rounded by are those found with their features, whose boxes are as wide in a preview as in the full
    /// image; one that goes on past the picture has no edges in it to turn away.
    @Test func theFacesRoundedAreThoseFoundWithTheirFeatures() throws {
        let context = try BrushRaster.context(width: 400, height: 200, mask: false)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let plain = try #require(context.makeImage())
        func face(_ box: CGRect) -> FaceLandmarks {
            FaceLandmarks(bounds: box, leftEye: [], rightEye: [], leftBrow: [], rightBrow: [], nose: [], outerLips: [], contour: [],
                          innerLips: [], leftPupil: nil, rightPupil: nil, yaw: 0)
        }
        let boxes = Relighting.faceBoxes(in: plain, found: [face(CGRect(x: 100, y: 40, width: 80, height: 80)), face(CGRect(x: 90, y: -30, width: 240, height: 240))])
        #expect(boxes == [CGRect(x: 0.25, y: 0.2, width: 0.2, height: 0.4)], "\(boxes)")
    }

    /// Over a face the depth counts as the model gave it. Pulled onto the photo's edges it takes on what is dark and light there, and
    /// a beard round a mouth would stand out of the face; off the faces, those edges are what it is pulled there for.
    @Test func aFaceIsLitByItsShapeAndNotByItsTones() throws {
        let head = head(), width = Self.headWidth
        let bearded = head.depth.indices.map { index -> Float in
            let x = ((Float(index % width) + 0.5) / Float(width) - 0.5) / 0.1, y = ((Float(index / width) + 0.5) / Float(width) - 0.66) / 0.045
            let r = x * x + y * y
            return head.depth[index] + (r > 1.2 && r < 5 ? 0.1 : 0)
        }
        func surface(_ depth: [Float], own: [Float]?, faces: [CGRect]) -> Relighting.Shape {
            Relighting.surface(width: width, height: width, depth: depth, ownDepth: own, subject: head.subject, faces: faces, subjectOnly: true)
        }
        /// How much a beard shows at most, in levels against the head without one.
        func shows(own: [Float]?) throws -> Float {
            let clean = try atTheMouth(sculpted(surface(head.depth, own: nil, faces: [Self.headFace])), reach: 2.4)
            let lit = try atTheMouth(sculpted(surface(bearded, own: own, faces: [Self.headFace])), reach: 2.4)
            return zip(clean, lit).map { abs($0 - $1) }.max() ?? 0
        }
        let pulled = try shows(own: nil), own = try shows(own: head.depth)
        #expect(pulled > 60 && own < pulled / 2, "by the pulled depth \(pulled), by the model's own \(own)")
        #expect(surface(bearded, own: head.depth, faces: []).slopes == surface(bearded, own: nil, faces: []).slopes, "no face: the depth as it was")
    }

    /// With Subject Only off, the scene behind the subject is lit by its own depth: the step from the subject down to it
    /// slopes nowhere on its side, or a line would run round the subject.
    @Test func theSceneBehindTheSubjectIsLitByItsOwnDepth() {
        let width = 64, disc = disc(width)
        let shape = Relighting.surface(width: width, height: width, depth: disc, subject: disc, faces: [], subjectOnly: false)
        let steepest = (0..<(width * width)).filter { disc[$0] == 0 }.map { hypot(shape.slopes[$0 * 4], shape.slopes[$0 * 4 + 1]) }.max() ?? 1
        #expect(steepest < 0.02, "\(steepest)")
    }

    /// Where the coverage is black the photo stays as it was, to the level.
    @Test func whatIsNotCoveredStaysAsItWas() throws {
        let shape = dome()
        let half = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: side / 2, height: side))
            .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: side, height: side)))
        let lit = try levels(Relighting.lit(gray(), coverage: half, shape: shape, settings: settings(), light: fromRight))
        let original = try levels(gray())
        // The right half, uncovered, though the lamp is on the right and the dome's right side faces it.
        for row in 0..<side { for column in (side / 2 + 1)..<side { #expect(lit[row * side + column] == original[row * side + column]) } }
        #expect(mean(lit, x: 0.25, y: 0.45) < mean(original, x: 0.25, y: 0.45) - 5, "the covered left half, turned away")
    }

    /// The surface is worked out on its own small grid, and the lamp is a place on the picture, so a preview a quarter
    /// the size is lit as the full image is.
    @Test func aSmallPreviewIsLitAsTheFullImageIs() throws {
        let shape = dome()
        let lamp = CGPoint(x: 0.15, y: 0.15)
        let full = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(height: 30), light: lamp))
        let small = try levels(Relighting.lit(gray(side: side / 4), coverage: nil, shape: shape, settings: settings(height: 30), light: lamp), side: side / 4)
        for (x, y) in [(0.22, 0.45), (0.68, 0.45), (0.45, 0.22), (0.45, 0.68), (0.45, 0.45)] {
            let a = mean(full, x: x, y: y), b = mean(small, x: x, y: y, side: side / 4)
            #expect(abs(a - b) < 5, "at \(x), \(y): \(a) full, \(b) small")
        }
    }

    /// A figure standing in front of a dark backdrop, `width` × `height`, at 16 bits when `deep`.
    private func figure(width: Int = 600, height: Int = 400, deep: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                                 | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)))
        context.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.55, green: 0.42, blue: 0.35, alpha: 1))
        context.fillEllipse(in: CGRect(x: 250, y: 220, width: 100, height: 120))
        context.fill(CGRect(x: 285, y: 170, width: 30, height: 60))
        context.fillEllipse(in: CGRect(x: 170, y: -120, width: 260, height: 310))
        return try #require(context.makeImage())
    }

    /// Through the panel, as the Filter menu opens it, on a 16-bit layer: OK applies it as one step, the layer stays
    /// 16-bit, and the light is on the side it was put; with neither Strength nor Shadows, OK closes as Cancel does.
    @MainActor @Test func applyingIsOneStepAndASixteenBitLayerStaysSixteenBit() async throws {
        // Without the depth model here, it's looked for where it isn't, so nothing is downloaded.
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("relight-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try figure(deep: true), nil)
        #expect(CGImageDestinationFinalize(destination))
        let session = EditorSession()
        await session.importImages([url])
        let before = try #require(session.activeLayer?.asset)
        #expect(before.deep != nil, "a 16-bit layer")
        let steps = session.history.undoCount
        func lightFromTheLeft(_ change: (inout RelightSettings) -> Void) async throws {
            session.beginFilter(.relight)
            while session.preparingDepth { try await Task.sleep(for: .milliseconds(20)) }
            var settings = try #require(session.filterEdit).settings
            let layer = try #require(session.activeLayer)
            // Standing at the left edge of the layer, level with the row read below.
            settings.relight.position = layer.transform.point(CGPoint(x: 0.02, y: 0.825))
            settings.relight.height = 0
            settings.relight.falloff = 0
            settings.relight.depth = 0
            change(&settings.relight)
            session.updateFilter(settings, preview: true)
            await session.commitFilter()
        }
        try await lightFromTheLeft { _ in }
        #expect(session.filterEdit == nil && session.history.undoCount == steps + 1)
        let after = try #require(session.activeLayer?.asset)
        #expect(after.deep != nil, "still 16-bit")
        let original = try GuidedMatte.levels(of: before.image, width: 600, height: 400)
        let lit = try GuidedMatte.levels(of: after.image, width: 600, height: 400)
        let row = 330, inside = (0..<600).filter { original[row * 600 + $0] > 0.2 }
        let left = try #require(inside.first), right = try #require(inside.last)
        #expect(lit[row * 600 + left + 12] > original[row * 600 + left + 12] + 0.015, "brighter on the left")
        #expect(lit[row * 600 + right - 12] < original[row * 600 + right - 12] - 0.015, "darker on the right")
        try await lightFromTheLeft { $0.strength = 0; $0.shadows = 0 }
        #expect(session.filterEdit == nil && session.history.undoCount == steps + 1, "nothing to apply, no step")
    }

    /// A canvas the figure's size with the figure on it, for opening the panel on.
    @MainActor private func figureSession() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 600, height: 400)
        let image = try figure()
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Figure"))
        return session
    }

    /// Waits for the lamp to be moved from where the panel first put it to beside the subject.
    @MainActor private func placed(_ edit: FilterEdit, from first: CGPoint?) async throws -> CGPoint {
        for _ in 0..<1500 where edit.settings.relight.position == first { try await Task.sleep(for: .milliseconds(20)) }
        let position = try #require(edit.settings.relight.position)
        #expect(position != first, "the subject was found")
        return position
    }

    /// The lamps kept from the last time stood on another picture: opened again, every one of them stands on this one,
    /// apart from the others, where it can be seen and picked up.
    @MainActor @Test func everyLampStartsOnThePictureThePanelOpensOn() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try figureSession()
        session.filterSettings.relight.lamps = [RelightLamp(position: CGPoint(x: 5000, y: 4000)),
                                                RelightLamp(position: CGPoint(x: 5600, y: 300)), RelightLamp(position: nil)]
        session.beginFilter(.relight)
        let lamps = try #require(session.filterEdit).settings.relight.lamps
        let places = lamps.compactMap(\.position)
        #expect(lamps.count == 3 && places.count == 3)
        #expect(places.allSatisfy { CGRect(x: 0, y: 0, width: 600, height: 400).contains($0) }, "on the canvas: \(places)")
        for (index, place) in places.enumerated() {
            for other in places[(index + 1)...] { #expect(hypot(place.x - other.x, place.y - other.y) > 100, "apart: \(places)") }
        }
        try await close(session)
    }

    /// Above and to the left of the subject as it's seen, on a mirrored layer too, whose own left is the canvas's right.
    @MainActor @Test func theLampStartsToTheLeftOfAMirroredSubject() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try figureSession()
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].transform.flipX = true
        session.beginFilter(.relight)
        let edit = try #require(session.filterEdit)
        let position = try await placed(edit, from: edit.settings.relight.position)
        #expect(position.x < 300 && position.y < 200, "up and to the left of the figure in the middle: \(position)")
        try await close(session)
    }

    /// A slider moved while the subject is still being found is undone as that slider alone: the lamp stays beside the
    /// subject, rather than going back to where it stood before.
    @MainActor @Test func undoingASliderLeavesTheLampBesideTheSubject() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try figureSession()
        session.beginFilter(.relight)
        let edit = try #require(session.filterEdit)
        let first = edit.settings.relight.position, strength = edit.settings.relight.strength
        var changed = edit.settings
        changed.relight.strength = 20
        session.updateFilter(changed, preview: true)
        let position = try await placed(edit, from: first)
        session.undoFilterChange()
        #expect(edit.settings.relight.strength == strength)
        #expect(edit.settings.relight.position == position, "\(String(describing: edit.settings.relight.position)), was \(position)")
        try await close(session)
    }

    /// While the first preview waits for the depth model, finding the subject moves the lamp and draws nothing: the preview
    /// would guess at the depth, and then jump. A lamp placed by hand in the meantime stays where it is.
    @MainActor @Test func theLampSettlesWithoutDrawingWhileTheDepthIsAwaited() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let session = try figureSession()
        session.beginFilter(.relight)
        let edit = try #require(session.filterEdit), first = try #require(edit.settings.relight.position)
        edit.previewTask?.cancel(); edit.previewTask = nil; edit.pending = nil
        edit.waitsForDepth = true
        let beside = CGPoint(x: 120, y: 70)
        session.settleRelightLight(in: edit, from: first, to: beside)
        #expect(edit.settings.relight.position == beside)
        #expect(edit.previewTask == nil && edit.pending == nil, "nothing drawn yet")
        session.settleRelightLight(in: edit, from: first, to: CGPoint(x: 300, y: 200))
        #expect(edit.settings.relight.position == beside, "moved already")
        try await close(session)
    }

    /// Asked for the same picture from two places at once, as the preview and the lamp's first place do, the subject is
    /// looked for once and both get that mask.
    @Test func theSubjectIsLookedForOnceForTwoAtATime() async throws {
        let image = try figure()
        let masks = await withTaskGroup(of: CGImage?.self) { group in
            for _ in 0..<2 { group.addTask { try? RimLighting.subject(image) } }
            return await group.reduce(into: [CGImage?]()) { $0.append($1) }
        }
        let first = try #require(masks[0]), second = try #require(masks[1])
        #expect(first === second)
    }

    /// A color past sRGB's, as an HDR layer holds one, keeps its component below 0 where the light falls and where it
    /// doesn't, rather than being pulled in to sRGB.
    @Test func aColorPastSRGBKeepsItsHue() throws {
        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let vivid = CIImage(color: CIColor(red: -0.2, green: 0.7, blue: 0.2, colorSpace: CGColorSpace(name: CGColorSpace.extendedSRGB)!)!)
            .cropped(to: extent)
        let lit = try Relighting.lit(vivid, coverage: nil, shape: dome(), settings: settings(), light: fromLeft)
        var pixels = [Float](repeating: 0, count: side * side * 4)
        DeepLayer.ciContext.render(lit, toBitmap: &pixels, rowBytes: side * 16, bounds: extent, format: .RGBAf, colorSpace: nil)
        let reds = stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
        #expect((reds.max() ?? 0) < -0.02, "red between \(reds.min() ?? 0) and \(reds.max() ?? 0)")
    }

    /// Through the Filter menu's own path, on a drawn figure: its outline alone rounds it (Depth 0, so it's the same
    /// whether the depth model has been downloaded or not), so a lamp at its left brightens its left edge, darkens its
    /// right, and leaves the backdrop alone.
    @Test func theFilterLightsTheSubjectFromTheSideTheLampIsOn() throws {
        let width = 600, height = 400
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 0.55, green: 0.42, blue: 0.35, alpha: 1))
        context.fillEllipse(in: CGRect(x: 250, y: 220, width: 100, height: 120))
        context.fill(CGRect(x: 285, y: 170, width: 30, height: 60))
        context.fillEllipse(in: CGRect(x: 170, y: -120, width: 260, height: 310))
        let original = try #require(context.makeImage())
        var filter = FilterSettings()
        filter.relight = settings(depth: 0)
        // Standing at the left edge, level with the row read below.
        filter.relight.position = CGPoint(x: 12, y: 270)
        let lit = try PixelFilter.run(FilterJob(kind: .relight, image: original, settings: filter, scale: 1, selection: nil, mapping: .identity))
        let before = try GuidedMatte.levels(of: original, width: width, height: height)
        let after = try GuidedMatte.levels(of: lit, width: width, height: height)
        func change(_ x: Int, _ y: Int) -> Float { (after[y * width + x] - before[y * width + x]) * 255 }
        // Rows top-down: across the middle of its head, just inside each edge.
        let row = 270
        let inside = (0..<width).filter { before[row * width + $0] > 0.2 }
        let left = try #require(inside.first), right = try #require(inside.last)
        #expect(change(left + 12, row) > 4 && change(right - 12, row) < -4, "left \(change(left + 12, row)), right \(change(right - 12, row))")
        #expect(change(20, 20) == 0, "the backdrop")
    }

    /// Smoke, a veil or a soft stroke, nowhere half opaque, is a subject like any other: a lamp lights it as it does what is solid
    /// rather than only shading it.
    @Test func aFaintLayerIsLitAsASolidOneIs() {
        let width = 64, solid = disc(width)
        let levels = [solid, solid.map { $0 * 0.4 }].map { subject -> Float in
            let shape = Relighting.surface(width: width, height: width, depth: nil, subject: subject, faces: [], subjectOnly: true)
            return Relighting.levels(of: shape, settings: settings(roundness: 0), lights: [fromLeft])[0]
        }
        #expect(levels[0] < 0.9 && abs(levels[0] - levels[1]) < 0.01, "light and shade part at \(levels[0]) solid, \(levels[1]) faint")
    }

    /// A cut-out layer or text is lit by its own outline, which is its transparency, rather than by what a search for a
    /// subject picks in it: every letter of a word has a lit side and a shaded one, and what is clear stays clear.
    @Test func aCutOutIsLitByItsOwnOutline() throws {
        // An L and an O.
        let context = try BrushRaster.context(width: 600, height: 400, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 100, y: 80, width: 50, height: 240))
        context.fill(CGRect(x: 100, y: 80, width: 140, height: 50))
        context.addEllipse(in: CGRect(x: 300, y: 80, width: 240, height: 240))
        context.addEllipse(in: CGRect(x: 360, y: 140, width: 120, height: 120))
        context.fillPath(using: .evenOdd)
        let word = try #require(context.makeImage())
        var filter = FilterSettings()
        filter.relight = settings(depth: 0)
        filter.relight.position = CGPoint(x: 12, y: 200)
        let lit = try PixelFilter.run(FilterJob(kind: .relight, image: word, settings: filter, scale: 1, selection: nil, mapping: .identity))
        let drawn = try BrushRaster.context(width: 600, height: 400, mask: false)
        BrushRaster.draw(lit, in: CGRect(x: 0, y: 0, width: 600, height: 400), mask: false, context: drawn)
        let bytes = try #require(drawn.data).assumingMemoryBound(to: UInt8.self)
        func level(_ x: Int, _ y: Int) -> Int { Int(bytes[y * drawn.bytesPerRow + x * 4]) }
        #expect(level(106, 200) > level(143, 200) + 15, "the L's stem: \(level(106, 200)) toward the lamp, \(level(143, 200)) away")
        #expect(level(306, 200) > level(353, 200) + 15, "the O's near side: \(level(306, 200)) toward the lamp, \(level(353, 200)) away")
        #expect(level(420, 200) == 0 && bytes[200 * drawn.bytesPerRow + 420 * 4 + 3] == 0, "nothing in the hole")
    }

    /// Lighting Effects on the canvas: a click picks the nearest lamp marker within reach, so clicking a lamp switches
    /// the panel to it; nothing else is picked, and a lamp without a place yet can't be hit.
    @Test func aClickOnTheCanvasPicksTheLampUnderIt() {
        let lamps: [CGPoint?] = [CGPoint(x: 40, y: 60), nil, CGPoint(x: 300, y: 60), CGPoint(x: 52, y: 60)]
        #expect(CanvasView.relightLamp(at: CGPoint(x: 44, y: 63), lamps: lamps) == 0)
        #expect(CanvasView.relightLamp(at: CGPoint(x: 298, y: 52), lamps: lamps) == 2)
        // Where two markers overlap, the nearer one is picked.
        #expect(CanvasView.relightLamp(at: CGPoint(x: 47, y: 60), lamps: lamps) == 3)
        #expect(CanvasView.relightLamp(at: CGPoint(x: 42, y: 60), lamps: lamps) == 0)
        // The edge of the reach picks, a point beyond it doesn't.
        #expect(CanvasView.relightLamp(at: CGPoint(x: 40, y: 75), lamps: lamps) == 0)
        #expect(CanvasView.relightLamp(at: CGPoint(x: 40, y: 77), lamps: lamps) == nil)
        #expect(CanvasView.relightLamp(at: CGPoint(x: 200, y: 60), lamps: lamps) == nil)
    }
}

/// Closes the panel, and waits for its look for the depth model to be over: left going, it would find the real address
/// back once the test had ended, and download the model.
@MainActor private func close(_ session: EditorSession) async throws {
    session.cancelFilter()
    while session.preparingDepth { try await Task.sleep(for: .milliseconds(20)) }
}

/// Lighting Effects' lamps pressed and dragged on the canvas, with the panel open.
@MainActor struct RelightCanvasTests {
    private let spots = [CGPoint(x: 100, y: 80), CGPoint(x: 300, y: 220)]

    /// A 400 × 300 canvas with a gray layer over it and the panel open with two lamps, at `spots`.
    private func makeCanvas() throws -> (EditorSession, CanvasView, NSWindow) {
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.6, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Gray"))
        let view = CanvasView(session: session)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = view
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: try #require(session.document?.size))
        session.beginFilter(.relight)
        var settings = try #require(session.filterEdit).settings
        settings.relight.lamps = spots.map { RelightLamp(position: $0) }
        session.updateFilter(settings, preview: false)
        view.synchronizeDisplay()
        return (session, view, window)
    }

    private func press(_ session: EditorSession, _ view: CanvasView, in window: NSWindow, from start: CGPoint, to end: CGPoint? = nil) throws {
        let size = try #require(session.document?.size)
        func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
            let spot = session.viewport.viewPoint(from: point, documentSize: size)
            return try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: spot.x, y: view.bounds.height - spot.y),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, at: start))
        if let end { view.mouseDragged(with: try event(.leftMouseDragged, at: end)) }
        view.mouseUp(with: try event(.leftMouseUp, at: end ?? start))
    }

    private func near(_ a: CGPoint?, _ b: CGPoint) -> Bool { a.map { abs($0.x - b.x) < 0.5 && abs($0.y - b.y) < 0.5 } ?? false }

    /// A press on a lamp's marker picks that lamp up where it stands, and a drag moves it by as much as the pointer; a
    /// press away from every marker brings the chosen lamp there.
    @Test func aPressPicksUpTheLampUnderItOrBringsTheChosenOne() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let (session, view, window) = try makeCanvas()
        let edit = try #require(session.filterEdit)
        let scale = session.viewport.pointsPerPixel
        // A little off the marker's middle, within its reach.
        let grab = CGPoint(x: spots[1].x + 5 / scale, y: spots[1].y)
        try press(session, view, in: window, from: grab)
        #expect(edit.relightLamp == 1 && near(edit.settings.relight.lamps[1].position, spots[1]), "picked, not moved")
        try press(session, view, in: window, from: grab, to: CGPoint(x: grab.x - 60, y: grab.y - 40))
        #expect(near(edit.settings.relight.lamps[1].position, CGPoint(x: spots[1].x - 60, y: spots[1].y - 40)))
        try press(session, view, in: window, from: CGPoint(x: 200, y: 40))
        #expect(near(edit.settings.relight.lamps[1].position, CGPoint(x: 200, y: 40)), "the chosen lamp comes to the press")
        #expect(near(edit.settings.relight.lamps[0].position, spots[0]), "the other stays")
        try await close(session)
    }

    /// With a lamp's color picker open, a press on the canvas samples the light's color from the picture, as it does for
    /// every other color, and leaves the lamps where they stand.
    @Test func aPressSamplesTheColorWhileTheColorPickerIsOpen() async throws {
        NoDepthModel.begin()
        defer { NoDepthModel.end() }
        let (session, view, window) = try makeCanvas()
        let edit = try #require(session.filterEdit)
        session.openRelightColorPicker(index: 0)
        #expect(session.colorPicker != nil)
        try press(session, view, in: window, from: CGPoint(x: 200, y: 150))
        #expect(edit.settings.relight.lamps.map(\.position) == spots, "\(edit.settings.relight.lamps.map(\.position))")
        let color = try #require(session.colorPicker?.color)
        #expect(abs(color.red - 0.2) < 0.02 && abs(color.green - 0.6) < 0.02 && abs(color.blue - 0.4) < 0.02, "sampled \(color)")
        try await close(session)
    }
}
