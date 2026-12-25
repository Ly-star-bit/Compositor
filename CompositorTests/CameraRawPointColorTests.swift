import AppKit
import Testing
@testable import Compositor

/// Camera Raw's point colors: that the eyedropper picks the color Point Color is then given, so what was clicked changes in full,
/// and what Uniformity does to the colors around it.
@MainActor struct CameraRawPointColorTests {
    typealias Color = SIMD3<Double>

    // MARK: Pictures

    /// `color` at each place, 0…1, at 8 or 16 bits.
    private static func picture(_ width: Int, _ height: Int, deep: Bool = false, _ color: (Int, Int) -> Color) throws -> CGImage {
        let context = try deep ? DeepLayer.context(width: width, height: height) : BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(context.data), full: Double = deep ? 65535 : 255
        for y in 0..<height {
            for x in 0..<width {
                let c = pointwiseMax(pointwiseMin(color(x, y), Color(repeating: 1)), Color(repeating: 0))
                let pixel = (SIMD4(c, 1) * full).rounded(.toNearestOrAwayFromZero)
                if deep { data.storeBytes(of: SIMD4<UInt16>(pixel), toByteOffset: y * context.bytesPerRow + x * 8, as: SIMD4<UInt16>.self) }
                else { data.storeBytes(of: SIMD4<UInt8>(pixel), toByteOffset: y * context.bytesPerRow + x * 4, as: SIMD4<UInt8>.self) }
            }
        }
        return try #require(context.makeImage())
    }
    private static func colors(_ image: CGImage) throws -> [Color] {
        let levels = try CameraRawChainTests.levels(image)
        return stride(from: 0, to: levels.count, by: 4).map { Color(Double(levels[$0]), Double(levels[$0 + 1]), Double(levels[$0 + 2])) / 255 }
    }
    /// `colors` graded with one point color, in 16 bits.
    private static func graded(_ colors: [Color], _ point: CameraRawPointColor) throws -> [Color] {
        var raw = CameraRawSettings()
        raw.mixer.points = [point]
        return try Self.colors(raw.apply(picture(colors.count, 1, deep: true) { x, _ in colors[x] }, sixteenBit: true))
    }
    private static func session(_ picture: CGImage) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: picture.width, height: picture.height)
        session.insert(ImportedImage(image: picture, thumbnail: picture, name: "Photo"))
        session.beginFilter(.cameraRaw)
        try #require(session.filterEdit).samplesPointColor = true
        return session
    }

    // MARK: Colors

    private static func levels(_ red: Double, _ green: Double, _ blue: Double) -> Color { Color(red, green, blue) / 255 }
    private static func spread(_ c: Color) -> Double { c.max() - c.min() }
    private static func light(_ c: Color) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    private static func apart(_ a: Color, _ b: Color) -> Double { let d = a - b; return max(d.max(), -d.min()) }
    private static func point(_ color: Color, uniformity: Double = 0) -> CameraRawPointColor {
        var point = CameraRawPointColor(uniformity: uniformity)
        point.pick(red: color.x, green: color.y, blue: color.z)
        return point
    }
    /// Degrees from red, −180…180.
    private static func hue(_ c: Color) -> Double { let hue = point(c).hue; return hue > 180 ? hue - 360 : hue }
    /// A color by its hue, HSB saturation and lightness.
    private static func color(hue: Double, saturation: Double, luminance: Double) -> Color {
        let c = CameraRawPointColor(hue: hue < 0 ? hue + 360 : hue, saturation: saturation, luminance: luminance).color
        return Color(c.red, c.green, c.blue)
    }

    /// Up to `levels` of 255 either way in each channel.
    private static func noise(_ seed: Int, levels: Int) -> Color {
        func one(_ seed: Int) -> Double { Double(seed % (levels * 2 + 1) - levels) / 255 }
        return Color(one(seed), one(seed + 104_729), one(seed + 15_485_863))
    }

    /// Bright, tanned, dark, pale and strong ones. The first three are lit skin, which used to change little or not at all.
    static let picks = [levels(249, 177, 163), levels(246, 203, 170), levels(245, 189, 168), levels(200, 150, 130), levels(60, 30, 20), levels(12, 7, 5),
                        levels(236, 230, 226), levels(253, 250, 247), levels(215, 20, 35), levels(20, 60, 220), levels(255, 0, 0), levels(90, 160, 80)]

    /// Skin from dark to bright.
    static let skins = [levels(60, 38, 28), levels(120, 80, 62), levels(170, 119, 100), levels(200, 150, 130), levels(227, 183, 165),
                        levels(244, 192, 164), levels(249, 177, 163), levels(246, 203, 170)]

    // MARK: The pick

    /// Saturation Shift at −100 takes all the color out of what was clicked, and only a color given the full shift turns gray.
    @Test(arguments: picks) func whatWasClickedGetsTheFullShift(_ color: SIMD3<Double>) async throws {
        let session = try Self.session(Self.picture(160, 150) { _, _ in color }), edit = try #require(session.filterEdit)
        session.sampleCameraRawPointColor(at: CGPoint(x: 80, y: 70))
        var settings = edit.settings
        let picked = try #require(settings.cameraRaw.mixer.points.last)
        // The panel's swatch.
        let swatch = Color(picked.color.red, picked.color.green, picked.color.blue)
        #expect(Self.apart(swatch, color) < 0.3 / 255, "\(swatch * 255) for \(color * 255)")
        settings.cameraRaw.mixer.points[0].saturationShift = -100
        for deep in [false, true] {
            let made = try Self.colors(settings.cameraRaw.apply(Self.picture(8, 8, deep: deep) { _, _ in color }, sixteenBit: deep))[0]
            #expect(Self.spread(made) < 1.01 / 255, "\(made * 255) of \(color * 255)")
        }
        session.cancelFilter()
    }

    /// Point colors saved before the kernels measured saturation as the eyedropper does make of the photo what they did then,
    /// though that was little on bright skin (the first one, a forehead's). The levels are those of the build before.
    @Test func pointsInAnOldFileLookAsTheyDid() throws {
        let skin = [Self.levels(246, 203, 170), Self.levels(230, 190, 170), Self.levels(120, 80, 62)]
        let red = [Self.levels(210, 140, 135), Self.levels(200, 120, 130), Self.levels(214, 168, 150)]
        let files: [(String, [Color], [Color])] = [
            (#"[{"hue": 26.05263, "saturation": 0.30894, "luminance": 0.81569, "saturationShift": -100}]"#, skin,
             [Self.levels(246, 203, 170), Self.levels(220.98, 193.01, 179.02), Self.levels(120, 80, 62)]),
            (#"[{"hue": 17.142857, "saturation": 0.35, "luminance": 0.6470588, "hueShift": 20, "luminanceShift": -60}]"#,
             [Self.levels(200, 150, 130), skin[1], skin[2]],
             [Self.levels(178.9, 118.46, 82.04), Self.levels(224.72, 178.47, 152.04), Self.levels(107.87, 73.16, 55.73)]),
            // The first turns some hues past red, where the second takes them for far away.
            (#"[{"hue": 4, "saturation": 0.3, "luminance": 0.6, "hueShift": -100, "hueRange": 60}, "#
                + #"{"hue": 350, "saturation": 0.3, "luminance": 0.6, "luminanceShift": 40, "hueRange": 60}]"#, red,
             [Self.levels(217, 153.68, 165.18), Self.levels(207.47, 138.34, 165.13), Self.levels(218.93, 168.12, 162.63)])]
        for (file, colors, then) in files {
            var raw = CameraRawSettings()
            raw.mixer.points = try JSONDecoder().decode([CameraRawPointColor].self, from: Data(file.utf8))
            #expect(raw.mixer.points.allSatisfy { $0.uniformity == 0 && !$0.reachesPick })
            let made = try Self.colors(raw.apply(Self.picture(colors.count, 1, deep: true) { x, _ in colors[x] }, sixteenBit: true))
            for (now, then) in zip(made, then) { #expect(Self.apart(now, then) < 0.02 / 255, "\(now * 255) for \(then * 255)") }
        }
        // Picked anew it reaches what was picked.
        var again = try JSONDecoder().decode(CameraRawPointColor.self, from: Data(#"{"saturationShift": -100}"#.utf8))
        again.pick(red: skin[0].x, green: skin[0].y, blue: skin[0].z)
        #expect(try Self.spread(Self.graded([skin[0]], again)[0]) < 1.01 / 255)
    }

    /// Skin from dark to bright, picked and made darker or lighter, stays skin: its hue, and about the color it has in that light.
    /// Bright skin turned orange one way and chalk white the other.
    @Test(arguments: skins) func luminanceShiftKeepsSkinItsColor(_ skin: SIMD3<Double>) throws {
        var last = Color(repeating: 0)
        for shift in [-100.0, -60, -30, 0, 30, 60, 100] {
            var point = Self.point(skin)
            point.luminanceShift = shift
            let made = try Self.graded([skin], point)[0], moved = Self.light(made) - Self.light(skin)
            #expect(Self.light(made) > Self.light(last) + 0.02, "\(shift)")
            last = made
            guard shift != 0 else { continue }
            #expect(abs(moved) > abs(shift) / 100 * 0.08 && moved.sign == shift.sign, "\(moved) at \(shift)")
            guard abs(shift) <= 60 else { continue }
            #expect(abs(Self.hue(made) - Self.hue(skin)) < 0.6, "\(shift)")
            // In dark skin the share of the brightest channel stays, in bright skin the levels apart, by and large; near white
            // there's room for no more.
            let kept = Self.point(skin).luminance < 0.5 ? Self.point(made).saturation / Self.point(skin).saturation : Self.spread(made) / Self.spread(skin)
            #expect(kept > 0.6 && kept < 1.25, "\(kept) at \(shift): \(made * 255) of \(skin * 255)")
        }
    }

    /// The color is taken where Point Color runs: after Light, the curve and the Color Mixer, before Color Grading and all that
    /// comes later, and from the settings as they are, not from a preview still on its way.
    @Test func aPickIsRightWithACurveAndGradingOn() throws {
        let color = Self.levels(205, 160, 140)
        let session = try Self.session(Self.picture(200, 150) { x, y in color + Color(repeating: Double((x + y) % 7) / 2550) })
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        settings.cameraRaw.exposure = 0.2; settings.cameraRaw.curve.lights = 25; settings.cameraRaw.mixer.hue[1] = 15
        settings.cameraRaw.grading.midtones = CameraRawGradeWheel(hue: 220, saturation: 80, luminance: 10)
        settings.cameraRaw.vignetteAmount = -60; settings.cameraRaw.glow = 40; settings.cameraRaw.optics.vignetteAmount = 60
        session.updateFilter(settings, preview: true)
        session.sampleCameraRawPointColor(at: CGPoint(x: 100, y: 70))
        settings = edit.settings
        let picked = try #require(settings.cameraRaw.mixer.points.last)
        // By itself what Point Color is given turns gray, as only the clicked color does.
        var alone = settings.cameraRaw.ahead(ofPoint: 1)
        alone.optics = CameraRawOpticsSettings()
        let given = try #require(try Self.colors(settings.cameraRaw.ahead(ofPoint: 0).apply(edit.previewSource)).dropFirst(70 * 200 + 100).first)
        #expect(Self.apart(given, Color(picked.color.red, picked.color.green, picked.color.blue)) < 1.5 / 255)
        #expect(Self.apart(given, color) > 0.03, "the curve and exposure did something")
        alone.mixer.points[0].saturationShift = -100
        #expect(try Self.spread(Self.colors(alone.apply(edit.previewSource))[70 * 200 + 100]) < 2 / 255)
        // A second one is given what the first has left.
        settings.cameraRaw.mixer.points[0].luminanceShift = -80
        session.updateFilter(settings, preview: true)
        edit.cameraRawPointIndex = 1
        session.sampleCameraRawPointColor(at: CGPoint(x: 100, y: 70))
        #expect(edit.settings.cameraRaw.mixer.points.count == 2 && edit.cameraRawPointIndex == 1)
        #expect(try #require(edit.settings.cameraRaw.mixer.points.last).luminance < picked.luminance - 0.1)
        session.cancelFilter()
    }

    /// Noise in the pixel clicked on doesn't move the pick, nor does what lies past an edge close by, and what isn't there
    /// can't be picked.
    @Test func aPickIsOfWhatLiesAroundThePointer() throws {
        let skin = Self.levels(214, 168, 150), shirt = Self.levels(60, 80, 150)
        let session = try Self.session(Self.picture(240, 200) { x, y in
            (x < 120 ? skin : shirt) + Self.noise(x &* 7919 &+ y &* 104_729, levels: 20)
        }), edit = try #require(session.filterEdit)
        for (x, y) in [(40, 60), (77, 133), (101, 20), (118, 90), (119, 91), (1, 1), (0, 199)] {
            session.sampleCameraRawPointColor(at: CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
            let picked = try #require(edit.settings.cameraRaw.mixer.points.first).color
            #expect(Self.apart(Color(picked.red, picked.green, picked.blue), skin) < 6.0 / 255, "\(picked) at \(x), \(y)")
        }
        let before = edit.settings.cameraRaw.mixer
        session.sampleCameraRawPointColor(at: CGPoint(x: 400, y: 60))
        #expect(edit.settings.cameraRaw.mixer == before)
        session.cancelFilter()
    }

    /// Picking anew for a color there is changes its color alone.
    @Test func aNewPickKeepsWhatTheSlidersSay() throws {
        let session = try Self.session(Self.picture(200, 100) { x, _ in x < 100 ? Self.picks[0] : Self.picks[4] }), edit = try #require(session.filterEdit)
        session.sampleCameraRawPointColor(at: CGPoint(x: 30, y: 50))
        var settings = edit.settings
        settings.cameraRaw.mixer.points[0].uniformity = 40; settings.cameraRaw.mixer.points[0].hueShift = 7; settings.cameraRaw.mixer.points[0].hueRange = 50
        session.updateFilter(settings, preview: true)
        session.sampleCameraRawPointColor(at: CGPoint(x: 160, y: 50))
        var expected = settings.cameraRaw.mixer.points[0]
        expected.pick(red: Self.picks[4].x, green: Self.picks[4].y, blue: Self.picks[4].z)
        let points = edit.settings.cameraRaw.mixer.points
        #expect(points.count == 1 && points[0].uniformity == 40 && points[0].hueShift == 7 && points[0].hueRange == 50)
        #expect(abs(points[0].hue - expected.hue) < 0.5 && abs(points[0].luminance - expected.luminance) < 0.002)
        session.cancelFilter()
    }

    /// With pixels moved by Geometry or Distortion the color is that of what is seen at the place clicked.
    @Test(arguments: [false, true]) func aPickFollowsMovedPixels(geometry: Bool) async throws {
        let size = (width: 2400, height: 1000), tones = Self.picks
        let session = try Self.session(Self.picture(size.width, size.height) { x, _ in tones[x / 100 % tones.count] })
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        if geometry { settings.cameraRaw.geometry.rotate = 8 } else { settings.cameraRaw.optics.distortion = 60 }
        session.updateFilter(settings, preview: true)
        for _ in 0..<2000 where edit.previewTask != nil || edit.pending != nil || edit.preparedIsQuick { try await Task.sleep(for: .milliseconds(5)) }
        let seen = try Self.colors(#require(edit.wholePreview)), plain = try Self.colors(edit.previewSource)
        var checked = 0
        for (x, y) in stride(from: 330, to: 2100, by: 90).flatMap({ x in [180, 250, 800].map { (x, $0) } }) {
            let at = y * size.width + x, here = seen[at]
            // In the middle of a stripe.
            guard (-14...14).allSatisfy({ Self.apart(seen[at + $0], here) < 0.01 }) else { continue }
            session.sampleCameraRawPointColor(at: CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5))
            let picked = try #require(edit.settings.cameraRaw.mixer.points.first).color
            #expect(Self.apart(Color(picked.red, picked.green, picked.blue), here) < 3.0 / 255, "\(x), \(y)")
            if Self.apart(plain[at], here) > 0.05 { checked += 1 }
        }
        #expect(checked > 5, "some places show what was elsewhere")
        session.cancelFilter()
    }

    /// A color brighter than white is picked as Point Color gets it, brought down to within white, also with pixels moved and in
    /// a picture too large to be worked whole.
    @Test(arguments: [0.0, 3]) func aHighlightIsPickedInItsColor(rotate: Double) throws {
        let context = try DeepLayer.context(width: 2400, height: 800, hdr: true)
        context.setFillColor(try #require(CGColor(colorSpace: DeepLayer.hdrSpace, components: [0.4, 0.4, 0.5, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 2400, height: 800))
        context.setFillColor(try #require(CGColor(colorSpace: DeepLayer.hdrSpace, components: [2.5, 1.7, 1.2, 1])))
        context.fill(CGRect(x: 1000, y: 200, width: 400, height: 400))
        let session = EditorSession()
        session.createDocument(width: 2400, height: 800)
        session.insert(try DeepLayer.wideAsset(try #require(context.makeImage()), name: "Photo"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        edit.samplesPointColor = true
        var settings = edit.settings
        settings.cameraRaw.geometry.rotate = rotate
        session.updateFilter(settings, preview: true)
        session.sampleCameraRawPointColor(at: CGPoint(x: 1200, y: 400))
        let picked = try #require(edit.settings.cameraRaw.mixer.points.first).color
        #expect(Self.apart(Color(picked.red, picked.green, picked.blue), Color(1, 1.7 / 2.5, 1.2 / 2.5)) < 1.5 / 255, "\(picked)")
        session.cancelFilter()
    }

    /// The eyedropper picks the chosen color anew; Add picks one more, up to eight, and Remove takes the chosen one out.
    @Test func upToEightColorsAreKept() throws {
        let stripes = (0..<10).map { Self.color(hue: Double($0) * 30, saturation: 0.5, luminance: 0.6) }
        let session = try Self.session(Self.picture(200, 40) { x, _ in stripes[x / 20] }), edit = try #require(session.filterEdit)
        func pick(_ stripe: Int) { session.sampleCameraRawPointColor(at: CGPoint(x: Double(stripe) * 20 + 10, y: 20)) }
        func hues() -> [Int] { edit.settings.cameraRaw.mixer.points.map { Int(($0.hue / 30).rounded()) } }
        pick(0); pick(1)
        #expect(hues() == [1])
        for stripe in 2...8 {
            session.addCameraRawPointColor()
            #expect(edit.addsPointColor && edit.samplesPointColor)
            pick(stripe)
            #expect(!edit.addsPointColor && edit.cameraRawPointIndex == stripe - 1)
        }
        #expect(hues() == Array(1...8))
        // Eight are all there is room for.
        session.addCameraRawPointColor()
        #expect(!edit.addsPointColor)
        pick(9)
        #expect(hues() == [1, 2, 3, 4, 5, 6, 7, 9])
        session.undoFilterChange()
        edit.cameraRawPointIndex = 2
        session.removeCameraRawPointColor()
        #expect(hues() == [1, 2, 4, 5, 6, 7, 8] && edit.cameraRawPointIndex == 2)
        edit.cameraRawPointIndex = 6
        session.removeCameraRawPointColor()
        #expect(hues() == [1, 2, 4, 5, 6, 7] && edit.cameraRawPointIndex == 5)
        session.undoFilterChange()
        #expect(hues() == [1, 2, 4, 5, 6, 7, 8])
        // Asked for and thought better of.
        session.addCameraRawPointColor()
        session.addCameraRawPointColor()
        #expect(!edit.addsPointColor && !edit.samplesPointColor)
        session.addCameraRawPointColor()
        session.removeCameraRawPointColor()
        #expect(!edit.addsPointColor && !edit.samplesPointColor)
        session.addCameraRawPointColor()
        session.chooseCameraRawPointColor(1)
        #expect(!edit.addsPointColor && !edit.samplesPointColor && edit.cameraRawPointIndex == 1)
        // Undone with it chosen, one that was added leaves the one before it chosen.
        while edit.settings.cameraRaw.mixer.points.count > 1 { session.removeCameraRawPointColor() }
        session.addCameraRawPointColor()
        pick(9)
        #expect(edit.cameraRawPointIndex == 1)
        session.undoFilterChange()
        #expect(edit.settings.cameraRaw.mixer.points.count == 1 && edit.cameraRawPointIndex == 0)
        session.cancelFilter()
    }

    // MARK: Visualize Range

    /// What an adjustment changes stays light and the rest is dimmed: for Uniformity as well, which leaves gray alone.
    @Test func theRangeShownIsWhatChanges() throws {
        let skin = Self.color(hue: 18, saturation: 0.3, luminance: 0.7)
        let colors = [skin, Self.color(hue: 2, saturation: 0.35, luminance: 0.62), Self.color(hue: 32, saturation: 0.45, luminance: 0.5),
                      Color(repeating: 0.7), Self.color(hue: 200, saturation: 0.4, luminance: 0.6), Self.color(hue: 20, saturation: 0.3, luminance: 0.1)]
        for (shift, uniformity) in [(0.0, 60.0), (40, 0), (40, 60), (0, 0)] {
            var raw = CameraRawSettings()
            raw.mixer.points = [Self.point(skin, uniformity: uniformity)]
            raw.mixer.points[0].luminanceShift = shift
            let picture = try Self.picture(colors.count, 1, deep: true) { x, _ in colors[x] }
            let plain = try Self.colors(raw.apply(picture, sixteenBit: true)), shown = try Self.colors(raw.apply(picture, visualizePointColor: 0, sixteenBit: true))
            for (index, color) in colors.enumerated() {
                let dimmed = Self.apart(shown[index], plain[index] * 0.35) < 1.0 / 255, light = Self.apart(shown[index], plain[index]) < 1.0 / 255
                #expect(dimmed != light, "\(index) \(shift) \(uniformity)")
                if shift != 0 || uniformity != 0 { #expect(light || Self.apart(plain[index], color) < 2.0 / 255, "\(index) \(shift) \(uniformity)") }
            }
            #expect(Self.apart(shown[0], plain[0]) < 1.0 / 255 && Self.apart(shown[4], plain[4] * 0.35) < 1.0 / 255)
        }
    }

    // MARK: Uniformity

    /// Skin from red to yellow, pale to strong, in light and in shade: it comes together in hue and strength, more the higher the
    /// slider, and each color stays about as light as it was.
    @Test func uniformityBringsColorsTogether() throws {
        let skin = Self.color(hue: 18, saturation: 0.32, luminance: 0.66)
        var colors: [Color] = []
        for hue in stride(from: 2.0, through: 34, by: 4) { for saturation in [0.24, 0.32, 0.42] { for luminance in [0.52, 0.66, 0.76] {
            colors.append(Self.color(hue: hue, saturation: saturation, luminance: luminance))
        } } }
        func spreads(_ colors: [Color]) -> (hue: Double, strength: Double) {
            func deviation(_ values: [Double]) -> Double {
                let mean = values.reduce(0, +) / Double(values.count)
                return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
            }
            return (deviation(colors.map(Self.hue)), deviation(colors.map(Self.spread)))
        }
        var last = spreads(colors)
        for (uniformity, most) in [(30.0, 0.85), (60, 0.65), (100, 0.35)] {
            let made = try Self.graded(colors, Self.point(skin, uniformity: uniformity)), now = spreads(made)
            #expect(now.hue < last.hue && now.strength < last.strength)
            #expect(now.hue < spreads(colors).hue * most && now.strength < spreads(colors).strength * (most + 0.1), "\(uniformity): \(now) of \(spreads(colors))")
            #expect(zip(made, colors).allSatisfy { abs(Self.light($0) - Self.light($1)) < 0.03 })
            // The picked color is the one color that stays.
            #expect(Self.apart(try Self.graded([skin], Self.point(skin, uniformity: uniformity))[0], skin) < 0.6 / 255)
            last = now
        }
    }

    /// From black to white every step stays a step up, whatever the hue, and none is more than a little steeper or flatter.
    @Test(arguments: [0.0, 12, 25, 40]) func lightAndShadeKeepTheirOrder(hue: Double) throws {
        let point = Self.point(Self.color(hue: 18, saturation: 0.32, luminance: 0.66), uniformity: 100)
        for saturation in [0.15, 0.35, 0.6] {
            let ramp = (0...500).map { Self.color(hue: hue, saturation: saturation, luminance: Double($0) / 500 * (1 - saturation / 2)) }
            let made = try Self.graded(ramp, point)
            for (index, (low, high)) in zip(made, made.dropFirst()).enumerated() {
                let step = Self.light(high) - Self.light(low), was = Self.light(ramp[index + 1]) - Self.light(ramp[index])
                #expect(step > was * 0.6 && step < was * 1.4, "\(hue) \(saturation) at \(index)")
            }
        }
    }

    /// Around the wheel through red, where hue starts over, and from gray to strong colors: no jump, no two colors change places,
    /// and past the reach nothing changes.
    @Test(arguments: [2.0, 18, 350]) func thereIsNoSeamAtRedAndNoEdgeWhereTheReachEnds(hue: Double) throws {
        let skin = Self.color(hue: hue, saturation: 0.32, luminance: 0.66), point = Self.point(skin, uniformity: 100), center = hue > 180 ? hue - 360 : hue
        func from(_ c: Color) -> Double { var away = Self.hue(c) - center; if away > 180 { away -= 360 }; if away < -180 { away += 360 }; return away }
        for saturation in [0.12, 0.3, 0.5] {
            let turns = (-240...240).map { Double($0) / 4 }
            let wheel = turns.map { Self.color(hue: center + $0, saturation: saturation, luminance: 0.6) }, made = try Self.graded(wheel, point)
            for index in 1..<made.count {
                #expect(from(made[index]) > from(made[index - 1]) - 0.02, "\(saturation) at \(turns[index])")
                #expect(Self.apart(made[index], made[index - 1]) < Self.apart(wheel[index], wheel[index - 1]) * 3 + 0.0002, "\(saturation) at \(turns[index])")
            }
            for (index, turn) in turns.enumerated() where abs(turn) > 30 && saturation > 0.3 { #expect(Self.apart(made[index], wheel[index]) < 0.02 / 255) }
        }
        let strengths = (0...400).map { Self.color(hue: hue, saturation: Double($0) / 400, luminance: 0.6) }, made = try Self.graded(strengths, point)
        for index in 1..<made.count {
            #expect(Self.spread(made[index]) > Self.spread(made[index - 1]) - 0.0001, "\(index)")
            #expect(Self.apart(made[index], made[index - 1]) < Self.apart(strengths[index], strengths[index - 1]) * 3 + 0.0002, "\(index)")
        }
        #expect(Self.apart(made[400], strengths[400]) < 0.02 / 255, "too strong to be reached")
    }

    /// Gray hair, teeth and a gray wall keep nearly all of their gray, and noise in gray and in shadows isn't made stronger.
    /// Where the reach ends, as in the last one, colors drawn in part of the way lie farther apart, but their brightness doesn't.
    @Test func grayStaysGrayAndNoiseDoesNotGrow() throws {
        let point = Self.point(Self.color(hue: 18, saturation: 0.32, luminance: 0.66), uniformity: 100)
        for gray in try Self.graded(stride(from: 0.0, through: 1, by: 0.05).map { Color(repeating: $0) }, point) { #expect(Self.spread(gray) < 0.025, "\(gray)") }
        for (base, most) in [(Self.levels(150, 148, 147), 1.05), (Self.levels(24, 16, 13), 1.05), (Self.levels(70, 45, 36), 1.35)] {
            let noisy = (0..<4000).map { base + Self.noise($0 &* 7919 &+ $0 / 41 &* 31, levels: 4) }
            func grain(_ colors: [Color]) -> Double {
                let mean = colors.reduce(Color(repeating: 0), +) / Double(colors.count)
                return (colors.reduce(0) { $0 + (($1 - mean) * ($1 - mean)).sum() } / Double(colors.count)).squareRoot()
            }
            let made = try Self.graded(noisy, point)
            func light(_ colors: [Color]) -> [Color] { colors.map { Color(repeating: ($0 * Color(0.2126, 0.7152, 0.0722)).sum()) } }
            #expect(grain(light(made)) < grain(light(noisy)) * 1.05 && grain(made) < grain(noisy) * most, "\(base * 255)")
        }
    }

    /// A click on a shiny spot, or in grayish shade, doesn't turn the skin around it gray; one on the skin still brings it together.
    @Test func aPalePickLeavesSkinItsColor() throws {
        let skin = [Self.levels(214, 168, 150), Self.levels(196, 146, 126), Self.levels(225, 170, 160)]
        for pale in [Self.levels(243, 223, 223), Self.levels(224, 201, 197), Self.levels(120, 112, 111)] {
            let made = try Self.graded(skin, Self.point(pale, uniformity: 100))
            for (made, skin) in zip(made, skin) { #expect(Self.spread(made) > Self.spread(skin) * 0.8, "\(made * 255) of \(skin * 255)") }
        }
        let made = try Self.graded(skin, Self.point(skin[0], uniformity: 100))
        #expect(abs(Self.hue(made[2]) - Self.hue(skin[0])) < abs(Self.hue(skin[2]) - Self.hue(skin[0])) * 0.2)
    }

    /// At 0 it is no adjustment, and changes nothing beside others.
    @Test func atNothingUniformityDoesNothing() throws {
        var raw = CameraRawSettings()
        raw.mixer.points = [Self.point(Self.picks[0])]
        #expect(!raw.adjustsMixer && raw.isIdentity)
        raw.mixer.points[0].uniformity = 1
        #expect(raw.adjustsMixer && !raw.isIdentity)
        #expect(raw.resetting(.mixer).mixer.points.isEmpty)
        #expect(raw.scaled(by: 2).mixer.points[0].uniformity == 2 && raw.scaled(by: 200).mixer.points[0].uniformity == 100 && !raw.scaled(by: 0).adjustsMixer)
        #expect(CameraRawPointColor(uniformity: -20).normalized.uniformity == 0 && CameraRawPointColor(uniformity: .nan).normalized.uniformity == 0)
    }

    // MARK: Files

    /// Uniformity and a color picked now take version 31, which older projects can't hold; without them neither is written, and
    /// the project saves as it did before.
    @Test func onlyWhatIsNewTakesTheNewVersion() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PointColor-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        let session = EditorSession()
        session.createDocument(width: 32, height: 24)
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let index = try #require(session.document?.layers.indices.last)
        for (uniformity, picked, version) in [(0.0, false, 28), (55, false, 31), (0, true, 31)] {
            var point = CameraRawPointColor(hue: 20, saturation: 0.3, luminance: 0.7, hueShift: 10, uniformity: uniformity)
            if picked { point.pick(red: 0.8, green: 0.6, blue: 0.5) }
            session.document?.layers[index].adjustment?.cameraRaw.mixer.points = [point]
            let snapshot = try #require(session.projectSnapshot())
            _ = try await ProjectStore.shared.save(snapshot, to: url)
            let loaded = try await ProjectStore.shared.load(from: url).manifest
            #expect(loaded.version == version && loaded.layers[index].adjustment?.cameraRaw.mixer.points == [point])
            let written = try String(contentsOf: url.appendingPathComponent("manifest.json"), encoding: .utf8)
            #expect(written.contains("uniformity") == (uniformity > 0) && written.contains("reachesPick") == picked)
            var older = snapshot.manifest
            older.version = 30
            if version > 30 {
                await #expect(throws: (any Error).self) { try await ProjectStore.shared.save(ProjectSnapshot(manifest: older, images: snapshot.images), to: url) }
            }
            point.visualize = false
        }
        let written = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(CameraRawPointColor())) as? [String: Any])
        #expect(Set(written.keys) == ["hue", "saturation", "luminance", "hueShift", "saturationShift", "luminanceShift", "hueRange", "saturationRange",
                                      "luminanceRange", "visualize"])
    }
}
