import SwiftUI

/// The bar over the canvas: the tool's name over the rail, its options, and at the right the buttons that finish what is
/// under way. Options there is no room for are behind a "…" at the right end, in rows of their own and as live as in the
/// bar; the bar takes the width it's given and never asks for more.
struct StudioOptionsBar<Buttons: View>: View {
    let session: EditorSession
    let title: LocalizedStringKey
    let options: [StudioOption]
    /// Return and Escape in a field behind "…", besides leaving it. In the bar the buttons at the right hear them.
    var answers: (apply: () -> Void, cancel: () -> Void)?
    let buttons: Buttons
    /// The options out of sight, and those the open list shows: one that finds room again stays there until it closes.
    @State private var left: Set<String> = []
    @State private var listed: Set<String> = []
    @State private var isOpen = false
    @FocusState private var typing: String?

    init(_ title: LocalizedStringKey, session: EditorSession, answers: (apply: () -> Void, cancel: () -> Void)? = nil,
         @StudioOptions options: () -> [StudioOption], @ViewBuilder buttons: () -> Buttons) {
        self.title = title
        self.session = session
        self.answers = answers
        self.options = options()
        self.buttons = buttons()
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(title).toolTitle()
            FittingRow {
                ForEach(options) { option in
                    let away = left.contains(option.id)
                    StudioOptionView(option: option)
                        // No key reaches what isn't in sight, and nothing reads it out.
                        .disabled(away).accessibilityHidden(away)
                        .focused($typing, equals: option.id)
                        .onGeometryChange(for: Bool.self) { FittingRow.isAway($0) } action: { away in
                            if away { left.insert(option.id) } else { left.remove(option.id) }
                        }
                        // What starts something under way, as typing a skew does, stays put while its buttons take up room.
                        .fitting(rank: typing == option.id ? FittingRow.always : option.rank, gap: option.gap, isListed: option.isListed, isWhole: !option.flexes)
                }
                more.fittingMore()
            }
            .coordinateSpace(FittingRow.space)
            buttons.fixedSize().frame(height: ToolHeaderStyle.rowHeight)
        }
        .background { closer }
    }

    private var more: some View {
        ToolHeaderPill {
            Button { listed = left; isOpen.toggle() } label: { Image(systemName: "ellipsis").fontWeight(.semibold) }
        }
        .frame(height: ToolHeaderStyle.rowHeight)
        .help("More options").accessibilityLabel("More options").accessibilityIdentifier("moreToolOptions")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            StudioOptionsList(options: options.filter { listed.contains($0.id) }, answers: answers) {
                isOpen = false
                session.canvasFocusRequest += 1
            }
        }
        .onChange(of: left) { if isOpen { listed.formUnion(left) } }
    }

    /// The list closes once the canvas is to have the keyboard, as after Return in one of its fields, and with the layer it was
    /// opened on. Apart, so neither has the whole bar made again.
    private var closer: some View {
        Closer(session: session, isOpen: $isOpen)
    }

    private struct Closer: View {
        let session: EditorSession
        @Binding var isOpen: Bool
        var body: some View {
            Color.clear.onChange(of: session.canvasFocusRequest) { isOpen = false }.onChange(of: session.activeLayerID) { isOpen = false }
        }
    }
}

extension StudioOptionsBar where Buttons == EmptyView {
    init(_ title: LocalizedStringKey, session: EditorSession, @StudioOptions options: () -> [StudioOption]) {
        self.init(title, session: session, options: options) { EmptyView() }
    }
}

/// An option of a tool, or a few that belong together: they are in the bar together or not at all.
struct StudioOption: Identifiable {
    /// Where the bar has its name: inside its box, in front of it, or nowhere, as it says itself what it is. Behind "…" the
    /// names are all in front, in a column.
    enum Naming { case inside, before, none }
    /// Between options, and between those of one kind.
    static let gap: CGFloat = 16, closeGap: CGFloat = 8

    let id: String
    /// The lowest leaves the bar first, and `FittingRow.never` is only ever behind "…".
    let rank: Int
    let gap: CGFloat
    let naming: Naming
    /// Whether it can do with less than all it would have, as one with a slider or a long number.
    let flexes: Bool
    /// Whether it's behind "…" when it isn't in the bar. A remark isn't.
    var isListed = true
    let name: (() -> AnyView)?
    let content: () -> AnyView

    init(_ id: String, rank: Int, gap: CGFloat = StudioOption.gap, naming: Naming, flexes: Bool = true, @ViewBuilder name: @escaping () -> some View, @ViewBuilder content: @escaping () -> some View) {
        self.id = id
        self.rank = rank
        self.gap = gap
        self.naming = naming
        self.flexes = flexes
        self.name = { AnyView(name()) }
        self.content = { AnyView(content()) }
    }

    /// One that says itself what it is in the bar; `name` is for the column behind "…".
    init(_ id: String, _ name: LocalizedStringKey? = nil, rank: Int, gap: CGFloat = StudioOption.gap, flexes: Bool = false, @ViewBuilder content: @escaping () -> some View) {
        self.id = id
        self.rank = rank
        self.gap = gap
        naming = .none
        self.flexes = flexes
        self.name = name.map { name in { AnyView(Text(name)) } }
        self.content = { AnyView(content()) }
    }

    /// Words that are left out where there's no room for all of them.
    static func remark(_ id: String, rank: Int = 0, _ text: LocalizedStringKey) -> StudioOption {
        var option = StudioOption(id, rank: rank) { Text(text).foregroundStyle(CompositorAppearance.secondaryText) }
        option.isListed = false
        return option
    }
}

/// The options of a bar, in the order they are in.
@resultBuilder enum StudioOptions {
    static func buildExpression(_ option: StudioOption) -> [StudioOption] { [option] }
    static func buildExpression(_ options: [StudioOption]) -> [StudioOption] { options }
    static func buildBlock(_ parts: [StudioOption]...) -> [StudioOption] { parts.flatMap { $0 } }
    static func buildOptional(_ part: [StudioOption]?) -> [StudioOption] { part ?? [] }
    static func buildEither(first: [StudioOption]) -> [StudioOption] { first }
    static func buildEither(second: [StudioOption]) -> [StudioOption] { second }
}

/// An option in the bar. A view of its own, so that a slider dragged in one has only that one made again.
private struct StudioOptionView: View {
    let option: StudioOption
    var body: some View {
        let name = option.name.map { FieldName(view: AnyView($0().fixedSize())) }
        HStack(spacing: StudioOption.closeGap) {
            if option.naming == .before, let name { name.view.rowLabel() }
            option.content().environment(\.fieldName, option.naming == .inside ? name : nil)
        }
        .lineLimit(1).frame(minHeight: ToolHeaderStyle.rowHeight)
    }
}

/// The options behind "…": a row each, their names in one column and what they set in another.
struct StudioOptionsList: View {
    let options: [StudioOption]
    var answers: (apply: () -> Void, cancel: () -> Void)?
    var leave: () -> Void = {}

    var body: some View {
        let named = options.contains { $0.name != nil }
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            ForEach(options) { option in
                GridRow {
                    if named { Name(option: option) }
                    Content(option: option)
                }
            }
        }
        .environment(\.isInOptionsList, true).environment(\.isOnFrame, false)
        .font(ToolHeaderStyle.controlFont).toggleStyle(.studio).buttonStyle(.studio).controlSize(.regular)
        .padding(14).fixedSize()
        .onSubmit { answers?.apply() }
        .onExitCommand { answers?.cancel(); leave() }
    }

    private struct Name: View {
        let option: StudioOption
        var body: some View {
            if let name = option.name { name().rowLabel().fixedSize() } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
        }
    }
    private struct Content: View {
        let option: StudioOption
        var body: some View { option.content() }
    }
}

// MARK: What is in them

private struct IsInOptionsList: EnvironmentKey { static let defaultValue = false }
/// The name an option has the field in it show.
private struct FieldName: EnvironmentKey {
    let view: AnyView
    static let defaultValue: FieldName? = nil
}

extension EnvironmentValues {
    /// Behind "…" rather than in the bar: signs have their names there.
    var isInOptionsList: Bool {
        get { self[IsInOptionsList.self] }
        set { self[IsInOptionsList.self] = newValue }
    }
    fileprivate var fieldName: FieldName? {
        get { self[FieldName.self] }
        set { self[FieldName.self] = newValue }
    }
}

/// A number in the bar: its name, dim, inside its box at the left, as its unit is at the right, so a row of them is boxes
/// alone. `width` is the least the number and its unit have; with room over they go to `ideal`, for decimals.
struct StudioBarField<Name: View, Field: View>: View {
    let width: CGFloat
    let ideal: CGFloat
    let unit: String
    let name: Name
    let field: Field
    @FocusState private var focused: Bool
    @Environment(\.fieldName) private var optionName
    @Environment(\.isInOptionsList) private var isListed
    @Environment(\.isEnabled) private var isEnabled

    init(_ width: CGFloat, ideal: CGFloat? = nil, unit: String = "", @ViewBuilder name: () -> Name, @ViewBuilder field: () -> Field) {
        self.width = width
        self.ideal = ideal ?? width
        self.unit = unit
        self.name = name()
        self.field = field()
    }

    var body: some View {
        // Behind "…" there's room for any number.
        let ideal = isListed ? max(ideal, TransformInspector.angleField) : ideal
        HStack(spacing: 4) {
            Group { if let optionName { optionName.view }; name }.foregroundStyle(CompositorAppearance.secondaryText)
            HStack(spacing: unit == "px" ? 2 : 0) {
                field.textFieldStyle(.plain).focused($focused).multilineTextAlignment(.trailing).font(PanelText.row.weight(.medium).monospacedDigit())
                if !unit.isEmpty { Text(unit).font(PanelText.note).foregroundStyle(CompositorAppearance.secondaryText).fixedSize().accessibilityHidden(true) }
            }
            .frame(minWidth: width, idealWidth: ideal, maxWidth: ideal)
        }
        .opacity(isEnabled ? 1 : 0.45)
        .padding(.horizontal, 6).frame(height: ToolHeaderStyle.controlHeight)
        .contentShape(Rectangle()).onTapGesture { focused = true }
        .fieldBox(focused: focused)
    }
}

extension StudioBarField where Name == EmptyView {
    init(_ width: CGFloat, ideal: CGFloat? = nil, unit: String = "", @ViewBuilder field: () -> Field) {
        self.init(width, ideal: ideal, unit: unit, name: { EmptyView() }, field: field)
    }
}

/// One of a list, as a button that names the one chosen; with a `least` width a long name is cut short down to that.
struct StudioBarMenu<Value: Hashable, Option: View, Chosen: View>: View {
    let title: LocalizedStringKey
    /// The choice in words: what is read out, and on the button where `chosen` doesn't draw it.
    let shows: String
    var least: CGFloat?
    @Binding var selection: Value
    @ViewBuilder let options: Option
    @ViewBuilder let chosen: Chosen

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { options }.pickerStyle(.inline).labelsHidden().nativeMenuToggles()
        } label: { StudioPopUpLabel { chosen } }
        .menuStyle(.button).buttonStyle(.studio).menuIndicator(.hidden).fixedSize(horizontal: least == nil, vertical: true).frame(minWidth: least)
        .accessibilityLabel(title).accessibilityValue(Text(verbatim: shows))
    }
}

extension StudioBarMenu where Chosen == Text {
    init(title: LocalizedStringKey, shows: String, least: CGFloat? = nil, selection: Binding<Value>, @ViewBuilder options: () -> Option) {
        self.init(title: title, shows: shows, least: least, selection: selection, options: options) { Text(verbatim: shows) }
    }
}

/// Something to do at once: its sign in the bar, its name behind "…".
struct StudioBarButton: View {
    let title: String
    let symbol: String
    var help: String?
    let action: () -> Void
    @Environment(\.isInOptionsList) private var isListed

    var body: some View {
        Group {
            if isListed { Button(title, action: action).buttonStyle(.studio) }
            else { ToolHeaderPill { Button(action: action) { Image(systemName: symbol) } } }
        }
        .help(help ?? title).accessibilityLabel(title)
    }
}

/// Something on or off: its sign in the bar, on a lighter plate while it's on, and a box to tick behind "…".
struct StudioBarSwitch: View {
    let title: String
    let symbol: String
    var help: String?
    @Binding var isOn: Bool
    @Environment(\.isInOptionsList) private var isListed
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Group {
            if isListed { Toggle(title, isOn: $isOn).toggleStyle(.studio) }
            else {
                let shape = RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
                Button { isOn.toggle() } label: {
                    Image(systemName: symbol)
                        .foregroundStyle(isOn ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.secondaryText)
                        .frame(width: ToolHeaderStyle.iconWidth, height: ToolHeaderStyle.controlHeight)
                        .background { if isOn { StudioChosen(radius: PanelCorner.control) } else { shape.fill(Studio.control) } }
                        .contentShape(shape)
                }
                .buttonStyle(.plain).opacity(isEnabled ? 1 : 0.45)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .help(help ?? title).accessibilityLabel(title)
    }
}

private struct BarSliderWidth: ViewModifier {
    let listed: CGFloat
    @Environment(\.isInOptionsList) private var isListed
    func body(content: Content) -> some View {
        content.frame(minWidth: isListed ? listed : 56, idealWidth: isListed ? listed : 100, maxWidth: isListed ? listed : 100)
    }
}

extension View {
    /// A slider in the bar: it gives up some of its travel before an option goes behind "…", where it is `listed` long.
    func barSlider(listed: CGFloat = 130) -> some View { modifier(BarSliderWidth(listed: listed)) }
}

// MARK: The row

/// A row of views that are there whole or not at all: where there's no room for all of them the ones that matter least are
/// put out of sight. Decided while the row is laid out, from what each takes, so nothing is drawn twice and nothing
/// can go back and forth.
struct FittingRow: Layout {
    /// Whether the last one is at the right end of the room there is, and not where the others end.
    var endsWithLast = false

    static let always = Int.max, never = Int.min
    /// Those ranked under it are only there while the others have half of what they'd like over the least: a slider long
    /// enough to be set with care, a number with its decimals.
    static let extra = 60
    /// Where the ones left out are: far under the row, past the edge of what it's in.
    private static let away: CGFloat = 20_000
    static let space = NamedCoordinateSpace.named("fittingRow")

    static func isAway(_ proxy: GeometryProxy) -> Bool { proxy.frame(in: space).minY > away / 2 }

    struct Item: Equatable {
        /// The least it can do with, and what it would have.
        var least: CGFloat, ideal: CGFloat
        var rank = 0
        /// Between it and the one before it.
        var gap: CGFloat = 16
        /// Whether "…" has it when it's left out.
        var isListed = true
    }

    /// Which items are in a row `room` wide and how wide each is; `more` is what the button for the others takes, its gap
    /// counted, and is only there while one of those is left out. The highest rank is given its room first, and none comes
    /// after one there's no room for: a wider row has all that a narrower one has.
    static func fit(_ items: [Item], more: CGFloat = 0, in room: CGFloat) -> (shown: [Bool], widths: [CGFloat], showsMore: Bool) {
        var shown: [Bool] = []
        func taken(_ width: (Item) -> CGFloat) -> CGFloat {
            var sum: CGFloat = 0, first = true
            for index in items.indices where shown[index] {
                sum += width(items[index]) + (first ? 0 : items[index].gap)
                first = false
            }
            return sum
        }
        func choose(in room: CGFloat) {
            shown = items.map { $0.rank == always }
            for index in items.indices.sorted(by: { (items[$1].rank, $0) < (items[$0].rank, $1) }) where items[index].rank != always && items[index].rank != never {
                shown[index] = true
                let isExtra = items[index].rank < extra
                // Half a point more or less is the rounding to pixels of what the row is in.
                if taken({ isExtra && $0.rank >= extra ? ($0.least + $0.ideal) / 2 : $0.least }) > room + 0.5 {
                    shown[index] = false
                    break
                }
            }
        }
        choose(in: room)
        let showsMore = more > 0 && items.indices.contains { !shown[$0] && items[$0].isListed }
        if showsMore { choose(in: room - more) }
        // What is over goes to those that can use it, each as far on its way from the least to all it would have.
        let least = taken(\.least), wish = taken(\.ideal) - least, over = room - (showsMore ? more : 0) - least
        let share = wish > 0 ? min(1, max(0, over / wish)) : 0
        // With room for all it would have, all of it: rounded down, a word a third of a point short ends in "…".
        var widths = items.map { share >= 1 ? max($0.least, $0.ideal) : max($0.least, ($0.least + ($0.ideal - $0.least) * share).rounded(.down)) }
        // Nothing left to leave out: the longest that stays is cut short. Not for the rounding let through above.
        if over < -0.5, let long = items.indices.filter({ shown[$0] }).max(by: { widths[$0] < widths[$1] }) { widths[long] = max(0, widths[long] + over) }
        return (shown, widths, showsMore)
    }

    struct Cache { var items: [Item] = [], sizes: [CGSize] = [], more: Int? }

    func makeCache(subviews: Subviews) -> Cache {
        var cache = Cache()
        cache.more = subviews.firstIndex { $0[IsMore.self] }
        for index in subviews.indices {
            let view = subviews[index], ideal = view.sizeThatFits(.unspecified)
            cache.sizes.append(ideal)
            if index != cache.more {
                cache.items.append(Item(least: view[IsWhole.self] ? ideal.width : view.sizeThatFits(.zero).width, ideal: ideal.width, rank: view[Rank.self], gap: view[Gap.self], isListed: view[IsListed.self]))
            }
        }
        return cache
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let height = proposal.height ?? cache.sizes.map(\.height).max() ?? 0
        // What has something at its right end takes all the room there is.
        if let room = proposal.width, endsWithLast || cache.more != nil { return CGSize(width: room, height: height) }
        let fit = Self.fit(cache.items, in: proposal.width ?? .infinity)
        var width: CGFloat = 0
        for index in cache.items.indices where fit.shown[index] { width += fit.widths[index] + (width > 0 ? cache.items[index].gap : 0) }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let more = cache.more.map { cache.sizes[$0].width + StudioOption.closeGap } ?? 0
        let fit = Self.fit(cache.items, more: more, in: bounds.width)
        func y(_ height: CGFloat) -> CGFloat { bounds.minY + ((bounds.height - height) / 2).rounded(.down) }
        let out = CGPoint(x: bounds.minX, y: bounds.minY + Self.away)
        let views = subviews.indices.filter { $0 != cache.more }
        var x = bounds.minX, first = true
        for (position, index) in views.enumerated() {
            guard fit.shown[position] else { subviews[index].place(at: out, proposal: .unspecified); continue }
            if !first { x += cache.items[position].gap }
            first = false
            let width = fit.widths[position], room = ProposedViewSize(width: width, height: bounds.height)
            let size = subviews[index].sizeThatFits(room)
            if endsWithLast, position == views.count - 1 { x = max(x, bounds.maxX - size.width) }
            subviews[index].place(at: CGPoint(x: x, y: y(size.height)), proposal: room)
            x += width
        }
        if let index = cache.more {
            subviews[index].place(at: fit.showsMore ? CGPoint(x: bounds.maxX - cache.sizes[index].width, y: y(cache.sizes[index].height)) : out, proposal: .unspecified)
        }
    }

    fileprivate struct Rank: LayoutValueKey { static let defaultValue = 0 }
    fileprivate struct Gap: LayoutValueKey { static let defaultValue: CGFloat = 16 }
    fileprivate struct IsListed: LayoutValueKey { static let defaultValue = true }
    fileprivate struct IsWhole: LayoutValueKey { static let defaultValue = false }
    fileprivate struct IsMore: LayoutValueKey { static let defaultValue = false }
}

extension View {
    /// How a view is in a `FittingRow`: the lowest rank is left out first. `isWhole`, it's only cut short once there's
    /// nothing else to leave out.
    func fitting(rank: Int, gap: CGFloat = 16, isListed: Bool = false, isWhole: Bool = false) -> some View {
        layoutValue(key: FittingRow.Rank.self, value: rank).layoutValue(key: FittingRow.Gap.self, value: gap)
            .layoutValue(key: FittingRow.IsListed.self, value: isListed).layoutValue(key: FittingRow.IsWhole.self, value: isWhole)
    }
    fileprivate func fittingMore() -> some View { layoutValue(key: FittingRow.IsMore.self, value: true) }
}
