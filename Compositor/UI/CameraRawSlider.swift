import AppKit
import SwiftUI

/// The colored tracks used by Camera Raw's color sliders: soft, as strong ones beside the photo change how its skin looks.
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
            return [NSColor(srgbRed: 0.36, green: 0.49, blue: 0.74, alpha: 1), NSColor(srgbRed: 0.52, green: 0.53, blue: 0.54, alpha: 1),
                    NSColor(srgbRed: 0.77, green: 0.68, blue: 0.38, alpha: 1)]
        case .tint:
            return [NSColor(srgbRed: 0.38, green: 0.60, blue: 0.44, alpha: 1), NSColor(srgbRed: 0.52, green: 0.52, blue: 0.52, alpha: 1),
                    NSColor(srgbRed: 0.66, green: 0.44, blue: 0.65, alpha: 1)]
        case .chroma:
            return [NSColor(srgbRed: 0.44, green: 0.44, blue: 0.44, alpha: 1), NSColor(srgbRed: 0.57, green: 0.48, blue: 0.47, alpha: 1),
                    NSColor(srgbRed: 0.72, green: 0.38, blue: 0.35, alpha: 1)]
        case .hue(let degrees):
            return [Self.color(degrees: degrees - 50, saturation: 0.54, brightness: 0.77),
                    Self.color(degrees: degrees + 50, saturation: 0.54, brightness: 0.77)]
        case .saturation(let degrees):
            return [NSColor(srgbRed: 0.55, green: 0.55, blue: 0.56, alpha: 1),
                    Self.color(degrees: degrees, saturation: 0.6, brightness: 0.77)]
        case .luminance(let degrees):
            return [Self.color(degrees: degrees, saturation: 0.55, brightness: 0.18),
                    Self.color(degrees: degrees, saturation: 0.35, brightness: 0.95)]
        case .opposing(let from, let to):
            return [from, to]
        case .spectrum(let degrees):
            return stride(from: -180.0, through: 180, by: 30).map { Self.color(degrees: degrees + $0, saturation: 0.54, brightness: 0.77) }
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
    var moved = true
    var onChange: (Double) -> Void
    var onReset: () -> Void
    @State var arrows = SliderArrows()

    var body: some View {
        let origin = range.lowerBound < 0 && range.upperBound > 0 ? SliderGeometry.fraction(of: 0, in: range) : 0
        RawTrack(fraction: SliderGeometry.fraction(of: value, in: range), origin: origin,
                 colors: track.colors?.map { Color(nsColor: $0) }, moved: moved, hasArrows: arrows.isOn,
                 onBegin: { arrows.take() },
                 onChange: { fraction in onChange(range.lowerBound + fraction * (range.upperBound - range.lowerBound)) },
                 onReset: { arrows.take(); onReset() })
            .help(help)
            .accessibilityLabel(label)
            .accessibilityValue(Text(spokenValue))
            .modifier(SliderKeys(arrows: arrows, adjust: adjust))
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
    /// Moved from its default, which lights the knob.
    var moved = true
    var hasArrows = false
    var onBegin: (() -> Void)? = nil
    let onChange: (Double) -> Void
    let onReset: (() -> Void)?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var grab: CGFloat?
    @State private var resetting = false
    @State private var lastKnobPress: Date?

    static let knob = SliderGeometry.knobSize.width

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
            let x = Self.knob / 2 + CGFloat(fraction) * travel, zero = origin > 0 ? Self.knob / 2 + CGFloat(origin) * travel : 0
            ZStack(alignment: .topLeading) {
                if let colors, colors.count >= 2 {
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .overlay { if colorScheme == .light { Capsule().strokeBorder(.black.opacity(0.14), lineWidth: 0.5) } }
                        .frame(width: width, height: 3).offset(y: middle - 1.5)
                } else {
                    Capsule().fill(SliderColors.track).frame(width: width, height: 3).offset(y: middle - 1.5)
                    Capsule().fill(grab != nil ? SliderColors.held : moved ? SliderColors.fill : CompositorAppearance.ink.opacity(0.22))
                        .frame(width: abs(x - zero), height: 3).offset(x: min(x, zero), y: middle - 1.5)
                }
                if origin > 0, origin < 1 {
                    Rectangle().fill(CompositorAppearance.ink.opacity(0.36)).frame(width: 1, height: 7).offset(x: zero - 0.5, y: middle - 3.5)
                }
                SliderKnob(held: grab != nil, resting: !moved, hasArrows: hasArrows)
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
        .modifier(FadesWhenDisabled())
    }
}

/// Fainter while disabled, as one picture, so the track doesn't show through the knob. Not grouped otherwise: a panel of
/// sixty sliders is drawn at each step of a drag.
private struct FadesWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @ViewBuilder func body(content: Content) -> some View {
        if isEnabled { content } else { content.compositingGroup().opacity(0.45) }
    }
}

/// A Camera Raw slider on one line: its name in a column of its own, the slider, and its value, signed where it goes both
/// ways. The name and the value are quiet until it's moved, so a glance down the panel shows what was changed. A
/// double-click on the name or the knob puts it back; the name scrubs, and the value takes typing and the arrow keys.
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
        return HStack(spacing: 0) {
            Text(title).rawName(moved: value != defaultValue)
                .help(help)
                .onTapGesture(count: 2, perform: reset)
                .scrubbable(sensitivity: 1 / step, value: Binding(get: { value }, set: set), range: range)
            CameraRawSlider(value: value, range: range, track: track, label: title, help: help, moved: value != defaultValue,
                            onChange: { raw in
                                if let drag { drag(raw) } else { set((raw * step).rounded() / step) }
                            },
                            onReset: reset)
            RawValueField(title: title, value: value, range: range, decimals: decimals, moved: value != defaultValue, set: set)
                .help(help).padding(.leading, 10)
        }
        .frame(height: CameraRawControls.rowHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension View {
    /// The name in front of one of Camera Raw's rows, in the column they all have: quiet until the row is moved, bright where nothing says that it is.
    func rawName(moved: Bool? = nil) -> some View {
        foregroundStyle(moved == nil ? AnyShapeStyle(CompositorAppearance.rowText) : moved == true ? AnyShapeStyle(.primary) : AnyShapeStyle(CompositorAppearance.secondaryText)).rowLabel()
            .lineLimit(1).minimumScaleFactor(0.8).padding(.trailing, 6)
            .frame(width: CameraRawControls.labelWidth, alignment: .leading)
            .contentShape(Rectangle())
    }
}

extension View {
    /// A line or two among the rows, about the one above.
    func rawNote() -> some View { noteStyle().padding(.top, 2).padding(.bottom, 6) }
}

/// A Camera Raw value, as text that takes typing: signed where it can go below zero, brighter once moved.
struct RawValueField: View {
    let title: LocalizedStringResource
    let value: Double
    let range: ClosedRange<Double>
    let decimals: Int
    let moved: Bool
    let set: (Double) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let step = pow(10, Double(decimals))
        let sign: FloatingPointFormatStyle<Double>.Configuration.SignDisplayStrategy =
            range.lowerBound < 0 ? .always(includingZero: false) : .automatic
        TextField(title, value: Binding(get: { value }, set: { set(min(range.upperBound, max(range.lowerBound, $0))) }),
                  format: .number.precision(.fractionLength(decimals)).sign(strategy: sign))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .font(PanelText.row.monospacedDigit())
            .frame(width: CameraRawControls.valueWidth - 12, height: 21)
            // The digits themselves: a text field keeps its own color, whatever style it's given.
            .opacity(moved || focused ? 1 : 0.55)
            .padding(.leading, 5).padding(.trailing, 7)
            .fieldBox(focused: focused, radius: PanelCorner.small)
            .focused($focused)
            .arrowSteps(ArrowStep.step(in: range), value: { value }, change: { stepped in
                set(min(range.upperBound, max(range.lowerBound, (stepped * step).rounded() / step)))
            })
    }
}

/// A choice from a menu among Camera Raw's sliders: its name in their names' column, so the menu starts where they do.
struct RawChoiceRow<Choice: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let choice: Choice

    var body: some View {
        HStack(spacing: 0) {
            Text(title).rawName()
            HStack(spacing: 8) { choice.labelsHidden() }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 28)
    }
}

/// The name of a group of rows in a section, and at the rows' right edge what goes for the whole group, as an eyedropper.
struct RawGroupTitle<Accessory: View>: View {
    let title: LocalizedStringResource
    /// It opens the section, so it needs no space above it.
    var first = false
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 8) {
            Text(title).groupTitle(first: true)
            Spacer(minLength: 0)
            accessory
        }
        .frame(height: 24).padding(.top, first ? 0 : 8)
    }
}

extension RawGroupTitle where Accessory == EmptyView {
    init(title: LocalizedStringResource, first: Bool = false) { self.init(title: title, first: first) { EmptyView() } }
}
