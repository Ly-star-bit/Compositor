import SwiftUI

/// Editing a curve in its graph, the same in Image › Curves and in Camera Raw: which point is selected, what a drag took,
/// and what the pointer, the keys and the fields do to the points. Each takes the curve's points as they are and gives
/// them back as they should be; the views only draw them, and pass on what the person does.
struct CurveGraphEditor {
    let rule: CurveRule
    /// The selected point, and how many points there were: with more or fewer since, as after an undo, that number may be
    /// another point, so nothing is selected.
    private var chosen: (index: Int, count: Int)? {
        didSet { if chosen?.index != oldValue?.index || chosen?.count != oldValue?.count { selection += 1 } }
    }
    /// Changes whenever another point is selected, or none: a number still being typed for the last one isn't this one's.
    private(set) var selection = 0
    private var press: Press?
    /// The point the last press added, and whether a press has taken it since: the second click of a double-click
    /// isn't asking for the point the first one made to go.
    private var fresh: (index: Int, taken: Bool)?

    /// A press, from when it starts until it's let go. Every step of its drag is worked out from the curve as the press
    /// found it, so however far or fast it goes, only its own point has moved.
    private struct Press {
        let start: CGPoint
        /// The curve with the point the press took or added, and which that is; nil where it took none.
        let points: [CurvePoint]
        let index: Int?
        /// Dragged off the graph, the point is gone until it's dragged back.
        var isAway = false
    }

    init(rule: CurveRule) { self.rule = rule }

    /// How near a point, in levels, a press takes it rather than adding one.
    static let reach = 14.0
    /// How far off the plot, in points on screen, a point is dragged to be removed: well past where a quick drag to black
    /// or white overshoots to.
    static let away: CGFloat = 60

    // MARK: Selection

    func selected(in points: [CurvePoint]) -> Int? {
        guard let chosen, chosen.count == points.count, points.indices.contains(chosen.index) else { return nil }
        return chosen.index
    }
    mutating func select(_ index: Int, in points: [CurvePoint]) {
        chosen = points.indices.contains(index) ? (index, points.count) : nil
    }
    /// Another curve is shown, or this one was replaced.
    mutating func deselect() { chosen = nil; press = nil; fresh = nil }

    // MARK: Pointer

    /// The pointer held down on the graph, from `start` to `location` so far, with the curve drawn in `plot`. The first
    /// call is the press: it takes the point under it, or adds one.
    mutating func drag(from start: CGPoint, to location: CGPoint, in plot: CGRect, _ points: [CurvePoint]) -> [CurvePoint] {
        // A press at another place is a new one, whether or not the last was ever let go.
        if press?.start != start { press = took(at: start, in: plot, points) }
        guard var press, let index = press.index else { return points }
        defer { self.press = press }
        let isEnd = index == 0 || index == press.points.count - 1
        press.isAway = !isEnd && !plot.insetBy(dx: -Self.away, dy: -Self.away).contains(location)
        if press.isAway, let without = rule.removing(index, from: press.points) {
            chosen = nil
            return without
        }
        chosen = (index, press.points.count)
        // From where the point was, not from the pointer, so pressing beside its middle doesn't move it; to whole levels.
        let from = ToneGraph.level(at: start, in: plot), to = ToneGraph.level(at: location, in: plot), point = press.points[index]
        func moved(_ value: Double, by change: Double) -> Double {
            change == 0 ? value : rule.value(atLevel: rule.level(value + change * rule.white))
        }
        return rule.moving(index, to: CurvePoint(x: moved(point.x, by: to.x - from.x), y: moved(point.y, by: to.y - from.y)), in: press.points)
    }

    private mutating func took(at start: CGPoint, in plot: CGRect, _ points: [CurvePoint]) -> Press {
        let level = ToneGraph.level(at: start, in: plot)
        let x = level.x * 255, y = level.y * 255
        func distance(_ point: CurvePoint) -> Double { hypot(point.x / rule.white * 255 - x, point.y / rule.white * 255 - y) }
        if let near = points.indices.min(by: { distance(points[$0]) < distance(points[$1]) }), distance(points[near]) < Self.reach {
            fresh = fresh.flatMap { $0.index == near && !$0.taken ? (near, true) : nil }
            return Press(start: start, points: points, index: near)
        }
        let point = CurvePoint(x: rule.value(atLevel: x.rounded()), y: rule.value(atLevel: y.rounded()))
        guard let added = rule.adding(point, to: points) else { return Press(start: start, points: points, index: nil) }
        fresh = (added.index, false)
        return Press(start: start, points: added.points, index: added.index)
    }

    /// The pointer let go: a point left off the graph stays gone.
    mutating func release() { press = nil }

    /// A double-click removes the point it was made on.
    mutating func doubleClick(_ points: [CurvePoint]) -> [CurvePoint] {
        defer { fresh = nil }
        return fresh == nil ? remove(points) : points
    }

    // MARK: Keys and buttons

    enum Key { case left, right, up, down, delete, add }

    /// A key pressed while the graph has the keyboard; nil when there's nothing for it to do here.
    mutating func key(_ key: Key, shift: Bool = false, _ points: [CurvePoint]) -> [CurvePoint]? {
        if key == .add { return add(points) }
        guard let index = selected(in: points) else { return nil }
        if key == .delete { return remove(points) }
        let step = shift ? 10.0 : 1, point = points[index]
        func stepped(_ value: Double, by levels: Double) -> Double { levels == 0 ? value : rule.value(atLevel: rule.level(value) + levels) }
        return rule.moving(index, to: CurvePoint(x: stepped(point.x, by: key == .left ? -step : key == .right ? step : 0),
                                                 y: stepped(point.y, by: key == .down ? -step : key == .up ? step : 0)), in: points)
    }

    func canRemove(_ points: [CurvePoint]) -> Bool { selected(in: points).flatMap { rule.removing($0, from: points) } != nil }
    /// `points` without the one selected; an end stays.
    mutating func remove(_ points: [CurvePoint]) -> [CurvePoint] {
        guard let index = selected(in: points), let without = rule.removing(index, from: points) else { return points }
        // Whatever is left of the press that asked for it moves nothing.
        press = press.map { Press(start: $0.start, points: without, index: nil) }
        chosen = nil
        return without
    }

    /// `points` with one more, selected, on the curve in the middle of its widest gap.
    mutating func add(_ points: [CurvePoint]) -> [CurvePoint]? {
        guard let widest = points.indices.dropLast().max(by: { points[$0 + 1].x - points[$0].x < points[$1 + 1].x - points[$1].x }) else { return nil }
        let x = rule.value(atLevel: rule.level((points[widest].x + points[widest + 1].x) / 2))
        guard let added = rule.adding(CurvePoint(x: x, y: rule.output(at: x, points)), to: points) else { return nil }
        select(added.index, in: added.points)
        return added.points
    }

    // MARK: Fields

    /// Which number is being typed, while a digit of it is put in: they make one undo step together, as a drag does.
    /// Below zero, apart from the presses `MouseGesture` counts.
    private(set) var typing: Int?
    private var numbers = -1
    /// A field has the keyboard: what's typed from here on is another number.
    mutating func startsNumber() { numbers -= 1 }
    mutating func isTyping(_ typing: Bool) { self.typing = typing ? numbers : nil }

    /// `level` (0…255) typed, stepped or scrubbed for the selected point's input or output, in the fields `selection` was
    /// showing; nil when another point has been picked since.
    func set(input level: Double, in selection: Int, _ points: [CurvePoint]) -> [CurvePoint]? {
        guard selection == self.selection, let index = selected(in: points) else { return nil }
        return rule.moving(index, to: CurvePoint(x: rule.value(atLevel: level.rounded()), y: points[index].y), in: points)
    }
    func set(output level: Double, in selection: Int, _ points: [CurvePoint]) -> [CurvePoint]? {
        guard selection == self.selection, let index = selected(in: points) else { return nil }
        return rule.moving(index, to: CurvePoint(x: points[index].x, y: rule.value(atLevel: level.rounded())), in: points)
    }
}
