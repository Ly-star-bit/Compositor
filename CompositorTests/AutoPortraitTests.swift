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

    private func masks() throws -> FaceMaskSet {
        try #require(try FaceMasks.masks(for: Self.face(), pixels: Self.image(), width: 600, height: 720))
    }
    private func value(_ plane: MaskPlane?, _ x: Int, _ y: Int) -> Int { plane.map { Int($0.data[y * $0.width + x]) } ?? -1 }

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
        #expect(value(set.lipGloss, 300, 525) > 80 && value(set.lipGloss, 300, 490) < 5)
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
        // Strongest just above the lash line, then fading up toward the brow.
        #expect(value(set.lids, 200, 270) > value(set.lids, 200, 250) + 20)
        #expect(value(set.lids, 200, 250) > value(set.lids, 200, 232) + 20)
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
}
