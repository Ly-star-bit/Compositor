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
}
