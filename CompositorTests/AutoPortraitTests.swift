import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// The face masks on a face drawn by hand (skin, hair across the brow, eyes with irises, lips with teeth), and what the
/// one-click retouch makes of them.
@MainActor struct AutoPortraitTests {

    nonisolated static func face(center: CGPoint = CGPoint(x: 300, y: 300)) -> FaceLandmarks {
        func place(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: center.x + x, y: center.y + y) }
        func ring(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ n: Int) -> [CGPoint] {
            (0..<n).map { let a = Double($0) / Double(n) * 2 * .pi; return place(cx + rx * cos(a), cy + ry * sin(a)) }
        }
        let contour = (0...16).map { s -> CGPoint in let a = Double(s) / 16 * .pi; return place(-190 * cos(a), 20 + 340 * sin(a)) }
        return FaceLandmarks(bounds: CGRect(x: 110, y: 100, width: 380, height: 560),
            leftEye: ring(-100, 0, 40, 14, 8), rightEye: ring(100, 0, 40, 14, 8),
            leftBrow: (0..<5).map { place(-140 + Double($0) * 20, -45) }, rightBrow: (0..<5).map { place(60 + Double($0) * 20, -45) },
            nose: [place(0, 20), place(0, 100)], outerLips: ring(0, 210, 80, 28, 12), contour: contour,
            innerLips: ring(0, 210, 60, 14, 10), leftPupil: place(-100, 0), rightPupil: place(100, 0))
    }
    nonisolated static func image() throws -> [UInt8] {
        let w = 600, h = 720
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        func fill(_ r: Double, _ g: Double, _ b: Double, _ rect: CGRect, ellipse: Bool = false) {
            ctx.setFillColor(red: r / 255, green: g / 255, blue: b / 255, alpha: 1)
            ellipse ? ctx.fillEllipse(in: rect) : ctx.fill(rect)
        }
        fill(40, 40, 60, CGRect(x: 0, y: 0, width: 600, height: 720))             // backdrop
        fill(224, 172, 150, CGRect(x: 110, y: 120, width: 380, height: 520), ellipse: true) // skin
        fill(175, 95, 90, CGRect(x: 232, y: 392, width: 16, height: 16), ellipse: true)  // a dark red spot
        fill(225, 120, 110, CGRect(x: 352, y: 412, width: 16, height: 16), ellipse: true) // a red spot
        fill(95, 60, 45, CGRect(x: 262, y: 432, width: 14, height: 14), ellipse: true)    // a mole: dark brown, round, not red
        fill(243, 212, 198, CGRect(x: 390, y: 340, width: 60, height: 50), ellipse: true)   // a shine: brighter and paler
        fill(170, 125, 110, CGRect(x: 380, y: 340, width: 3, height: 60))                 // a crease: a long thin line
        fill(30, 20, 20, CGRect(x: 100, y: 100, width: 400, height: 150))        // hair across the forehead
        for cx in [200.0, 400.0] {
            fill(240, 240, 240, CGRect(x: cx - 40, y: 286, width: 80, height: 28), ellipse: true)
            fill(90, 60, 40, CGRect(x: cx - 14, y: 286, width: 28, height: 28), ellipse: true)
        }
        fill(190, 70, 80, CGRect(x: 220, y: 482, width: 160, height: 56), ellipse: true)   // lips
        fill(245, 245, 240, CGRect(x: 240, y: 496, width: 120, height: 28), ellipse: true) // teeth
        let d = ctx.data!.assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: d, count: w * h * 4))
    }

    /// In a close-up an eye can lie beyond the picture's edge, a guess of which a little may reach in: nothing is made for it.
    @Test func anEyeBeyondTheEdgeIsNoEye() throws {
        let pixels = try Self.image()
        for (cut, both) in [(150, true), (206, false)] {
            // The picture without its first columns; the left eye's middle was at 200, its corner at 240.
            let part = FaceMasks.part(of: pixels, width: 600, columns: cut..<600, rows: 0..<720)
            let face = Self.face().mapped { CGPoint(x: $0.x - CGFloat(cut), y: $0.y) }
            let set = try #require(try FaceMasks.masks(for: [face], over: part, width: 600 - cut, height: 720))
            func most(_ plane: MaskPlane, _ columns: Range<Int>) -> UInt8 {
                (0..<720).map { y in columns.map { plane.data[y * plane.width + $0] }.max() ?? 0 }.max() ?? 0
            }
            for plane in [set.eyeWhites, set.irises, set.liner, set.lids, set.aegyo] {
                #expect((most(plane, 0..<(290 - cut)) > 60) == both && most(plane, (310 - cut)..<(600 - cut)) > 60)
            }
            #expect(set.skin.data[300 * set.width + max(0, 206 - cut)] < 100, "nor is it skin")
        }
    }

    private func masks() throws -> FaceMaskSet {
        try #require(try FaceMasks.masks(for: Self.face(), pixels: Self.image(), width: 600, height: 720))
    }
    private func value(_ plane: MaskPlane?, _ x: Int, _ y: Int) -> Int { plane.map { Int($0.data[y * $0.width + x]) } ?? -1 }

    /// The drawn face with its eyes' outlines at `left` and `right` of their height, and skin round them, or all over an eye
    /// that `isShut`.
    private func masks(left: Double, right: Double, isShut: (left: Bool, right: Bool)) throws -> FaceMaskSet {
        var face = Self.face(), pixels = try Self.image()
        face.leftEye = face.leftEye.map { CGPoint(x: $0.x, y: 300 + ($0.y - 300) * left) }
        face.rightEye = face.rightEye.map { CGPoint(x: $0.x, y: 300 + ($0.y - 300) * right) }
        for (cx, height, shut) in [(200, left, isShut.left), (400, right, isShut.right)] {
            for y in 284...316 {
                for x in (cx - 42)...(cx + 42) {
                    let dx = Double(x - cx) / 40, dy = Double(y - 300) / 14 / height
                    guard shut || dx * dx + dy * dy > 1 else { continue }
                    // Skin, with the lashes a dark line over it.
                    let lash = shut && y > 300 && y < 303, color: [UInt8] = lash ? [60, 40, 36] : [224, 172, 150]
                    for k in 0..<3 { pixels[(y * 600 + x) * 4 + k] = color[k] }
                }
            }
        }
        return try #require(try FaceMasks.masks(for: face, pixels: pixels, width: 600, height: 720))
    }

    @Test func aShutEyeHasNoIrisAndNoWhite() throws {
        let set = try masks(left: 0.25, right: 0.25, isShut: (true, true))
        #expect(set.irises.data.allSatisfy { $0 == 0 } && set.eyeWhites.data.allSatisfy { $0 == 0 } && set.catchlights.data.allSatisfy { $0 == 0 })
        // Shadow and a line along the lashes are for lids.
        #expect(value(set.lids, 200, 285) > 100 && (set.liner.data.max() ?? 0) > 200)
    }

    @Test func aNarrowEyeKeepsItsIrisAndWhite() throws {
        for height in [0.5, 0.7] {
            let set = try masks(left: height, right: height, isShut: (false, false))
            #expect(value(set.irises, 200, 300) > 220 && value(set.irises, 400, 300) > 220, "at \(height)")
            #expect(value(set.eyeWhites, 175, 300) > 130, "at \(height)")
        }
    }

    /// The outlines of a pair are found alike: a wink is told by what shows in each eye.
    @Test func aWinkKeepsOnlyTheOpenEye() throws {
        let set = try masks(left: 0.65, right: 0.65, isShut: (false, true))
        #expect(value(set.irises, 200, 300) > 220 && value(set.irises, 400, 300) < 5)
    }

    @Test func irisesFadeAsAnEyeCloses() throws {
        let values = try [0.3, 0.38, 0.42, 0.46, 0.6].map { try value(masks(left: $0, right: $0, isShut: (false, false)).irises, 200, 300) }
        #expect(values == values.sorted() && values.first! < 5 && values.last! > 220)
        #expect(values.contains { $0 > 30 && $0 < 200 })
    }

    /// A brow's points go round it: the mask is all of it, not its outline.
    @Test func browsAreFilledNotRinged() throws {
        var face = Self.face()
        func brow(_ cx: CGFloat) -> [CGPoint] {
            [(-55, 0), (-25, -14), (20, -16), (55, -4), (20, 12), (-25, 14)].map { CGPoint(x: cx + $0.0, y: 252 + $0.1) }
        }
        face.leftBrow = brow(190); face.rightBrow = brow(410)
        let set = try #require(try FaceMasks.masks(for: face, pixels: Self.image(), width: 600, height: 720))
        for x in [160, 175, 190, 205, 220] { #expect(value(set.brows, x, 252) > 230, "at \(x)") }
        #expect(value(set.brows, 190, 224) < 20 && value(set.brows, 190, 280) < 20 && value(set.brows, 300, 252) < 5)
        // Points along the brow only are a line through it.
        let line = try masks()
        #expect(value(line.brows, 200, 255) > 230 && value(line.brows, 200, 235) < 20)
    }

    @Test func skinIsTheCheeksNotHairEyesOrLips() throws {
        let set = try masks()
        #expect(value(set.skin, 220, 370) > 230)
        #expect(value(set.skin, 300, 150) < 10)
        #expect(value(set.skin, 300, 515) < 10)
    }

    @Test func eyesSplitIntoWhitesAndIrises() throws {
        let set = try masks()
        #expect(value(set.eyeWhites, 175, 300) > 150 && value(set.eyeWhites, 200, 300) < 30)
        #expect(value(set.irises, 200, 300) > 200 && value(set.irises, 175, 300) < 30)
        #expect(value(set.underEyes, 200, 330) > 150 && value(set.underEyes, 200, 300) < 10)
    }

    @Test func lipsAndTeethDoNotOverlap() throws {
        let set = try masks()
        #expect(value(set.lips, 300, 490) > 200 && value(set.lips, 300, 510) < 10)
        #expect(value(set.teeth, 300, 510) > 200 && value(set.teeth, 300, 530) < 10)
    }

    @Test func aClosedMouthHasNoTeeth() throws {
        var face = Self.face()
        face.innerLips = []
        let set = try #require(try FaceMasks.masks(for: face, pixels: Self.image(), width: 600, height: 720))
        #expect(set.teeth == nil)
    }

    @Test func strengthScalesEachPartsOpacity() {
        var options = AutoPortraitOptions()
        options.strength = 100
        options.style = .refined
        #expect(AutoPortraitPart.smoothing.opacity(options) == 1)
        #expect(abs(AutoPortraitPart.lips.opacity(options) - 0.5) < 1e-9)
        options.strength = 0
        #expect(AutoPortraitPart.allCases.allSatisfy { $0.opacity(options) == 0 })
        options.strength = 100; options.style = .glam
        #expect(AutoPortraitPart.allCases.allSatisfy { $0.opacity(options) <= 1 })
    }

    @Test func spotsAreFoundAndCleanSkinIsNot() throws {
        let set = try masks()
        #expect(value(set.blemishes, 240, 400) > 200 && value(set.blemishes, 360, 420) > 150)
        #expect(value(set.blemishes, 300, 380) < 10 && value(set.blemishes, 220, 370) < 10)
    }

    @Test func molesAndCreasesAreNotSpots() throws {
        let set = try masks()
        // A round dark brown mole stays; a long thin line is a crease, not a blemish.
        #expect(value(set.blemishes, 269, 439) < 10)
        #expect(value(set.blemishes, 381, 370) < 10)
    }

    @Test func catchLightsSitOnTheIrisAwayFromThePupil() throws {
        let set = try masks()
        #expect(value(set.catchlights, 193, 293) > 150)
        #expect(value(set.catchlights, 200, 300) < 20 && value(set.catchlights, 220, 370) < 5)
    }

    @Test func relightFavorsTheSideTheLightComesFrom() throws {
        let build = AutoPortraitBuild(masks: try masks(), smooth: nil, spot: nil, tone: nil, faceWidth: 380)
        let fromLeft = try #require(try build.relightMask(angle: 180)), fromRight = try #require(try build.relightMask(angle: 0))
        #expect(value(fromLeft, 200, 380) > value(fromLeft, 400, 380) + 60)
        #expect(value(fromRight, 400, 380) > value(fromRight, 200, 380) + 60)
        #expect(value(fromLeft, 40, 40) < 5)
    }

    @Test func facesFoundInACropComeBackInThePhotosPixels() {
        let face = Self.face()
        let moved = face.mapped { CGPoint(x: $0.x + 100, y: $0.y - 50) }
        #expect(moved.leftPupil == CGPoint(x: face.leftPupil!.x + 100, y: face.leftPupil!.y - 50))
        #expect(moved.bounds == face.bounds.offsetBy(dx: 100, dy: -50))
        #expect(moved.contour.count == face.contour.count && moved.innerLips.count == face.innerLips.count)
    }

    @Test func overlapIsTheShareOfTheSmallerBox() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(FaceDetection.overlap(a, CGRect(x: 50, y: 0, width: 100, height: 100)) == 0.5)
        #expect(FaceDetection.overlap(a, CGRect(x: 10, y: 10, width: 20, height: 20)) == 1)
        #expect(FaceDetection.overlap(a, CGRect(x: 200, y: 200, width: 20, height: 20)) == 0)
    }

    /// A close-up's face goes on past the picture's edges, and its turn is one of a few round numbers.
    @Test(arguments: [0, Double.pi / 4, -.pi / 4]) func aFaceThatGoesOnPastThePictureHasMasks(yaw: Double) throws {
        for (zoom, dx, dy) in [(2.0, -300.0, -300.0), (3, -300, -600), (3, -1100, -700)] {
            var face = Self.face().mapped { CGPoint(x: $0.x * zoom + dx, y: $0.y * zoom + dy) }
            face.yaw = yaw
            let small = try Self.image()
            var pixels = [UInt8](repeating: 255, count: 600 * 720 * 4)
            for y in 0..<720 { for x in 0..<600 {
                let sx = Int((Double(x) - dx) / zoom), sy = Int((Double(y) - dy) / zoom)
                for k in 0..<4 { pixels[(y * 600 + x) * 4 + k] = small[(min(719, max(0, sy)) * 600 + min(599, max(0, sx))) * 4 + k] }
            } }
            let set = try #require(try FaceMasks.masks(for: face, pixels: pixels, width: 600, height: 720))
            let covered = set.skin.data.count { $0 > 200 }
            #expect(covered > 600 * 720 / 5, "\(covered) at \(zoom) from \(dx), \(dy)")
        }
    }

    /// Room round the picture finds no face where there is none, and Set Up then goes by the picture's size.
    @Test func aPictureWithoutAFaceHasNoneUpClose() throws {
        let context = try BrushRaster.context(width: 640, height: 480, mask: false)
        for y in 0..<12 {
            context.setFillColor(CGColor(srgbRed: 0.3, green: CGFloat(y) / 24 + 0.3, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: y * 40, width: 640, height: 40))
        }
        let image = try #require(context.makeImage())
        #expect(try FaceDetection.closeUp(in: image).isEmpty)
        #expect(PortraitPixels.facePlaces(in: image).isEmpty)
    }

    /// Curls beside a face that fills much of the picture are no second face; someone farther off is, and so is anyone beside a small one.
    @Test func whatIsRoundALargeFaceIsItsOwnPersons() {
        let large = CGRect(x: 900, y: 400, width: 980, height: 980)
        #expect(FaceDetection.isPart(CGRect(x: 460, y: 860, width: 690, height: 690), of: large, short: 1590))
        #expect(FaceDetection.isPart(CGRect(x: 1950, y: 1200, width: 220, height: 220), of: large, short: 1590))
        #expect(!FaceDetection.isPart(CGRect(x: 80, y: 700, width: 220, height: 220), of: large, short: 1590))
        #expect(!FaceDetection.isPart(CGRect(x: 460, y: 860, width: 690, height: 690), of: large, short: 4000))
    }

    @Test func theCropRoundAFaceStaysInsideThePhoto() throws {
        let image = try #require(try BrushRaster.context(width: 600, height: 720, mask: false).makeImage())
        let rect = try #require(FaceDetection.cropRect(for: Self.face(), in: image))
        #expect(CGRect(x: 0, y: 0, width: 600, height: 720).contains(rect) && rect.width >= 32)
        var tiny = Self.face(); tiny.bounds = CGRect(x: 10, y: 10, width: 4, height: 4)
        #expect(FaceDetection.cropRect(for: tiny, in: image) == nil)
    }

    @Test func theFacesEdgeIsTheRimNotItsMiddle() throws {
        let set = try masks()
        #expect(value(set.rim, 130, 380) > 120 && value(set.rim, 300, 400) < 10)
        #expect(value(set.highlights, 300, 360) > 80 && value(set.highlights, 180, 420) < 10)
    }

    @Test func curvesPartsTakeTheirCurvesFromTheOptions() {
        var options = AutoPortraitOptions()
        #expect(AutoPortraitPart.smoothing.channels(options) == nil)
        options.eyeWhitesLift = 40
        #expect(AutoPortraitPart.eyeWhites.channels(options)?[0]?[1].y == 168)
        options.teethYellow = 0
        #expect(AutoPortraitPart.teeth.channels(options)?[3]?[1].y == 128)
        #expect(AutoPortraitPart.lips.channels(options)?[2]?[1].y == 122)
        // Every Curves part makes a valid curve at the sliders' extremes.
        options.eyeWhitesLift = 50; options.browDepth = 50; options.lipsDepth = 30; options.contourDepth = 40
        for part in AutoPortraitPart.allCases {
            var settings = CurvesSettings()
            for (channel, points) in part.channels(options) ?? [:] { settings.channels[channel] = points }
            #expect(settings.isValid)
        }
    }

    @Test func eachPartsAmountScalesItsOpacity() {
        var options = AutoPortraitOptions()
        options.strength = 100; options.style = .refined
        options.amounts[.lips] = 50
        #expect(abs(AutoPortraitPart.lips.opacity(options) - 0.25) < 1e-9)
        #expect(AutoPortraitPart.smoothing.opacity(options) == 1)
    }

    @Test func makeupPlacesAreOnTheLidsLashesAndLowerLip() throws {
        let set = try masks()
        #expect(value(set.lids, 200, 282) > 60 && value(set.lids, 200, 300) < 20 && value(set.lids, 300, 400) < 5)
        #expect(value(set.liner, 200, 287) > 150 && value(set.liner, 220, 370) < 5)
        // The lower lip runs from the opening (524) to its foot (538): the gloss sits on its middle.
        #expect(value(set.lipGloss, 300, 531) > 150 && value(set.lipGloss, 300, 490) < 5 && value(set.lipGloss, 300, 541) < 20)
    }

    @Test func aSolidColorImageHoldsItsColor() throws {
        let color = MakeupColor(0.86, 0.32, 0.45)
        let image = try MakeupPixels.solid(color)
        #expect(MakeupPixels.holds(image, color))
        #expect(!MakeupPixels.holds(image, MakeupColor(0.2, 0.32, 0.45)))
    }

    @Test func finishSetsTheGlossAndTurnedOffLipsHaveNone() {
        var options = MakeupOptions()
        options.finish = .matte
        #expect(MakeupPart.gloss.opacity(options) == 0)
        options.finish = .gloss
        #expect(MakeupPart.gloss.opacity(options) > 0.5)
        options.lipstick.isOn = false
        #expect(MakeupPart.gloss.opacity(options) == 0)
        options.blush.amount = 40
        #expect(abs(MakeupPart.blush.opacity(options) - 0.4) < 1e-9)
    }

    @Test func everyLookHasUsableColors() {
        for look in MakeupLook.allCases {
            let o = look.options
            for part in MakeupPart.allCases {
                let c = o.item(part).color
                #expect((0...1).contains(c.red) && (0...1).contains(c.green) && (0...1).contains(c.blue))
                #expect((0...1).contains(part.opacity(o)))
            }
        }
        #expect(Set(MakeupLook.allCases.map { $0.options.lipstick.color.red }).count > 3)
    }

    @Test func shineIsWhereSkinIsBrighterAndPalerThanItsSurroundings() throws {
        let set = try #require(try FaceMasks.masks(for: Self.face(), pixels: Self.image(), width: 600, height: 720, includeShine: true))
        #expect(value(set.shine, 420, 365) > 200)
        #expect(value(set.shine, 220, 370) < 10 && value(set.shine, 300, 330) < 10 && value(set.shine, 300, 280) < 10)
        // Not asked for, there is none.
        #expect(try masks().shine.isEmpty)
    }

    @Test func theSkinColorFieldIsTheSkinsOwnNotTheLipsNextToIt() throws {
        let set = try masks()
        let field = try #require(try FaceMasks.skinColorField(pixels: Self.image(), skin: set.skin, sigma: 12, width: 600, height: 720))
        let context = try BrushRaster.copy(field)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Just above the lips: skin, which the lips' red must not have tinted.
        let i = 470 * context.bytesPerRow + 300 * 4
        #expect(abs(Int(data[i]) - 224) < 8 && abs(Int(data[i + 1]) - 172) < 10 && abs(Int(data[i + 2]) - 150) < 10)
    }

    @Test func fineTextureIsMeasuredAndSmoothingLowersIt() throws {
        let width = 200, height = 200
        var skin = MaskPlane(width: width, height: height)
        skin.data = [UInt8](repeating: 255, count: width * height)
        var noisy = [UInt8](repeating: 255, count: width * height * 4), flat = noisy
        var seed: UInt32 = 7
        for i in 0..<(width * height) {
            seed = seed &* 1664525 &+ 1013904223
            let grain = UInt8(170 + (seed >> 24) % 21)
            for c in 0..<3 { noisy[i * 4 + c] = grain; flat[i * 4 + c] = 180 }
        }
        let rough = FaceMasks.textureEnergy(pixels: noisy, skin: skin, sigma: 2, width: width, height: height)
        let smooth = FaceMasks.textureEnergy(pixels: flat, skin: skin, sigma: 2, width: width, height: height)
        #expect(rough > 3 && smooth < 0.5)
    }

    @Test func aShadowIsStrongestAtTheLashLineAndFadesTowardTheBrow() throws {
        let set = try masks()
        // Strongest just above the lash line, then fading up toward the brow, and off the brow itself (at 255).
        #expect(value(set.lids, 200, 276) > 120)
        #expect(value(set.lids, 200, 276) > value(set.lids, 200, 266) + 40)
        #expect(value(set.lids, 200, 255) < 20 && value(set.lids, 200, 250) < 20)
    }

    @Test func noMarkIsTheStartOfAnother() {
        let marks = PortraitRetouchNames.allMarks
        for a in marks { for b in marks where a != b { #expect(!a.hasPrefix(b), "\(a) starts with \(b)") } }
        #expect(Set(marks).count == marks.count)
    }

    @Test func aRetouchFolderGoesAboveTheWholeOfTheFrequencyFolder() {
        var photo = ImageLayer(name: "Photo", blankSize: CGSize(width: 10, height: 10))
        photo.parentID = nil
        var folder = ImageLayer(name: PortraitRetouchNames.frequencyFolder, blankSize: CGSize(width: 10, height: 10))
        folder.isGroup = true
        var low = ImageLayer(name: "Low", blankSize: CGSize(width: 10, height: 10)); low.parentID = folder.id
        var high = ImageLayer(name: "High", blankSize: CGSize(width: 10, height: 10)); high.parentID = folder.id
        let other = ImageLayer(name: "Logo", blankSize: CGSize(width: 10, height: 10))
        let layers = [photo, folder, low, high, other]
        #expect(EditorSession.retouchInsertionIndex(in: layers, photo: photo, above: [PortraitRetouchNames.frequencyMark]) == 4)
        // Without the folder named, just above the photo.
        #expect(EditorSession.retouchInsertionIndex(in: layers, photo: photo, above: []) == 1)
        #expect(EditorSession.retouchInsertionIndex(in: [photo, other], photo: photo, above: [PortraitRetouchNames.frequencyMark]) == 1)
    }

    @Test func makeupCompanionsPullLightnessAFractionAndFollowTheSwitch() {
        var options = MakeupOptions()
        options.lipstick.amount = 100; options.finish = .matte
        #expect(abs(MakeupPart.lipstickTone.opacity(options) - 0.30) < 1e-9)
        options.finish = .satin
        #expect(abs(MakeupPart.lipstickTone.opacity(options) - 0.35) < 1e-9)
        #expect(MakeupPart.shadowTone.opacity(options) <= 0.30 && MakeupPart.browsTone.opacity(options) <= 0.20)
        options.lipstick.isOn = false
        #expect(MakeupPart.lipstick.opacity(options) == 0 && MakeupPart.lipstickTone.opacity(options) == 0 && MakeupPart.gloss.opacity(options) == 0)
        // A companion shares its item's color, and a lightness companion is a Luminosity layer under Color's.
        #expect(MakeupOptions().item(.lipstickTone) == MakeupOptions().item(.lipstick) && MakeupPart.lipstickTone.blend == .luminosity)
    }

    @Test func turningAnAutoPartOffHidesItAndTheDeShinePairFollowsOneAmount() {
        var options = AutoPortraitOptions()
        options.deShine = true; options.amounts[.deShine] = 50
        #expect(AutoPortraitPart.deShine.opacity(options) > 0)
        #expect(abs(AutoPortraitPart.deShineTone.opacity(options) / AutoPortraitPart.deShine.opacity(options) - 0.5 / 0.9) < 1e-9)
        options.deShine = false
        #expect(AutoPortraitPart.deShine.opacity(options) == 0 && AutoPortraitPart.deShineTone.opacity(options) == 0)
        options.lips = false
        #expect(AutoPortraitPart.lips.opacity(options) == 0)
        // The whites come down by the depth and the middle stays.
        let curve = AutoPortraitCurves.pullWhites(16)
        #expect(curve.last == CurvePoint(x: 255, y: 239) && curve[1] == CurvePoint(x: 128, y: 128))
    }

    @Test func aFaceCutOffByThePicturesEdgeIsWorkedOnWithoutRunningPastIt() throws {
        // Vision places a cut-off face's points beyond the picture: the eyes above its top, past its side, or all of it outside.
        for shift in [CGPoint(x: 0, y: -330), CGPoint(x: 0, y: -305), CGPoint(x: 520, y: 0), CGPoint(x: -250, y: 0),
                      CGPoint(x: 0, y: 500), CGPoint(x: -700, y: -700), CGPoint(x: 2000, y: 3000)] {
            let face = Self.face().mapped { CGPoint(x: $0.x + shift.x, y: $0.y + shift.y) }
            _ = try FaceMasks.masks(for: face, pixels: Self.image(), width: 600, height: 720, includeHair: true, includeShine: true,
                                    includeWrinkles: true)
        }
        #expect(FaceMasks.span(-20, -5, limit: 100).isEmpty && FaceMasks.span(120, 140, limit: 100).isEmpty)
        #expect(FaceMasks.span(-3.5, 4.2, limit: 100) == 0..<5 && FaceMasks.span(90, 300, limit: 100) == 90..<100)
        #expect(FaceMasks.span(.nan, 4, limit: 100).isEmpty && FaceMasks.span(0, 10, limit: 0).isEmpty)
    }

    @Test func theNosesFootIsItsLowestPointWhereTheNostrilsAre() throws {
        let face = Self.face()
        #expect(FaceMasks.noseBase(face, try #require(FaceFrame(face))) == face.nose.max { $0.y < $1.y })
        // Turned upside down, it is the highest point in the picture.
        let turned = face.mapped { CGPoint(x: 600 - $0.x, y: 720 - $0.y) }
        #expect(FaceMasks.noseBase(turned, try #require(FaceFrame(turned))) == turned.nose.min { $0.y < $1.y })
    }

    @Test func aPartsLayerIsTheOneInItsOwnFolderNotAnotherWithItsMark() {
        let session = EditorSession()
        session.createDocument(width: 100, height: 100)
        let size = CGSize(width: 100, height: 100)
        var folder = ImageLayer(name: PortraitRetouchNames.autoFolder, blankSize: size)
        folder.isGroup = true
        var auto = ImageLayer(name: PortraitRetouchNames.autoSmoothing, blankSize: size)
        auto.parentID = folder.id
        // The Set Up page's own smoothing layer, above the Auto Portrait, begins with the same mark.
        let manual = ImageLayer(name: PortraitRetouchNames.smoothing, blankSize: size)
        session.document?.layers = [folder, auto, manual]
        #expect(session.retouchLayer(marked: PortraitRetouchNames.smoothingMark)?.id == manual.id)
        #expect(session.autoPortraitLayer(.smoothing)?.id == auto.id)
        #expect(session.hasAutoPortraitPart(.smoothing) && !session.hasAutoPortraitPart(.lips) && session.makeupLayer(.lipstick) == nil)
    }

    @Test func blurKeepsAFlatMaskFlat() throws {
        var plane = MaskPlane(width: 64, height: 48)
        plane.data = [UInt8](repeating: 200, count: plane.data.count)
        #expect(plane.blurred(sigma: 4).data.allSatisfy { $0 == 200 })
    }

    /// Only the part round what a mask covers is blurred: the same bytes as blurring the whole of it, wherever it lies.
    @Test func blurringOnlyWhatAMaskCoversChangesNothing() {
        func whole(_ plane: MaskPlane, sigma: Double) -> [UInt8] {
            let radius = max(1, Int((((4 * sigma * sigma + 1).squareRoot() - 1) / 2).rounded())), w = plane.width, h = plane.height
            var data = plane.data
            func pass(_ dx: Int, _ dy: Int) {
                let source = data
                for y in 0..<h {
                    for x in 0..<w {
                        var sum = 0
                        for k in -radius...radius { sum += Int(source[min(h - 1, max(0, y + k * dy)) * w + min(w - 1, max(0, x + k * dx))]) }
                        data[y * w + x] = UInt8((Double(sum) / Double(radius * 2 + 1)).rounded())
                    }
                }
            }
            for _ in 0..<3 { pass(1, 0); pass(0, 1) }
            return data
        }
        var random = SystemRandomNumberGenerator()
        for round in 0..<60 {
            let w = Int.random(in: 2...70, using: &random), h = Int.random(in: 2...50, using: &random)
            var plane = MaskPlane(width: w, height: h)
            // A patch anywhere, its corner or an edge often against the picture's; every tenth mask is empty.
            let x = Int.random(in: 0..<w, using: &random), y = Int.random(in: 0..<h, using: &random)
            if round % 10 != 0 {
                for j in y..<min(h, y + Int.random(in: 1...20, using: &random)) {
                    for i in x..<min(w, x + Int.random(in: 1...20, using: &random)) { plane.data[j * w + i] = UInt8.random(in: 1...255, using: &random) }
                }
            }
            let sigma = Double.random(in: 0.5...12, using: &random)
            #expect(plane.blurred(sigma: sigma).data == whole(plane, sigma: sigma), "\(w)×\(h), a patch from \(x), \(y), sigma \(sigma)")
        }
    }

    @Test func theFullnessUnderTheEyeIsABandBelowTheLowerLidWithItsShadeUnderIt() throws {
        let set = try masks()
        // The lower lid is at 314: the band lies just under it, the shade under the band; neither on the eye or the cheek.
        #expect(value(set.aegyo, 200, 324) > 150 && value(set.aegyo, 200, 300) == 0 && value(set.aegyo, 220, 370) == 0)
        #expect(value(set.aegyoShade, 200, 338) > 60 && value(set.aegyoShade, 200, 338) > value(set.aegyo, 200, 338))
        #expect(value(set.aegyoShade, 200, 318) < 10 && value(set.aegyoShade, 200, 300) == 0)
        // Fading out toward the eye's corners.
        #expect(value(set.aegyo, 200, 324) > value(set.aegyo, 160, 316) + 40)
    }

    @Test func theAegyoLayersFollowItsSwitchAndAmount() {
        var options = MakeupOptions()
        #expect(MakeupPart.aegyo.opacity(options) == 0 && MakeupPart.aegyoShade.opacity(options) == 0)
        options.aegyo.isOn = true
        options.aegyo.amount = 40
        #expect(abs(MakeupPart.aegyo.opacity(options) - 0.4) < 1e-9 && abs(MakeupPart.aegyoShade.opacity(options) - 0.4) < 1e-9)
        // The band is lifted and its shade pulled down, lightness only.
        let band = MakeupPart.aegyo.channels(options)?[0] ?? [], shade = MakeupPart.aegyoShade.channels(options)?[0] ?? []
        #expect(band.contains { $0.y > $0.x + 0.02 } && shade.contains { $0.y < $0.x - 0.02 })
        #expect(MakeupPart.aegyo.blend == .luminosity && MakeupPart.aegyoShade.blend == .luminosity)
    }

    @Test func skinToneGoesFairerOrTannedAndWarmerOrCooler() {
        var options = AutoPortraitOptions()
        #expect(AutoPortraitPart.skinTone.opacity(options) == 0)
        options.skinTone = true
        options.skinFair = 50
        options.skinWarmth = 40
        #expect(AutoPortraitPart.skinTone.opacity(options) > 0)
        let fair = AutoPortraitPart.skinTone.channels(options) ?? [:]
        func bend(_ points: [CurvePoint]?) -> Double {
            let moves: [Double] = (points ?? []).map { $0.y - $0.x }
            return moves.max { abs($0) < abs($1) } ?? 0
        }
        #expect(bend(fair[0]) > 0.02 && bend(fair[1]) > 0.01 && bend(fair[3]) < -0.01)
        options.skinFair = -50
        options.skinWarmth = -40
        let tan = AutoPortraitPart.skinTone.channels(options) ?? [:]
        #expect(bend(tan[0]) < -0.02 && bend(tan[1]) < -0.01 && bend(tan[3]) > 0.01)
    }

    private func part(_ name: String, in folder: UUID?, opacity: Double = 1) -> ImageLayer {
        var layer = ImageLayer(name: name, blankSize: CGSize(width: 10, height: 10))
        layer.parentID = folder
        layer.opacity = opacity
        return layer
    }

    @Test func bringingARetouchUpToDateKeepsWhatIsThereAndAddsWhatIsMissing() throws {
        let names = PortraitRetouchNames.self
        let photo = part("Photo", in: nil)
        var folder = ImageLayer(name: names.autoFolder, blankSize: CGSize(width: 10, height: 10))
        folder.isGroup = true
        // The folder as it stands: glow painted and turned down, a layer the user added, lips, and teeth (not among what is made now).
        var glow = part(names.glow, in: folder.id, opacity: 0.3)
        let painted = try LayerMask.asset(from: try MaskPlane(width: 4, height: 4).image(width: 4, height: 4))
        glow.mask = LayerMask(asset: painted, placement: nil, isLinked: false)
        let mine = part("My own layer", in: folder.id)
        let teeth = part(names.teeth, in: folder.id)
        let lips = part(names.lips, in: folder.id, opacity: 0.2)
        let other = part("Logo", in: nil)
        // As it would be made now: tone (new), glow, eye whites (new), lips.
        let fresh = [part(names.tone, in: nil), part(names.glow, in: nil), part(names.eyeWhites, in: nil), part(names.lips, in: nil)]
        let result = EditorSession.refreshedRetouch([photo, folder, glow, mine, teeth, lips, other], folder: folder.id, parts: fresh,
                                                    marks: AutoPortraitPart.allCases.map(\.mark), freshPixels: true)
        #expect(result.map(\.name) == ["Photo", names.autoFolder, names.tone, names.glow, names.eyeWhites, "My own layer", names.teeth, names.lips, "Logo"])
        // What was there is the same layer, as it was painted and set.
        let keptGlow = try #require(result.first { $0.id == glow.id })
        #expect(keptGlow.opacity == 0.3 && keptGlow.mask?.asset.image === painted.image)
        // Nothing is taken out: a part not made this time stays, with whatever was painted on it.
        #expect(result.first { $0.id == lips.id }?.opacity == 0.2 && result.contains { $0.id == teeth.id })
        // What was added is in the folder.
        #expect(result.filter { $0.name == names.tone || $0.name == names.eyeWhites }.allSatisfy { $0.parentID == folder.id })
    }

    @Test func aCopyOfThePhotoTakesFreshPixelsButKeepsItsMask() throws {
        let names = PortraitRetouchNames.self
        func pixels(_ gray: CGFloat) throws -> ImportedImage {
            let context = try BrushRaster.context(width: 4, height: 4, mask: false)
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            let image = try #require(context.makeImage())
            return ImportedImage(image: image, thumbnail: image, name: "copy")
        }
        var folder = ImageLayer(name: names.autoFolder, blankSize: CGSize(width: 4, height: 4))
        folder.isGroup = true
        var old = ImageLayer(asset: try pixels(0.2), origin: .zero)
        old.name = names.autoSmoothing
        old.parentID = folder.id
        old.opacity = 0.45
        let painted = try LayerMask.asset(from: try MaskPlane(width: 4, height: 4).image(width: 4, height: 4))
        old.mask = LayerMask(asset: painted, placement: nil, isLinked: false)
        var new = ImageLayer(asset: try pixels(0.8), origin: .zero)
        new.name = names.autoSmoothing
        let result = EditorSession.refreshedRetouch([folder, old], folder: folder.id, parts: [new],
                                                    marks: AutoPortraitPart.allCases.map(\.mark), freshPixels: true)
        #expect(result.count == 2 && result[1].id == old.id && result[1].asset?.image === new.asset?.image)
        #expect(result[1].opacity == 0.45 && result[1].mask?.asset.image === painted.image)
        // Makeup's solid colors are left alone: `setMakeup` owns them.
        let untouched = EditorSession.refreshedRetouch([folder, old], folder: folder.id, parts: [new],
                                                       marks: AutoPortraitPart.allCases.map(\.mark), freshPixels: false)
        #expect(untouched[1].asset?.image === old.asset?.image)
        // A mask still as a build made it is made afresh (the face may have moved); one painted since is kept.
        let made = try LayerMask.asset(from: try MaskPlane(width: 4, height: 4).image(width: 4, height: 4))
        new.mask = LayerMask(asset: made, placement: nil, isLinked: false)
        RetouchMaskMemory.shared.remember([old])
        #expect(RetouchMaskMemory.shared.isAsMade(old))
        let renewed = EditorSession.refreshedRetouch([folder, old], folder: folder.id, parts: [new], marks: AutoPortraitPart.allCases.map(\.mark),
                                                     freshPixels: true, asMade: RetouchMaskMemory.shared.isAsMade)
        #expect(renewed[1].id == old.id && renewed[1].mask?.asset.image === made.image && renewed[1].opacity == 0.45)
        var brushed = old
        brushed.mask = LayerMask(asset: try LayerMask.asset(from: try MaskPlane(width: 4, height: 4).image(width: 4, height: 4)), placement: nil, isLinked: false)
        #expect(!RetouchMaskMemory.shared.isAsMade(brushed))
        let keptMask = EditorSession.refreshedRetouch([folder, brushed], folder: folder.id, parts: [new], marks: AutoPortraitPart.allCases.map(\.mark),
                                                      freshPixels: true, asMade: RetouchMaskMemory.shared.isAsMade)
        #expect(keptMask[1].mask?.asset.image === brushed.mask?.asset.image)
        // A layer no build is remembered for counts as painted.
        #expect(!RetouchMaskMemory.shared.isAsMade(new))
    }

    @Test func aFacesShareIsItsPersonsAlone() throws {
        let faces = [CGRect(x: 300, y: 400, width: 200, height: 200), CGRect(x: 1100, y: 400, width: 200, height: 200)]
        let pixelSize = CGSize(width: 1600, height: 1200)
        // Every face at all of it: no mask.
        #expect(try AutoPortraitFaces.shareMask(faces: faces, shares: [1, 1], pixelSize: pixelSize) == nil)
        let plane = try #require(try AutoPortraitFaces.shareMask(faces: faces, shares: [0.4, 1], pixelSize: pixelSize))
        #expect(plane.width == 640 && plane.height == 480)
        // Over the photo, at its own size: the first face's middle is at (400, 500) in its pixels.
        func at(_ plane: MaskPlane, _ x: Double, _ y: Double) -> Int { Int(plane.data[Int(y * Double(plane.height) / 1200) * plane.width + Int(x * Double(plane.width) / 1600)]) }
        // Its forehead, jaw and neck go with it, all alike.
        for (x, y) in [(400, 500), (400, 340), (310, 500), (490, 590), (400, 640)] { #expect(abs(at(plane, Double(x), Double(y)) - 102) <= 2, "at \(x), \(y)") }
        #expect(at(plane, 1200, 500) == 255 && at(plane, 1550, 1150) == 255 && at(plane, 1000, 500) == 255)
        // Off altogether is black there.
        let off = try #require(try AutoPortraitFaces.shareMask(faces: faces, shares: [1, 0], pixelSize: pixelSize))
        #expect(at(off, 1200, 500) == 0 && at(off, 400, 500) == 255)
    }

    /// Two people with their heads together: one turned down leaves the other whole to the edge of the face, whichever is larger.
    @Test func aFaceTurnedDownLeavesTheOneBesideItWhole() throws {
        let faces = [CGRect(x: 100, y: 200, width: 200, height: 200), CGRect(x: 310, y: 230, width: 160, height: 160), CGRect(x: 3000, y: 300, width: 60, height: 60)]
        for down in 0..<2 {
            let plane = try #require(try AutoPortraitFaces.shareMask(faces: faces, shares: faces.indices.map { $0 == down ? 0.2 : 1 }, pixelSize: CGSize(width: 4000, height: 1000)))
            for (index, face) in faces.enumerated() {
                let scale = Double(plane.width) / 4000
                for y in stride(from: face.minY, through: face.maxY, by: 10) {
                    for x in stride(from: face.minX, through: face.maxX, by: 5) where hypot((x - face.midX) / face.width, (y - face.midY) / face.height) < 0.45 {
                        let value = Int(plane.data[Int(y * scale) * plane.width + Int(x * scale)])
                        #expect(index == down ? value < 80 : value > 225, "face \(index) with \(down) turned down, at \(x), \(y): \(value)")
                    }
                }
            }
        }
    }

    /// A face's share is set on the folder's mask in one undo step, read back from it, and setting what it already has
    /// (as the panel does when it opens) is no step at all.
    @Test func faceSharesAreKeptInTheFoldersMaskAndSettingThemAgainIsNoEdit() throws {
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        var folder = ImageLayer(name: PortraitRetouchNames.autoFolder, blankSize: CGSize(width: 400, height: 300))
        folder.isGroup = true
        var glow = ImageLayer(name: PortraitRetouchNames.glow, blankSize: CGSize(width: 400, height: 300))
        glow.parentID = folder.id
        session.beginEdit("Set up")
        session.document?.layers.append(contentsOf: [folder, glow])
        session.endEdit()
        // Not yet run on this photo: no faces to list, and nothing to set.
        #expect(session.autoPortraitFaces.isEmpty)
        session.setAutoPortraitFaceShares([0.5])
        #expect(session.autoPortraitFolder?.mask == nil)
        // Two faces found, listed from the left whatever order they were found in.
        AutoPortraitReport.shared.remember(faces: [CGRect(x: 260, y: 100, width: 60, height: 60), CGRect(x: 80, y: 100, width: 60, height: 60)], in: image, layer: try #require(session.retouchPhotoLayer).id)
        #expect(session.autoPortraitFaces.map(\.minX) == [80, 260] && session.autoPortraitFaceShares == [1, 1])
        let steps = session.history.undoCount
        session.setAutoPortraitFaceShares([1, 1])
        #expect(session.history.undoCount == steps && session.autoPortraitFolder?.mask == nil)
        session.setAutoPortraitFaceShares([0.25, 1])
        #expect(session.history.undoCount == steps + 1)
        let shares = session.autoPortraitFaceShares
        #expect(abs(shares[0] - 0.25) < 0.01 && shares[1] > 0.99)
        // What it has, set again: no new step, and the same mask.
        let mask = try #require(session.autoPortraitFolder?.mask?.asset.image)
        session.setAutoPortraitFaceShares(shares)
        session.setAutoPortraitFaceShares([0.25, 1])
        #expect(session.history.undoCount == steps + 1 && session.autoPortraitFolder?.mask?.asset.image === mask)
        // All of every face again: the mask goes, in a step of its own; undo brings the share back.
        session.setAutoPortraitFaceShares([1, 1])
        #expect(session.autoPortraitFolder?.mask == nil && session.history.undoCount == steps + 2)
        session.undo()
        #expect(abs(session.autoPortraitFaceShares[0] - 0.25) < 0.01)
        // Another photo's faces aren't this one's.
        let other = try #require(context.makeImage())
        let photo = try #require(session.retouchPhotoLayer).id
        #expect(PortraitFaceBook.shared.people(in: image, layer: photo)?.count == 2)
        #expect(PortraitFaceBook.shared.people(in: other, layer: photo) == nil && PortraitFaceBook.shared.people(in: nil, layer: photo) == nil)
    }
}
