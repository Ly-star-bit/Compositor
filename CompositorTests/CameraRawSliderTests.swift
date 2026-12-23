import AppKit
import SwiftUI
import Testing
@testable import Compositor

@MainActor
struct CameraRawSliderTests {
    @Observable final class Picked {
        var one = 0
        var other = 0
        var written: [Int: Double] = [:]
    }

    /// A row like the mixer's, for whichever of two things is picked: both look the same.
    private struct PickedRow: View {
        let picked: Picked
        var body: some View {
            let one = picked.one
            let _ = picked.other
            RawSliderRow(title: "Hue", value: 0, range: -100...100, help: "Hue", set: { picked.written[one] = $0 }, reset: {}, target: one)
        }
    }

    /// Each section is shown its own part of the settings, and follows what's set from elsewhere, as by a preset or Undo.
    @Test func aSectionShowsWhatIsSetFromElsewhere() async throws {
        let session = try CameraRawLayerRenderingTests.session()
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        defer { session.cancelFilter() }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CameraRawMixerControls(session: session))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func rest() async throws { try await Task.sleep(for: .milliseconds(200)) }
        func shown(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(shown) }
        try await rest()
        var settings = edit.settings
        settings.cameraRaw.curve.shadows = 11
        settings.cameraRaw.mixer.hue[2] = 37
        settings.cameraRaw.grading.blending = 61
        settings.cameraRaw.detail.sharpenAmount = 21
        settings.cameraRaw.optics.distortion = 4
        settings.cameraRaw.geometry.vertical = 5
        settings.cameraRaw.calibration.shadowTint = 6
        session.updateFilter(settings, preview: true)
        func agree() -> Bool {
            let raw = edit.settings.cameraRaw
            return edit.panelCurve == raw.curve && edit.panelMixer == raw.mixer && edit.panelGrading == raw.grading && edit.panelDetail == raw.detail
                && edit.panelOptics == raw.optics && edit.panelGeometry == raw.geometry && edit.panelCalibration == raw.calibration
        }
        #expect(agree())
        try await rest()
        #expect(shown(host).contains("+37"))
        session.undoFilterChange()
        #expect(agree() && edit.panelMixer.hue[2] == 0)
        try await rest()
        #expect(!shown(host).contains("+37"))
    }

    /// A row that looks as it did isn't made again, unless what it changes is another thing: a number typed after picking
    /// the second goes to the second.
    @Test func aRowThatLooksTheSameChangesWhatIsPickedNow() async throws {
        let picked = Picked()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PickedRow(picked: picked))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func rest() async throws { try await Task.sleep(for: .milliseconds(200)) }
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        try await rest()
        // Without a few redraws first the row is made again without being compared, and this can't fail.
        for _ in 0..<3 { picked.other += 1; try await rest() }
        picked.one = 1
        try await rest()
        let field = try #require(fields(host).first { $0.isEditable })
        // Another suite's window may have the keyboard just then.
        for _ in 0..<5 where !(window.firstResponder is NSTextView) || field.currentEditor() == nil {
            window.makeFirstResponder(field)
            try await rest()
        }
        let typing = try #require(window.firstResponder as? NSTextView)
        typing.selectAll(nil)
        for digit in "37" { typing.insertText(String(digit), replacementRange: typing.selectedRange()); try await rest() }
        #expect(picked.written == [1: 37])
    }

    @Test func colorTracksRunFromTheCoolOrMutedEndToTheWarmOrStrongEnd() throws {
        let temperature = try #require(CameraRawSliderTrack.temperature.colors)
        let cool = try #require(temperature.first)
        let warm = try #require(temperature.last)
        #expect(cool.blueComponent > warm.blueComponent)
        let tint = try #require(CameraRawSliderTrack.tint.colors)
        let green = try #require(tint.first)
        let mauve = try #require(tint.last)
        #expect(green.greenComponent > mauve.greenComponent)
        let chroma = try #require(CameraRawSliderTrack.chroma.colors)
        let gray = try #require(chroma.first)
        let red = try #require(chroma.last)
        #expect(abs(gray.redComponent - gray.greenComponent) < 0.05)
        #expect(red.redComponent > red.greenComponent + 0.4)
        #expect(CameraRawSliderTrack.plain.colors == nil)
    }

    @Test func colorBalanceTracksRunFromEachColorToItsOpposite() throws {
        let cyanRed = try #require(FilterSheet.cyanRedTrack.colors)
        #expect(cyanRed[0].blueComponent > cyanRed[0].redComponent && cyanRed[1].redComponent > cyanRed[1].blueComponent)
        let magentaGreen = try #require(FilterSheet.magentaGreenTrack.colors)
        #expect(magentaGreen[0].redComponent > magentaGreen[0].greenComponent && magentaGreen[1].greenComponent > magentaGreen[1].redComponent)
        let yellowBlue = try #require(FilterSheet.yellowBlueTrack.colors)
        #expect(yellowBlue[0].greenComponent > yellowBlue[0].blueComponent && yellowBlue[1].blueComponent > yellowBlue[1].greenComponent)
        let greens = try #require(CameraRawSliderTrack.luminance(120).colors?.last?.usingColorSpace(.sRGB))
        #expect(greens.greenComponent > greens.redComponent && greens.greenComponent > greens.blueComponent)
    }

    /// A press puts the knob's center under the pointer: the ends of the track are the ends of the range, and the
    /// middle is the middle.
    @Test func aPointOnTheTrackStandsForTheValueUnderIt() {
        #expect(SliderGeometry.fraction(atX: 0, width: 200) == 0)
        #expect(abs(SliderGeometry.fraction(atX: 100, width: 200) - 0.5) < 0.001)
        #expect(SliderGeometry.fraction(atX: 200, width: 200) == 1)
        for fraction in [0.0, 0.3, 1.0] {
            let x = SliderGeometry.knobCenter(fraction: fraction, width: 200)
            #expect(abs(SliderGeometry.fraction(atX: x, width: 200) - fraction) < 0.001)
        }
        #expect(SliderGeometry.fraction(of: 0, in: -100...100) == 0.5)
    }

    /// The fill ends at the knob's center, but is empty at the minimum and full at the maximum.
    @Test func theFillFollowsTheKnobAndReachesBothEnds() {
        #expect(SliderGeometry.fillWidth(fraction: 0, width: 200) == 0)
        #expect(SliderGeometry.fillWidth(fraction: 1, width: 200) == 200)
        #expect(abs(SliderGeometry.fillWidth(fraction: 0.5, width: 200) - SliderGeometry.knobCenter(fraction: 0.5, width: 200)) < 0.001)
        // Rising throughout, with no jump where the ramps meet the knob.
        let widths = stride(from: 0.0, through: 1.0, by: 0.001).map { SliderGeometry.fillWidth(fraction: $0, width: 200) }
        #expect(zip(widths, widths.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < 1 })
    }
}
