import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// Filter › Lighting Effects: a lamp standing in the picture lights a surface — a dome, a slope — against one facing the
/// camera, which keeps its brightness; its rays fan out from where it stands and fall off with distance. The surfaces
/// here are made up, so nothing waits on the depth model.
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
        #expect(abs(mean(open, x: behind.x, y: behind.y, size: 0.06) - mean(plain, x: behind.x, y: behind.y, size: 0.06)) < 1, "no cast shadow at 0")
        #expect(abs(mean(shadowed, x: 0.12, y: 0.46, size: 0.06) - mean(plain, x: 0.12, y: 0.46, size: 0.06)) < 1, "between it and the lamp")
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

    /// The shape model's normals make the slopes, as it gives them (x right, y down, z away from the camera): a surface
    /// it finds turned to the left is brightened by a lamp on the left and darkened by one on the right, and Roundness,
    /// with nothing of its own to round, changes nothing.
    @Test func theShapeModelsNormalsTurnTheSurface() throws {
        let width = 32
        let normals: [Float] = (0..<(width * width)).flatMap { _ -> [Float] in [-0.6, 0, -0.8] }
        let shape = Relighting.surface(width: width, height: width, depth: nil, subject: nil,
                                       faces: [CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)], subjectOnly: true, normals: normals)
        #expect(shape.hasNormals)
        let plain = mean(try levels(gray()), x: 0.45, y: 0.45)
        let left = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromLeft)), x: 0.45, y: 0.45)
        let right = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromRight)), x: 0.45, y: 0.45)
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

    /// A dome lit by a lamp to its left is brighter on its left and darker on its right; its top, facing the camera,
    /// keeps its brightness. With the lamp above, its top half is the brighter: the slopes' rows run down, and up is
    /// up. With no falloff, a surface facing the camera keeps its light wherever it stands.
    @Test func aDomeIsLitOnTheSideTheLampStandsOn() throws {
        let shape = dome()
        let plain = mean(try levels(gray()), x: 0.45, y: 0.45)
        let litFromLeft = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromLeft))
        let left = mean(litFromLeft, x: 0.22, y: 0.45), right = mean(litFromLeft, x: 0.68, y: 0.45)
        #expect(left > plain + 8 && right < plain - 8, "left \(left), right \(right), unlit \(plain)")
        let summit = mean(litFromLeft, x: 0.48, y: 0.48, size: 0.04), unlitSummit = mean(try levels(gray()), x: 0.48, y: 0.48, size: 0.04)
        #expect(abs(summit - unlitSummit) < 3, "the top of the dome faces the camera: \(summit), unlit \(unlitSummit)")
        let litFromAbove = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(), light: fromAbove))
        let top = mean(litFromAbove, x: 0.45, y: 0.22), bottom = mean(litFromAbove, x: 0.45, y: 0.68)
        #expect(top > plain + 8 && bottom < plain - 8, "top \(top), bottom \(bottom)")
        // Far from the dome, where nothing slopes, nothing changes.
        #expect(abs(mean(litFromLeft, x: 0.02, y: 0.02, size: 0.05) - mean(try levels(gray()), x: 0.02, y: 0.02, size: 0.05)) < 1)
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
    /// picture as a whole, so a flat place far from the lamp stays as it was.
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
        // Flat and far from the lamp: as it was.
        #expect(abs(mean(falling, x: 0.9, y: 0.9, size: 0.05) - mean(plain, x: 0.9, y: 0.9, size: 0.05)) < 1)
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

    /// The depth's slopes turn the surface as much as Depth says: a surface coming nearer to the right faces left, so a
    /// lamp on the left brightens it and one on the right darkens it; at Depth 0 it lies flat.
    @Test func theDepthTurnsTheSurface() throws {
        let width = 32
        let ramp = (0..<(width * width)).map { Float($0 % width) / Float(width - 1) }
        let shape = Relighting.surface(width: width, height: width, depth: ramp, subject: nil, faces: [], subjectOnly: false)
        let plain = mean(try levels(gray()), x: 0.45, y: 0.45)
        let litLeft = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(depth: 100), light: fromLeft)), x: 0.45, y: 0.45)
        let litRight = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(depth: 100), light: fromRight)), x: 0.45, y: 0.45)
        let flat = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(depth: 0), light: fromLeft)), x: 0.45, y: 0.45)
        #expect(litLeft > plain + 3 && litRight < plain - 3, "from the left \(litLeft), from the right \(litRight), unlit \(plain)")
        #expect(abs(flat - plain) < 1, "Depth 0: \(flat)")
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
        filter.relight.position = CGPoint(x: 12, y: 330)
        let lit = try PixelFilter.run(FilterJob(kind: .relight, image: original, settings: filter, scale: 1, selection: nil, mapping: .identity))
        let before = try GuidedMatte.levels(of: original, width: width, height: height)
        let after = try GuidedMatte.levels(of: lit, width: width, height: height)
        func change(_ x: Int, _ y: Int) -> Float { (after[y * width + x] - before[y * width + x]) * 255 }
        // Rows top-down: the figure's row there, just inside each edge.
        let row = 330
        let inside = (0..<width).filter { before[row * width + $0] > 0.2 }
        let left = try #require(inside.first), right = try #require(inside.last)
        #expect(change(left + 12, row) > 4 && change(right - 12, row) < -4, "left \(change(left + 12, row)), right \(change(right - 12, row))")
        #expect(change(20, 20) == 0, "the backdrop")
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
