import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// Filter › Lighting Effects: a surface lit from a direction, against one facing the camera, which keeps its brightness. The
/// surfaces here are made up — a dome, a slope — so nothing waits on the depth model.
struct RelightTests {
    private let side = 128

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

    private func settings(angle: Double, depth: Double = 50, roundness: Double = 50) -> RelightSettings {
        var settings = RelightSettings()
        settings.angle = angle
        settings.depth = depth
        settings.roundness = roundness
        return settings
    }

    @Test func settingsAreKeptInRangeAndNothingLitIsNothingChanged() throws {
        var settings = RelightSettings()
        settings.angle = 400
        settings.strength = -5
        settings.warmth = .nan
        let normal = settings.normalized
        #expect(normal.angle == 180 && normal.strength == 0 && normal.warmth == 0)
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

    /// A dome lit from the left is brighter on its left and darker on its right; its top, facing the camera, keeps
    /// its brightness. From above, its top half is the brighter: the slopes' rows run down, and light's y runs up.
    @Test func aDomeIsLitOnTheSideTheLightComesFrom() throws {
        let shape = dome()
        let plain = mean(try levels(gray()), x: 0.45, y: 0.45)
        let fromLeft = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(angle: 180)))
        let left = mean(fromLeft, x: 0.22, y: 0.45), right = mean(fromLeft, x: 0.68, y: 0.45)
        #expect(left > plain + 8 && right < plain - 8, "left \(left), right \(right), unlit \(plain)")
        let summit = mean(fromLeft, x: 0.48, y: 0.48, size: 0.04), unlitSummit = mean(try levels(gray()), x: 0.48, y: 0.48, size: 0.04)
        #expect(abs(summit - unlitSummit) < 3, "the top of the dome faces the camera: \(summit), unlit \(unlitSummit)")
        let fromAbove = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(angle: 90)))
        let top = mean(fromAbove, x: 0.45, y: 0.22), bottom = mean(fromAbove, x: 0.45, y: 0.68)
        #expect(top > plain + 8 && bottom < plain - 8, "top \(top), bottom \(bottom)")
        // Far from the dome, where nothing slopes, nothing changes.
        #expect(abs(mean(fromLeft, x: 0.02, y: 0.02, size: 0.05) - mean(try levels(gray()), x: 0.02, y: 0.02, size: 0.05)) < 1)
    }

    /// The depth's slopes turn the surface as much as Depth says: a surface coming nearer to the right faces left, so a
    /// light from the left brightens it and one from the right darkens it; at Depth 0 it lies flat.
    @Test func theDepthTurnsTheSurface() throws {
        let width = 32
        let ramp = (0..<(width * width)).map { Float($0 % width) / Float(width - 1) }
        let shape = Relighting.surface(width: width, height: width, depth: ramp, subject: nil, faces: [], subjectOnly: false)
        let plain = mean(try levels(gray()), x: 0.45, y: 0.45)
        let fromLeft = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(angle: 180, depth: 100))), x: 0.45, y: 0.45)
        let fromRight = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(angle: 0, depth: 100))), x: 0.45, y: 0.45)
        let flat = mean(try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(angle: 180, depth: 0))), x: 0.45, y: 0.45)
        #expect(fromLeft > plain + 3 && fromRight < plain - 3, "from the left \(fromLeft), from the right \(fromRight), unlit \(plain)")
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
        let lit = try levels(Relighting.lit(gray(), coverage: half, shape: shape, settings: settings(angle: 0)))
        let original = try levels(gray())
        // The right half, uncovered, though the light comes from the right and the dome's right side faces it.
        for row in 0..<side { for column in (side / 2 + 1)..<side { #expect(lit[row * side + column] == original[row * side + column]) } }
        #expect(mean(lit, x: 0.25, y: 0.45) < mean(original, x: 0.25, y: 0.45) - 5, "the covered left half, turned away")
    }

    /// The surface is worked out on its own small grid, so a preview a quarter the size is lit as the full image is.
    @Test func aSmallPreviewIsLitAsTheFullImageIs() throws {
        let shape = dome()
        let full = try levels(Relighting.lit(gray(), coverage: nil, shape: shape, settings: settings(angle: 135)))
        let small = try levels(Relighting.lit(gray(side: side / 4), coverage: nil, shape: shape, settings: settings(angle: 135)), side: side / 4)
        for (x, y) in [(0.22, 0.45), (0.68, 0.45), (0.45, 0.22), (0.45, 0.68), (0.45, 0.45)] {
            let a = mean(full, x: x, y: y), b = mean(small, x: x, y: y, side: side / 4)
            #expect(abs(a - b) < 3, "at \(x), \(y): \(a) full, \(b) small")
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
    /// 16-bit, and the light is on the side chosen; with neither Strength nor Shadows, OK closes as Cancel does.
    @MainActor @Test func applyingIsOneStepAndASixteenBitLayerStaysSixteenBit() async throws {
        // Without the depth model here, it's looked for where it isn't, so nothing is downloaded.
        let source = DepthModel.source
        defer { DepthModel.source = source }
        if !DepthModel.isReady { DepthModel.source = FileManager.default.temporaryDirectory.appendingPathComponent("no-depth-model-\(UUID().uuidString)/") }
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
            settings.relight.angle = 180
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
    /// whether the depth model has been downloaded or not), so a light from the left brightens its left edge, darkens
    /// its right, and leaves the backdrop alone.
    @Test func theFilterLightsTheSubjectFromTheSideChosen() throws {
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
        filter.relight = settings(angle: 180, depth: 0)
        let lit = try PixelFilter.run(FilterJob(kind: .relight, image: original, settings: filter, scale: 1, selection: nil, mapping: .identity))
        let before = try GuidedMatte.levels(of: original, width: width, height: height)
        let after = try GuidedMatte.levels(of: lit, width: width, height: height)
        func change(_ x: Int, _ y: Int) -> Float { (after[y * width + x] - before[y * width + x]) * 255 }
        // Rows top-down: the shoulders' row, just inside each edge.
        let row = 330
        let inside = (0..<width).filter { before[row * width + $0] > 0.2 }
        let left = try #require(inside.first), right = try #require(inside.last)
        #expect(change(left + 12, row) > 4 && change(right - 12, row) < -4, "left \(change(left + 12, row)), right \(change(right - 12, row))")
        #expect(change(20, 20) == 0, "the backdrop")
    }
}
