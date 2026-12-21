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

    /// Settings with the lamp standing right at the picture (Height 0) and lighting evenly (no falloff), unless said.
    private func settings(height: Double = 0, falloff: Double = 0, depth: Double = 50, roundness: Double = 50,
                          strength: Double = 50, shadows: Double = 50) -> RelightSettings {
        var settings = RelightSettings()
        settings.height = height
        settings.falloff = falloff
        settings.depth = depth
        settings.roundness = roundness
        settings.strength = strength
        settings.shadows = shadows
        return settings
    }

    @Test func settingsAreKeptInRangeAndNothingLitIsNothingChanged() throws {
        var settings = RelightSettings()
        settings.height = 400
        settings.falloff = -5
        settings.strength = -5
        settings.warmth = .nan
        settings.edge = 400
        let normal = settings.normalized
        #expect(normal.height == 100 && normal.falloff == 0 && normal.strength == 0 && normal.warmth == 0 && normal.edge == 100)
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
        #expect(settings.applying(.warm).warmth > 20)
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
}
