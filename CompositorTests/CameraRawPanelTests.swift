import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// Camera Raw's panel: nothing in it wider than its window, the clipping keys clear of what they lie over, and the menu that puts
/// settings on again.
@MainActor struct CameraRawPanelTests {
    /// What the window leaves between the panel's margins.
    private static let room = FloatingPanelController.dockedWidth - 2 * 24

    private func fits(_ content: some View, _ name: Comment, sourceLocation: SourceLocation = #_sourceLocation) {
        let host = NSHostingController(rootView: content.font(PanelText.row).roundedControls().toggleStyle(.studio))
        let width = host.sizeThatFits(in: NSSize(width: Self.room, height: 4000)).width
        #expect(width <= Self.room, name, sourceLocation: sourceLocation)
    }
    private func panel(_ change: (inout CameraRawSettings) -> Void = { _ in }) throws -> EditorSession {
        let session = EditorSession(), picture = try CameraRawMaskPanelTests.picture()
        session.createDocument(width: picture.width, height: picture.height)
        session.insert(ImportedImage(image: picture, thumbnail: picture, name: "Photo"))
        session.beginFilter(.cameraRaw)
        try set(session, change)
        return session
    }
    private func set(_ session: EditorSession, _ change: (inout CameraRawSettings) -> Void) throws {
        var settings = try #require(session.filterEdit).settings
        change(&settings.cameraRaw)
        session.updateFilter(settings, preview: false)
    }

    @Test func everySectionFitsThePanel() async throws {
        let session = try panel(), edit = try #require(session.filterEdit)
        for page in CameraRawCurvePage.allCases {
            edit.cameraRawCurvePage = page
            fits(CameraRawCurveControls(session: session), "Curve, \(page)")
        }
        try set(session) { raw in raw.mixer.points = (0..<8).map { CameraRawPointColor(hue: Double($0) * 40, saturation: 0.5, luminance: 0.5, hueShift: 10) } }
        for page in CameraRawMixerPage.allCases {
            edit.cameraRawMixerPage = page
            fits(CameraRawMixerControls(session: session), "Color Mixer, \(page)")
        }
        for page in CameraRawGradePage.allCases {
            edit.cameraRawGradePage = page
            fits(CameraRawGradingControls(session: session), "Color Grading, \(page)")
        }
        fits(CameraRawDetailControls(session: session), "Detail")
        try set(session) { $0.geometry.upright = .guided; $0.geometry.guides = [CameraRawGeometryGuide(startX: 0.2, startY: 0.1, endX: 0.2, endY: 0.9)] }
        fits(CameraRawGeometryControls(session: session), "Geometry")
        fits(CameraRawCalibrationControls(session: session), "Calibration")
        let profiles = try #require(await LensProfiles.load()), longest = try #require(profiles.lenses.max { $0.name.count < $1.name.count })
        try set(session) { $0.optics.enableLensProfile = true; $0.optics.lens = profiles.profile(longest, for: nil, crop: nil, set: nil) }
        fits(CameraRawOpticsControls(session: session), "Optics")
        session.cancelFilter()
    }

    @Test func everyKindOfMaskFitsThePanel() async throws {
        let session = try await CameraRawMaskPanelTests.panel()
        fits(CameraRawMaskSection(session: session), "No mask")
        for kind in [CameraRawMaskSource.Kind.linear, .radial, .luminance] {
            await session.makeCameraRawMask(kind); await session.settleCameraRawMask()
            fits(CameraRawMaskSection(session: session), "\(kind)")
        }
        await session.makeCameraRawMask(.color)
        fits(CameraRawMaskSection(session: session), "Color, waiting for its click")
        session.pickCameraRawMaskColor(AdjustmentColor(red: 0.8, green: 0.1, blue: 0.1)); await session.settleCameraRawMask()
        fits(CameraRawMaskSection(session: session), "Color")
        session.cancelFilter()
    }

    /// The whole panel with its foot, whose OK is the last to fit: on the photo, and on a layer of its own. Measured without the
    /// window's own width, which the panel has whatever is in it.
    @Test func theFootFitsThePanel() async throws {
        let filter = try panel(), layer = try await CameraRawMaskPanelTests.panel()
        for (session, name) in [(filter, "a photo"), (layer, "a layer")] {
            fits(FilterSheet(session: session).environment(\.isInColumn, true).padding(.horizontal, -columnMargin), "The panel on \(name)")
            session.cancelFilter()
        }
    }

    /// The keys are 14 high, 4 from the top: a white in the waveform's corner must not lie under one.
    @Test(arguments: [CameraRawScopeMode.waveform, .parade]) func theWaveformsStartBelowTheClippingKeys(_ mode: CameraRawScopeMode) {
        let size = CGSize(width: 310, height: mode.height)
        let plain = ScopeLayout(mode: mode, size: size), keyed = ScopeLayout(mode: mode, size: size, hasKeys: true)
        for (plot, other) in zip(keyed.plots, plain.plots) {
            #expect(keyed.height(of: 1, in: plot) >= 18 && plot.height > 100)
            // Only their top moves: the levels' foot and the columns stay.
            #expect(plot.maxY == other.maxY && plot.minX == other.minX && plot.width == other.width)
        }
    }

    @Test func settingsAreOnlyPutOnAgainOnceSomeWereApplied() async throws {
        let session = try panel()
        func items() -> [NSMenuItem] {
            let menu = NSHostingMenu(rootView: CameraRawReuseItems(session: session))
            menu.update()
            return menu.items
        }
        var both = items()
        #expect(both.count == 2 && both.allSatisfy { !$0.isEnabled && $0.subtitle?.isEmpty == false && $0.toolTip?.isEmpty == false })
        let whyNot = both.map(\.subtitle)
        try set(session) { $0.exposure = 0.5 }
        await session.commitFilter()
        session.beginFilter(.cameraRaw)
        both = items()
        #expect(both[0].isEnabled && both[0].subtitle != whyNot[0])
        session.applyLastCameraRaw()
        #expect(session.filterEdit?.settings.cameraRaw.exposure == 0.5)
        session.cancelFilter()
    }
}
