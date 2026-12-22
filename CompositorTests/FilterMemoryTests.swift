import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Filter settings going from one photo's tab to the next: what is carried, what stays with its picture, Last Filter in a tab
/// where none has run, and Camera Raw's Previous Settings.
@MainActor
struct FilterMemoryTests {
    /// Colored stripes under a slope of light, so a blur, a grade and where they fall all show.
    private func photo(width: Int, height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        for x in stride(from: 0, to: width, by: 6) {
            context.setFillColor(CGColor(srgbRed: CGFloat(x) / CGFloat(width), green: x % 12 == 0 ? 0.7 : 0.25, blue: 0.4, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 6, height: height))
        }
        return try #require(context.makeImage())
    }
    private func open(_ session: EditorSession, width: Int, height: Int) throws {
        session.createDocument(width: width, height: height)
        let image = try photo(width: width, height: height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
    }
    /// Two photos of different sizes, each in a tab of its own.
    private func tabs() throws -> (first: EditorSession, second: EditorSession) {
        let workspace = ProjectWorkspace()
        let first = workspace.current.session, second = workspace.addTab(reuseEmpty: false).session
        try open(first, width: 120, height: 80)
        try open(second, width: 60, height: 90)
        return (first, second)
    }
    private func pixels(_ session: EditorSession) throws -> [UInt8] {
        let image = try #require(session.activeLayer?.asset?.image)
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        return Array(UnsafeRawBufferPointer(start: context.data, count: context.bytesPerRow * image.height))
    }
    private func apply(_ kind: FilterKind, to session: EditorSession, _ change: (inout FilterSettings) -> Void) async throws {
        session.beginFilter(kind)
        var settings = try #require(session.filterEdit).settings
        change(&settings)
        session.updateFilter(settings, preview: false)
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.brushError == nil)
    }

    @Test func filtersOpenWithTheSettingsLastUsedInAnyTab() async throws {
        let (first, second) = try tabs()
        try await apply(.gaussianBlur, to: first) { $0.radius = 9 }
        try await apply(.addNoise, to: second) { $0.amount = 33; $0.monochromatic = true }
        second.beginFilter(.gaussianBlur)
        #expect(second.filterEdit?.settings.radius == 9)
        second.cancelFilter()
        first.beginFilter(.addNoise)
        #expect(first.filterEdit?.settings.amount == 33 && first.filterEdit?.settings.monochromatic == true)
        // Changed and canceled, it isn't what was last used.
        var settings = try #require(first.filterEdit).settings
        settings.amount = 200
        first.updateFilter(settings, preview: false)
        first.cancelFilter()
        second.beginFilter(.addNoise)
        #expect(second.filterEdit?.settings.amount == 33)
        second.cancelFilter()
        // A window of its own shares nothing.
        let apart = EditorSession()
        try open(apart, width: 50, height: 50)
        apart.beginFilter(.gaussianBlur)
        #expect(apart.filterEdit?.settings.radius == FilterSettings().radius && !apart.canRepeatLastFilter)
        apart.cancelFilter()
    }

    @Test func lastFilterRunsInATabWhereNoneHasRun() async throws {
        let (first, second) = try tabs()
        #expect(!second.canRepeatLastFilter)
        try await apply(.gaussianBlur, to: first) { $0.radius = 4; $0.preserveTransparency = true }
        #expect(second.canRepeatLastFilter && second.lastFilter == .gaussianBlur)
        let before = try pixels(second)
        await second.repeatLastFilter()
        #expect(second.history.undoName == FilterKind.gaussianBlur.rawValue)
        let repeated = try pixels(second)
        #expect(repeated != before)
        // The same as opening the panel there and setting it by hand.
        let byHand = EditorSession()
        try open(byHand, width: 60, height: 90)
        try await apply(.gaussianBlur, to: byHand) { $0.radius = 4; $0.preserveTransparency = true }
        #expect(try pixels(byHand) == repeated)
    }

    /// Progressive Blur's line stood on the first photo: Last Filter lays it on the second as the panel would, and goes on
    /// using a line drawn there.
    @Test func whereAFilterWasPlacedStaysWithItsPicture() async throws {
        let (first, second) = try tabs()
        try await apply(.progressiveBlur, to: first) {
            $0.progressiveTo = 12
            $0.progressiveStart = CGPoint(x: 118, y: 2); $0.progressiveEnd = CGPoint(x: 100, y: 5)
        }
        await second.repeatLastFilter()
        let opened = EditorSession()
        try open(opened, width: 60, height: 90)
        try await apply(.progressiveBlur, to: opened) { $0.progressiveTo = 12 }
        #expect(try pixels(second) == pixels(opened))
        #expect(second.filterSettings.progressiveEnd == CGPoint(x: 30, y: 90))
        // And on the first, where it was drawn.
        await first.repeatLastFilter()
        #expect(first.filterSettings.progressiveStart == CGPoint(x: 118, y: 2))
    }

    @Test func whatBelongsToOnePictureIsNotCarried() {
        let memory = FilterMemory(), photo = UUID(), another = UUID()
        var used = FilterSettings()
        used.volumetric.center = CGPoint(x: 900, y: 40)
        used.volumetric.haze = 11
        used.relight.lamps = [RelightLamp(position: CGPoint(x: 800, y: 20), strength: 12), RelightLamp(position: CGPoint(x: 5, y: 5), strength: 34)]
        used.relight.edge = 40
        used.relight.softness = 77
        used.rgbSplitCenter = CGPoint(x: 700, y: 700)
        used.rgbSplitDistance = 25
        used.fillExclusions = [CGRect(x: 0, y: 0, width: 1, height: 1)]
        used.curves.channels[0] = [CurvePoint(x: 0, y: 40), CurvePoint(x: 255, y: 255)]
        used.exposure.exposure = 2
        used.cameraRaw.exposure = 1
        used.faceLiquify = FaceLiquifySettings(faces: 2)
        memory.remember(.relight, used, in: photo)
        let opened = memory.opening(FilterSettings())
        #expect(opened.volumetric.haze == 11 && opened.relight.softness == 77 && opened.rgbSplitDistance == 25)
        #expect(opened.relight.lamps.map(\.strength) == [12, 34] && opened.relight.lamps.allSatisfy { $0.position == nil })
        #expect(opened.volumetric.center == nil && opened.rgbSplitCenter == nil && opened.relight.edge == 0 && opened.fillExclusions.isEmpty)
        // The Image menu's adjustments and Camera Raw open as they did.
        #expect(opened.curves == CurvesSettings() && opened.exposure == ExposureSettings() && opened.cameraRaw == CameraRawSettings())
        #expect(opened.faceLiquify == FaceLiquifySettings())
        #expect(memory.repeating(.relight, FilterSettings(), in: another).faceLiquify == used.faceLiquify, "Last Filter gives each face its sliders")
    }

    @Test func cameraRawOpensFreshAndPreviousSettingsPutsTheOtherPhotosGradeOn() async throws {
        let (first, second) = try tabs()
        first.beginFilter(.cameraRaw)
        #expect(first.previousCameraRaw == nil)
        var settings = try #require(first.filterEdit).settings
        settings.cameraRaw.exposure = 0.8
        settings.cameraRaw.contrast = 30
        settings.cameraRaw.saturation = -40
        settings.cameraRaw.geometry.rotate = 10
        first.updateFilter(settings, preview: false)
        // A section whose eye is closed isn't on the photo, so it doesn't go to the next one either.
        first.filterEdit?.setShows(.color, false)
        await first.commitFilter()

        second.beginFilter(.cameraRaw)
        let edit = try #require(second.filterEdit)
        #expect(edit.settings.cameraRaw == CameraRawSettings(), "a new photo starts at its defaults")
        var turned = edit.settings
        turned.cameraRaw.geometry.rotate = 0.5
        turned.cameraRaw.shadows = 60
        second.updateFilter(turned, preview: false)
        edit.setShows(.light, false)
        second.applyPreviousCameraRaw()
        let grade = edit.settings.cameraRaw
        #expect(grade.exposure == 0.8 && grade.contrast == 30 && grade.saturation == 0 && grade.shadows == 0)
        #expect(grade.geometry.rotate == 0.5, "the other photo's geometry stays there, and this one's here")
        #expect(edit.shows(.light), "nothing of it is put on unseen")
        second.undoFilterChange()
        #expect(edit.settings.cameraRaw == turned.cameraRaw, "one step back")
        second.redoFilterChange()
        await second.commitFilter()

        let byHand = EditorSession()
        try open(byHand, width: 60, height: 90)
        try await apply(.cameraRaw, to: byHand) {
            $0.cameraRaw.exposure = 0.8; $0.cameraRaw.contrast = 30; $0.cameraRaw.geometry.rotate = 0.5
        }
        #expect(try pixels(byHand) == pixels(second))
        // Back on the first, the previous photo is the second.
        first.beginFilter(.cameraRaw)
        #expect(first.previousCameraRaw?.geometry.rotate == 0.5)
        first.cancelFilter()
    }

    /// Last Filter after Camera Raw on another photo: its grade without its geometry; on the same photo, all of it.
    @Test func lastFilterPutsAGradeOnAnotherPhotoWithoutItsGeometry() throws {
        let memory = FilterMemory(), photo = UUID()
        var used = FilterSettings()
        used.cameraRaw.exposure = 1
        used.cameraRaw.geometry.rotate = 5
        used.cameraRaw.whiteBalance = .auto
        memory.remember(.cameraRaw, used, in: photo)
        #expect(memory.repeating(.cameraRaw, FilterSettings(), in: photo).cameraRaw == used.cameraRaw)
        let other = memory.repeating(.cameraRaw, FilterSettings(), in: UUID()).cameraRaw
        #expect(other.exposure == 1 && other.geometry == CameraRawGeometrySettings() && other.whiteBalance == .custom)
        #expect(memory.opening(FilterSettings()).cameraRaw == CameraRawSettings())
    }
}
