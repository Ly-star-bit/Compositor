import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What Camera Raw's controls do to a photo against what they say: the curve drawn is the curve applied, nearly nothing
/// changes nearly nothing, a lens is the photo's own, and Auto leaves a studio's backdrop alone.
@MainActor struct CameraRawTuningTests {
    /// Every gray from black to white, left to right.
    private static func grays() throws -> CGImage {
        try picture(width: 256, height: 4) { x, _ in let gray = Double(x) / 255; return (gray, gray, gray) }
    }
    private static func picture(width: Int, height: Int, _ color: (Int, Int) -> (Double, Double, Double)) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let c = color(x, y), pixel = bytes + y * context.bytesPerRow + x * 4
                for (channel, value) in [c.0, c.1, c.2].enumerated() { pixel[channel] = UInt8((min(1, max(0, value)) * 255).rounded()) }
                pixel[3] = 255
            }
        }
        return try #require(context.makeImage())
    }
    /// The red of the top row, 0…255.
    private static func reds(_ image: CGImage) throws -> [Double] {
        let context = try BrushRaster.copy(image)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return withExtendedLifetime(context) { (0..<image.width).map { Double(bytes[$0 * 4]) } }
    }
    private static func points(_ levels: [(Double, Double)]) -> [CurvePoint] { levels.map { CurvePoint(x: $0.0 / 255, y: $0.1 / 255) } }

    /// The graph draws the curve itself, so that is what the picture has to get, however close its points are.
    @Test func theCurveDrawnIsTheOneApplied() throws {
        let ramp = try Self.grays()
        for levels in [[(0, 0), (115, 30), (140, 225), (255, 255)], [(0, 0), (60, 60), (70, 110), (80, 80), (255, 255)],
                       [(0, 0), (124, 20), (132, 235), (255, 255)]] as [[(Double, Double)]] {
            var raw = CameraRawSettings()
            raw.curve.rgb = Self.points(levels)
            let drawn = raw.curve.channelTable(raw.curve.rgb).map { Double($0) * 255 }, applied = try Self.reds(raw.apply(ramp))
            let worst = zip(drawn, applied).map { abs($0 - $1) }.max()!
            #expect(worst <= 2, "\(levels): \(worst) levels off")
        }
    }

    /// An end dragged in by one level moves the picture as little as it moves the curve, however the two are worked out, and
    /// what stands in for the picture meanwhile follows the curve too.
    @Test func anEndMovedByALevelMakesNoJump() throws {
        let ramp = try Self.grays(), brightness = CameraRawTables.Brightness()
        for levels in [[(0, 0), (64, 26), (191, 230), (255, 255)], [(0, 0), (60, 60), (70, 110), (80, 80), (255, 255)],
                       [(0, 0), (124, 20), (132, 235), (255, 255)]] as [[(Double, Double)]] {
            var still = CameraRawSettings()
            still.exposure = 0.5; still.contrast = 20
            var moved = still
            still.curve.rgb = Self.points(levels); moved.curve.rgb = Self.points([(1, 0)] + levels.dropFirst())
            let drawn = zip(still.curve.toneTable(), moved.curve.toneTable()).map { abs(Double($0) - Double($1)) * 255 }.max()!
            let one = try Self.reds(still.apply(ramp, brightness: brightness)), other = try Self.reds(moved.apply(ramp, brightness: brightness))
            let jump = zip(one, other).map { abs($0 - $1) }.max()!
            #expect(jump <= drawn + 1.5, "\(levels): \(jump) levels for \(drawn) of the curve's")
            let sharp = still.curveOutgrowsTable(after: CameraRawTables.stages(for: still, brightness: brightness))
            #expect(CameraRawLayer.dimension(of: try still.perPixelCube(brightness: brightness)) == (sharp ? 64 : 33))
        }
    }

    /// What lies behind the curve is what goes into it: a slider before it moves that, the curve itself doesn't, and a color's
    /// own curve is given what the RGB curve makes.
    @Test func theTonesBehindTheCurveAreTheOnesItIsGiven() async throws {
        let session = EditorSession(), gray = try Self.picture(width: 40, height: 40) { _, _ in (0.4, 0.4, 0.4) }
        session.createDocument(width: 40, height: 40)
        session.insert(ImportedImage(image: gray, thumbnail: gray, name: "Gray"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit), page = edit.cameraRawCurvePage
        defer { edit.cameraRawCurvePage = page; session.cancelFilter() }
        edit.cameraRawCurvePage = .point
        func tone() async throws -> Int { let tones = try #require(await edit.curveTones.count()); return tones.indices.max { tones[$0] < tones[$1] }! }
        let before = edit.curveTones
        #expect(try await tone() == 102)
        edit.settings.cameraRaw.curve.rgb = Self.points([(0, 0), (102, 180), (255, 255)])
        edit.settings.cameraRaw.mixer.luminance[1] = 40
        #expect(edit.curveTones == before)
        edit.cameraRawPointChannel = .red
        #expect(try await tone() == 180)
        edit.cameraRawPointChannel = .rgb
        edit.settings.cameraRaw.exposure = 1
        #expect(try await tone() > 120 && edit.curveTones != before)
        edit.cameraRawCurvePage = .parametric
        #expect(edit.curveTones.settings.curve == CameraRawCurveSettings())
    }

    /// Each color slider runs a table of its own; what the tables round must not add up.
    @Test func manySlidersAtNextToNothingLeaveGraysAlone() throws {
        let ramp = try Self.grays()
        var raw = CameraRawSettings()
        raw.mixer.hue = Array(repeating: 0.1, count: 8); raw.mixer.saturation = raw.mixer.hue; raw.mixer.luminance = raw.mixer.hue
        for (name, settings) in [("the whole Color Mixer at 0.1", raw)] + CameraRawPreset.builtIn.map({ ($0.name + " at 1", $0.applied(to: CameraRawSettings(), amount: 1).keeping(.mixer)) }) {
            let worst = try Self.reds(settings.apply(ramp)).enumerated().map { abs($1 - Double($0)) }.max()!
            #expect(worst <= 1, "\(name): \(worst) levels off")
        }
    }

    /// A black and a white point far in stay in their order when a preset goes on more strongly than it was saved.
    @Test func amountNeverTurnsACurveOver() throws {
        let ramp = try Self.grays()
        var raw = CameraRawSettings()
        raw.curve.rgb = Self.points([(77, 0), (191, 255)])
        let preset = CameraRawPreset(name: "Haze", sections: [.curve], settings: raw)
        for amount in [100.0, 150, 180, 200] {
            let grays = try Self.reds(preset.applied(to: CameraRawSettings(), amount: amount).apply(ramp))
            #expect(grays[20] < grays[235], "at \(amount), dark gives \(grays[20]) and light \(grays[235])")
        }
    }

    /// Another version of a lens, or another maker's of the same numbers, bends otherwise: it's offered, not taken.
    @Test func anotherLensIsNotTakenForThePhotos() async throws {
        let profiles = try #require(await LensProfiles.load())
        for (maker, model, lens, focal, aperture) in [
            ("SONY", "ILCE-7M4", "FE 70-200mm F2.8 GM OSS II", 135, 2.8), ("SONY", "ILCE-7M4", "FE 16-35mm F2.8 GM II", 16, 2.8),
            ("SONY", "ILCE-1M2", "FE 85mm F1.4 GM II", 85, 1.4), ("SONY", "ILCE-7M4", "FE 100mm F2.8 STF GM OSS", 100, 5.6),
            ("Canon", "Canon EOS 5D Mark IV", "EF70-200mm f/2.8L IS III USM", 135, 2.8), ("Canon", "Canon EOS 5D Mark IV", "EF35mm f/1.4L II USM", 35, 1.4),
            ("Canon", "Canon EOS 7D", "EF300mm f/4L USM", 300, 4), ("Canon", "Canon EOS 5D Mark IV", "TAMRON SP 90mm F/2.8 Di MACRO VC USD F017", 90, 2.8),
            ("Canon", "Canon EOS R5", "RF70-200mm F2.8 L IS USM Z", 135, 2.8), ("OM Digital Solutions", "OM-1", "OM 90mm F3.5", 90, 3.5),
        ] as [(String, String, String, Double, Double)] {
            let match = profiles.match(LensPhoto(maker: maker, model: model, lens: lens, focal: focal, focal35: nil, aperture: aperture))
            #expect(match.lens == nil, "\(lens) taken for \(match.lens?.title ?? "")")
            #expect(!match.suggestions.isEmpty, "\(lens): nothing to pick from")
            // The last names its maker and its numbers only, so it may be the one listed.
            #expect(match.isUnmeasured == !lens.hasPrefix("OM "), "\(lens): \(match.suggestions.map(\.title))")
        }
    }

    /// The database asked for itself, a lens in four: it is found by its own name, and with a word more it is another lens.
    @Test func everyLensAnswersToItsNameOnly() async throws {
        let profiles = try #require(await LensProfiles.load())
        var asked = 0, found = 0, mistaken: [String] = []
        for lens in stride(from: 0, to: profiles.lenses.count, by: 4).map({ profiles.lenses[$0] }) {
            guard let camera = profiles.cameras.first(where: { lens.mounts.contains($0.mount) && $0.crop >= lens.calibrations.map(\.crop).min()! }) else { continue }
            func match(_ name: String) -> LensProfiles.Lens? {
                profiles.match(LensPhoto(maker: camera.maker, model: camera.model, lens: name, focal: lens.focals?.lowerBound, focal35: nil, aperture: nil)).lens
            }
            asked += 1
            if match(lens.title)?.id == lens.id { found += 1 }
            // A lens built into its camera goes by the camera's name.
            let fits = profiles.lenses.filter { $0.mounts.contains(camera.mount) }.count, words = LensNaming.words(lens.name + " " + lens.model)
            if fits > 6, !words.contains("ii"), match(lens.title + " II")?.id == lens.id { mistaken.append(lens.title) }
        }
        #expect(Double(found) > 0.9 * Double(asked), "\(found) of \(asked) found")
        #expect(mistaken.isEmpty, "\(mistaken.count): \(mistaken.prefix(5))")
    }

    /// A face of ordinary tones before a plain wall: Auto keeps black paper black and white paper white.
    @Test func autoKeepsAStudiosBackdrop() throws {
        for (wall, allowed) in [(8.0, 4.0), (247, 2)] {
            let image = try Self.picture(width: 240, height: 160) { x, y in
                let dx = Double(x - 120) / 40, dy = Double(y - 90) / 56, r = dx * dx + dy * dy
                guard r < 1 else { return (wall / 255, wall / 255, wall / 255) }
                let light = 0.55 + 0.45 * (1 - r) * (0.6 - 0.4 * dx)
                return (0.94 * light, 0.76 * light, 0.66 * light)
            }
            let raw = try #require(CameraRawAuto(image)?.solve())
            let after = try Self.reds(raw.apply(image))[4]
            #expect(abs(after - wall) <= allowed, "\(wall) became \(after): shadows \(raw.shadows), highlights \(raw.highlights)")
        }
    }

    /// Pure blue is bright to the eye that lit it, dark by its luminance alone.
    @Test func autoLeavesAPictureOfOneStrongColor() throws {
        let image = try Self.picture(width: 120, height: 80) { x, _ in (0.10, 0.25, 0.70 + 0.02 * Double(x) / 120) }
        let raw = try #require(CameraRawAuto(image)?.solve())
        #expect(raw.exposure <= 0.5, "exposure \(raw.exposure)")
    }
}
