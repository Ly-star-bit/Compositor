import AppKit
import SwiftUI

/// The app's slider: a slim track and a narrow upright knob that marks the value like a fader, rather than the
/// system's wide glass knob, which hid a color track's colors under it. A press on the track puts the knob under the
/// pointer and drags from there; a press on the knob drags it from where it is.
struct AppSlider<Value: BinaryFloatingPoint>: View where Value.Stride: BinaryFloatingPoint {
    @Binding var value: Value
    let range: ClosedRange<Value>
    var step: Value?
    /// What a double-click on the knob goes back to; nil for none.
    var reset: Value?
    var onEditingChanged: (Bool) -> Void = { _ in }

    @FocusState private var focused: Bool

    init(value: Binding<Value>, in range: ClosedRange<Value>, step: Value? = nil, reset: Value? = nil,
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        _value = value
        self.range = range
        self.step = step
        self.reset = reset
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        SliderTrackView(fraction: SliderGeometry.fraction(of: Double(value), in: Double(range.lowerBound)...Double(range.upperBound)),
                        colors: nil,
                        onBegin: { focused = true; onEditingChanged(true) },
                        onChange: { fraction in value = snapped(fraction) },
                        onEnd: { onEditingChanged(false) },
                        // Begun and ended as a drag is, so it's undone in one step.
                        onReset: reset.map { reset in { onEditingChanged(true); value = reset; onEditingChanged(false) } })
            .focusable()
            .focused($focused)
            .onKeyPress(.leftArrow) { adjust(.decrement); return .handled }
            .onKeyPress(.downArrow) { adjust(.decrement); return .handled }
            .onKeyPress(.rightArrow) { adjust(.increment); return .handled }
            .onKeyPress(.upArrow) { adjust(.increment); return .handled }
            .accessibilityValue(Text(spokenValue))
            .accessibilityAdjustableAction { direction in adjust(direction) }
    }

    /// One step for a VoiceOver adjustment or an arrow key; a drag's begin and end keep it one undo step.
    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        let nudge = step ?? (range.upperBound - range.lowerBound) / 100
        let next: Value
        switch direction {
        case .increment: next = min(range.upperBound, value + nudge)
        case .decrement: next = max(range.lowerBound, value - nudge)
        @unknown default: return
        }
        guard next != value else { return }
        onEditingChanged(true)
        value = next
        onEditingChanged(false)
    }

    private var spokenValue: String {
        let span = Double(range.upperBound - range.lowerBound)
        let delta = step.map { Double($0) } ?? span / 100
        let decimals = delta >= 1 ? 0 : delta >= 0.1 ? 1 : 2
        return String(format: "%.\(decimals)f", Double(value))
    }

    private func snapped(_ fraction: Double) -> Value {
        var result = range.lowerBound + Value(fraction) * (range.upperBound - range.lowerBound)
        if let step, step > 0 { result = range.lowerBound + ((result - range.lowerBound) / step).rounded() * step }
        return min(range.upperBound, max(range.lowerBound, result))
    }
}

/// A slider's number, to type into. What's typed is taken on Return, on a click in another field, or once the typing
/// stops, not at each key: that would put a 3 in on the way to 37, as an undo step of its own.
struct TypedNumberField: View {
    let title: LocalizedStringResource
    let value: Double
    let range: ClosedRange<Double>
    var decimals = 0
    var width: CGFloat = 28
    /// Taken as it's typed: for a dialog whose default button takes Return before the field sees it.
    var live = false
    let set: (Double) -> Void
    /// What's in the field while it's being typed in; nil when it shows the value.
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        TextField(title, text: Binding(get: { draft ?? Self.text(value, decimals: decimals) },
                                       set: { typed in
                                           guard focused else { return }
                                           draft = typed
                                           if live { take(typed, done: false) }
                                       }))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .font(.caption.monospacedDigit())
            .frame(width: width)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .focused($focused)
            .onSubmit { if let draft { take(draft, done: true) } }
            .onChange(of: focused) { _, focused in if !focused, let draft { take(draft, done: true) } }
            .task(id: draft) {
                guard let draft else { return }
                try? await Task.sleep(for: .milliseconds(800))
                if !Task.isCancelled { take(draft, done: false) }
            }
            // Changed from somewhere else, by the slider or an undo: show that.
            .onChange(of: value) { _, value in
                if let draft, Self.number(draft, decimals: decimals).map(within) != value { self.draft = nil }
            }
            .arrowSteps(ArrowStep.step(in: range), value: { value }, change: { set(within($0)) })
    }

    private func take(_ text: String, done: Bool) {
        if done { draft = nil }
        guard let number = Self.number(text, decimals: decimals) else { return }
        // Still typing, a number short of the range may be the start of one inside it; one past it only gets further.
        if !done, !range.contains(number), number <= max(range.upperBound, 0), number >= min(range.lowerBound, 0) { return }
        let taken = within(number)
        if taken != value { set(taken) }
    }

    private func within(_ number: Double) -> Double { min(range.upperBound, max(range.lowerBound, number)) }

    static func text(_ value: Double, decimals: Int) -> String { String(format: "%.\(decimals)f", value) }

    /// The number `text` says, to `decimals` places; nil when it says none.
    static func number(_ text: String, decimals: Int) -> Double? {
        guard let number = Double(text.trimmingCharacters(in: .whitespaces)), number.isFinite else { return nil }
        let scale = pow(10, Double(decimals))
        return (number * scale).rounded() / scale
    }
}

/// Where along the track a value sits, and which value a point on the track stands for.
enum SliderGeometry {
    static let knobSize = CGSize(width: 10, height: 18)
    /// The track's thickness: a color track is a little thicker, so its colors read.
    static let plainTrack: CGFloat = 3
    static let colorTrack: CGFloat = 4

    static func fraction(of value: Double, in range: ClosedRange<Double>) -> Double {
        guard range.upperBound > range.lowerBound, value.isFinite else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    /// The fraction whose knob is centered at `x` on a track `width` wide: the knob's center travels from half a knob
    /// in from one end to half a knob in from the other.
    static func fraction(atX x: CGFloat, width: CGFloat) -> Double {
        let travel = width - knobSize.width
        guard travel > 0 else { return 0 }
        return Double(min(1, max(0, (x - knobSize.width / 2) / travel)))
    }

    /// How far the fill reaches: to the knob's center, as macOS's own sliders do, except over the last few points at
    /// each end, where it ramps quickly to empty and to full, so the glass knob shows none at the minimum and all at
    /// the maximum.
    static func fillWidth(fraction: Double, width: CGFloat) -> CGFloat {
        let half = knobSize.width / 2, travel = max(0, width - knobSize.width)
        let position = CGFloat(fraction) * travel, ramp = min(6, travel / 2)
        guard ramp > 0 else { return CGFloat(fraction) * width }
        if position < ramp { return position / ramp * (ramp + half) }
        let remaining = travel - position
        if remaining < ramp { return width - remaining / ramp * (ramp + half) }
        return position + half
    }

    static func knobCenter(fraction: Double, width: CGFloat) -> CGFloat {
        knobSize.width / 2 + CGFloat(fraction) * max(0, width - knobSize.width)
    }
}

/// The drawn slider and its pointer handling, shared by `AppSlider` and Camera Raw's sliders. `colors`, when set,
/// paint the whole track as a gradient in place of the filled bar.
struct SliderTrackView: View {
    let fraction: Double
    let colors: [Color]?
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    /// A double-click on the knob; nil when the slider has no default to go back to.
    let onReset: (() -> Void)?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var grab: CGFloat?
    @State private var resetting = false
    @State private var lastKnobPress: Date?

    /// Solid while it rests; held, it turns to Liquid Glass and grows a little, as the system's knob does, so the
    /// track shows through it. A soft shadow, not an outline, keeps it apart from a light track.
    private var knob: some View {
        let shape = RoundedRectangle(cornerRadius: SliderGeometry.knobSize.width / 2, style: .continuous)
        return Group {
            if grab != nil {
                shape.fill(.clear).glassEffect(.clear, in: shape)
            } else {
                shape.fill(Color(white: 0.92))
                    .shadow(color: .black.opacity(0.35), radius: 1, y: 0.5)
            }
        }
        .frame(width: SliderGeometry.knobSize.width, height: SliderGeometry.knobSize.height)
        .scaleEffect(grab != nil ? 1.25 : 1)
        .animation(.easeOut(duration: 0.15), value: grab != nil)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let center = SliderGeometry.knobCenter(fraction: fraction, width: width)
            let thickness = colors == nil ? SliderGeometry.plainTrack : SliderGeometry.colorTrack
            ZStack(alignment: .leading) {
                if let colors, colors.count >= 2 {
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        // In Light, an edge, so a track running to white doesn't fade into the panel.
                        .overlay { if colorScheme == .light { Capsule().strokeBorder(.black.opacity(0.14), lineWidth: 0.5) } }
                        .frame(height: thickness)
                } else {
                    Capsule().fill(CompositorAppearance.ink.opacity(0.14))
                        .frame(height: thickness)
                    Capsule().fill(Color.accentColor).frame(width: SliderGeometry.fillWidth(fraction: fraction, width: width), height: thickness)
                }
                knob
                    .offset(x: center - SliderGeometry.knobSize.width / 2)
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard isEnabled else { return }
                if grab == nil {
                    // On the knob, it drags from where it is; on the track, it jumps under the pointer first.
                    let onKnob = abs(drag.startLocation.x - center) <= SliderGeometry.knobSize.width / 2 + 3
                    if onKnob, let onReset, let last = lastKnobPress, Date().timeIntervalSince(last) < NSEvent.doubleClickInterval {
                        lastKnobPress = nil
                        resetting = true
                        grab = 0
                        onReset()
                        return
                    }
                    lastKnobPress = onKnob ? Date() : nil
                    grab = onKnob ? drag.startLocation.x - center : 0
                    onBegin()
                }
                guard !resetting, let grab else { return }
                onChange(SliderGeometry.fraction(atX: drag.location.x - grab, width: width))
            }.onEnded { _ in
                if !resetting { onEnd() }
                resetting = false
                grab = nil
            })
        }
        .frame(minWidth: 40, maxWidth: .infinity)
        .frame(height: 22)
        // Its own arrow, so a cursor left behind by something else (a label's left-right scrub cursor) doesn't stay.
        .pointerStyle(.default)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement()
    }
}
