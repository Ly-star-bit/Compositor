import Testing
@testable import Compositor

/// The row under the histogram panel reads as photographers write it.
struct ExposureInfoTests {
    @Test func exposureReadsAsPhotographersWriteIt() {
        let info = ExposureInfo(iso: 2000, shutter: 1 / 125, aperture: 9)
        #expect(info.isoText == "ISO 2000")
        #expect(info.shutterText == "1/125 s")
        #expect(info.apertureText == "f/9")
        #expect(ExposureInfo(shutter: 2).shutterText == "2 s")
        #expect(ExposureInfo(iso: 400).shutterText == nil)
        #expect(ExposureInfo().isEmpty)
    }
}
