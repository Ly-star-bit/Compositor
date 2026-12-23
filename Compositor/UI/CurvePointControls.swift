import SwiftUI

/// Something done to a curve through its editor: the points as they are go in, and come back as they should be, or nil for
/// nothing to change.
typealias CurveChange = (inout CurveGraphEditor, [CurvePoint]) -> [CurvePoint]?

/// Under a curve's graph: the selected point's input and output as fields, 0…255, and buttons that add a point and remove
/// the one selected.
struct CurvePointControls: View {
    let editor: CurveGraphEditor
    let points: [CurvePoint]
    let change: (CurveChange) -> Void

    var body: some View {
        let selected = editor.selected(in: points)
        HStack(spacing: 6) {
            field("Input", \.x, selected.map { points[$0].x }, "Input level of the selected curve point.") { $0.set(input: $1, in: $2, $3) }
            field("Output", \.y, selected.map { points[$0].y }, "Output level of the selected curve point.") { $0.set(output: $1, in: $2, $3) }
                .padding(.leading, 8)
            Spacer(minLength: 0)
            let isFull = points.count >= editor.rule.most
            button("plus", "Add a point", isFull ? "This curve has as many points as it can take." : nil) { $0.add($1) }
            button("minus", "Remove point", editor.canRemove(points) ? nil : selected == nil ? "Select a point on the curve to remove it."
                   : "The black and white points can’t be removed, only moved.") { $0.remove($1) }
        }
    }

    /// `reason` is why it can't be pressed now; nil when it can.
    private func button(_ symbol: String, _ title: LocalizedStringResource, _ reason: LocalizedStringResource?, _ action: @escaping CurveChange) -> some View {
        Button { change(action) } label: { Image(systemName: symbol).frame(width: 14, height: 14) }
        .disabled(reason != nil)
        .help(reason ?? title)
        .accessibilityLabel(title)
    }

    private func field(_ title: LocalizedStringResource, _ axis: KeyPath<CurvePoint, Double>, _ value: Double?, _ help: LocalizedStringResource,
                       _ set: @escaping (CurveGraphEditor, Double, Int, [CurvePoint]) -> [CurvePoint]?) -> some View {
        let level = value.map(editor.rule.level), selection = editor.selection
        /// Asks for `level`, and says what the point could be given.
        func put(_ level: Double, typed: Bool) -> Double? {
            var given: Double?
            change { editor, points in
                editor.isTyping(typed)
                let after = set(editor, level, selection, points)
                given = editor.selected(in: points).flatMap { index in after.map { editor.rule.level($0[index][keyPath: axis]) } }
                return after
            }
            change { editor, _ in editor.isTyping(false); return nil }
            return given
        }
        return HStack(spacing: 5) {
            Text(title).foregroundStyle(.secondary)
                .scrubbable(sensitivity: 1, value: Binding(get: { level ?? 0 }, set: { _ = put($0, typed: false) }), range: 0...255, step: 1)
            if let level {
                CurveLevelField(title: title, level: level, put: put) { change { editor, _ in editor.startsNumber(); return nil } }
            } else {
                // Where the number goes once a point is picked, so nothing shifts when one is.
                Text(verbatim: "–").foregroundStyle(.tertiary).curveLevelStyle()
            }
        }
        // A field for each point picked, so one's number never goes to the next.
        .id(selection)
        .disabled(value == nil)
        .help(help)
    }
}

/// An input or output level, as text that takes typing, which moves the point as far as its neighbors let it with every
/// digit. What's typed stays as typed until the field is left: a 1 on the way to 140 isn't turned into the least the point
/// can have, as a field bound to the number did.
private struct CurveLevelField: View {
    let title: LocalizedStringResource
    let level: Double
    let put: (Double, _ typed: Bool) -> Double?
    let start: () -> Void
    @State private var text = ""
    @State private var stepper = ArrowStepper()
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: $text)
            .textFieldStyle(.plain)
            .curveLevelStyle()
            .focused($focused)
            .onAppear { text = Self.shown(level) }
            .onChange(of: level) { if !focused { text = Self.shown(level) } }
            .onChange(of: focused) { if focused { start() } else { text = Self.shown(level) } }
            .onSubmit { focused = false }
            .onChange(of: text) {
                if focused, text != Self.shown(level), let typed = Double(text), typed.isFinite { _ = put(typed, true) }
            }
            .arrowSteps(editing: focused, stepper: stepper, value: { level }, change: { stepped in
                if let given = put(stepped, false) { text = Self.shown(given) }
            })
    }

    private static func shown(_ level: Double) -> String { String(Int(level)) }
}

private extension View {
    /// As `RawValueField` shows its values.
    func curveLevelStyle() -> some View {
        multilineTextAlignment(.trailing)
            .font(.callout.monospacedDigit())
            .frame(width: 50, alignment: .trailing)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

extension CurveGraphEditor {
    /// What VoiceOver says of a curve's graph: the point selected and where it is, or how many there are to select.
    func spoken(_ points: [CurvePoint]) -> String {
        guard let index = selected(in: points) else { return String(localized: "\(points.count) points, none selected") }
        return String(localized: "Point \(index + 1) of \(points.count), input \(Int(rule.level(points[index].x))), output \(Int(rule.level(points[index].y)))")
    }
}

extension View {
    /// Gives a curve's graph the keyboard while `focus` is on it: the arrows move the selected point a level at a time, or
    /// ten with Shift, Delete removes it, and + adds one. The rim lights up while it listens.
    func curveKeys(_ focus: FocusState<Bool>.Binding, isActive: Bool = true, change: @escaping (CurveChange) -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: ToneGraph.cornerRadius, style: .continuous)
        return overlay { if focus.wrappedValue, isActive { shape.strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1) } }
            .focusable(isActive)
            .focused(focus)
            .focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard isActive, let key = CurveGraphEditor.Key(press) else { return .ignored }
                var handled = false
                change { editor, points in
                    let result = editor.key(key, shift: press.modifiers.contains(.shift), points)
                    handled = result != nil
                    return result
                }
                return handled ? .handled : .ignored
            }
    }
}

extension CurveGraphEditor.Key {
    init?(_ press: KeyPress) {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
        switch press.key {
        case .leftArrow: self = .left
        case .rightArrow: self = .right
        case .upArrow: self = .up
        case .downArrow: self = .down
        // The Delete key sends the second of these.
        case .delete, "\u{7F}", .deleteForward: self = .delete
        // + is = with Shift on most keyboards, and either will do.
        case "+", "=": self = .add
        default: return nil
        }
    }
}
