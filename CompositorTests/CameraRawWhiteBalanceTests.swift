import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Camera Raw's White Balance › Auto and its eyedropper, on made pictures whose light is known.
@MainActor struct CameraRawWhiteBalanceTests {
    typealias Color = (red: Double, green: Double, blue: Double)

    /// `color` for every pixel, in sRGB, 0…1; `alpha` for how much of it is there.
    private func picture(width: Int = 240, height: Int = 160, alpha: (Int, Int) -> Double = { _, _ in 1 }, _ color: (Int, Int) -> Color) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false), data = try #require(context.data)
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = pixels + y * context.bytesPerRow + x * 4, color = color(x, y), alpha = alpha(x, y)
                for (channel, value) in [color.red, color.green, color.blue].enumerated() {
                    pixel[channel] = UInt8((min(1, max(0, value)) * alpha * 255).rounded())
                }
                pixel[3] = UInt8((alpha * 255).rounded())
            }
        }
        return try #require(context.makeImage())
    }
    /// The same numbers every time, −1…1.
    private func noise(_ x: Int, _ y: Int, _ channel: Int = 0) -> Double {
        var value = UInt64(x &* 73_856_093 ^ y &* 19_349_663 ^ (channel &+ 7) &* 83_492_791)
        value = (value ^ value >> 13) &* 0x9E37_79B9_7F4A_7C15
        return Double(value >> 40) / Double(1 << 23) - 1
    }
    /// A `light`'s color on something, red, green and blue in linear light; one that isn't there leaves it alone.
    private func lit(_ color: Color, _ light: Color) -> Color {
        func channel(_ value: Double, _ gain: Double) -> Double { CameraRawSettings.encode(min(1, CameraRawSettings.decode(min(1, max(0, value))) * gain)) }
        return (channel(color.red, light.red), channel(color.green, light.green), channel(color.blue, light.blue))
    }
    private nonisolated static let white: Color = (1, 1, 1)
    private static let lights: [(name: String, color: Color)] = [("lamplight", (1.25, 0.95, 0.6)), ("shade", (0.75, 1, 1.3)), ("fluorescent", (0.88, 1.03, 0.78))]

    /// A room in white light, then in `light`: a gray wall, a white shirt, dark cloth, a red and a blue thing, leaves; shaded from
    /// side to side, with some noise.
    private func room(_ light: Color = white) throws -> CGImage {
        let things: [Color] = [(0.62, 0.62, 0.61), (0.84, 0.84, 0.85), (0.24, 0.24, 0.26), (0.66, 0.22, 0.20), (0.25, 0.35, 0.62), (0.35, 0.45, 0.24)]
        return try picture { x, y in
            let thing = things[(x / 40 + y / 40 * 2) % things.count], shade = 0.75 + 0.3 * Double(x) / 240 + 0.03 * noise(x, y)
            return lit((thing.red * shade, thing.green * shade, thing.blue * shade), light)
        }
    }
    /// A street without people in white light, then in `light`: hardly a quarter of it is gray or white. `exposure` is for more light.
    private func street(_ light: Color = white, exposure: Double = 1) throws -> CGImage {
        let things: [Color] = [(0.55, 0.68, 0.85), (0.42, 0.42, 0.43), (0.55, 0.33, 0.26), (0.33, 0.42, 0.22), (0.72, 0.64, 0.52), (0.80, 0.80, 0.79)]
        return try picture { x, y in
            lit(things[(x / 40 + y / 40 * 2) % things.count], (light.red * exposure, light.green * exposure, light.blue * exposure))
        }
    }
    /// Nothing but skin, from its lights to its shades, redder in places.
    private func skin(_ base: Color = (0.80, 0.62, 0.53), _ light: Color = white) throws -> CGImage {
        try picture { x, y in
            let shade = 0.72 + 0.25 * sin(Double(x) / 60 + Double(y) / 45) + 0.02 * noise(x, y), blush = 0.02 * sin(Double(x) / 23) * cos(Double(y) / 31)
            return lit((base.red * shade + blush, base.green * shade, base.blue * shade), light)
        }
    }
    /// The mean of `image` from `x`, `y`, as sRGB, 0…1.
    private func mean(_ image: CGImage, _ x: Int, _ y: Int, side: Int = 30) throws -> Color {
        let context = try BrushRaster.copy(image), pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var sum = [0.0, 0.0, 0.0]
        for y in y..<y + side { for x in x..<x + side { for c in 0..<3 { sum[c] += Double(pixels[y * context.bytesPerRow + x * 4 + c]) / 255 / Double(side * side) } } }
        return (sum[0], sum[1], sum[2])
    }
    private func apart(_ one: Color, _ other: Color) -> Double {
        // Without its brightness: what's left is the cast.
        let a = one.red + one.green + one.blue, b = other.red + other.green + other.blue
        return max(abs(one.red / a - other.red / b), abs(one.green / a - other.green / b), abs(one.blue / a - other.blue / b)) * 3
    }
    private func balanced(_ image: CGImage) throws -> CGImage {
        let found = try #require(CameraRawSettings.autoBalance(of: image))
        var settings = CameraRawSettings()
        settings.temperature = found.temperature
        settings.tint = found.tint
        return try settings.apply(image)
    }

    @Test func aPictureInWhiteLightStaysAsItIs() throws {
        let found = try #require(CameraRawSettings.autoBalance(of: room()))
        #expect(abs(found.temperature) <= 3 && abs(found.tint) <= 3, "\(found)")
    }

    @Test func aCastIsTakenBack() throws {
        let fine = try room()
        for light in Self.lights {
            let cast = try room(light.color), after = try balanced(cast)
            // The gray wall and the white shirt.
            for x in [5, 45] {
                let before = try apart(mean(cast, x, 5), mean(fine, x, 5)), left = try apart(mean(after, x, 5), mean(fine, x, 5))
                #expect(before > 0.05 && left < before * 0.4, "\(light.name): \(before) before, \(left) left")
            }
        }
    }

    /// A black-and-white photo that was toned, or a gray wall in lamplight: gray again, not pink, and not half way.
    @Test func grayInLamplightBecomesGray() throws {
        for (name, light) in [("lamplight", (1.4, 1, 0.55)), ("a candle", (1.9, 0.9, 0.2)), ("a toned print", (1.2, 1, 0.72)), ("shade", (0.7, 1, 1.5))] as [(String, Color)] {
            let cast = try picture { x, y in let value = 0.1 + 0.5 * Double(x) / 240 + 0.01 * noise(x, y); return lit((value, value, value), light) }
            let found = try #require(CameraRawLight.color(of: cast)), planted = CameraRawLight.tone(SIMD3(light.red, light.green, light.blue)), off = found - planted
            #expect((off * off).sum().squareRoot() < 0.05, "\(name): \(found) for \(planted)")
            let after = try mean(balanced(cast), 180, 60)
            #expect(apart(after, (0.5, 0.5, 0.5)) < 0.04, "\(name): \(after)")
        }
    }

    /// With less that's gray to go by, still most of the cast goes, the red of it as well as the blue.
    @Test func aStreetWithoutPeopleLosesMostOfItsCast() throws {
        for light in [(1.4, 1, 0.55), (0.7, 1, 1.5)] as [Color] {
            let found = try #require(CameraRawLight.color(of: street(light))), planted = CameraRawLight.tone(SIMD3(light.red, light.green, light.blue))
            #expect(found.x / planted.x > 0.7 && found.y / planted.y > 0.7 && found.x / planted.x < 1.2 && found.y / planted.y < 1.2, "\(found) for \(planted)")
        }
        let found = try #require(CameraRawSettings.autoBalance(of: street()))
        #expect(abs(found.temperature) <= 3 && abs(found.tint) <= 3, "\(found)")
    }

    /// Brighter by a fiftieth, a photo comes to nearly the same.
    @Test func aLittleMoreLightChangesLittle() throws {
        var last: CameraRawLight.Tone?
        for step in 0..<16 {
            let exposure = 0.84 + 0.02 * Double(step), found = try #require(CameraRawLight.color(of: street(Self.lights[0].color, exposure: exposure)))
            if let last {
                let moved = found - last
                #expect((moved * moved).sum().squareRoot() < 0.04, "\(last) then \(found) at \(exposure)")
            }
            last = found
        }
    }

    /// A wall that may be beige, or white in lamplight: the face before it knows.
    @Test func aFacesColorTellsTheLight() throws {
        var light = try #require(CameraRawLight(picture { x, y in
            let shade = 0.75 + 0.3 * Double(x) / 240 + 0.03 * noise(x, y)
            return (0.80 * shade, 0.70 * shade, 0.58 * shade)
        }))
        #expect(light.skins.isEmpty)
        let skin = CameraRawLight.Tone(0.65, -0.34), lamp = CameraRawLight.Tone(0.3, -0.4)
        light.skins = [(skin, 1)]
        let usual = light.likeliest()
        light.skins = [(skin + lamp, 1)]
        let lit = light.likeliest()
        #expect(lit.y < -0.35 && usual.y > lit.y + 0.12, "\(usual) with a usual face, \(lit) with one in lamplight")
        // Two that say half as much each come to one, and one without a say to none.
        light.skins = [(skin, 0.5), (skin, 0.5)]
        let half = light.likeliest() - usual
        #expect((half * half).sum() < 1e-6)
    }

    /// Whether a face's color counts isn't yes or no: a photo a shade darker would flip.
    @Test func aFaceHasLessToSayTheLessOfItIsAlike() throws {
        let skin = CameraRawLight.Tone(0.65, -0.34)
        /// Of a hundred pixels of a face, `alike` are like it, and the others on either side of its color.
        func say(_ alike: Int) -> Double {
            let tones = (0..<100).map { $0 < alike ? skin : skin + ($0 % 2 == 0 ? 1 : -1) * CameraRawLight.Tone(0.9, 0.9) }
            guard let found = CameraRawLight.skin(of: tones) else { return 0 }
            #expect(found.tone == skin)
            return found.say
        }
        #expect(say(100) == 1 && say(60) == 1 && say(16) == 0)
        for alike in stride(from: 16, to: 60, by: 2) {
            #expect(say(alike + 2) >= say(alike) && say(alike + 2) - say(alike) < 0.15, "\(alike): \(say(alike)), \(say(alike + 2))")
        }
    }

    /// Vision takes the room in lamplight for a face when it looks for one that fills the picture, and its red for the skin.
    @Test func aPatternIsNoFace() throws {
        let light = try #require(CameraRawLight(room(Self.lights[0].color)))
        #expect(light.skins.isEmpty)
    }

    /// The average of a close-up is the face's own color, not the light's.
    @Test func skinThatFillsThePictureKeepsItsColor() throws {
        for base in [(0.80, 0.62, 0.53), (0.88, 0.71, 0.62), (0.45, 0.31, 0.25)] as [Color] {
            let before = try skin(base), after = try balanced(before)
            let was = try mean(before, 100, 60), now = try mean(after, 100, 60)
            #expect(apart(was, now) < 0.06, "\(base): \(was) became \(now)")
            #expect((now.red - now.blue) / now.red > 0.7 * (was.red - was.blue) / was.red)
        }
    }

    @Test func aPictureWithoutColorIsLeftAlone() throws {
        let gray = try picture { x, y in let value = Double(x) / 240 * 0.9 + 0.05 + 0.03 * self.noise(x, y); return (value, value, value) }
        #expect(try #require(CameraRawSettings.autoBalance(of: gray)) == (0, 0))
        for value in [0.0, 1.0] {
            #expect(try #require(CameraRawSettings.autoBalance(of: picture { _, _ in (value, value, value) })) == (0, 0), "nothing but \(value)")
        }
        #expect(try CameraRawSettings.autoBalance(of: picture(alpha: { _, _ in 0 }) { _, _ in (1, 0, 0) }) == nil)
    }

    /// A backdrop's color is its own: the average would turn it gray.
    @Test func oneStrongColorDoesNotRunTheSlidersToTheirEnds() throws {
        for color in [(0.80, 0.10, 0.12), (0.12, 0.60, 0.25), (0.15, 0.35, 0.75), (0.90, 0.80, 0.10)] as [Color] {
            for flat in [true, false] {
                let image = try picture { x, y in
                    let shade = flat ? 1 : 0.75 + 0.3 * Double(x) / 240 + 0.03 * self.noise(x, y)
                    return (color.red * shade, color.green * shade, color.blue * shade)
                }
                let found = try #require(CameraRawSettings.autoBalance(of: image))
                #expect(abs(found.temperature) <= 10 && abs(found.tint) <= 10, "\(color) \(flat): \(found)")
            }
        }
    }

    /// A cut-out is judged by what's there of it, and a picture of a few pixels answers too.
    @Test func clearPixelsAndTinyPicturesAreNoTrouble() throws {
        let light = Self.lights[0].color, cast = try room(light), whole = try #require(CameraRawSettings.autoBalance(of: cast))
        let context = try BrushRaster.copy(cast), pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Straight from the room, with all round it clear.
        let cut = try picture(width: 480, height: 480, alpha: { x, y in x < 240 && y < 160 ? 1 : 0 }) { x, y in
            guard x < 240, y < 160 else { return (0, 0, 0) }
            let pixel = pixels + y * context.bytesPerRow + x * 4
            return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
        }
        let found = try #require(CameraRawSettings.autoBalance(of: cut))
        #expect(abs(found.temperature - whole.temperature) <= 3 && abs(found.tint - whole.tint) <= 3, "\(found), \(whole)")
        for side in [1, 2, 7] {
            let tiny = try picture(width: side, height: side) { x, y in lit((x + y) % 2 == 0 ? (0.6, 0.6, 0.6) : (0.3, 0.3, 0.3), light) }
            let found = try #require(CameraRawSettings.autoBalance(of: tiny))
            #expect((-60...0).contains(found.temperature) && abs(found.tint) <= 30, "\(side): \(found)")
        }
    }

    /// Auto reads the layer as it was, not as the sliders leave it: again, it comes to the same.
    @Test func pressedTwiceItComesToTheSame() async throws {
        let cast = try room(Self.lights[0].color), session = EditorSession()
        session.createDocument(width: cast.width, height: cast.height)
        session.insert(ImportedImage(image: cast, thumbnail: cast, name: "Room"))
        session.beginFilter(.cameraRaw)
        await session.applyCameraRawAutoWhiteBalance()
        let first = try #require(session.filterEdit).settings.cameraRaw
        await session.applyCameraRawAutoWhiteBalance()
        #expect(try #require(session.filterEdit).settings.cameraRaw == first && first.whiteBalance == .auto && first.temperature < -5)
        session.cancelFilter()
    }

    // MARK: - The eyedropper

    /// One pixel of a noisy gray is any color; the patch is the gray it is.
    @Test func thePatchEvensOutNoise() throws {
        // 3000 × 2000, for its 5 pixels: only a strip of them drawn.
        let gray = lit((0.5, 0.5, 0.5), Self.lights[0].color), context = try BrushRaster.context(width: 3000, height: 2000, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 900..<1100 {
            for x in 1400..<1600 {
                let pixel = pixels + y * context.bytesPerRow + x * 4
                for (channel, value) in [gray.red, gray.green, gray.blue].enumerated() {
                    pixel[channel] = UInt8((min(1, value + 0.08 * noise(x, y, channel)) * 255).rounded())
                }
                pixel[3] = 255
            }
        }
        let image = try #require(context.makeImage())
        var worst = 0.0, worstPixel = 0.0
        for step in 0..<40 {
            let x = 1420 + step * 4, y = 920 + step * 4, pixel = pixels + y * context.bytesPerRow + x * 4
            let patch = try #require(try CameraRawSettings.patch(of: image, round: CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)))
            worst = max(worst, apart(patch, gray))
            worstPixel = max(worstPixel, apart((Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255), gray))
        }
        #expect(worst < 0.06 && worstPixel > 0.12, "\(worst) for the patch, \(worstPixel) for a pixel alone")
    }

    /// Averaged as light adds up: half black and half white is 188, not 128.
    @Test func thePatchIsAveragedInLinearLight() throws {
        let checks = try picture(width: 30, height: 30) { x, y in let value = x % 3 == 0 ? 0.9 : 0.3; return (value, value, value) }
        let patch = try #require(try CameraRawSettings.patch(of: checks, round: CGPoint(x: 10.5, y: 10.5)))
        let expected = CameraRawSettings.encode((CameraRawSettings.decode(230.0 / 255) + 2 * CameraRawSettings.decode(77.0 / 255)) / 3)
        #expect(abs(patch.red - expected) < 0.002 && patch.red == patch.blue)
    }

    /// Clicked on a gray right beside something red, the red has no part in it.
    @Test func thePatchLeavesOutTheNeighborsColor() throws {
        let gray: Color = (0.50, 0.47, 0.42), image = try picture(width: 60, height: 20) { x, _ in x < 30 ? gray : (0.70, 0.14, 0.12) }
        for x in [15.5, 28.5, 29.5] {
            let found = try #require(try CameraRawSettings.patch(of: image, round: CGPoint(x: x, y: 10.5)))
            #expect(apart(found, gray) < 0.01, "\(x): \(found)")
        }
    }

    @Test func thePatchAnswersAtTheEdgesAndLeavesOutWhatHasNoColor() throws {
        // Blown on the left, black at the bottom, clear on the right, a warm gray in between.
        let warm: Color = (160.0 / 255, 140.0 / 255, 120.0 / 255)
        let image = try picture(width: 40, height: 40, alpha: { x, _ in x >= 30 ? 0 : 1 }) { x, y in
            x < 10 ? (1, 1, 0.9) : y >= 30 ? (0.01, 0, 0.02) : warm
        }
        func patch(_ x: Double, _ y: Double) throws -> Color? { try CameraRawSettings.patch(of: image, round: CGPoint(x: x, y: y)) }
        for (x, y) in [(20.5, 0.0), (20.5, 15.5), (10.5, 15.5), (29.5, 0.5), (29.9, 29.9), (10.0, 29.5)] {
            let found = try #require(try patch(x, y), "\(x), \(y)")
            #expect(abs(found.red - warm.red) < 0.005 && abs(found.green - warm.green) < 0.005 && abs(found.blue - warm.blue) < 0.005, "\(x), \(y): \(found)")
        }
        // Blown, black, clear, and outside. A blown pixel just beside the gray has enough of it round it.
        for (x, y) in [(5.0, 5.0), (0.0, 0.0), (20.0, 35.0), (20.0, 39.9), (30.5, 10.0), (39.5, 39.5), (-1.0, 5.0), (5.0, -0.5), (40.0, 5.0), (5.0, 40.0)] {
            #expect(try patch(x, y) == nil, "\(x), \(y)")
        }
        #expect(try patch(9.5, 15.5) != nil)
    }

    /// Clicked where there's no color to go by, nothing changes, the panel says why, and the eyedropper stays for another try.
    @Test func aBlownOrBlackPatchIsRefused() throws {
        let image = try picture(width: 60, height: 20) { x, _ in x < 20 ? (1, 1, 1) : x < 40 ? (0, 0, 0) : (0.63, 0.55, 0.47) }
        let session = EditorSession()
        session.createDocument(width: 60, height: 20)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Steps"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        edit.samplesWhiteBalance = true
        let before = edit.settings
        for x in [5.0, 30.0] {
            session.sampleCameraRawWhiteBalance(at: CGPoint(x: x, y: 10))
            #expect(edit.settings == before && edit.samplesWhiteBalance && session.brushError == nil && edit.whiteBalanceMissed, "\(x)")
            edit.samplesWhiteBalance = false
            #expect(!edit.whiteBalanceMissed)
            edit.samplesWhiteBalance = true
        }
        session.sampleCameraRawWhiteBalance(at: CGPoint(x: 5, y: 10))
        session.sampleCameraRawWhiteBalance(at: CGPoint(x: 50, y: 10))
        #expect(edit.settings.cameraRaw.temperature < 0 && edit.settings.cameraRaw.whiteBalance == .custom && !edit.whiteBalanceMissed)
        session.cancelFilter()
    }
}
