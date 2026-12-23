import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The numbers typed beside the portrait panel's and the RAW sheet's sliders: each taken once, and not lost to Return.
@Suite(.serialized) @MainActor
struct TypedNumberFieldTests {
    @MainActor @Observable final class Box { var value = 40.0; var written: [Double] = [] }

    struct Row: View {
        let box: Box
        var body: some View {
            TypedNumberField(title: "Value", value: box.value, range: 5...100) { box.written.append($0); box.value = $0 }.padding()
        }
    }

    private func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
    private func rest(_ milliseconds: Int = 150) async throws { try await Task.sleep(for: .milliseconds(milliseconds)) }

    private func window(_ view: some View, _ size: CGSize) async throws -> (NSWindow, [NSTextField]) {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await rest(400)
        return (window, fields(host).filter(\.isEditable))
    }

    /// `text` in place of what `field` holds, a key at a time.
    private func type(_ text: String, into field: NSTextField, of window: NSWindow) async throws {
        // Another suite's window may have the keyboard just then.
        for _ in 0..<5 where !(window.firstResponder is NSTextView) || field.currentEditor() == nil {
            window.makeFirstResponder(field)
            try await rest()
        }
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        for key in text {
            editor.insertText(String(key), replacementRange: editor.selectedRange())
            try await rest(100)
        }
    }

    /// Return as the app delivers it: to the window's buttons first, then to the field.
    private func pressReturn(in window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                  isARepeat: false, keyCode: 36))
        if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
    }

    @Test(arguments: [("37", 37.0), ("250", 100.0), ("3", 5.0)]) func aTypedNumberIsPutInOnce(text: String, taken: Double) async throws {
        let box = Box()
        let (window, editable) = try await window(Row(box: box), CGSize(width: 300, height: 100))
        try await type(text, into: try #require(editable.first), of: window)
        try await rest(1200)
        // 3 is short of the range, so it waits: it may be the start of 30.
        #expect(box.written == (text == "3" ? [] : [taken]))
        try pressReturn(in: window)
        try await rest()
        #expect(box.written == [taken])
    }

    @Test func returnInTheRawSheetImportsWithTheNumberJustTyped() async throws {
        let session = EditorSession(), url = URL(fileURLWithPath: "/nonexistent/typed.dng")
        var imported: RawDevelopSettings?
        let asked = Task { @MainActor in imported = await session.developRaw(url, of: RawSeries([url])) }
        for _ in 0..<50 where session.rawDevelop == nil { try await rest() }
        let sheet = RawDevelopSheet(session: session, url: url, settings: RawDevelopSettings())
        let (window, editable) = try await window(sheet, CGSize(width: 640, height: 700))
        try await type("1.5", into: try #require(editable.first), of: window)
        try pressReturn(in: window)
        try await rest(400)
        #expect(imported?.exposure == 1.5)
        session.finishRawDevelop(nil)
        await asked.value
    }
}
