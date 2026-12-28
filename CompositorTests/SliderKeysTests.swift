import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The keyboard after a slider was used: the arrows are the slider's, and every other key is still the canvas's. Nothing is put
/// on the screen, where alone a slider hears of a press: here its arrows are told of it.
@MainActor @Suite(.serialized) struct SliderKeysTests {
    @Observable final class Values {
        var exposure = 0.0
        var isBusy = false
        var isShown = true
    }

    private struct Beside: View {
        let session: EditorSession
        let values: Values
        let arrows: SliderArrows
        var body: some View {
            HStack(spacing: 0) {
                EditorCanvas(session: session).frame(width: 300)
                if values.isShown {
                    CameraRawSlider(value: values.exposure, range: -100...100, track: .plain, label: "Exposure", help: "Exposure",
                                    onChange: { values.exposure = $0 }, onReset: { values.exposure = 0 }, arrows: arrows)
                        .disabled(values.isBusy).frame(width: 200)
                }
            }
            .frame(width: 500, height: 80, alignment: .leading)
        }
    }

    @MainActor private struct Place {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        let session = EditorSession()
        let values = Values(), arrows = SliderArrows()

        init() async throws {
            session.createDocument(width: 60, height: 40)
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: Beside(session: session, values: values, arrows: arrows))
            host.sizingOptions = []
            window.contentView = host
            try await rest()
            window.makeFirstResponder(canvas)
        }

        var canvas: CanvasView? { FloatingPanelController.canvas(in: window) }

        func rest() async throws {
            for _ in 0..<6 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        }

        /// The mouse pressed in the window, on the slider or not.
        func press(onSlider: Bool) async throws {
            #expect(!SliderArrows.handles(try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 400, y: 40), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))))
            if onSlider { arrows.take() }
            try await rest()
        }

        /// A key as the app gives it out: to the slider first, then to the window.
        func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) async throws {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            if !SliderArrows.handles(key) { window.sendEvent(key) }
            try await rest()
        }
    }

    @Test func theArrowsMoveTheSliderThatWasUsed() async throws {
        let place = try await Place(), values = place.values
        try await place.press(126, "\u{F700}")
        #expect(values.exposure == 0, "not one nobody has touched")
        try await place.press(onSlider: true)
        #expect(place.arrows.isOn && place.window.firstResponder === place.canvas, "the keyboard stays where it was")
        // Each from the value the one before it left.
        for (code, value) in [(126, 2), (124, 4), (124, 6), (125, 4), (123, 2)] as [(UInt16, Double)] {
            try await place.press(code, "\u{F700}")
            #expect(abs(values.exposure - value) < 0.0001)
        }
        values.isBusy = true
        try await place.rest()
        try await place.press(124, "\u{F703}")
        #expect(abs(values.exposure - 2) < 0.0001 && !place.arrows.isOn)
    }

    /// Hosts a slider of the app's, bound to `value` as it is kept: in whole numbers.
    private struct Whole: View {
        let values: Values
        let arrows: SliderArrows
        /// Read as the view is drawn and not again, as the layer effects' are.
        var isDrawn = false
        var changed: (Bool) -> Void = { _ in }
        var body: some View {
            let drawn = values.exposure
            AppSlider(value: isDrawn ? Binding(get: { drawn }, set: { values.exposure = $0 }) : Binding(get: { values.exposure }, set: { values.exposure = $0.rounded() }), in: 1...32, arrows: arrows, onEditingChanged: changed)
                .frame(width: 200, height: 30)
        }
    }

    private func mouseDown(_ window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// A hundredth of the range is rounded away: the arrows go on to the next number that is another one, both ways, and
    /// the keys that follow one another are one edit.
    @Test func aRunOfArrowsIsOneEditAndNoneIsRoundedAway() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let values = Values(), arrows = SliderArrows()
        var edits: [Bool] = []
        values.exposure = 4
        let host = NSHostingView(rootView: Whole(values: values, arrows: arrows) { edits.append($0) })
        host.sizingOptions = []
        window.contentView = host
        func rest(_ milliseconds: Int = 40) async throws { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(milliseconds)); window.layoutIfNeeded() }
        try await rest()
        _ = SliderArrows.handles(try mouseDown(window))
        arrows.take()
        try await rest()
        for (code, value) in [(124, 5), (124, 6), (123, 5), (123, 4), (123, 3)] as [(UInt16, Double)] {
            let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    characters: "", charactersIgnoringModifiers: "", isARepeat: true, keyCode: code))
            #expect(SliderArrows.handles(key) && values.exposure == value)
        }
        #expect(edits == [true], "still under way")
        for _ in 0..<300 where edits.count < 2 { try await rest(10) }
        #expect(edits == [true, false])
        // Ended at once by a click elsewhere, and by Command alone, before Undo is looked for in the menu.
        _ = SliderArrows.handles(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                               characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 124)))
        _ = SliderArrows.handles(try mouseDown(window))
        #expect(edits == [true, false, true, false] && values.exposure == 4)
        for arrows in [arrows, SliderArrows()] {
            edits = []
            arrows.edit { edits.append($0) }
            _ = SliderArrows.handles(try #require(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                                   characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55)))
            #expect(edits == [true, false])
        }
        // One moved without the arrows being its own.
        edits = []
        let other = SliderArrows()
        other.edit { edits.append($0) }
        _ = SliderArrows.handles(try mouseDown(window))
        #expect(edits == [true, false])
        window.contentView = nil
    }

    /// A slider whose value is the one it was drawn with moves a hundredth, and no farther to look for a change.
    @Test func aValueReadOnlyWhenDrawnMovesAStep() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let values = Values(), arrows = SliderArrows()
        values.exposure = 4
        let host = NSHostingView(rootView: Whole(values: values, arrows: arrows, isDrawn: true))
        host.sizingOptions = []
        window.contentView = host
        func rest() async throws { for _ in 0..<6 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(10)) } }
        try await rest()
        _ = SliderArrows.handles(try mouseDown(window))
        arrows.take()
        try await rest()
        for (code, value) in [(124, 4.31), (124, 4.62), (123, 4.31)] as [(UInt16, Double)] {
            #expect(SliderArrows.handles(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                                       characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))))
            #expect(abs(values.exposure - value) < 0.0001)
            try await rest()
        }
        window.contentView = nil
    }

    /// The layers panel's Opacity, gone from the window, lets go of its project.
    @Test func aProjectIsLetGoOfWithItsSliders() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        weak var held: EditorSession?
        do {
            let session = EditorSession()
            session.createDocument(width: 60, height: 40)
            session.addBlankLayer()
            held = session
            window.contentView = NSHostingView(rootView: LayerAppearanceControls(session: session, layerID: session.activeLayerID).frame(width: 340, height: 40))
            for _ in 0..<10 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(held != nil)
        window.contentView = nil
        for _ in 0..<200 where held != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(held == nil)
    }

    /// A tool's letter after a slider picks the tool, and the arrows are the canvas's from then on; so they are after a click
    /// elsewhere, and once the slider is gone.
    @Test func everythingElseIsTheCanvases() async throws {
        let place = try await Place()
        place.session.selectTool(.move)
        try await place.press(onSlider: true)
        try await place.press(11, "b")
        #expect(place.session.tool == .brush && !place.arrows.isOn && SliderArrows.current == nil)
        try await place.press(124, "\u{F703}")
        #expect(place.values.exposure == 0)
        try await place.press(onSlider: true)
        try await place.press(onSlider: false)
        #expect(!place.arrows.isOn)
        try await place.press(onSlider: true)
        place.values.isShown = false
        try await place.rest()
        #expect(SliderArrows.current == nil)
    }
}
