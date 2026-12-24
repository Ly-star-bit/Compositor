import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// What the face masks take for skin, on faces drawn by hand: beards, a lined forehead, a shine, the shaded side of a face, and
/// where the forehead ends; and what is no skin or no beard though it looks like it.
struct FaceSkinTests {
    private static let width = 600, height = 900
    /// The eyes on y 450, 200 apart; the lips from 632 to 688, the chin's end at 810.
    private static let face = AutoPortraitTests.face(center: CGPoint(x: 300, y: 450))

    /// The skin found on a bare face of `tone` with dark hair above y `hairline`, `noise` all over it, by default as little as
    /// skin's own grain, and what `paint` draws on it, in as much `light` as it says for each place; `face` as it was found on it.
    private func skin(tone: (Double, Double, Double) = (224, 172, 150), hairline: CGFloat = 140, noise: (size: Int, amount: Double) = (1, 3),
                      _ paint: (CGContext) -> Void = { _ in }, light: ((Double, Double) -> Double)? = nil, face: FaceLandmarks = Self.face) throws -> MaskPlane {
        let w = Self.width, h = Self.height
        let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.translateBy(x: 0, y: CGFloat(h)); context.scaleBy(x: 1, y: -1)
        func fill(_ color: (Double, Double, Double), _ rect: CGRect, ellipse: Bool = false) {
            context.setFillColor(red: color.0 / 255, green: color.1 / 255, blue: color.2 / 255, alpha: 1)
            ellipse ? context.fillEllipse(in: rect) : context.fill(rect)
        }
        fill((70, 90, 110), CGRect(x: 0, y: 0, width: w, height: h))
        fill(tone, CGRect(x: 90, y: 60, width: 420, height: 780), ellipse: true)
        fill((30, 22, 20), CGRect(x: 60, y: 0, width: 480, height: hairline))
        paint(context)
        for x in [200.0, 400.0] {
            fill((235, 235, 235), CGRect(x: x - 40, y: 436, width: 80, height: 28), ellipse: true)
            fill((60, 40, 30), CGRect(x: x - 14, y: 436, width: 28, height: 28), ellipse: true)
        }
        fill((170, 70, 75), CGRect(x: 220, y: 632, width: 160, height: 56), ellipse: true)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var pixels = Array(UnsafeBufferPointer(start: bytes, count: w * h * 4))
        for i in 0..<(w * h) {
            // Chance, the same for each square of `size` pixels and on every run.
            var random = UInt32(i % w / noise.size) &* 73_856_093 ^ UInt32(i / w / noise.size) &* 19_349_663
            for _ in 0..<2 { random = (random ^ random >> 13) &* 1_540_483_477 }
            let grain = (Double(random >> 24) / 127.5 - 1) * noise.amount, share = light?(Double(i % w), Double(i / w)) ?? 1
            for channel in 0..<3 { pixels[i * 4 + channel] = UInt8(min(255, max(0, (Double(pixels[i * 4 + channel]) + grain) * share))) }
        }
        return try #require(try FaceMasks.masks(for: face, pixels: pixels, width: w, height: h)).skin
    }

    /// The mean of `plane` over `rect`, 0…1.
    private func covered(_ plane: MaskPlane, _ rect: CGRect) -> Double {
        var sum = 0
        for y in Int(rect.minY)..<Int(rect.maxY) { for x in Int(rect.minX)..<Int(rect.maxX) { sum += Int(plane.data[y * plane.width + x]) } }
        return Double(sum) / 255 / Double(Int(rect.width) * Int(rect.height))
    }

    /// Lines `apart` pixels from each other over `rect`, along it or, `upright`, up and down.
    private func lines(_ context: CGContext, _ color: (Double, Double, Double), in rect: CGRect, apart: CGFloat, thick: CGFloat, upright: Bool) {
        context.setStrokeColor(red: color.0 / 255, green: color.1 / 255, blue: color.2 / 255, alpha: 1)
        context.setLineWidth(thick)
        for at in stride(from: upright ? rect.minX : rect.minY, to: upright ? rect.maxX : rect.maxY, by: apart) {
            context.move(to: upright ? CGPoint(x: at, y: rect.minY) : CGPoint(x: rect.minX, y: at))
            context.addLine(to: upright ? CGPoint(x: at + 4, y: rect.maxY) : CGPoint(x: rect.maxX, y: at + 3))
        }
        context.strokePath()
    }

    private let chin = CGRect(x: 250, y: 710, width: 100, height: 70), lip = CGRect(x: 250, y: 580, width: 100, height: 30)
    private let cheeks = [CGRect(x: 160, y: 540, width: 60, height: 60), CGRect(x: 380, y: 540, width: 60, height: 60)]
    private let forehead = CGRect(x: 230, y: 290, width: 140, height: 80)

    @Test func aBeardsHairsStayOutAndAShavenChinStaysIn() throws {
        let shaven = try skin()
        #expect(covered(shaven, chin) > 0.95 && covered(shaven, lip) > 0.95)
        let bearded = try skin { context in
            lines(context, (92, 62, 48), in: CGRect(x: 220, y: 574, width: 160, height: 50), apart: 7, thick: 3.5, upright: true)
            lines(context, (92, 62, 48), in: CGRect(x: 150, y: 690, width: 300, height: 150), apart: 7, thick: 3.5, upright: true)
        }
        #expect(covered(bearded, chin) < 0.15 && covered(bearded, lip) < 0.3)
        for cheek in cheeks { #expect(covered(bearded, cheek) > 0.95) }
    }

    /// Dark pores here and there, as shaven skin has, are no beard.
    @Test func neitherDarkPoresNorNoiseAreABeard() throws {
        let plane = try skin { context in
            context.setFillColor(red: 0.72, green: 0.5, blue: 0.43, alpha: 1)
            for k in 0..<60 { context.fillEllipse(in: CGRect(x: 160 + (k * 67) % 280, y: 560 + (k * 41) % 220, width: 4, height: 4)) }
        }
        #expect(covered(plane, chin) > 0.95 && covered(plane, lip) > 0.95)
        // Nor is a picture's noise, on a face with its lower half in some shade.
        let noisy = try skin(noise: (3, 40), light: { _, y in 1 - 0.35 * Double(FaceMasks.smooth(Float(y), 594, 606)) })
        #expect(covered(noisy, chin) > 0.8 && covered(noisy, lip) > 0.8)
    }

    @Test func linesAcrossAForeheadStayInAndStrandsOverItStayOut() throws {
        let rect = CGRect(x: 190, y: 270, width: 220, height: 120)
        // The same lines, as dark and as fine: once as a forehead's own, once as a fringe hangs.
        let lined = try skin { lines($0, (176, 124, 102), in: rect, apart: 14, thick: 4, upright: false) }
        #expect(covered(lined, forehead) > 0.9)
        let fringe = try skin { lines($0, (176, 124, 102), in: rect, apart: 14, thick: 4, upright: true) }
        #expect(covered(fringe, forehead) < 0.3)
    }

    @Test func aShineOnBrownSkinStaysInAndAGrayThingAsDarkAsTheSkinDoesNot() throws {
        let brown = (120.0, 78.0, 55.0), spot = CGRect(x: 270, y: 490, width: 60, height: 44)
        func over(_ gray: Double) throws -> Double {
            covered(try skin(tone: brown) { context in
                context.setFillColor(red: gray / 255, green: gray / 255, blue: gray / 255, alpha: 1)
                context.fillEllipse(in: spot.insetBy(dx: -12, dy: -12))
            }, spot)
        }
        #expect(try over(150) > 0.9)
        #expect(try over(86) < 0.5)
    }

    @Test func aCheekInShadowStaysInAndWhatIsBlackDoesNot() throws {
        // Light from the left: past the nose a quarter of it is left.
        func light(_ x: Double, _ y: Double) -> Double { 1 - 0.75 * Double(FaceMasks.smooth(Float(x), 290, 340)) }
        let plane = try skin(light: light)
        for cheek in cheeks { #expect(covered(plane, cheek) > 0.9) }
        #expect(covered(plane, CGRect(x: 380, y: 290, width: 30, height: 70)) > 0.9)
        let lock = CGRect(x: 420, y: 480, width: 40, height: 160)
        let hidden = try skin({ context in
            context.setFillColor(red: 0.09, green: 0.08, blue: 0.08, alpha: 1)
            context.fill(lock)
        }, light: light)
        #expect(covered(hidden, lock.insetBy(dx: 8, dy: 8)) < 0.1)
    }

    /// The outline's arc ends 220 pixels over the eyes, at y 230: skin goes on above it, and hair does not come in, not even
    /// where it is of the skin's own color.
    @Test func aHighForeheadIsSkinUpToTheHair() throws {
        let high = CGRect(x: 240, y: 175, width: 120, height: 45)
        #expect(covered(try skin(hairline: 150), high) > 0.9)
        #expect(covered(try skin(hairline: 150), CGRect(x: 200, y: 60, width: 200, height: 80)) < 0.02)
        let light = try skin(hairline: 0) { context in
            context.setFillColor(red: 0.84, green: 0.65, blue: 0.56, alpha: 1)
            context.fill(CGRect(x: 60, y: 0, width: 480, height: 225))
            lines(context, (182, 134, 112), in: CGRect(x: 60, y: 0, width: 480, height: 221), apart: 9, thick: 3, upright: true)
        }
        #expect(covered(light, CGRect(x: 200, y: 60, width: 200, height: 140)) < 0.05)
        #expect(covered(light, forehead) > 0.9)
    }

    /// On a broad face the forehead goes on past 1.3 eye distances from its middle, at x 40: nothing cuts it off there.
    @Test func aBroadForeheadIsNotCutOffAtItsSides() throws {
        var broad = Self.face
        broad.contour = broad.contour.map { CGPoint(x: 300 + ($0.x - 300) * 1.5, y: $0.y) }
        let plane = try skin(hairline: 80, { context in
            context.setFillColor(red: 224 / 255, green: 172 / 255, blue: 150 / 255, alpha: 1)
            context.fill(CGRect(x: 0, y: 80, width: 600, height: 700))
        }, face: broad)
        #expect(covered(plane, forehead) > 0.95)
        for y in stride(from: CGFloat(240), to: 400, by: 20) {
            let row = stride(from: CGFloat(10), to: 100, by: 4).map { covered(plane, CGRect(x: $0, y: y, width: 4, height: 20)) }
            for (one, next) in zip(row, row.dropFirst()) { #expect(abs(one - next) < 0.2) }
        }
    }

    /// A shine can be as white as a collar or a blanket. It fades into the skin round it; they come in from outside.
    @Test func aWhiteThingOverTheOutlineStaysOutAndAShineWithinItStaysIn() throws {
        let brown = (150.0, 96.0, 60.0), white = CGColor(red: 0.86, green: 0.86, blue: 0.86, alpha: 1)
        for (cloth, seen) in [(CGRect(x: 100, y: 725, width: 400, height: 175), CGRect(x: 250, y: 740, width: 100, height: 40)),
                              (CGRect(x: 390, y: 620, width: 210, height: 280), CGRect(x: 400, y: 640, width: 40, height: 60))] {
            let plane = try skin(tone: brown) { context in
                context.setFillColor(white)
                context.fill(cloth)
            }
            #expect(covered(plane, seen) < 0.05)
            for cheek in cheeks { #expect(covered(plane, cheek) > 0.95) }
        }
        let shining = try skin(tone: brown) { context in
            let fade = CGGradient(colorsSpace: nil, colors: [white, white, white.copy(alpha: 0)!] as CFArray, locations: [0, 0.4, 1])!, middle = CGPoint(x: 300, y: 330)
            context.drawRadialGradient(fade, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 60, options: [])
        }
        #expect(covered(shining, CGRect(x: 270, y: 300, width: 60, height: 60)) > 0.95)
    }

    /// Light hair hanging over the forehead is hardly darker and hardly rougher than the skin.
    @Test func aSoftLightFringeStaysOut() throws {
        let rect = CGRect(x: 190, y: 270, width: 220, height: 120)
        #expect(covered(try skin { lines($0, (206, 154, 132), in: rect, apart: 14, thick: 5, upright: true) }, forehead) < 0.1)
        #expect(covered(try skin { lines($0, (206, 154, 132), in: rect, apart: 14, thick: 5, upright: false) }, forehead) > 0.95)
    }

    /// Round a mouth held wide open there are hard edges and dark folds on a child as well.
    @Test func aMouthWideOpenIsNoBeard() throws {
        var open = Self.face
        open.outerLips = open.outerLips.map { CGPoint(x: $0.x, y: 660 + ($0.y - 660) * 2) }
        open.innerLips = open.innerLips.map { CGPoint(x: $0.x, y: 660 + ($0.y - 660) * 3.2) }
        let plane = try skin({ context in
            for rect in [CGRect(x: 220, y: 570, width: 160, height: 36), CGRect(x: 230, y: 716, width: 140, height: 80)] {
                lines(context, (150, 100, 84), in: rect, apart: 9, thick: 3, upright: false)
            }
        }, face: open)
        #expect(covered(plane, CGRect(x: 250, y: 574, width: 100, height: 14)) > 0.95)
        #expect(covered(plane, CGRect(x: 250, y: 736, width: 100, height: 50)) > 0.95)
    }

    /// Folds from the nose down past the mouth's corners are at the lip's ends, a mustache is in its middle too: with those and a
    /// rough patch on the chin nothing is taken for a beard.
    @Test func foldsBesideAnOlderMouthAreNoMustache() throws {
        let plane = try skin { context in
            for rect in [CGRect(x: 208, y: 574, width: 48, height: 60), CGRect(x: 344, y: 574, width: 48, height: 60), CGRect(x: 208, y: 690, width: 70, height: 90)] {
                lines(context, (92, 62, 48), in: rect, apart: 7, thick: 3.5, upright: true)
            }
        }
        #expect(covered(plane, lip) > 0.95)
        #expect(covered(plane, CGRect(x: 214, y: 580, width: 24, height: 40)) > 0.75)
    }

    /// A gray or white beard need not be darker than the skin: it is told by having no color.
    @Test func aBeardWithoutColorStaysOut() throws {
        for (between, hairs) in [(176.0, 214.0), (120, 146), (60, 76)] {
            let plane = try skin { context in
                context.setFillColor(red: between / 255, green: between / 255, blue: between / 255, alpha: 1)
                for rect in [CGRect(x: 220, y: 574, width: 160, height: 50), CGRect(x: 150, y: 690, width: 300, height: 150)] {
                    context.fill(rect)
                    lines(context, (hairs, hairs, hairs), in: rect, apart: 9, thick: 4, upright: true)
                }
            }
            #expect(covered(plane, chin) < 0.05 && covered(plane, lip) < 0.1)
            for cheek in cheeks { #expect(covered(plane, cheek) > 0.9) }
        }
    }

    /// On a face lying on its side the eye called the left one may be the right one. The dark cheek is still the dark one.
    @Test func whicheverEyeIsTheLeftOneTheDarkCheekStaysIn() throws {
        var other = Self.face
        (other.leftEye, other.rightEye, other.leftPupil, other.rightPupil) = (other.rightEye, other.leftEye, other.rightPupil, other.leftPupil)
        for face in [Self.face, other] {
            let plane = try skin(light: { x, _ in 1 - 0.75 * Double(FaceMasks.smooth(Float(x), 290, 340)) }, face: face)
            for cheek in cheeks { #expect(covered(plane, cheek) > 0.9) }
        }
    }
}
