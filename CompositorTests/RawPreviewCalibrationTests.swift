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

    @Test func whatIsOffIsFoundInExposureTemperatureAndTintAlike() throws {
        try withRAW { url, shot in
            let preview = CIImage(cgImage: try RawImporter.develop(url, settings: shot))
            #expect(try fit(url, shot, to: preview) == nil, "it matches already")
            for (exposure, temperature, tint) in [(-1, 0, -25), (-1, 800, -25), (-1, -800, 25), (-1.5, 0, -50)] as [(Float, Float, Float)] {
                var off = shot
                off.exposure += exposure
                off.temperature += temperature
                off.tint += tint
                let found = try #require(try fit(url, off, to: preview), "\(exposure) \(temperature) \(tint)")
                // It stops once the pictures look alike, which a few units of temperature and tint don't change.
                #expect(abs(found.exposure + exposure) < 0.1 && abs(found.temperatureOffset + temperature) < 150
                        && abs(found.tintOffset + tint) < 10, "\(exposure) \(temperature) \(tint): \(found)")
            }
        }
    }

    @Test func aPhotoInDeepShadeKeepsItsTemperature() throws {
        try withRAW { url, shot in
            var shade = shot
            shade.temperature = 16000
            let preview = CIImage(cgImage: try RawImporter.develop(url, settings: shade))
            shade.exposure = -1
            let found = try #require(try fit(url, shade, to: preview))
            #expect(abs(found.exposure - 1) < 0.1 && abs(found.temperatureOffset) < 1500, "\(found)")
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
