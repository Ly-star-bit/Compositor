import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Compositor

/// The RAW decoder's starting look moved to the camera's own preview. The preview here is the file developed as it should
/// look, and the starting point is off from it by a known amount, which the correction has to find.
@MainActor @Suite(.serialized)
struct RawPreviewCalibrationTests {
    private let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])

    private func withRAW(_ body: (URL, RawDevelopSettings) throws -> Void) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RawPreviewCalibrationTests-\(UUID()).dng")
        defer { try? FileManager.default.removeItem(at: url) }
        try SyntheticRAW.write(to: url, patches: true)
        try body(url, #require(RawImporter.asShot(url)))
    }
    private func fit(_ url: URL, _ settings: RawDevelopSettings, to preview: CIImage) throws -> RawPreviewCalibration.Correction? {
        RawPreviewCalibration.fit(try #require(CIRAWFilter(imageURL: url)), to: preview, settings: settings, context: context)
    }

    @Test func whatIsOffIsFoundInExposureAndTint() throws {
        try withRAW { url, shot in
            let preview = CIImage(cgImage: try RawImporter.develop(url, settings: shot))
            #expect(try fit(url, shot, to: preview) == nil, "it matches already")
            for (exposure, tint) in [(-1, 0), (-1, -25), (-1, 25), (-1.5, -50), (1, 0)] as [(Float, Float)] {
                var off = shot
                off.exposure += exposure
                off.tint += tint
                let found = try #require(try fit(url, off, to: preview), "\(exposure) \(tint)")
                // It stops once the pictures look alike, which a few units of tint don't change.
                #expect(abs(found.exposure + exposure) < 0.1 && abs(found.tintOffset + tint) < 10, "\(exposure) \(tint): \(found)")
            }
        }
    }

    /// The preview's look is the camera's, not the light's: the photo is brightened to it and keeps its own temperature.
    @Test func aWarmStyleInThePreviewLeavesTheTemperatureAlone() throws {
        try withRAW { url, shot in
            var dark = shot
            dark.exposure = -1
            let right = CIImage(cgImage: try RawImporter.develop(url, settings: shot))
            let warm = right.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1.1, y: 0, z: 0, w: 0),
                                                                          "inputBVector": CIVector(x: 0, y: 0, z: 0.8, w: 0)])
            let filter = try #require(CIRAWFilter(imageURL: url))
            let found = try #require(RawPreviewCalibration.fit(filter, to: warm, settings: dark, context: context))
            #expect(abs(found.exposure - 1) < 0.25, "\(found)")
            #expect(filter.neutralTemperature == shot.temperature)
        }
    }

    @Test func aBlackAndWhiteOrSepiaPreviewLeavesTheColorsAlone() throws {
        try withRAW { url, shot in
            var dark = shot
            dark.exposure = -1
            let preview = CIImage(cgImage: try RawImporter.develop(url, settings: shot))
            for style in ["CIPhotoEffectNoir", "CIPhotoEffectMono", "CISepiaTone"] {
                #expect(try fit(url, dark, to: preview.applyingFilter(style).cropped(to: preview.extent)) == nil, "\(style)")
            }
        }
    }

    /// A camera style's contrast and muted, turned colors, which no exposure or tint holds, come with the photo.
    @Test func theCamerasTonesAndColorsAreMatched() throws {
        try withRAW { url, shot in
            #expect(shot.previewLook == nil, "a thumbnail is too small to tell by")
            let style = RawCameraLook(lift: 0.2, slope: -0.3, red: [0.12, 0.05], green: [0.08, 0.1], blue: [-0.02, 0.06])
            var styled = shot
            styled.previewLook = style
            let preview = CIImage(cgImage: try RawImporter.develop(url, settings: styled))
            let found = try #require(try fit(url, shot, to: preview))
            #expect(found.exposure == 0 && found.tintOffset == 0, "\(found)")
            var matched = shot
            #expect(found.look != nil)
            matched.previewLook = found.look
            let target = try bytes(url, styled)
            let before = difference(try bytes(url, shot), target), after = difference(try bytes(url, matched), target)
            #expect(before > 3 && after < before * 0.35, "\(before) to \(after)")

            // Dark besides: the exposure and the look each make up for their part.
            var dark = shot
            dark.exposure = -1.5
            let both = try #require(try fit(url, dark, to: preview))
            #expect(abs(both.exposure - 1.5) < 0.4, "\(both)")
            dark.previewExposure = both.exposure
            dark.previewTintOffset = both.tintOffset
            dark.previewLook = both.look
            #expect(difference(try bytes(url, dark), target) < before * 0.6)
        }
    }

    @Test func theLookKeepsGraysNeutralAndGoesWithBoost() throws {
        let look = RawCameraLook(lift: 0.4, slope: -0.6, red: [0.2, 0.1], green: [-0.1, 0.2], blue: [0.1, -0.2])
        for gray in stride(from: 0.0, through: 1, by: 0.125) {
            let shown = look(SIMD3(repeating: gray))
            #expect(shown.max() - shown.min() < 1e-9, "\(gray)")
        }
        #expect(look(.zero) == .zero && look(.one).min() > 1 - 1e-9)
        try withRAW { url, shot in
            var flat = shot
            flat.boost = 0
            var looked = flat
            looked.previewLook = look
            let shown = try bytes(url, looked), plain = try bytes(url, flat)
            #expect(shown == plain)
        }
    }

    @Test func anImplausibleLookIsLeftOut() {
        #expect(RawCameraLook().isPlausible)
        #expect(!RawCameraLook(lift: -1.5).isPlausible, "dark tones turned over")
        #expect(!RawCameraLook(red: [0.9, 0]).isPlausible, "red made of green")
        // Colors that have nothing to do with the photo's.
        let photo = (0..<900).map { Double(($0 * 37) % 101) / 100 }, other = (0..<900).map { Double(($0 * 53 + 11) % 97) / 96 }
        #expect(RawCameraLook.fit(photo, to: other) == nil)
        #expect(RawCameraLook.fit(photo, to: photo) == nil)
    }

    private func bytes(_ url: URL, _ settings: RawDevelopSettings) throws -> [UInt8] {
        let image = try RawImporter.develop(url, settings: settings, sixteenBit: true)
        var result = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let target = try #require(CGContext(data: &result, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        target.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return result
    }
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        zip(a, b).reduce(0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
    }
}
