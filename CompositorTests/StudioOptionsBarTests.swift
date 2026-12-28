import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The options bar over the canvas: what is in it when there's no room for everything, and what is behind its "…".
/// Nothing is put on the screen.
@MainActor @Suite(.serialized) struct StudioOptionsBarTests {
    private typealias Item = FittingRow.Item

    @Test func theLowestRanksLeaveFirst() {
        let items = [Item(least: 100, ideal: 100, rank: 90), Item(least: 60, ideal: 60, rank: 70), Item(least: 80, ideal: 80, rank: 80)]
        let all = FittingRow.fit(items, more: 36, in: 272)
        #expect(all.shown == [true, true, true] && !all.showsMore)
        // A point too few: the "…" needs room of its own, and the one of rank 80 fits beside it.
        let two = FittingRow.fit(items, more: 36, in: 271)
        #expect(two.shown == [true, false, true] && two.showsMore)
        #expect(FittingRow.fit(items, more: 36, in: 232).shown == [true, false, true])
        #expect(FittingRow.fit(items, more: 36, in: 231).shown == [true, false, false])
        // Nothing takes the place of a higher one that didn't fit.
        #expect(FittingRow.fit(items, more: 36, in: 130).shown == [false, false, false])
    }

    @Test func someAreAlwaysThereAndSomeNever() {
        var items = [Item(least: 100, ideal: 100, rank: FittingRow.never), Item(least: 200, ideal: 200, rank: FittingRow.always), Item(least: 50, ideal: 50, rank: 90)]
        let wide = FittingRow.fit(items, more: 36, in: 2000)
        #expect(wide.shown == [false, true, true] && wide.showsMore)
        // With nothing left to leave out it's cut short.
        let narrow = FittingRow.fit(items, more: 36, in: 150)
        #expect(narrow.shown == [false, true, false] && narrow.widths[1] == 114)
        // A remark isn't behind "…", so the button isn't there for it alone.
        items[0].isListed = false
        #expect(!FittingRow.fit(items, more: 36, in: 2000).showsMore)
    }

    @Test func whatIsOverIsSharedAndTheLesserOnesMakeWay() {
        let slider = Item(least: 60, ideal: 100, rank: 80)
        #expect(FittingRow.fit([slider, slider], in: 156).widths == [70, 70])
        #expect(FittingRow.fit([slider, slider], in: 900).widths == [100, 100])
        // Words keep all of their width, to the fraction: a row as wide as they are together has them all.
        let words = [Item(least: 40.3, ideal: 40.3), Item(least: 50.4, ideal: 50.4)]
        #expect(FittingRow.fit(words, in: .infinity).widths == [40.3, 50.4])
        #expect(FittingRow.fit(words, in: 106.5).shown == [true, true])
        // Beside a slider with all it would have too, and where the row is a hair narrower for the rounding to pixels.
        #expect(FittingRow.fit([words[0], slider, words[1]], in: 500).widths == [40.3, 100, 50.4])
        #expect(FittingRow.fit(words, in: 106.4).widths == [40.3, 50.4])
        // The second is one of the lesser: it's only there once the slider has half of what it would like more.
        let tick = Item(least: 40, ideal: 40, rank: 30)
        #expect(FittingRow.fit([slider, tick], in: 135).shown == [true, false])
        #expect(FittingRow.fit([slider, tick], in: 136).shown == [true, true])
    }

    private func photo() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 60, height: 40)
        let context = try BrushRaster.context(width: 60, height: 40, mask: false)
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 40))
        let image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    /// The bar of each tool, in each of its modes.
    private func eachBar(_ body: (String, EditorSession, AnyView, [StudioOption]) throws -> Void) throws {
        let session = try photo()
        func bar(_ name: String, _ view: some View, _ options: [StudioOption]) throws { try body(name, session, AnyView(view), options) }
        for tool in NavigationTool.allCases {
            session.selectTool(tool)
            switch tool {
            case .move: try bar("Move", TransformInspector(session: session), TransformInspector(session: session).options)
            case .marquee, .lasso: try bar("\(tool)", LassoControls(session: session), LassoControls(session: session).options)
            case .wand:
                for mode in WandMode.allCases {
                    session.wandMode = mode
                    try bar("\(mode)", LassoControls(session: session), LassoControls(session: session).options)
                }
            case .crop:
                for ratio in ["Free", "Output Size", "Perspective"] {
                    session.cropRatioChoice = ratio
                    session.changeCropRatio()
                    try bar("Crop, \(ratio)", CropControls(session: session), CropControls(session: session).options)
                }
                session.cropRatioChoice = "Free"
                session.cancelCrop()
            case .type: try bar("Type", TypeControls(session: session), TypeControls(session: session).options)
            case .gradient: try bar("Gradient", GradientControls(session: session), GradientControls(session: session).options)
            case .shape:
                for kind in ShapeKind.allCases {
                    session.shapeKind = kind
                    try bar("\(kind)", ShapeControls(session: session), ShapeControls(session: session).options)
                }
                session.shapeKind = .rectangle
            case .blur:
                for mode in BlurToolMode.allCases {
                    session.blurMode = mode
                    try bar("\(mode)", BrushControls(session: session), BrushControls(session: session).options)
                }
            case .brush, .spotHealing, .cloneStamp: try bar("\(tool)", BrushControls(session: session), BrushControls(session: session).options)
            default: break
            }
        }
    }

    @Test func everyOptionHasItsOwnNameAndRoomInANarrowWindow() throws {
        try eachBar { name, _, view, options in
            #expect(!options.isEmpty, "\(name)")
            #expect(Set(options.map(\.id)).count == options.count, "\(name)")
            // Beside the widest column in the smallest window, and in between: the bar never asks for more than it's given.
            for width: CGFloat in [320, 450, 724, 984] {
                #expect(NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 40)).width <= width, "\(name) at \(width)")
            }
        }
    }

    private func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }

    private func window(_ view: some View, width: CGFloat, height: CGFloat = 40) async throws -> (window: NSWindow, host: NSView) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        window.contentView = host
        try await rest(window)
        return (window, host)
    }
    private func rest(_ window: NSWindow) async throws {
        for _ in 0..<20 { window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A number with no room is out of sight and takes no typing, and is itself again once there's room.
    @Test func numbersWithNoRoomTakeNoTyping() async throws {
        let session = try photo()
        session.selectTool(.move)
        let (window, host) = try await window(TransformInspector(session: session), width: 450)
        defer { window.contentView = nil }
        func inSight() -> [NSTextField] { fields(host).filter { host.bounds.contains($0.convert($0.bounds, to: host)) } }
        #expect(fields(host).count == 8)
        #expect(inSight().count == 4)
        #expect(fields(host).filter(\.isEnabled).count == 4 && inSight().allSatisfy(\.isEnabled))
        window.setContentSize(NSSize(width: 1500, height: 40))
        try await rest(window)
        #expect(inSight().count == 8 && inSight().allSatisfy(\.isEnabled))
    }

    private struct TwoNumbers: View {
        let session: EditorSession
        @State private var one = "1"
        @State private var two = "2"
        var body: some View {
            StudioOptionsBar("Move", session: session) {
                StudioOption("one", rank: 90) { StudioBarField(60) { TextField("One", text: $one) } }
                StudioOption("two", rank: 70) { StudioBarField(60) { TextField("Two", text: $two) } }
            }
        }
    }

    /// What is typed can start something whose buttons take up room: the field with the keyboard is the last to leave.
    @Test func theOptionTypedInStays() async throws {
        let (window, host) = try await window(TwoNumbers(session: EditorSession()), width: 400)
        defer { window.contentView = nil }
        func isInSight(_ text: String) -> Bool { fields(host).contains { $0.stringValue == text && host.bounds.contains($0.convert($0.bounds, to: host)) } }
        #expect(isInSight("1") && isInSight("2"))
        window.makeFirstResponder(try #require(fields(host).first { $0.stringValue == "2" }))
        try await rest(window)
        window.setContentSize(NSSize(width: 220, height: 40))
        try await rest(window)
        #expect(!isInSight("1") && isInSight("2"))
        #expect(window.firstResponder is NSTextView, "it lost the keyboard")
        window.makeFirstResponder(nil)
        try await rest(window)
        #expect(isInSight("1") && !isInSight("2"))
    }

    private func press(_ code: UInt16, _ characters: String, in window: NSWindow) throws {
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        window.firstResponder?.keyDown(with: key)
    }

    /// Return in a number behind "…" applies the transform under way and Escape drops it, as in the bar.
    @Test func returnAndEscapeBehindTheMenu() async throws {
        let session = try photo()
        session.selectTool(.move)
        for (code, characters, applies) in [(UInt16(36), "\r", true), (53, "\u{1b}", false)] {
            session.beginTransform(persistent: true)
            let before = session.canvasFocusRequest, x = try #require(session.activeLayer?.transform.origin.x)
            var left = 0
            let position = TransformInspector(session: session).options.filter { $0.id == "position" }
            let list = StudioOptionsList(options: position, answers: (apply: { session.commitTransform() }, cancel: { session.cancelTransform() })) { left += 1 }
            let (window, host) = try await window(list, width: 300, height: 80)
            defer { window.contentView = nil }
            window.makeFirstResponder(try #require(fields(host).first))
            try await rest(window)
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(String(Int(x) + 130), replacementRange: editor.selectedRange())
            try await rest(window)
            #expect(session.transformEdit != nil && session.transformEdit?.draft.origin.x != x)
            try press(code, characters, in: window)
            try await rest(window)
            #expect(session.transformEdit == nil)
            #expect((session.activeLayer?.transform.origin.x != x) == applies)
            // Return gives the canvas the keyboard, which closes the menu; Escape closes it itself.
            #expect(applies ? session.canvasFocusRequest > before : left == 1)
        }
    }
}
