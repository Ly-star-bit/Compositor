import SwiftUI

/// A panel's rows at an even pitch: each at least as high as a slider's and in the middle of its place, so names, boxes to
/// tick and buttons follow one another evenly; what is taller, as a graph, takes what it needs.
struct PanelRowStack: Layout {
    static let rowHeight: CGFloat = 26, spacing: CGFloat = 2

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    /// Each row's place from the top, and how high they are together.
    private func places(_ sizes: [CGSize], _ subviews: Subviews) -> (rows: [(y: CGFloat, height: CGFloat)], height: CGFloat) {
        var rows: [(y: CGFloat, height: CGFloat)] = [], y: CGFloat = 0
        for (size, view) in zip(sizes, subviews) {
            if !rows.isEmpty { y += Self.spacing + view[RowGap.self] }
            let height = max(Self.rowHeight, size.height)
            rows.append((y, height))
            y += height
        }
        return (rows, y)
    }

    private func sizes(_ width: CGFloat?, _ subviews: Subviews) -> [CGSize] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = sizes(proposal.width, subviews)
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: places(sizes, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = sizes(bounds.width, subviews)
        for ((view, size), row) in zip(zip(subviews, sizes), places(sizes, subviews).rows) {
            view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + row.y + (row.height - size.height) / 2),
                       proposal: ProposedViewSize(width: bounds.width, height: size.height))
        }
    }

    fileprivate struct RowGap: LayoutValueKey { static let defaultValue: CGFloat = 0 }
}

/// A panel's rows, their names in a column as wide as the longest, so every slider, menu and color starts at the same place.
struct PanelRows<Content: View>: View {
    /// As wide as the names' column gets, a longer one going to two lines; nil where they all fit.
    var limit: CGFloat? = nil
    @ViewBuilder let content: Content
    @State private var nameWidth = PanelNameWidth.defaultValue

    var body: some View {
        PanelRowStack { content }
            .environment(\.panelNameWidth, min(nameWidth, limit ?? nameWidth)).environment(\.panelNamesWrap, limit != nil)
            .onPreferenceChange(PanelNameWidthKey.self) { nameWidth = max(PanelNameWidth.defaultValue, $0.rounded(.up)) }
    }
}

/// A row that isn't a slider: its name, then a menu, segments, a color or buttons from where the sliders start.
struct PanelRow<Choice: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let choice: Choice

    init(_ title: LocalizedStringResource, @ViewBuilder choice: () -> Choice) {
        self.title = title
        self.choice = choice()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title).panelRowName()
            HStack(spacing: 6) { choice }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension View {
    /// The name in front of a row of a `PanelRows`, fainter while the row changes nothing.
    func panelRowName(quiet: Bool = false) -> some View { modifier(PanelRowName(quiet: quiet)) }

    /// Starts where the rows' sliders and menus do: a box to tick that belongs to the row above it.
    func panelRowInset() -> some View { modifier(PanelRowInset()) }

    /// More room above a row of a `PanelRowStack` than between rows: where a group of its own starts.
    func rowGap(_ gap: CGFloat = 6) -> some View { layoutValue(key: PanelRowStack.RowGap.self, value: gap) }

    /// The box at a slider's end: its number, fainter while the slider changes nothing, and its unit.
    func sliderField(_ unit: String = "", quiet: Bool = false) -> some View {
        frame(width: CompositorFieldStyle.sliderWidth).textFieldStyle(.compositor).multilineTextAlignment(.trailing).controlSize(.small)
            .environment(\.isFieldQuiet, quiet)
            .unitSuffix(unit)
    }
}

private struct PanelRowName: ViewModifier {
    let quiet: Bool
    @Environment(\.panelNameWidth) private var width
    @Environment(\.panelNamesWrap) private var wraps

    func body(content: Content) -> some View {
        Group {
            if wraps { content.lineLimit(2).minimumScaleFactor(0.85) } else { content.lineLimit(1).fixedSize() }
        }
        .rowLabel().opacity(quiet ? 0.7 : 1)
        .background {
            content.font(PanelText.row).lineLimit(1).fixedSize().hidden()
                .background(GeometryReader { Color.clear.preference(key: PanelNameWidthKey.self, value: $0.size.width) })
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct PanelRowInset: ViewModifier {
    @Environment(\.panelNameWidth) private var width
    func body(content: Content) -> some View { content.padding(.leading, width + 10) }
}

private struct PanelNameWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// As wide as the Portrait Retouch panel's names, for a slider to start where that panel's do.
private struct PanelNameWidth: EnvironmentKey {
    static let defaultValue: CGFloat = 70
}

private struct PanelNamesWrap: EnvironmentKey { static let defaultValue = false }

private extension EnvironmentValues {
    var panelNameWidth: CGFloat {
        get { self[PanelNameWidth.self] }
        set { self[PanelNameWidth.self] = newValue }
    }
    var panelNamesWrap: Bool {
        get { self[PanelNamesWrap.self] }
        set { self[PanelNamesWrap.self] = newValue }
    }
}

/// One of several from a menu, as a button with the choice on it: the system's pop-up button takes no style, and stands
/// beside the panel's buttons in a gray and a height of its own.
struct StudioPopUp<Value: Hashable, Options: View>: View {
    let title: LocalizedStringResource
    @Binding var selection: Value
    /// The choice's name, on the button.
    let shows: String
    /// The choices, as a `Picker` takes them.
    let options: Options

    init(_ title: LocalizedStringResource, selection: Binding<Value>, shows: String, @ViewBuilder options: () -> Options) {
        self.title = title
        _selection = selection
        self.shows = shows
        self.options = options()
    }

    var body: some View {
        Menu {
            Picker(selection: $selection) { options } label: { Text(title) }.pickerStyle(.inline).labelsHidden().nativeMenuToggles()
        } label: { StudioPopUpLabel(shows) }
        .menuStyle(.button).buttonStyle(.studio).menuIndicator(.hidden)
        .accessibilityLabel(Text(title)).accessibilityValue(Text(verbatim: shows))
    }
}

/// The label of a menu that picks one of several: the one picked, and the arrows that say there are others.
struct StudioPopUpLabel<Chosen: View>: View {
    @ViewBuilder let chosen: Chosen

    var body: some View {
        HStack(spacing: 7) {
            chosen
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .truncationMode(.middle)
    }
}

extension StudioPopUpLabel where Chosen == Text {
    init(_ shows: String) { self.init { Text(verbatim: shows) } }
}

/// An eyedropper, or another tool that waits for a click on the picture, as a button lit while it waits.
struct StudioToolButton: View {
    let symbol: String
    /// A small plus or minus on it.
    var badge: String? = nil
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 15)
                .overlay(alignment: .bottomTrailing) {
                    if let badge { Image(systemName: badge).font(.system(size: 8, weight: .semibold)).offset(x: 4, y: 2) }
                }
        }
        .buttonStyle(StudioButtonStyle(on: isOn))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
