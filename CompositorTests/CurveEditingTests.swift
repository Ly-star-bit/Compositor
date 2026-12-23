import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// A curve's points in their graph, in Image › Curves and in Camera Raw: what the pointer, the keys and the fields do to
/// them. The mouse can't reach a SwiftUI drag in a test, so whole drags go to the editor the graphs hand them to.
@MainActor struct CurveEditingTests {
    private static let plot = ToneGraph.plot(in: CGSize(width: 374, height: 280))

    /// A curve in either panel, kept as its panel keeps it: Camera Raw's goes through `normalized` at every step, as
    /// every change to a filter's settings does.
    private struct Graph {
        var editor: CurveGraphEditor
        var points: [CurvePoint]
        init(_ rule: CurveRule, _ levels: [(Double, Double)]) {
            editor = CurveGraphEditor(rule: rule)
            points = levels.map { CurvePoint(x: rule.value(atLevel: $0.0), y: rule.value(atLevel: $0.1)) }
        }
        var levels: [[Double]] { points.map { [editor.rule.level($0.x), editor.rule.level($0.y)] } }
        var selected: Int? { editor.selected(in: points) }
        static func place(_ x: Double, _ y: Double) -> CGPoint { ToneGraph.location(of: CGPoint(x: x / 255, y: y / 255), in: plot) }

        mutating func change(_ action: CurveChange) {
            guard let after = action(&editor, points) else { return }
            if editor.rule == .cameraRaw {
                var curve = CameraRawCurveSettings()
                curve.rgb = after
                points = curve.normalized.rgb
                #expect(points == after, "kept as the drag left it")
            } else {
                var curves = CurvesSettings()
                curves.channels[0] = after
                #expect(curves.isValid)
                points = after
            }
        }
        /// The pointer pressed at the first place and moved through the rest, as levels on the graph.
        mutating func drag(_ path: (Double, Double)..., release: Bool = true) { drag(path.map { Self.place($0.0, $0.1) }, release: release) }
        mutating func drag(_ path: [CGPoint], release: Bool = true) {
            for place in path { change { $0.drag(from: path[0], to: place, in: plot, $1) } }
            if release { editor.release() }
        }
    }

    /// The same places every time, so a failure can be run again.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64 = 7
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 31)
        }
    }
    private static let both = [CurveRule.curves, .cameraRaw]

    @Test(arguments: both) func theBlackAndWhitePointsMoveSideways(rule: CurveRule) {
        var graph = Graph(rule, [(0, 0), (255, 255)])
        graph.drag((0, 0), (12, 3), (60, 0))
        graph.drag((255, 255), (240, 250), (200, 255))
        #expect(graph.levels == [[60, 0], [200, 255]])
        #expect(graph.selected == 1)
        func output(_ level: Double) -> Double { rule.output(at: rule.value(atLevel: level), graph.points) / rule.white }
        #expect(output(0) == 0 && output(59) == 0 && output(201) == 1 && output(255) == 1, "level past them")
        #expect(abs(output(130) - 0.5) < 1e-9)
        // Far past the other end, each stops a level short of it.
        graph.drag((60, 0), (900, 0))
        #expect(graph.levels == [[199, 0], [200, 255]])
    }

    /// Four points came to three, and the drag went on with the white one, down to 0.7.
    @Test(arguments: both) func aPointDraggedPastItsNeighborStopsBesideIt(rule: CurveRule) {
        var graph = Graph(rule, [(0, 0), (64, 46), (191, 209), (255, 255)])
        graph.drag((64, 46), (90, 60), (150, 120), (189, 170), (191, 180), (230, 200), (252, 178), (290, 178))
        #expect(graph.levels == [[0, 0], [190, 178], [191, 209], [255, 255]])
        graph.drag((190, 178), (20, 178), (-30, 100))
        #expect(graph.levels == [[0, 0], [1, 100], [191, 209], [255, 255]])
    }

    /// Whatever the pointer does, short of going well off the graph, the curve keeps every point, and only the one
    /// pressed has moved.
    @Test(arguments: both) func noDragLosesAPointOrMovesAnother(rule: CurveRule) {
        var random = Seeded()
        let reach = Self.plot.insetBy(dx: 1 - CurveGraphEditor.away, dy: 1 - CurveGraphEditor.away)
        for count in [2, 3, 5, 16] {
            for index in 0..<count {
                let start: [(Double, Double)] = (0..<count).map { step in
                    let x = (Double(step) * 255 / Double(count - 1)).rounded()
                    return (x, Double((step * 37) % 256))
                }
                var graph = Graph(rule, start)
                let before = graph.points, press = Graph.place(start[index].0, start[index].1)
                var path = [press]
                for _ in 0..<60 {
                    path.append(CGPoint(x: .random(in: reach.minX...reach.maxX, using: &random), y: .random(in: reach.minY...reach.maxY, using: &random)))
                }
                for place in path {
                    graph.drag([press, place], release: false)
                    #expect(graph.points.count == count && graph.selected == index)
                    #expect(graph.points.indices.allSatisfy { $0 == index || graph.points[$0] == before[$0] })
                    #expect(zip(graph.points, graph.points.dropFirst()).allSatisfy { $1.x - $0.x > rule.gap * 0.999 })
                    #expect(rule.repaired(graph.points) == graph.points)
                }
            }
        }
    }

    @Test(arguments: both) func aPressTakesAPointWhereItIsOrAddsOne(rule: CurveRule) {
        var graph = Graph(rule, [(0, 0), (63.75, 45.9), (255, 255)])
        let before = graph.points
        graph.drag((68, 40))
        #expect(graph.points == before && graph.selected == 1, "pressed beside its middle, it's selected where it was")
        graph.drag((68, 40), (78, 50))
        #expect(graph.levels[1] == [74, 56], "and goes as far as the pointer does")
        graph.drag((160, 200), (170, 190))
        #expect(graph.levels == [[0, 0], [74, 56], [170, 190], [255, 255]] && graph.selected == 2)
        // One press adds one point, however long it lasts; and none past the ends, which stay the ends.
        graph = Graph(rule, [(80, 0), (255, 255)])
        graph.drag((30, 120), (60, 120), (120, 120))
        #expect(graph.levels == [[80, 0], [255, 255]] && graph.selected == nil)
        // A press never let go of, its panel gone, isn't part of the next.
        graph.drag([Graph.place(150, 20)], release: false)
        graph.drag((255, 255), (255, 200))
        #expect(graph.levels == [[80, 0], [150, 20], [255, 200]])
    }

    @Test(arguments: both) func aPointDraggedOffTheGraphIsRemovedAndDraggedBackReturns(rule: CurveRule) {
        let start = [(0.0, 0.0), (100, 140), (180, 190), (255, 255)]
        let press = Graph.place(100, 140), high = CGPoint(x: press.x, y: Self.plot.minY - 55), off = CGPoint(x: press.x, y: Self.plot.minY - 70)
        var graph = Graph(rule, start)
        graph.drag([press, high])
        #expect(graph.levels[1] == [100, 255], "a quick drag to white overshoots by a little")
        graph = Graph(rule, start)
        graph.drag([press, high, off], release: false)
        #expect(graph.levels == [[0, 0], [180, 190], [255, 255]] && graph.selected == nil)
        graph.drag([press, Graph.place(110, 130)], release: false)
        #expect(graph.levels == [[0, 0], [110, 130], [180, 190], [255, 255]] && graph.selected == 1)
        graph.drag([press, off])
        #expect(graph.levels == [[0, 0], [180, 190], [255, 255]])
        // The ends stay, wherever they're dragged.
        for end in [Graph.place(0, 0), Graph.place(255, 255)] {
            graph.drag([end, CGPoint(x: -500, y: 900), CGPoint(x: 5000, y: -900), CGPoint(x: end.x, y: end.y)])
        }
        #expect(graph.levels == [[0, 0], [180, 190], [255, 255]])
    }

    @Test func aDoubleClickRemovesThePointItWasMadeOnButNotOneItMade() {
        var graph = Graph(.cameraRaw, [(0, 0), (100, 140), (255, 255)])
        // Both clicks on the point; the drag ends before the double-click is told of, or after.
        graph.drag((100, 140)); graph.drag((100, 140), release: false)
        graph.change { $0.doubleClick($1) }
        graph.drag((100, 140), (101, 141))
        #expect(graph.levels == [[0, 0], [255, 255]], "what's left of the press doesn't put a point back")
        // On nothing, the first click adds a point and the second leaves it.
        graph.drag((60, 90)); graph.drag((60, 90))
        graph.change { $0.doubleClick($1) }
        #expect(graph.levels == [[0, 0], [60, 90], [255, 255]])
        graph.drag((60, 90)); graph.drag((60, 90))
        graph.change { $0.doubleClick($1) }
        #expect(graph.levels == [[0, 0], [255, 255]])
        graph.drag((255, 255)); graph.drag((255, 255))
        graph.change { $0.doubleClick($1) }
        #expect(graph.levels == [[0, 0], [255, 255]])
    }

    @Test(arguments: both) func theKeysMoveRemoveAndAdd(rule: CurveRule) {
        var graph = Graph(rule, [(0, 0), (63.75, 45.9), (90, 100), (255, 255)])
        #expect(graph.editor.key(.left, graph.points) == nil && graph.editor.key(.delete, graph.points) == nil, "nothing selected")
        graph.editor.select(1, in: graph.points)
        graph.change { $0.key(.right, $1) }
        #expect(graph.levels[1] == [65, 46])
        graph.change { $0.key(.up, shift: true, $1) }
        graph.change { $0.key(.left, shift: true, $1) }
        graph.change { $0.key(.down, $1) }
        #expect(graph.levels[1] == [55, 55])
        for _ in 0..<9 { graph.change { $0.key(.right, shift: true, $1) } }
        #expect(graph.levels == [[0, 0], [89, 55], [90, 100], [255, 255]])
        graph.change { $0.key(.delete, $1) }
        #expect(graph.levels == [[0, 0], [90, 100], [255, 255]] && graph.selected == nil)
        // + puts one on the curve, in the middle of the widest gap.
        let curve = graph.points
        graph.change { $0.key(.add, $1) }
        #expect(graph.selected == 2 && graph.points[2].x == rule.value(atLevel: 173))
        #expect(graph.points[2].y == rule.output(at: graph.points[2].x, curve))
        // An end goes sideways with the keys too, and isn't deleted.
        graph.editor.select(0, in: graph.points)
        graph.change { $0.key(.right, shift: true, $1) }
        graph.change { $0.key(.delete, $1) }
        #expect(graph.levels.first == [10, 0] && graph.points.count == 4)
        while let more = graph.editor.key(.add, graph.points) { graph.points = more }
        #expect(graph.points.count == rule.most)
    }

    @Test(arguments: both) func theFieldsMoveThePointTheyShow(rule: CurveRule) {
        var graph = Graph(rule, [(0, 0), (64, 64), (128, 128), (255, 255)])
        graph.editor.select(2, in: graph.points)
        let shown = graph.editor.selection
        // As typed, a digit at a time: the neighbors hold it, and the number typed last is what counts.
        for typed in [1.0, 14, 140] { graph.change { $0.set(input: typed, in: shown, $1) } }
        graph.change { $0.set(output: 300, in: shown, $1) }
        #expect(graph.levels[2] == [140, 255])
        // Another point picked, or another curve shown: the number was for the last one.
        graph.editor.select(1, in: graph.points)
        graph.change { $0.set(input: 100, in: shown, $1) }
        #expect(graph.levels == [[0, 0], [64, 64], [140, 255], [255, 255]])
        let picked = graph.editor.selection
        graph.editor.deselect()
        graph.change { $0.set(input: 100, in: picked, $1) }
        #expect(graph.levels[1] == [64, 64])
        // Undone, a point that was added is gone, and the one now in its place isn't selected for it.
        graph.editor.select(2, in: graph.points)
        graph.points.remove(at: 2)
        #expect(graph.selected == nil && graph.editor.key(.delete, graph.points) == nil)
    }

    /// From a file, points too close, out of order or out of range are put right, and none is lost.
    @Test func aCurveReadFromAFileKeepsItsPoints() throws {
        let raw = try JSONDecoder().decode(CameraRawCurveSettings.self, from: Data(#"""
            {"rgb": [{"x": 0.2, "y": 0}, {"x": 0.5, "y": 0.4}, {"x": 0.5, "y": 0.6}, {"x": 0.501, "y": 0.7}, {"x": 0.9, "y": 1}],
             "red": [{"x": 1, "y": 1}, {"x": 0.999, "y": 0.5}, {"x": 1.5, "y": 2}, {"x": -1, "y": 0}], "green": [{"x": 0.3, "y": 0.3}]}
            """#.utf8)).normalized
        #expect(raw.rgb.count == 5 && raw.rgb[0] == CurvePoint(x: 0.2, y: 0) && raw.rgb[1] == CurvePoint(x: 0.5, y: 0.4)
                && raw.rgb[4] == CurvePoint(x: 0.9, y: 1) && raw.rgb.map(\.y) == [0, 0.4, 0.6, 0.7, 1])
        #expect(raw.red.count == 4 && raw.red.first == CurvePoint(x: 0, y: 0) && raw.red.last == CurvePoint(x: 1, y: 1))
        #expect(raw.green == CameraRawCurveSettings.linear)
        for points in [raw.rgb, raw.red] { #expect(zip(points, points.dropFirst()).allSatisfy { $1.x - $0.x > 0.99 / 255 }) }
        #expect(raw.normalized == raw)
        let crowded = CurveRule.cameraRaw.repaired((0..<900).map { CurvePoint(x: Double($0) / 90_000, y: 0.5) })
        #expect(crowded?.count == 32 && crowded?.last == CurvePoint(x: 899.0 / 90_000, y: 0.5) || (crowded?.last?.x ?? 0) >= 31.0 / 255 - 1e-9)
    }

    // MARK: On the picture

    /// Camera Raw open on a ramp of grays, a tone to every column.
    static func ramp() throws -> (EditorSession, FilterEdit) {
        let context = try BrushRaster.context(width: 256, height: 64, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<64 { for x in 0..<256 {
            for channel in 0..<3 { bytes[y * context.bytesPerRow + x * 4 + channel] = UInt8(x) }
            bytes[y * context.bytesPerRow + x * 4 + 3] = 255
        } }
        let image = try #require(context.makeImage()), session = EditorSession()
        session.createDocument(width: 256, height: 64)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Ramp"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        edit.targetsCameraRawCurve = true
        edit.cameraRawCurvePage = .point
        return (session, edit)
    }
    private func previewed(_ edit: FilterEdit) async throws {
        for _ in 0..<500 where edit.previewBrightness == nil || edit.preparedPreview == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(edit.previewBrightness != nil && edit.preparedPreview != nil)
    }

    /// On a straight curve it was black that moved, and the whole picture's shadows with it.
    @Test func draggingAToneInThePictureAddsAPointForIt() async throws {
        let page = CameraRawCurvePage.lastUsed
        defer { CameraRawCurvePage.lastUsed = page }
        for waits in [false, true] {
            let (session, edit) = try CurveEditingTests.ramp()
            if waits { try await previewed(edit) }
            func levels(_ channel: CameraRawPointChannel = .rgb) -> [[Double]] {
                edit.settings.cameraRaw.curve[channel].map { [($0.x * 255).rounded(), ($0.y * 255).rounded()] }
            }
            session.beginCameraRawDrag(at: CGPoint(x: 80, y: 40))
            #expect(levels() == [[0, 0], [80, 80], [255, 255]], "it's there from the press on")
            #expect(edit.curveEditor.selected(in: edit.settings.cameraRaw.curve.rgb) == 1)
            session.dragCameraRaw(to: CGPoint(x: 90, y: 30))
            session.dragCameraRaw(to: CGPoint(x: 80, y: 20))
            edit.cameraRawDrag = nil
            let raised = levels()
            #expect(raised.count == 3 && raised[0] == [0, 0] && raised[2] == [255, 255] && raised[1][0] == 80 && raised[1][1] > 85)
            // The same place again, its tone moved by now, takes the same point; the drag starts from where it is.
            session.beginCameraRawDrag(at: CGPoint(x: 80, y: 20))
            #expect(levels() == raised)
            session.dragCameraRaw(to: CGPoint(x: 80, y: 40))
            edit.cameraRawDrag = nil
            #expect(levels()[1] == [80, 80])
            // Another tone gets its own; black itself moves black.
            session.beginCameraRawDrag(at: CGPoint(x: 200, y: 20))
            session.dragCameraRaw(to: CGPoint(x: 200, y: 30))
            edit.cameraRawDrag = nil
            #expect(levels().map { $0[0] } == [0, 80, 200, 255] && levels()[2][1] < 195)
            session.beginCameraRawDrag(at: CGPoint(x: 0, y: 30))
            session.dragCameraRaw(to: CGPoint(x: 0, y: 20))
            edit.cameraRawDrag = nil
            #expect(levels().count == 4 && levels()[0][0] == 0 && levels()[0][1] > 5)
            // A color's curve has its own.
            edit.cameraRawPointChannel = .green
            session.beginCameraRawDrag(at: CGPoint(x: 120, y: 30))
            edit.cameraRawDrag = nil
            #expect(levels(.green).count == 3 && levels(.red).count == 2 && levels().count == 4)
            session.cancelFilter()
        }
    }

    /// The canvas's own press, drag and release, as events.
    @Test func thePictureIsDraggedWithTheMouse() throws {
        let page = CameraRawCurvePage.lastUsed
        defer { CameraRawCurvePage.lastUsed = page }
        let (session, edit) = try CurveEditingTests.ramp()
        let view = CanvasView(session: session)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 256, height: 64), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        let size = CGSize(width: 256, height: 64)
        session.viewport.resize(to: view.bounds.size, backingScale: 1, documentSize: size)
        view.synchronizeDisplay()
        func event(_ type: NSEvent.EventType, _ x: Double, _ y: Double) throws -> NSEvent {
            let spot = session.viewport.viewPoint(from: CGPoint(x: x, y: y), documentSize: size)
            return try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: spot.x, y: view.bounds.height - spot.y), modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, 150.5, 40))
        #expect(edit.cameraRawDrag != nil && edit.settings.cameraRaw.curve.rgb.count == 3)
        view.mouseDragged(with: try event(.leftMouseDragged, 150.5, 30))
        view.mouseDragged(with: try event(.leftMouseDragged, 150.5, 20))
        view.mouseUp(with: try event(.leftMouseUp, 150.5, 20))
        let points = edit.settings.cameraRaw.curve.rgb
        #expect(edit.cameraRawDrag == nil && points.count == 3 && points[0] == CurvePoint(x: 0, y: 0) && points[2] == CurvePoint(x: 1, y: 1))
        #expect((points[1].x * 255).rounded() == 150 && points[1].y > points[1].x + 0.02)
        #expect(edit.curveEditor.selected(in: points) == 1)
        session.cancelFilter()
    }

    /// With the light changed and a curve that crushes the darks, the point still goes where the pressed tone comes in.
    @Test func theToneIsTakenBeforeTheCurveNotAfterIt() async throws {
        let page = CameraRawCurvePage.lastUsed
        defer { CameraRawCurvePage.lastUsed = page }
        let (session, edit) = try CurveEditingTests.ramp()
        var settings = edit.settings
        settings.cameraRaw.exposure = 0.5
        settings.cameraRaw.curve.rgb = [CurvePoint(x: 60.0 / 255, y: 0), CurvePoint(x: 1, y: 1)]
        session.updateFilter(settings, preview: true)
        try await previewed(edit)
        var light = settings.cameraRaw
        light.curve = CameraRawCurveSettings()
        let lit = try BrushRaster.copy(light.apply(edit.previewSource, brightness: edit.previewBrightness))
        let expected = Double(try #require(lit.data).assumingMemoryBound(to: UInt8.self)[100 * 4])
        session.beginCameraRawDrag(at: CGPoint(x: 100, y: 30))
        edit.cameraRawDrag = nil
        let points = edit.settings.cameraRaw.curve.rgb
        #expect(points.count == 3 && abs(points[1].x * 255 - expected) <= 1.5, "\(points[1].x * 255), not \(expected)")
        // A tone past the black point comes out as black does: that end is what there is to move.
        session.beginCameraRawDrag(at: CGPoint(x: 10, y: 30))
        #expect(edit.curveEditor.selected(in: points) == 0 && edit.settings.cameraRaw.curve.rgb == points)
        edit.cameraRawDrag = nil
        session.cancelFilter()
    }

    @Test func thePanelOpensOnPointAndThenWhereItWasLeft() throws {
        let page = CameraRawCurvePage.lastUsed
        defer { CameraRawCurvePage.lastUsed = page }
        CameraRawCurvePage.lastUsed = .point
        let (session, edit) = try CurveEditingTests.ramp()
        #expect(edit.cameraRawCurvePage == .point)
        edit.cameraRawCurvePage = .parametric
        session.cancelFilter()
        session.beginFilter(.cameraRaw)
        #expect(session.filterEdit?.cameraRawCurvePage == .parametric)
        session.cancelFilter()
    }
}

/// The keyboard in the panels' own views, in windows never shown. One at a time: two windows' fields take it from
/// each other.
@Suite(.serialized) @MainActor struct CurveKeyboardTests {
    @Observable final class Panel {
        var points = [CurvePoint(x: 0, y: 0), CurvePoint(x: 64, y: 64), CurvePoint(x: 128, y: 128), CurvePoint(x: 190, y: 190), CurvePoint(x: 255, y: 255)]
        var editor = CurveGraphEditor(rule: .curves)
        var presses = 0
    }
    private struct PanelView: View {
        @Bindable var panel: Panel
        @FocusState private var focused: Bool
        var body: some View {
            VStack {
                Color.gray.frame(width: 200, height: 200).curveKeys($focused, change: change)
                CurvePointControls(editor: panel.editor, points: panel.points, change: change)
            }
            .frame(width: 300, height: 300)
            .onChange(of: panel.presses) { focused = true }
        }
        private func change(_ action: CurveChange) { if let after = action(&panel.editor, panel.points) { panel.points = after } }
    }

    /// Real key events, to a window that is never shown: the graph listens once it's pressed, and a number half typed in a
    /// field isn't turned into another.
    @Test func keysAndTypingReachTheCurve() async throws {
        let panel = Panel()
        panel.editor.select(2, in: panel.points)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: PanelView(panel: panel))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func settle(_ done: () -> Bool = { false }) async throws { for _ in 0..<20 where !done() { try await Task.sleep(for: .milliseconds(10)) } }
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        func send(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
            window.sendEvent(try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                           context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
            try await settle()
        }
        try await settle()
        try await send("\u{F703}", 124, [.function, .numericPad])
        #expect(panel.points[2].x == 128, "not before the graph has the keyboard")
        panel.presses += 1
        try await settle()
        try await send("\u{F703}", 124, [.function, .numericPad])
        try await send("\u{F700}", 126, [.function, .numericPad, .shift])
        #expect(panel.points[2] == CurvePoint(x: 129, y: 138))
        try await send("\u{F703}", 124, [.function, .numericPad, .command])
        #expect(panel.points[2].x == 129, "with Command it's somebody else's key")

        let field = try #require(fields(host).first)
        #expect(field.stringValue == "129")
        window.makeFirstResponder(field)
        try await settle()
        let typing = try #require(window.firstResponder as? NSTextView)
        typing.selectAll(nil)
        for digit in ["1", "4", "0"] { typing.insertText(digit, replacementRange: typing.selectedRange()); try await settle() }
        #expect(panel.points[2] == CurvePoint(x: 140, y: 138) && field.stringValue == "140")
        try await send("\u{7F}", 51)
        #expect(panel.points.count == 5 && panel.points[2].x == 65, "Delete is the field's while it's typed in: \(panel.points.map(\.x))")
        typing.insertText("9", replacementRange: typing.selectedRange())
        try await settle()
        panel.presses += 1
        try await settle()
        #expect(fields(host).first?.stringValue == "149" && panel.points[2].x == 149)
        try await send("\u{7F}", 51)
        #expect(panel.points.map(\.x) == [0, 64, 190, 255])
        try await send("+", 24, .shift)
        #expect(panel.points.map(\.x) == [0, 64, 127, 190, 255] && panel.editor.selected(in: panel.points) == 2)
    }

    /// In the panels themselves: a number typed is one step to undo, however many digits it has and wherever they took
    /// the point on the way.
    @Test(arguments: [FilterKind.curves, .cameraRaw]) func aTypedNumberIsOneStepToUndo(kind: FilterKind) async throws {
        let page = CameraRawCurvePage.lastUsed
        defer { CameraRawCurvePage.lastUsed = page }
        let (session, raw) = try CurveEditingTests.ramp()
        if kind == .curves { session.cancelFilter(); session.beginFilter(.curves) }
        let edit = kind == .curves ? try #require(session.filterEdit) : raw, rule = edit.curveEditor.rule
        func points() -> [CurvePoint] { kind == .curves ? edit.settings.curves.channels[0] : edit.settings.cameraRaw.curve.rgb }
        var settings = edit.settings
        let start = [0.0, 64, 128, 190, 255].map { CurvePoint(x: rule.value(atLevel: $0), y: rule.value(atLevel: $0)) }
        if kind == .curves { settings.curves.channels[0] = start } else { settings.cameraRaw.curve.rgb = start }
        session.updateFilter(settings, preview: true)
        edit.curveEditor.select(2, in: points())
        let steps = edit.settingsPast.count

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 640), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: kind == .curves ? AnyView(FilterSheet(session: session)) : AnyView(CameraRawCurveControls(session: session)))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
        func write(_ digits: String, field index: Int) async throws {
            let field = try #require(fields(host).filter { $0.stringValue == "128" || $0.stringValue == "140" }[index])
            // Another suite's window may have the keyboard just then.
            for _ in 0..<5 where !(window.firstResponder is NSTextView) || field.currentEditor() == nil {
                window.makeFirstResponder(field)
                try await settle()
            }
            let typing = try #require(window.firstResponder as? NSTextView)
            typing.selectAll(nil)
            for digit in digits { typing.insertText(String(digit), replacementRange: typing.selectedRange()); try await settle() }
        }
        try await settle()
        try await write("140", field: 0)
        #expect((points()[2].x / rule.gap).rounded() == 140 && edit.settingsPast.count == steps + 1)
        try await write("99", field: 1)
        #expect((points()[2].y / rule.gap).rounded() == 99 && edit.settingsPast.count == steps + 2, "another field, another step")
        // Something else changed while the field still has the keyboard isn't part of the number.
        settings = edit.settings
        if kind == .curves { settings.curves.channels[1][0].y = 9 } else { settings.cameraRaw.contrast = 9 }
        session.updateFilter(settings, preview: true)
        #expect(edit.settingsPast.count == steps + 3)
        for _ in 0..<2 { session.undoFilterChange() }
        #expect((points()[2].x / rule.gap).rounded() == 140 && points()[2].y == start[2].y)
        session.undoFilterChange()
        #expect(points() == start)
        session.cancelFilter()
    }

    /// VoiceOver is told the point selected and its levels, or that none is.
    @Test func aCurveTellsVoiceOverItsPoint() {
        let points = [(0, 0), (102, 180), (255, 255)].map { CurvePoint(x: Double($0.0) / 255, y: Double($0.1) / 255) }
        var editor = CurveGraphEditor(rule: .cameraRaw)
        #expect(editor.spoken(points) == String(localized: "\(3) points, none selected"))
        editor.select(1, in: points)
        #expect(editor.spoken(points) == String(localized: "Point \(2) of \(3), input \(102), output \(180)"))
    }
}
