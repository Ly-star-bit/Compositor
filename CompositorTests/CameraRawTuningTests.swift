import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What Camera Raw's controls do to a photo against what they say: the curve drawn is the curve applied, nearly nothing
/// changes nearly nothing, a lens is the photo's own, Auto leaves a studio's backdrop alone, Shadows and softening keep
/// to a picture's own colors, and Masking lets skin go before lashes.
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

    /// Every pixel's red, green and blue, 0…255, row by row.
    private static func colors(_ image: CGImage) throws -> [SIMD3<Double>] {
        let context = try BrushRaster.copy(image)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return withExtendedLifetime(context) {
            (0..<(image.width * image.height)).map { i in
                let pixel = bytes + i / image.width * context.bytesPerRow + i % image.width * 4
                return SIMD3(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
            }
        }
    }
    private static func brightness(_ color: SIMD3<Double>) -> Double { 0.2126 * color.x + 0.7152 * color.y + 0.0722 * color.z }
    /// How far a color's hue is from another's, in degrees.
    private static func turned(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        func hue(_ c: SIMD3<Double>) -> Double { atan2((c.y - c.z) * 3.0.squareRoot() / 2, c.x - (c.y + c.z) / 2) * 180 / .pi }
        let off = abs(hue(a) - hue(b))
        return min(off, 360 - off)
    }
    /// A pale wall with a fine weave, as bright as Shadows' table goes, and in the middle a black jacket with a shirt of
    /// `color` under it, every other thread of it `gap` as bright.
    private static func jacket(width: Int, shirt color: SIMD3<Double>, gap: Double) throws -> CGImage {
        let height = width * 2 / 3
        return try picture(width: width, height: height) { x, y in
            let across = abs(Double(x) / Double(width) - 0.5), down = abs(Double(y) / Double(height) - 0.5), thread = (x + y) % 2 == 1
            if across < 0.08, down < 0.2 { let c = color * (thread ? 1 : gap) / 255; return (c.x, c.y, c.z) }
            let gray = (across < 0.3 && down < 0.35 ? (thread ? 16.0 : 12) : (thread ? 248 : 236)) / 255
            return (gray, gray, gray)
        }
    }
    /// The shirt's threads and the gaps between them.
    private static func shirt(_ image: CGImage) throws -> (threads: [SIMD3<Double>], gaps: [SIMD3<Double>]) {
        let all = try colors(image), width = image.width, height = image.height
        var threads: [SIMD3<Double>] = [], gaps: [SIMD3<Double>] = []
        for y in (height * 2 / 5)..<(height * 3 / 5) {
            for x in (width * 9 / 20)..<(width * 11 / 20) { if (x + y) % 2 == 1 { threads.append(all[y * width + x]) } else { gaps.append(all[y * width + x]) } }
        }
        return (threads, gaps)
    }

    /// Nothing in the table Shadows goes by for bright pictures may swing: a gain under −1 turns texture inside out, and
    /// one of 5 takes a dark blue shirt to white.
    @Test func shadowsTableIsSmoothForBrightPictures() throws {
        let tables = try #require(CameraRawShadows.tables)
        for (set, amounts) in tables.coefficients.enumerated() {
            for (amount, terms) in zip(tables.amounts, amounts) {
                let finite = terms.allSatisfy { $0.isFinite }
                #expect(finite, "set \(set), Shadows \(amount)")
                for term in 1...2 {
                    let first = (term * tables.kCount + tables.kCount - 1) * tables.xCount, row = terms[first..<(first + tables.xCount)]
                    let step = zip(row, row.dropFirst()).map { abs($0 - $1) }.max()!
                    #expect(row.min()! > -1 && row.max()! < 1.5 && step < 0.8, "set \(set), Shadows \(amount), term \(term): \(row.min()!) to \(row.max()!), a step of \(step)")
                }
            }
        }
    }

    /// In a bright picture, dark cloth keeps its weave the right way round and about as strong, at any depth of gray.
    @Test(arguments: [1200, 600]) func shadowsKeepsTheWeaveOfDarkCloth(width: Int) throws {
        for gray in [55.0, 65, 75, 87, 100, 115, 130, 150] {
            let image = try Self.jacket(width: width, shirt: SIMD3(repeating: gray), gap: 0.8), before = try Self.shirt(image)
            func contrast(_ cloth: (threads: [SIMD3<Double>], gaps: [SIMD3<Double>])) -> Double {
                let threads = cloth.threads.reduce(0.0) { $0 + $1.y } / Double(cloth.threads.count)
                return threads - cloth.gaps.reduce(0.0) { $0 + $1.y } / Double(cloth.gaps.count)
            }
            for amount in [100.0, 50, 25, -50, -100] {
                var raw = CameraRawSettings()
                raw.shadows = amount
                let kept = contrast(try Self.shirt(raw.apply(image))) / contrast(before)
                #expect(kept > 0.1 && kept < 4, "\(width) wide, gray \(gray), Shadows \(amount): \(kept) of its weave")
            }
        }
    }

    /// Beside white, a gray ramp only gets lighter from end to end, whichever way Shadows goes.
    @Test(arguments: [1200, 600]) func shadowsNeverTurnsARampAround(width: Int) throws {
        let height = width * 2 / 3
        let image = try Self.picture(width: width, height: height) { x, y in
            let across = Double(x) / Double(width), down = abs(Double(y) / Double(height) - 0.5)
            let gray = (0.1..<0.9).contains(across) && down < 0.2 ? (across - 0.1) / 0.8 : ((x + y) % 2 == 1 ? 252.0 : 244) / 255
            return (gray, gray, gray)
        }
        for amount in [100.0, 75, 50, 25, -50, -100] {
            var raw = CameraRawSettings()
            raw.shadows = amount
            let row = try Self.colors(raw.apply(image))[(height / 2 * width + width / 10)..<(height / 2 * width + width * 9 / 10)]
            var lightest = 0.0, fall = 0.0
            for color in row { lightest = max(lightest, color.y); fall = max(fall, lightest - color.y) }
            #expect(fall <= 2, "\(width) wide, Shadows \(amount): falls \(fall) levels")
        }
    }

    /// A lift stops at white by the color, not by the channel: a blue shirt gets light, not cyan.
    @Test(arguments: [1200, 600]) func shadowsLiftsAStrongColorWithoutTurningIt(width: Int) throws {
        for color in [SIMD3(30.0, 70, 200), SIMD3(40, 90, 160), SIMD3(190, 50, 30)] {
            let image = try Self.jacket(width: width, shirt: color, gap: 0.65), before = try Self.shirt(image)
            for amount in [50.0, 100] {
                var raw = CameraRawSettings()
                raw.shadows = amount
                let after = try Self.shirt(raw.apply(image))
                let turned = zip(before.threads + before.gaps, after.threads + after.gaps).map { Self.turned($0, $1) }.max()!
                #expect(turned < 3, "\(width) wide, \(color), Shadows \(amount): the hue turned \(turned)°")
                #expect(after.gaps[0].max() > before.gaps[0].max() + 5, "\(width) wide, \(color), Shadows \(amount): not lifted")
            }
        }
    }

    /// Nor does it end in one flat color: lifted until its brightest channel is at white, cloth keeps its folds and weave.
    @Test(arguments: [1200, 600]) func shadowsKeepsTheWeaveOfColoredCloth(width: Int) throws {
        for color in [SIMD3(40.0, 70, 170), SIMD3(60, 110, 240), SIMD3(190, 50, 30), SIMD3(200, 120, 95)] {
            let image = try Self.jacket(width: width, shirt: color, gap: 0.65), before = try Self.shirt(image)
            func contrast(_ cloth: (threads: [SIMD3<Double>], gaps: [SIMD3<Double>])) -> Double {
                let threads = cloth.threads.reduce(0.0) { $0 + Self.brightness($1) } / Double(cloth.threads.count)
                return threads - cloth.gaps.reduce(0.0) { $0 + Self.brightness($1) } / Double(cloth.gaps.count)
            }
            for amount in [50.0, 100] {
                var raw = CameraRawSettings()
                raw.shadows = amount
                let kept = contrast(try Self.shirt(raw.apply(image))) / contrast(before)
                #expect(kept > 0.2 && kept < 4, "\(width) wide, \(color), Shadows \(amount): \(kept) of its weave")
            }
        }
    }

    /// Texture and Clarity below zero take the color along with the brightness: the line between two lips doesn't come up
    /// glowing red, a speck of blue in black hair doesn't light up, and shine takes on some of the skin around it.
    @Test func softeningTakesTheColorAlong() throws {
        let width = 900, height = 600, skin = SIMD3(214.0, 160, 136), line = SIMD3(60.0, 14, 12)
        func within(_ x: Int, _ y: Int, of centerX: Int, _ centerY: Int, _ radius: Int) -> Bool { (x - centerX) * (x - centerX) + (y - centerY) * (y - centerY) < radius * radius }
        func color(_ x: Int, _ y: Int) -> SIMD3<Double> {
            if abs(y - 150) < 3 { return line }
            if within(x, y, of: 200, 400, 12) { return SIMD3(repeating: 255) }
            if x >= 450 && y >= 300 { return within(x, y, of: 650, 420, 3) ? SIMD3(0, 0, 6) : SIMD3(40, 38, 36) }
            return skin
        }
        let image = try Self.picture(width: width, height: height) { x, y in let c = color(x, y) / 255; return (c.x, c.y, c.z) }
        let plain = try Self.picture(width: width, height: height) { x, y in let gray = Self.brightness(color(x, y)) / 255; return (gray, gray, gray) }
        for (texture, clarity) in [(-60.0, -30.0), (0, -100), (-100, -100)] {
            var raw = CameraRawSettings()
            raw.texture = texture
            raw.clarity = clarity
            let made = try Self.colors(raw.apply(image)), asked = try Self.colors(raw.apply(plain)), name = "Texture \(texture), Clarity \(clarity)"
            func at(_ x: Int, _ y: Int) -> SIMD3<Double> { made[y * width + x] }
            let lip = at(450, 150)
            #expect(Self.brightness(lip) > Self.brightness(line) + 3 && lip.x - lip.z < (line.x - line.z) + 8, "\(name): the line came up red, \(lip)")
            let speck = at(650, 420)
            #expect(speck.max() - speck.min() < 12, "\(name): the speck came up blue, \(speck)")
            let shine = at(200, 400)
            #expect(shine.x >= shine.z + 3, "\(name): the shine is still gray, \(shine)")
            // A picture without color gets the brightness asked for, and stays without it.
            #expect(asked.allSatisfy { $0.x == $0.y && $0.y == $0.z }, "\(name): gray took on color")
            let off = zip(made, asked).map { abs(Self.brightness($0) - $1.x) }.max()!
            #expect(off < 2, "\(name): the brightness is \(off) from what was asked")
        }
    }

    /// Where two colors are as bright as each other there is nothing to smooth, and neither runs into the other.
    @Test func softeningKeepsColorsApart() throws {
        let rose = (200.0 / 255, 120.0 / 255, 110.0 / 255), green = (96.0 / 255, 151.0 / 255, 120.0 / 255)
        let image = try Self.picture(width: 900, height: 400) { x, _ in x < 450 ? rose : green }
        var raw = CameraRawSettings()
        raw.texture = -100
        raw.clarity = -100
        let before = try Self.colors(image), after = try Self.colors(raw.apply(image))
        let off = zip(before, after).map { max(abs($0.x - $1.x), abs($0.y - $1.y), abs($0.z - $1.z)) }.max()!
        #expect(off <= 5, "\(off) levels ran over")
    }

    /// Above zero a color keeps its proportions, as before.
    @Test func sharpeningTextureKeepsAColorsProportions() throws {
        let image = try Self.picture(width: 900, height: 300) { x, _ in let light = x / 6 % 2 == 0 ? 0.8 : 0.6; return (light, light * 0.7, light * 0.5) }
        var raw = CameraRawSettings()
        raw.texture = 60
        raw.clarity = 40
        let before = try Self.colors(image), after = try Self.colors(raw.apply(image))
        let off = after.map { max(abs($0.y - $0.x * 0.7), abs($0.z - $0.x * 0.5)) }.max()!
        #expect(off < 1.5 && after != before, "\(off) levels off")
    }

    /// Skin with soft texture on the left, plain noise in the middle past a lash, and a faint outline on the right.
    private static func lash(width: Int = 900, height: Int = 600, noise: Double, scale: Double = 1) throws -> CGImage {
        var state: UInt64 = 7
        func unit() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        return try picture(width: width, height: height) { column, row in
            let x = Double(column) / scale, y = Double(row) / scale
            var gray = 150 + noise * (unit() + unit() - 1)
            if x < 300 { gray += 4 * sin(x / 9) * sin(y / 11) }
            if abs(x - 450 + 0.4 * (y - 300)) < 2, abs(y - 300) < 200 { gray -= 110 }
            if x >= 700 { gray -= 14 }
            return (gray / 255, gray / 255, gray / 255)
        }
    }
    /// How far sharpening at `masking` moves the lash, the soft skin, the noise and the outline.
    private static func moved(_ image: CGImage, masking: Double, _ edit: (inout CameraRawSettings) -> Void = { _ in }) throws -> [String: Double] {
        var raw = CameraRawSettings()
        raw.detail.sharpenAmount = 100
        raw.detail.sharpenMasking = masking
        edit(&raw)
        let before = try colors(image), after = try colors(raw.apply(image))
        var sums: [String: (Double, Double)] = [:]
        for y in 150..<450 {
            for x in 50..<702 {
                let lash = abs(Double(x) - 450 + 0.4 * (Double(y) - 300))
                let place = lash < 4 ? "lash" : x < 250 ? "skin" : (560..<680).contains(x) ? "noise" : x >= 698 ? "outline" : ""
                let i = y * image.width + x, sum = sums[place] ?? (0, 0)
                sums[place] = (sum.0 + abs(after[i].y - before[i].y), sum.1 + 1)
            }
        }
        return sums.mapValues { $0.0 / $0.1 }
    }

    /// Masking lets go of smooth skin and noise first, then of faint outlines, and holds on to a lash to the end; and
    /// there is no jump at its start.
    @Test func maskingLetsSkinGoBeforeLashes() throws {
        for noise in [6.0, 14] {
            for edit in [{ _ in }, { $0.detail.sharpenRadius = 60; $0.detail.sharpenDetail = 80 }] as [(inout CameraRawSettings) -> Void] {
                let image = try Self.lash(noise: noise), whole = try Self.moved(image, masking: 0, edit)
                var last = whole.mapValues { _ in 1.0 }
                for masking in [1.0, 20, 40, 60, 80, 100] {
                    let left = try Self.moved(image, masking: masking, edit).reduce(into: [String: Double]()) { $0[$1.key] = $1.value / whole[$1.key]! }
                    let name = "noise \(noise), Masking \(masking): \(left)"
                    #expect(left.allSatisfy { $0.value <= last[$0.key]! + 0.03 }, "more is sharpened, \(name)")
                    if masking == 1 { #expect(left.values.min()! > 0.95, "a jump, \(name)") }
                    if masking == 20 { #expect(left["noise"]! < 0.75 && left["skin"]! < 0.75 && left["outline"]! > 0.9, "\(name)") }
                    if masking >= 40 { #expect(left["noise"]! < 0.15 && left["skin"]! < 0.15, "\(name)") }
                    if masking == 60 { #expect(left["outline"]! > 0.35, "\(name)") }
                    if masking == 100 { #expect(left["outline"]! < 0.1, "\(name)") }
                    #expect(left["lash"]! > 0.9, "\(name)")
                    last = left
                }
            }
        }
    }

    /// Where a cutout ends is no edge of the picture's: with Masking up its rim is let go like the skin beside it.
    @Test func maskingDoesNotTakeACutoutsRimForAnEdge() throws {
        let cut = try BrushRaster.copy(try Self.lash(noise: 6)), width = 900
        cut.clear(CGRect(x: 620, y: 0, width: 280, height: 600))
        let image = try #require(cut.makeImage()), before = try Self.colors(image)
        func rim(_ masking: Double) throws -> Double {
            var raw = CameraRawSettings()
            raw.detail.sharpenAmount = 100
            raw.detail.sharpenMasking = masking
            let after = try Self.colors(raw.apply(image))
            return (100..<500).map { abs(after[$0 * width + 619].y - before[$0 * width + 619].y) }.reduce(0, +) / 400
        }
        let whole = try rim(0), masked = try rim(50)
        #expect(whole > 10 && masked < whole / 10, "\(masked) levels of \(whole)")
    }

    /// Option on Masking shows what the sharpening really gets, whatever else has been done to the picture before it.
    @Test func maskingsViewIsTheMaskUsed() throws {
        let image = try Self.lash(noise: 10)
        var raw = CameraRawSettings()
        raw.exposure = 0.3
        raw.contrast = 20
        raw.curve.lights = 20
        raw.clarity = 20
        raw.detail.noiseLuminance = 40
        raw.detail.sharpenMasking = 50
        let view = try Self.colors(raw.apply(image, sharpenMask: true)), before = try Self.colors(raw.apply(image))
        raw.detail.sharpenAmount = 100
        let masked = try Self.colors(raw.apply(image))
        raw.detail.sharpenMasking = 0
        let whole = try Self.colors(raw.apply(image)), allWhite = try Self.colors(raw.apply(image, sharpenMask: true))
        var off = 0.0, count = 0.0
        for i in view.indices where abs(whole[i].y - before[i].y) >= 12 && whole[i].y > 0 && whole[i].y < 255 {
            off += abs((masked[i].y - before[i].y) / (whole[i].y - before[i].y) - view[i].y / 255)
            count += 1
        }
        #expect(count > 1000 && off / count < 0.05, "\(off / count) apart over \(count) pixels")
        #expect(view.contains { $0.y > 240 } && view.contains { $0.y < 10 })
        #expect(allWhite.allSatisfy { $0.y == 255 }, "at 0 everything is sharpened")
    }

    /// The mask is told from what is near a pixel alone, so a part of a picture has the whole one's, and so has the small
    /// copy worked on while a slider is dragged.
    @Test func maskingIsTheSameInAPartAndInASmallCopy() throws {
        let image = try Self.lash(noise: 6), width = image.width
        var raw = CameraRawSettings()
        raw.detail.sharpenMasking = 50
        let whole = try Self.colors(raw.apply(image, sharpenMask: true))
        let part = CGRect(x: 331, y: 207, width: 420, height: 300), margin = 24
        let cut = try Self.colors(raw.apply(try #require(image.cropping(to: part)), sharpenMask: true))
        var most = 0.0
        for y in margin..<(300 - margin) {
            for x in margin..<(420 - margin) {
                let here = cut[y * 420 + x].y, there = whole[(y + 207) * width + x + 331].y
                most = max(most, abs(here - there))
            }
        }
        #expect(most <= 1, "\(most) levels apart in a part")

        let pixels = try Self.colors(image), half = width / 2
        func quarter(_ all: [SIMD3<Double>], _ x: Int, _ y: Int) -> Double {
            let top = 2 * y * width + 2 * x, below = top + width
            return (all[top].y + all[top + 1].y + all[below].y + all[below + 1].y) / 4
        }
        let small = try Self.picture(width: half, height: image.height / 2) { x, y in let gray = quarter(pixels, x, y) / 255; return (gray, gray, gray) }
        let copy = try Self.colors(raw.apply(small, scale: 0.5, sharpenMask: true))
        var apart = 0.0
        for i in copy.indices { apart += abs(copy[i].y - quarter(whole, i % half, i / half)) / Double(copy.count) }
        #expect(apart < 8, "\(apart) levels apart in a copy at half the size")
    }

    /// On a picture resized, Masking moves so that as much of it is sharpened as before. These waves are as a photo's
    /// detail is: the finer, the steeper, by the square root of their length.
    @Test func maskingMovesWithTheSizeOfThePicture() throws {
        let width = 600, height = 400
        func gray(_ x: Double, _ y: Double) -> Double {
            var gray = 0.5, length = 3.0, wave = 0.0
            while length < 200 {
                for _ in 0..<3 {
                    gray += 0.007 * length.squareRoot() * sin(2 * .pi * (x * cos(2.4 * wave) + y * sin(2.4 * wave)) / length + 1.7 * wave)
                    wave += 1
                }
                length *= 1.6
            }
            return min(1, max(0, gray))
        }
        let whole = try Self.picture(width: width, height: height) { x, y in let gray = gray(Double(x), Double(y)); return (gray, gray, gray) }
        let half = try Self.picture(width: width / 2, height: height / 2) { x, y in
            let x = Double(2 * x), y = Double(2 * y), mean = (gray(x, y) + gray(x + 1, y) + gray(x, y + 1) + gray(x + 1, y + 1)) / 4
            return (mean, mean, mean)
        }
        func through(_ raw: CameraRawSettings, _ image: CGImage) throws -> Double {
            let mask = try Self.colors(raw.apply(image, sharpenMask: true))
            return mask.reduce(0.0) { $0 + $1.y } / Double(mask.count) / 255
        }
        var raw = CameraRawSettings()
        raw.detail.sharpenAmount = 60
        for masking in [40.0, 60, 80] {
            raw.detail.sharpenMasking = masking
            let small = raw.sized(by: 0.5), full = try through(raw, whole), made = try through(small, half)
            #expect(abs(made - full) < 0.05, "Masking \(masking): \(made) of the small one, \(full) of the whole")
            #expect(small.detail.sharpenMasking > masking && abs(small.sized(by: 2).detail.sharpenMasking - masking) < 1e-6)
        }
        for (masking, factor) in [(0.0, 0.25), (0, 4), (100, 0.25)] {
            raw.detail.sharpenMasking = masking
            #expect(raw.sized(by: factor).detail.sharpenMasking == masking)
        }
        raw.detail.sharpenAmount = 0
        raw.detail.sharpenMasking = 50
        #expect(raw.sized(by: 0.5).detail.sharpenMasking == 50, "nothing to mask")
    }
}
