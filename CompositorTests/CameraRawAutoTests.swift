import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Camera Raw's Auto, on made pictures whose light is known.
@MainActor struct CameraRawAutoTests {
    /// A scene with everything in it: a sky, a wall, a face's skin, leaves and dark cloth, each shaded from side to side.
    /// `tone` is what the light does to it, value by value.
    private func scene(width: Int = 240, height: Int = 160, _ tone: (Double) -> Double = { $0 }) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bands: [(Double, Double, Double)] = [(0.62, 0.76, 0.92), (0.80, 0.78, 0.74), (0.78, 0.58, 0.48), (0.34, 0.44, 0.22), (0.12, 0.12, 0.16)]
        for (row, band) in bands.enumerated() {
            for x in 0..<width {
                let shade = 0.35 + 0.75 * Double(x) / Double(width)
                func value(_ channel: Double) -> CGFloat { min(1, max(0, tone(min(1, channel * shade)))) }
                context.setFillColor(CGColor(srgbRed: value(band.0), green: value(band.1), blue: value(band.2), alpha: 1))
                context.fill(CGRect(x: x, y: row * height / 5, width: 1, height: height / 5 + 1))
            }
        }
        return try #require(context.makeImage())
    }
    private func exposed(_ stops: Double) throws -> CGImage { try scene { $0 * pow(2, stops / 2.2) } }
    private func solve(_ image: CGImage, selection: SelectionClip? = nil) throws -> (auto: CameraRawAuto, raw: CameraRawSettings) {
        let auto = try #require(CameraRawAuto(image, selection: selection))
        return (auto, try #require(auto.solve()))
    }

    @Test func aWellExposedPictureIsLeftNearlyAlone() throws {
        let (auto, raw) = try solve(scene())
        #expect(raw.exposure == 0 && abs(raw.contrast) <= 8 && abs(raw.highlights) <= 15 && raw.shadows <= 20)
        #expect(raw.whites <= 15 && raw.blacks >= -12 && abs(raw.vibrance) <= 15 && abs(raw.saturation) <= 8)
        let before = try #require(auto.measure(CameraRawSettings())), after = try #require(auto.measure(raw))
        #expect(abs(after.key - before.key) < 0.03)
    }

    @Test func aDarkOneIsLiftedAndABrightOnePulledDown() throws {
        let (dark, up) = try solve(exposed(-2)), (bright, down) = try solve(exposed(2))
        let darkBefore = try #require(dark.measure(CameraRawSettings())), darkAfter = try #require(dark.measure(up))
        #expect(up.exposure >= 0.8 && darkAfter.key > darkBefore.key + 0.12 && darkAfter.key < 0.55)
        #expect(darkAfter.atTop <= 0.02, "lifted without clipping")
        let brightBefore = try #require(bright.measure(CameraRawSettings())), brightAfter = try #require(bright.measure(down))
        #expect(down.exposure <= -0.3 && brightAfter.key < brightBefore.key - 0.05)
        #expect(brightAfter.atTop <= brightBefore.atTop, "and nothing more lost")
    }

    @Test func aFlatPictureGetsItsRangeBack() throws {
        let (auto, raw) = try solve(scene { 0.35 + $0 * 0.3 })
        let before = try #require(auto.measure(CameraRawSettings())), after = try #require(auto.measure(raw))
        #expect(raw.contrast > 0 && raw.whites > 15 && raw.blacks < -12)
        #expect(after.brightest - after.darkest > (before.brightest - before.darkest) * 1.4 && after.atTop < 0.01)
    }

    /// What is dark or bright by nature stays so: a night with its lamps, a white room.
    @Test func aNightStaysDarkAndAWhiteRoomWhite() throws {
        func picture(_ back: CGFloat, _ spot: CGFloat) throws -> CGImage {
            let context = try BrushRaster.context(width: 200, height: 120, mask: false)
            context.setFillColor(CGColor(srgbRed: back, green: back, blue: back, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 120))
            context.setFillColor(CGColor(srgbRed: spot, green: spot, blue: spot * 0.8, alpha: 1))
            for x in stride(from: 20, to: 200, by: 40) { context.fill(CGRect(x: x, y: 50, width: 10, height: 10)) }
            return try #require(context.makeImage())
        }
        let (night, lifted) = try solve(picture(0.08, 0.96)), (room, white) = try solve(picture(0.9, 0.4))
        #expect(lifted.exposure <= 0.5 && (night.measure(lifted)?.key ?? 1) < 0.25)
        #expect(white.exposure == 0 && (room.measure(white)?.key ?? 0) > 0.85)
    }

    /// Without color there is none to bring up.
    @Test func aGrayPictureStaysGray() throws {
        let context = try BrushRaster.context(width: 64, height: 64, mask: false)
        for x in 0..<64 {
            context.setFillColor(CGColor(gray: CGFloat(x) / 63, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: 64))
        }
        let raw = try solve(#require(context.makeImage())).raw
        #expect(raw.vibrance == 0 && raw.saturation == 0)
        // Nothing but one tone, or nothing at all, is no trouble.
        let plain = try BrushRaster.context(width: 8, height: 8, mask: false)
        #expect(CameraRawAuto(try #require(plain.makeImage())) == nil)
        plain.setFillColor(CGColor(gray: 0, alpha: 1))
        plain.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        #expect(CameraRawAuto(try #require(plain.makeImage()))?.solve() != nil)
    }

    @Test func onlyTheSelectionIsLookedAt() throws {
        let half = try scene { $0 }, context = try BrushRaster.copy(half)
        // The left half is almost black.
        context.setFillColor(CGColor(gray: 0.02, alpha: 0.95))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
        let image = try #require(context.makeImage())
        let clip = try DocumentSelection(path: CGPath(rect: CGRect(x: 120, y: 0, width: 120, height: 160), transform: nil))
            .clip(canvas: CGSize(width: 240, height: 160))
        let whole = try solve(image).raw, right = try solve(image, selection: clip).raw
        #expect(right.exposure == 0 && whole != right)
    }

    /// Pressed, it sets its eight sliders as one step and nothing else; pressed again it comes to the same, and adds no step.
    @Test func pressingItTwiceIsPressingItOnce() async throws {
        let session = EditorSession(), image = try exposed(-2)
        session.createDocument(width: 240, height: 160)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Dark"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        settings.cameraRaw.clarity = 12; settings.cameraRaw.temperature = 8; settings.cameraRaw.contrast = 70; settings.cameraRaw.exposure = -3
        session.updateFilter(settings, preview: false)
        edit.setShows(.light, false)
        let steps = edit.settingsPast.count
        await session.applyCameraRawAuto()
        let once = edit.settings
        #expect(once.cameraRaw.exposure > 0.5 && once.cameraRaw.contrast < 40, "it doesn't start from the sliders")
        #expect(once.cameraRaw.clarity == 12 && once.cameraRaw.temperature == 8 && edit.shows(.light) && edit.settingsPast.count == steps + 1)
        await session.applyCameraRawAuto()
        #expect(edit.settings == once && edit.settingsPast.count == steps + 1)
        session.undoFilterChange()
        #expect(edit.settings.cameraRaw == settings.cameraRaw)
        session.redoFilterChange()
        await session.commitFilter()
        // On the picture it has already set right there is little left to do.
        session.beginFilter(.cameraRaw)
        await session.applyCameraRawAuto()
        #expect(abs(try #require(session.filterEdit).settings.cameraRaw.exposure) <= 0.35)
        session.cancelFilter()
    }

    @Test func aPanelClosedMeanwhileIsLeftAlone() async throws {
        let session = EditorSession(), image = try exposed(-2)
        session.createDocument(width: 240, height: 160)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Dark"))
        session.beginFilter(.cameraRaw)
        let first = try #require(session.filterEdit), before = first.settings
        let pressed = Task { await session.applyCameraRawAuto() }
        await Task.yield()
        session.cancelFilter()
        session.beginFilter(.cameraRaw)
        await pressed.value
        #expect(session.filterEdit !== first && first.settings == before)
        #expect(session.filterEdit?.settings.cameraRaw == CameraRawSettings())
        session.cancelFilter()
    }

    /// On a Camera Raw layer it goes by what is under the layer.
    @Test func onALayerItGoesByWhatIsUnderIt() async throws {
        let session = EditorSession(), image = try exposed(-2)
        session.createDocument(width: 240, height: 160)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Dark"))
        session.addAdjustment(.cameraRaw, opensEditor: false)
        let id = try #require(session.document?.layers.first { $0.adjustment?.kind == .cameraRaw }?.id)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        await session.applyCameraRawAuto()
        #expect(try #require(session.filterEdit).settings.cameraRaw.exposure >= 0.8)
        await session.commitFilter()
        #expect((session.document?.layers.first { $0.id == id }?.adjustment?.cameraRaw.exposure ?? 0) >= 0.8)
    }
}
