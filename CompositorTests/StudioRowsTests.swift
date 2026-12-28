import AppKit
import SwiftUI
import Testing
@testable import Compositor

@MainActor struct StudioRowsTests {
    private func size(_ content: some View, width: CGFloat? = nil) -> CGSize {
        let host = NSHostingView(rootView: AnyView(content.frame(width: width).fixedSize(horizontal: false, vertical: true)))
        host.layoutSubtreeIfNeeded()
        return host.fittingSize
    }

    @Test func rowsStandAtOnePitchAndATallOneTakesItsRoom() {
        let row = Color.clear.frame(height: 10)
        #expect(size(PanelRowStack { row }, width: 200).height == 26)
        #expect(size(PanelRowStack { row; row; row }, width: 200).height == 82)
        #expect(size(PanelRowStack { row; Color.clear.frame(height: 90); row }, width: 200).height == 146)
    }

    @Test func aGapIsAboveItsRowAndNotAboveTheFirst() {
        let row = Color.clear.frame(height: 26)
        #expect(size(PanelRowStack { row; row.rowGap(8) }, width: 200).height == 62)
        #expect(size(PanelRowStack { row.rowGap(8); row }, width: 200).height == 54)
        #expect(size(PanelRowStack { row; PanelFooter { Text("OK") }.rowGap() }, width: 200).height == 66)
    }

    @Test func theNamesColumnIsAsWideAsTheLongestName() async throws {
        var starts: [CGFloat] = []
        let content = PanelRows {
            PanelRow("A") { Color.clear.frame(width: 20, height: 10).onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { starts.append($0) } }
            PanelRow("A name a good deal longer") { Color.clear.frame(width: 20, height: 10).onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { starts.append($0) } }
        }
        let host = NSHostingView(rootView: content.frame(width: 320))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        for _ in 0..<50 where starts.suffix(2).count < 2 || starts.last! < 100 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        let last = starts.suffix(2)
        #expect(last.count == 2 && last.first == last.last, "Both start at the same place: \(starts)")
        #expect((last.last ?? 0) > 100, "Past the longer name")
    }

    /// Hidden with `labelsHidden()`, a box's name stood beside the row's own: every name twice in Export As's list.
    @Test func aBoxWithoutItsLabelIsTheBoxAlone() {
        let toggle = Toggle("A name", isOn: .constant(true)).toggleStyle(.studio)
        #expect(size(toggle.labelsHidden()).width == 14)
        #expect(size(toggle).width > 40)
        #expect(size(Toggle("A name", isOn: .constant(true)).toggleStyle(.studioSwitch).labelsHidden()).width == 32)
    }

    @Test func aPopUpIsAsHighAsAButtonAndGivesWayToItsRow() {
        let popUp = StudioPopUp("Color From", selection: .constant(0), shows: "A layer with a name that goes on and on and on for longer than there is room") { Text("0").tag(0) }
        let button = Button("OK") {}.buttonStyle(.studio)
        #expect(size(popUp).height == size(button).height)
        #expect(size(TextField("", text: .constant("1")).textFieldStyle(.compositor), width: 60).height == size(button).height)
        #expect(size(PanelRow("Color From") { popUp; Button("Image File…") {}.fixedSize() }, width: 310).width == 310)
    }

    /// The film panel's sliders and the dialogs' that go both ways fill from zero.
    @Test func aSliderRestsAtItsOrigin() {
        #expect(SliderGeometry.fraction(of: 0, in: -100...100) == 0.5)
        #expect(AppSlider(value: .constant(0.0), in: -100...100, origin: 0).origin == 0)
        #expect(AppSlider(value: .constant(0.0), in: -100...100).origin == nil, "Only where it's asked for: a logarithmic slider's zero is no zero")
    }
}
