import CoreGraphics
import Testing
@testable import Compositor

/// The look at a photo before it's retouched (shut eyes, focus, light), and the line detector wrinkles use.
@MainActor struct PhotoCheckTests {
    private func grain(width: Int, height: Int) -> [Float] {
        var values = [Float](repeating: 0, count: width * height)
        var seed: UInt32 = 5
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1664525 &+ 1013904223
                values[y * width + x] = (((x / 6 + y / 6) % 2 == 0) ? 60 : 200) + Float((seed >> 24) % 20)
            }
        }
        return values
    }

    @Test func aSoftPictureScoresLowerThanACrispOne() {
        let crisp = grain(width: 256, height: 256)
        let soft = FaceMasks.blurredFloat(crisp, width: 256, height: 256, sigma: 4)
        let crispScore = PhotoCheck.sharpness(luma: crisp, width: 256, height: 256)
        let softScore = PhotoCheck.sharpness(luma: soft, width: 256, height: 256)
        #expect(crispScore > 3 && softScore < PhotoCheck.softBelow)
        #expect(PhotoReport(faces: 1, sharpness: softScore).isSoft && !PhotoReport(faces: 1, sharpness: crispScore).isSoft)
        // A picture with nothing measured isn't called soft.
        #expect(!PhotoReport().isSoft)
    }

    @Test func shutEyesReadAsClosedAndOpenOnesDoNot() {
        let open = AutoPortraitTests.face()
        #expect((PhotoCheck.eyeOpenness(open) ?? 0) > 0.25)
        var shut = open
        func flatten(_ eye: [CGPoint]) -> [CGPoint] {
            let middle = eye.map(\.y).reduce(0, +) / CGFloat(eye.count)
            return eye.map { CGPoint(x: $0.x, y: middle + ($0.y - middle) * 0.1) }
        }
        shut.leftEye = flatten(shut.leftEye)
        #expect((PhotoCheck.eyeOpenness(shut) ?? 1) < PhotoCheck.closedBelow)
        // One shut eye is enough: the narrower of the two counts.
        #expect(PhotoCheck.eyeOpenness(shut)! < PhotoCheck.eyeOpenness(open)!)
    }

    @Test func exposureIsTheShareOfTheFaceNearWhiteOrBlack() throws {
        let context = try BrushRaster.context(width: 200, height: 200, mask: false)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 100, width: 200, height: 100))
        let report = PhotoCheck.inspect(try #require(context.makeImage()), faces: [])
        #expect(abs(report.overexposed - 0.5) < 0.05 && report.underexposed < 0.01 && report.isBlownOut && !report.isTooDark)
        #expect(report.notes.contains { !$0.isEmpty })
    }

    @Test func aThinDarkLineIsFoundAndADotAnEdgeAndFlatSkinAreNot() {
        let width = 240, height = 160
        var luma = [Float](repeating: 180, count: width * height)
        var seed: UInt32 = 11
        for i in 0..<(width * height) { seed = seed &* 1664525 &+ 1013904223; luma[i] += Float((seed >> 24) % 5) - 2 }
        for x in 20..<110 { for t in 0..<2 { luma[(40 + t) * width + x] -= 14 } }
        for y in 0..<height { for x in 0..<width where (x - 170) * (x - 170) + (y - 100) * (y - 100) < 16 { luma[y * width + x] -= 30 } }
        for y in 120..<height { for x in 0..<width { luma[y * width + x] -= 25 } }
        let score = FaceMasks.lineScore(luma, width: width, height: height, sigma: 1.5)
        #expect(score[40 * width + 60] > 0.8 && score[41 * width + 60] > 0.8)
        #expect(score[100 * width + 170] < 0.2)
        #expect(score[120 * width + 100] < 0.2 && score[119 * width + 100] < 0.2)
        #expect(score[60 * width + 150] < 0.05)
    }

    @Test func aBlurredFloatPlaneKeepsItsAverage() {
        let plane = [Float](repeating: 100, count: 64 * 48)
        #expect(FaceMasks.blurredFloat(plane, width: 64, height: 48, sigma: 3).allSatisfy { abs($0 - 100) < 0.01 })
    }
}
