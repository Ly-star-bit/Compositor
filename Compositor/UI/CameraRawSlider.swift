import AppKit
import SwiftUI

/// The colored tracks used by Camera Raw's color sliders. Plain sliders keep the system track.
enum CameraRawSliderTrack: Equatable {
    case plain
    case temperature
    case tint
    case chroma
    /// Neighboring hues around a color-family center, in degrees.
    case hue(Double)
    /// Gray to that family's own color.
    case saturation(Double)
    /// Dark to light in that family's hue.
    case luminance(Double)
    /// One color to its opposite, as Color Balance's Cyan / Red.
    case opposing(NSColor, NSColor)
    /// The whole hue circle, with that hue in the middle.
    case spectrum(Double)

    /// Left-to-right track colors. Nil keeps the system track.
    var colors: [NSColor]? {
        switch self {
        case .plain:
            return nil
        case .temperature:
            return [NSColor(srgbRed: 0.22, green: 0.46, blue: 0.95, alpha: 1),
                    NSColor(srgbRed: 0.98, green: 0.82, blue: 0.18, alpha: 1)]
        case .tint:
            return [NSColor(srgbRed: 0.28, green: 0.70, blue: 0.34, alpha: 1),
                    NSColor(srgbRed: 0.70, green: 0.40, blue: 0.64, alpha: 1)]
        case .chroma:
            return [NSColor(srgbRed: 0.62, green: 0.62, blue: 0.64, alpha: 1),
                    NSColor(srgbRed: 0.86, green: 0.18, blue: 0.20, alpha: 1)]
        case .hue(let degrees):
            return [Self.color(degrees: degrees - 50, saturation: 0.85, brightness: 0.9),
                    Self.color(degrees: degrees + 50, saturation: 0.85, brightness: 0.9)]
        case .saturation(let degrees):
            return [NSColor(srgbRed: 0.55, green: 0.55, blue: 0.56, alpha: 1),
                    Self.color(degrees: degrees, saturation: 0.9, brightness: 0.9)]
        case .luminance(let degrees):
            return [Self.color(degrees: degrees, saturation: 0.55, brightness: 0.18),
                    Self.color(degrees: degrees, saturation: 0.35, brightness: 0.95)]
        case .opposing(let from, let to):
            return [from, to]
        case .spectrum(let degrees):
            return stride(from: -180.0, through: 180, by: 30).map { Self.color(degrees: degrees + $0, saturation: 0.85, brightness: 0.9) }
        }
    }

    private static func color(degrees: Double, saturation: CGFloat, brightness: CGFloat) -> NSColor {
        var turns = degrees / 360
        turns -= floor(turns)
        return NSColor(hue: turns, saturation: saturation, brightness: brightness, alpha: 1)
    }
}

/// Camera Raw slider, drawn as Camera Raw's are: a hairline track, filled from zero to the knob where the slider goes
/// both ways (and from its left end where it doesn't), with a tick at zero, and a small round knob. A gradient track, when
/// set, colors the whole track. A double-click on the knob restores the default.
struct CameraRawSlider: View {
    var value: Double
    var range: ClosedRange<Double>
    var track: CameraRawSliderTrack
    var label: LocalizedStringResource
    var help: LocalizedStringResource
    var onChange: (Double) -> Void
    var onReset: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let origin = range.lowerBound < 0 && range.upperBound > 0 ? SliderGeometry.fraction(of: 0, in: range) : 0
        RawTrack(fraction: SliderGeometry.fraction(of: value, in: range), origin: origin,
                 colors: track.colors?.map { Color(nsColor: $0) },
                 onBegin: { focused = true },
                 onChange: { fraction in onChange(range.lowerBound + fraction * (range.upperBound - range.lowerBound)) },
                 onReset: onReset)
            .help(help)
            .focusable()
            .focused($focused)
            .onKeyPress(.leftArrow) { adjust(.decrement); return .handled }
            .onKeyPress(.downArrow) { adjust(.decrement); return .handled }
            .onKeyPress(.rightArrow) { adjust(.increment); return .handled }
            .onKeyPress(.upArrow) { adjust(.increment); return .handled }
            .accessibilityLabel(label)
            .accessibilityValue(Text(spokenValue))
            .accessibilityAdjustableAction { direction in adjust(direction) }
    }

    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        let nudge = max(0.01, (range.upperBound - range.lowerBound) / 100)
        let next: Double
        switch direction {
        case .increment: next = min(range.upperBound, value + nudge)
        case .decrement: next = max(range.lowerBound, value - nudge)
        @unknown default: return
        }
        guard next != value else { return }
        onChange(next)
    }

    private var spokenValue: String {
        let span = range.upperBound - range.lowerBound
        let delta = max(0.01, span / 100)
        let decimals = delta >= 1 ? 0 : delta >= 0.1 ? 1 : 2
        return String(format: "%.\(decimals)f", value)
    }
}

/// The track and knob under a Camera Raw slider. On the knob, a drag moves it from where it is; on the track, the knob
/// jumps under the pointer first.
struct RawTrack: View {
    let fraction: Double
    /// Where the fill starts, as a fraction of the track: zero's place on a two-way slider, else its left end.
    let origin: Double
    let colors: [Color]?
    var onBegin: (() -> Void)? = nil
    let onChange: (Double) -> Void
    let onReset: (() -> Void)?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var grab: CGFloat?
    @State private var resetting = false
    @State private var lastKnobPress: Date?

    static let knob: CGFloat = 12

    /// The fraction whose knob is centered at `x` on a track `width` wide.
    static func fraction(atX x: CGFloat, width: CGFloat) -> Double {
        let travel = width - knob
        guard travel > 0 else { return 0 }
        return Double(min(1, max(0, (x - knob / 2) / travel)))
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width, middle = proxy.size.height / 2
            let travel = max(0, width - Self.knob)
            let x = Self.knob / 2 + CGFloat(fraction) * travel, zero = Self.knob / 2 + CGFloat(origin) * travel
            ZStack(alignment: .topLeading) {
                if let colors, colors.count >= 2 {
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .overlay { if colorScheme == .light { Capsule().strokeBorder(.black.opacity(0.14), lineWidth: 0.5) } }
                        .frame(width: width, height: 3).offset(y: middle - 1.5)
                } else {
                    Capsule().fill(CompositorAppearance.ink.opacity(0.16)).frame(width: width, height: 2).offset(y: middle - 1)
                    Capsule().fill(CompositorAppearance.ink.opacity(0.6))
                        .frame(width: abs(x - zero), height: 2).offset(x: min(x, zero), y: middle - 1)
                    if origin > 0, origin < 1 {
                        Capsule().fill(CompositorAppearance.ink.opacity(0.4)).frame(width: 1.5, height: 7)
                            .offset(x: zero - 0.75, y: middle - 3.5)
                    }
                }
                Circle().fill(Color(white: 0.94))
                    .shadow(color: .black.opacity(0.4), radius: 1, y: 0.5)
                    .overlay { if colorScheme == .light { Circle().strokeBorder(.black.opacity(0.2), lineWidth: 0.5) } }
                    .frame(width: Self.knob, height: Self.knob)
                    .scaleEffect(grab != nil ? 1.2 : 1)
                    .animation(.easeOut(duration: 0.12), value: grab != nil)
                    .offset(x: x - Self.knob / 2, y: middle - Self.knob / 2)
            }
            .frame(width: width, height: proxy.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard isEnabled else { return }
                if grab == nil {
                    let onKnob = abs(drag.startLocation.x - x) <= Self.knob / 2 + 3
                    if onKnob, let onReset, let last = lastKnobPress, Date().timeIntervalSince(last) < NSEvent.doubleClickInterval {
                        lastKnobPress = nil
                        resetting = true
                        grab = 0
                        onReset()
                        return
                    }
                    lastKnobPress = onKnob ? Date() : nil
                    grab = onKnob ? drag.startLocation.x - x : 0
                    onBegin?()
                }
                guard !resetting, let grab else { return }
                onChange(Self.fraction(atX: drag.location.x - grab, width: width))
            }.onEnded { _ in
                resetting = false
                grab = nil
            })
        }
        .frame(minWidth: 40, maxWidth: .infinity)
        .frame(height: 16)
        .pointerStyle(.default)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// A Camera Raw slider as Camera Raw lays it out: its name on the left and its value on the right, signed where it goes
/// both ways and brighter once it's moved, with the slider under them across the column. A double-click on the name or
/// the knob puts it back; the name scrubs, and the value takes typing and the arrow keys.
struct RawSliderRow: View {
    let title: LocalizedStringResource
    let value: Double
    let range: ClosedRange<Double>
    var decimals = 0
    var track: CameraRawSliderTrack = .plain
    var defaultValue: Double = 0
    let help: LocalizedStringResource
    /// An exact value: typed, stepped or scrubbed.
    let set: (Double) -> Void
    /// A value from the slider; nil rounds it to the row's steps and sets it.
    var drag: ((Double) -> Void)? = nil
    let reset: () -> Void
    /// What `set`, `drag` and `reset` change. A row that looks as it did and changes the same thing isn't made again, so a
    /// panel of sixty rows keeps up with the one being dragged. Nil, for a row whose callbacks hold something that can
    /// change unseen: made again every time.
    var target: AnyHashable? = nil

    var body: some View { Content(row: self).equatable() }

    private struct Content: View, @MainActor Equatable {
        let row: RawSliderRow

        static func == (old: Content, new: Content) -> Bool {
            let a = old.row, b = new.row
            return a.target != nil && a.target == b.target && a.value == b.value && a.range == b.range && a.decimals == b.decimals
                && a.track == b.track && a.defaultValue == b.defaultValue
        }

        var body: some View { row.content }
    }

    private var content: some View {
        let step = pow(10, Double(decimals))
        return VStack(spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).foregroundStyle(.secondary)
                    .help(help)
                    .onTapGesture(count: 2, perform: reset)
                    .scrubbable(sensitivity: 1 / step, value: Binding(get: { value }, set: set), range: range)
                Spacer(minLength: 8)
                RawValueField(title: title, value: value, range: range, decimals: decimals, moved: value != defaultValue, set: set)
                    .help(help)
            }
            CameraRawSlider(value: value, range: range, track: track, label: title, help: help,
                            onChange: { raw in
                                if let drag { drag(raw) } else { set((raw * step).rounded() / step) }
                            },
                            onReset: reset)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// A Camera Raw value, as text that takes typing: signed where it can go below zero, brighter once moved.
struct RawValueField: View {
    let title: LocalizedStringResource
    let value: Double
    let range: ClosedRange<Double>
    let decimals: Int
    let moved: Bool
    let set: (Double) -> Void

    var body: some View {
        let step = pow(10, Double(decimals))
        let sign: FloatingPointFormatStyle<Double>.Configuration.SignDisplayStrategy =
            range.lowerBound < 0 ? .always(includingZero: false) : .automatic
        TextField(title, value: Binding(get: { value }, set: { set(min(range.upperBound, max(range.lowerBound, $0))) }),
                  format: .number.precision(.fractionLength(decimals)).sign(strategy: sign))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .font(.callout.monospacedDigit())
            .foregroundStyle(moved ? Color.primary : Color.secondary)
            .frame(width: 50)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .arrowSteps(ArrowStep.step(in: range), value: { value }, change: { stepped in
                set(min(range.upperBound, max(range.lowerBound, (stepped * step).rounded() / step)))
            })
    }
}
