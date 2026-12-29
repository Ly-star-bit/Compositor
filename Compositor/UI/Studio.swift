import AppKit
import SwiftUI

/// The window's grays, from the dark frame round everything to the lighter table the photo lies on. All of them neutral: a
/// tint round a photo is seen in its skin.
enum Studio {
    /// The title strip, the tool rail, the bars and the gaps between.
    static let frame = CompositorAppearance.gray(dark: frameWhite.dark, light: frameWhite.light)
    /// A plate in the right column, and every panel.
    static let plate = CompositorAppearance.gray(dark: 33.0 / 255, light: 0.965)
    /// What holds segments, graphs and values: a step into the plate.
    static let well = CompositorAppearance.gray(dark: 21.0 / 255, light: 0.885)
    /// The same on the frame, where a step in would be black: a step out.
    static let control = CompositorAppearance.gray(dark: 37.0 / 255, light: 0.965)
    /// A button.
    static let raised = CompositorAppearance.gray(dark: 53.0 / 255, light: 1)
    /// The tool, the tab or the segment in use.
    static let chosen = CompositorAppearance.gray(dark: 70.0 / 255, light: 1)
    /// The line round one thing chosen among several outlined ones: in Light its ground is white on near white, so the line tells.
    static let choiceEdge = Color(nsColor: NSColor(name: nil) {
        CompositorAppearance.isLight($0) ? NSColor(white: 0, alpha: 0.45) : NSColor(white: 1, alpha: 0.16)
    })
    /// The one button that finishes what a panel is for: near white rather than blue, which would lie beside the skin being judged.
    static let primary = CompositorAppearance.gray(dark: 0.88, light: 0.20)
    static let primaryText = CompositorAppearance.gray(dark: 0.09, light: 1)
    /// How far a slider has been moved.
    static let fill = CompositorAppearance.gray(dark: 0.745, light: 0.36)
    /// The dot on what has been changed, the only color in the frame.
    static let mark = Color(nsColor: NSColor(name: nil) {
        CompositorAppearance.isLight($0) ? NSColor(srgbRed: 0.27, green: 0.42, blue: 0.62, alpha: 1)
                                         : NSColor(srgbRed: 142.0 / 255, green: 169.0 / 255, blue: 203.0 / 255, alpha: 1)
    })
    /// A hairline where a gap alone doesn't part two things.
    static let line = CompositorAppearance.ink.opacity(0.08)

    static let frameWhite: (dark: CGFloat, light: CGFloat) = (24.0 / 255, 0.915)
    /// The table the photo lies on: under 3% of white, dark enough to judge a photo's brightness by and light enough to
    /// see where a black background ends.
    static let tableWhite: (dark: CGFloat, light: CGFloat) = (48.0 / 255, CompositorAppearance.lightSurroundWhite)

    /// The corners of the table and of the column's plates.
    static let corner: CGFloat = 9
    /// Between the table and the column, and between the column's plates.
    static let gap: CGFloat = 6
    /// Between the column and the window's edge.
    static let margin: CGFloat = 8
    /// The bar under the photo.
    static let viewBarHeight: CGFloat = 36
}

/// A push button: a raised plate with a hair of light along its top; the primary one near white.
struct StudioButtonStyle: ButtonStyle {
    var primary = false
    /// Switched on, as an eyedropper waiting for its click.
    var on = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    private var height: CGFloat {
        switch controlSize {
        case .mini: 18
        case .small: 21
        case .large, .extraLarge: 30
        default: 25
        }
    }
    private var margin: CGFloat { controlSize == .mini || controlSize == .small ? 8 : 11 }

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: controlSize == .mini || controlSize == .small ? 5 : PanelCorner.control, style: .continuous)
        return configuration.label
            .font(primary ? PanelText.row.weight(.semibold) : PanelText.row.weight(.medium)).lineLimit(1)
            .foregroundStyle(primary ? AnyShapeStyle(Studio.primaryText) : configuration.role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(CompositorAppearance.ink.opacity(0.92)))
            .padding(.horizontal, margin)
            .frame(minHeight: height)
            .background(primary ? Studio.primary : on ? Studio.chosen : Studio.raised, in: shape)
            .overlay { shape.fill(primary ? Color.black.opacity(configuration.isPressed ? 0.18 : 0) : CompositorAppearance.ink.opacity(configuration.isPressed ? 0.12 : 0)) }
            .overlay { StudioEdge(shape: shape, primary: primary) }
            .overlay { if on { shape.strokeBorder(Studio.mark, lineWidth: 1) } }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(shape)
    }
}

/// Light along a raised plate's top edge in Dark; in Light, where the plate is white on near white, a hairline all round it.
struct StudioEdge<S: InsettableShape>: View {
    let shape: S
    var primary = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if primary { EmptyView() }
        else if colorScheme == .light { shape.strokeBorder(Color.black.opacity(0.14), lineWidth: 0.5).allowsHitTesting(false) }
        else {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.10), .white.opacity(0)], startPoint: .top, endPoint: .bottom), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
}

extension ButtonStyle where Self == StudioButtonStyle {
    static var studio: StudioButtonStyle { StudioButtonStyle() }
    static var studioPrimary: StudioButtonStyle { StudioButtonStyle(primary: true) }
}

extension View {
    /// A menu's ticked items are the system's own. A panel's checkbox style (`StudioCheckbox`) would otherwise be drawn
    /// inside them too, hiding their names and doubling the tick.
    func nativeMenuToggles() -> some View { toggleStyle(.automatic) }
}

/// One of a few, in a well with the chosen one raised. `even` gives each as much room as the others.
struct StudioSegments<Value: Hashable, Option: View>: View {
    @Binding var selection: Value
    let options: [Value]
    var even = true
    var height: CGFloat = 26
    @ViewBuilder let option: (Value) -> Option
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isOnFrame) private var isOnFrame

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { value in
                let selected = selection == value
                Button { if !selected { selection = value } } label: {
                    option(value)
                        .font(selected ? PanelText.row.weight(.semibold) : PanelText.row)
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.rowText)
                        .padding(.horizontal, even ? 6 : 9)
                        .frame(maxWidth: even ? .infinity : nil, minHeight: height - 4)
                        .background { if selected { StudioChosen(radius: PanelCorner.control - 2) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(isOnFrame ? Studio.control : Studio.well, in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .contain)
    }
}

/// Whether controls lie on the window's frame rather than on a plate: a well there would be black, so theirs is a step out.
private struct IsOnFrame: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var isOnFrame: Bool {
        get { self[IsOnFrame.self] }
        set { self[IsOnFrame.self] = newValue }
    }
}

/// A box to tick: near white when it is, as the primary button is, rather than blue.
struct StudioCheckbox: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.font) private var font
    @Environment(\.labelsVisibility) private var labelsVisibility

    func makeBody(configuration: Configuration) -> some View {
        let box = RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        return Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 7) {
                ZStack {
                    if configuration.isOn {
                        box.fill(Studio.primary.opacity(0.92))
                        Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(Studio.primaryText)
                    } else {
                        box.fill(CompositorAppearance.ink.opacity(0.04)).overlay { box.strokeBorder(CompositorAppearance.ink.opacity(0.32), lineWidth: 1.2) }
                    }
                }
                .frame(width: 14, height: 14)
                if labelsVisibility != .hidden { configuration.label.font(font ?? PanelText.row).foregroundStyle(CompositorAppearance.rowText) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}

extension ToggleStyle where Self == StudioCheckbox {
    static var studio: StudioCheckbox { StudioCheckbox() }
}

/// A switch, for one setting on a line of its own: near white while it's on, as a ticked box is.
struct StudioSwitch: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.labelsVisibility) private var labelsVisibility

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                if labelsVisibility != .hidden { configuration.label }
                Capsule().fill(configuration.isOn ? AnyShapeStyle(Studio.primary.opacity(0.92)) : AnyShapeStyle(CompositorAppearance.ink.opacity(0.18)))
                    .frame(width: 32, height: 18)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(configuration.isOn ? Studio.primaryText : Color(white: colorScheme == .light ? 1 : 0.78))
                            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5).padding(2)
                    }
                    .animation(.easeOut(duration: 0.12), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

extension ToggleStyle where Self == StudioSwitch {
    static var studioSwitch: StudioSwitch { StudioSwitch() }
}

/// One of a few with a line each: a ring, filled for the one chosen.
struct StudioRadios<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let options: [Value]
    let name: (Value) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(options, id: \.self) { value in
                let selected = value == selection
                Button { selection = value } label: {
                    HStack(spacing: 7) {
                        ZStack {
                            if selected {
                                Circle().fill(Studio.primary.opacity(0.92))
                                Circle().fill(Studio.primaryText).padding(4.5)
                            } else {
                                Circle().fill(CompositorAppearance.ink.opacity(0.04))
                                    .overlay { Circle().strokeBorder(CompositorAppearance.ink.opacity(0.32), lineWidth: 1.2) }
                            }
                        }
                        .frame(width: 14, height: 14)
                        Text(verbatim: name(value)).font(PanelText.row).foregroundStyle(CompositorAppearance.rowText)
                    }
                    .frame(minHeight: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityRepresentation {
            Picker(title, selection: $selection) { ForEach(options, id: \.self) { Text(verbatim: name($0)).tag($0) } }.pickerStyle(.radioGroup)
        }
    }
}

/// The label of a menu that looks like a button: its name, with the chevron the button style leaves out.
struct StudioMenuLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

/// An explanation kept out of the way: read by resting on the sign, or in full by clicking it.
struct StudioInfo: View {
    let text: LocalizedStringKey
    @State private var isShown = false
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Button { isShown.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(text).accessibilityLabel("More About This")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            Text(text).font(PanelText.row).fixedSize(horizontal: false, vertical: true).frame(width: 240, alignment: .leading).padding(14)
        }
    }
}

/// The plate under a chosen segment, tab or tool.
struct StudioChosen: View {
    let radius: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(Studio.chosen).shadow(color: .black.opacity(0.28), radius: 1, y: 0.5).overlay { StudioEdge(shape: shape) }
    }
}

extension View {
    /// A plate of the right column.
    func studioPlate() -> some View {
        let shape = RoundedRectangle(cornerRadius: Studio.corner, style: .continuous)
        return background(Studio.plate, in: shape).clipShape(shape)
    }

    /// The frame's color over the four corners of the photo's table, which stays a plain rectangle: clipping the canvas
    /// would cost it the GPU's straight way to the screen.
    func studioTable(rounded: Bool) -> some View {
        overlay {
            if rounded {
                StudioCorners(radius: Studio.corner).fill(Studio.frame, style: FillStyle(eoFill: true)).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }
}

/// All of a rectangle but the rounded one in it.
private struct StudioCorners: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(Path(roundedRect: rect, cornerRadius: radius, style: .continuous))
        return path
    }
}
