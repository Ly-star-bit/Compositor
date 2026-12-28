import SwiftUI

/// The corners in use: small wells and thumbnails; buttons, fields, segments and tiles; cards.
enum PanelCorner {
    static let small: CGFloat = 4, control: CGFloat = 6, card: CGFloat = 10
}

/// The few text sizes panels, sheets and the tool bars are set in.
enum PanelText {
    /// A tool, a panel's section or a card.
    static let heading = Font.system(size: 13, weight: .semibold)
    /// A group of rows inside a section or a card.
    static let group = Font.system(size: 12, weight: .semibold)
    /// The rows of the Camera Raw, Portrait Retouch and Layers panels.
    static let row = Font.system(size: 12)
    /// Explanations and second lines.
    static let note = Font.system(size: 11)
    /// Names under tiles and thumbnails, and nothing else.
    static let tiny = Font.system(size: 10)
}

extension View {
    /// The name in front of a row's slider or field, fainter still while the row is off.
    func rowLabel(_ font: Font = PanelText.row) -> some View { self.font(font).modifier(RowLabel()) }

    /// The name of a group of rows: closer to them than to what is above.
    func groupTitle(_ font: Font = PanelText.group, first: Bool = false) -> some View {
        self.font(font).foregroundStyle(.primary).padding(.top, first ? 0 : 8).accessibilityAddTraits(.isHeader)
    }

    /// A line or two explaining the controls beside it.
    func noteStyle() -> some View {
        font(PanelText.note).foregroundStyle(CompositorAppearance.secondaryText).fixedSize(horizontal: false, vertical: true)
    }

    /// A button that acts for as long as it's held, as Hold to Compare: the system's bordered gray, lit while down.
    func holdButton(held: Bool, height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
        return font(PanelText.row.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 10)
            .foregroundStyle(CompositorAppearance.ink.opacity(0.92))
            .frame(maxWidth: .infinity, minHeight: height)
            .background(held ? Studio.chosen : Studio.raised, in: shape)
            .overlay { StudioEdge(shape: shape) }
            .contentShape(shape)
    }
}

private struct RowLabel: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content.foregroundStyle(CompositorAppearance.rowText).opacity(isEnabled ? 1 : 0.45)
    }
}

/// The foot of a panel or sheet: Preview or another utility at the left, then what it is busy with, Cancel and OK together
/// at the right, as macOS has them.
struct PanelFooter<Leading: View, Buttons: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 6) {
            leading
            Spacer(minLength: 8)
            buttons
        }
        .frame(minHeight: 28).padding(.top, 4)
    }
}

extension View {
    /// The name of a button at a `PanelFooter`'s right, so Cancel and OK are as wide as each other.
    func footerTitle() -> some View { frame(minWidth: 38) }
}

extension PanelFooter where Leading == EmptyView {
    init(@ViewBuilder buttons: () -> Buttons) { self.init(leading: { EmptyView() }, buttons: buttons) }
}

extension View {
    /// The ground of one thing to choose or switch on among several: raised with a line round it when it is, else only
    /// outlined.
    func studioChoice(_ on: Bool, radius: CGFloat = PanelCorner.control) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(on ? Studio.chosen : .clear, in: shape)
            .overlay { shape.strokeBorder(on ? Studio.choiceEdge : CompositorAppearance.ink.opacity(0.13), lineWidth: 1).allowsHitTesting(false) }
    }

    /// The name of one thing among several as a tile of its own: bright and raised while it's on, dim in an outline while not.
    func studioTile(_ on: Bool) -> some View {
        font(on ? PanelText.row.weight(.semibold) : PanelText.row).lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(on ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.secondaryText)
            .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: 30)
            .background { if on { StudioChosen(radius: PanelCorner.control) } else { Color.clear.studioChoice(false) } }
            .contentShape(RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
    }
}

/// A part switched on and off with a click on its tile, for many short names at once; to the keyboard and VoiceOver a
/// checkbox like any other.
struct StudioTileToggle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: { configuration.label.studioTile(configuration.isOn) }
            .buttonStyle(.plain)
            .opacity(isEnabled ? 1 : 0.45)
            .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.checkbox) }
    }
}

extension ToggleStyle where Self == StudioTileToggle {
    static var studioTile: StudioTileToggle { StudioTileToggle() }
}

/// The retouch panels' building blocks: cards that hold what belongs together under a small heading, rows that switch a
/// part on, and tiles for tools. In the window's right column a card has no ground of its own: its heading and the space
/// round it part it from the others, and what it holds starts at the column's margin.
struct PanelCard<Content: View>: View {
    let title: LocalizedStringKey?
    let symbol: String?
    /// What explains it, behind an info sign at the end of its heading.
    let info: LocalizedStringKey?
    let content: Content
    @Environment(\.isInColumn) private var isInColumn

    init(_ title: LocalizedStringKey? = nil, symbol: String? = nil, info: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.info = info
        self.content = content()
    }

    var body: some View {
        let card = VStack(alignment: .leading, spacing: isInColumn ? 6 : 10) {
            if let title {
                HStack(spacing: 6) {
                    if let symbol, !isInColumn {
                        // As wide for every symbol, so the cards' titles start at the same place.
                        Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 16)
                    }
                    Text(title).font(PanelText.heading).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if let info { StudioInfo(info).flushTrailing() }
                }
                // As tall with an info sign as without.
                .frame(height: 22)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if isInColumn { card } else {
            card.padding(12)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: PanelCorner.card, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: PanelCorner.card, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        }
    }
}

extension StudioInfo {
    /// Its sign, narrower than its click area, on the margin at the right.
    func flushTrailing() -> some View { padding(.trailing, -4) }
}

/// A panel's pages in one row, the one shown on a lighter plate, as a segmented control's are: for more pages than one
/// of those has room for.
struct PanelTabs<Page: Hashable>: View {
    @Binding var selection: Page
    let options: [Page]
    var height: CGFloat = 28
    let title: (Page) -> String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        EvenlyPadded(spacing: 2) {
            ForEach(options, id: \.self) { page in
                let selected = selection == page
                Button { selection = page } label: {
                    Text(title(page)).font(selected ? PanelText.row.weight(.semibold) : PanelText.row).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.rowText)
                        .frame(maxWidth: .infinity, minHeight: height - 4)
                        .background { if selected { StudioChosen(radius: PanelCorner.control - 2) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Studio.well, in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
        .opacity(isEnabled ? 1 : 0.45)
    }
}

/// What is under a panel's tabs: the page on show, and only that one made. All of them there at once, the others out of sight, were
/// made again with every step of a slider. The page just left stays a moment more, disabled, which has a number still being typed
/// on it taken.
struct PanelPages<Page: Hashable, Content: View>: View {
    let page: Page
    @ViewBuilder let content: (Page) -> Content
    @State private var settled: Page

    init(_ page: Page, @ViewBuilder content: @escaping (Page) -> Content) {
        self.page = page
        self.content = content
        _settled = State(initialValue: page)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(settled == page ? [page] : [settled, page], id: \.self) { one in
                content(one).opacity(one == page ? 1 : 0).disabled(one != page).accessibilityHidden(one != page)
            }
        }
        .task(id: page) {
            guard settled != page, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            settled = page
        }
    }
}

/// A row whose parts each take their own width and an equal share of what is left, so a long name has as much room round
/// it as the short ones.
private struct EvenlyPadded: Layout {
    let spacing: CGFloat

    private func widths(_ width: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        let own = subviews.map { $0.sizeThatFits(.unspecified).width }
        guard let width, !own.isEmpty else { return own }
        let room = max(0, width - spacing * CGFloat(own.count - 1)), sum = own.reduce(0, +)
        return sum > room ? own.map { $0 * room / max(1, sum) } : own.map { $0 + (room - sum) / CGFloat(own.count) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(proposal.width, subviews)
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        // The width it was given and not the sum, which rounding can leave a hair wider: that would widen the whole panel.
        return CGSize(width: proposal.width ?? widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(bounds.width, subviews)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

/// A part to switch on: a box to tick, its name, and what it does behind an info sign; what it takes, under its name while
/// it's on.
struct PanelSwitchRow<Detail: View>: View {
    @Binding var isOn: Bool
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let detail: Detail

    init(isOn: Binding<Bool>, title: LocalizedStringKey, note: LocalizedStringKey, @ViewBuilder detail: () -> Detail) {
        _isOn = isOn
        self.title = title
        self.note = note
        self.detail = detail()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle(isOn: $isOn) {
                    Text(title).font(PanelText.row.weight(isOn ? .medium : .regular))
                        .foregroundStyle(isOn ? CompositorAppearance.ink.opacity(0.92) : CompositorAppearance.rowText)
                }
                .toggleStyle(.studio)
                Spacer(minLength: 0)
                StudioInfo(note).flushTrailing()
            }
            if isOn { detail.padding(.leading, 21) }
        }
    }
}

extension PanelSwitchRow where Detail == EmptyView {
    init(isOn: Binding<Bool>, title: LocalizedStringKey, note: LocalizedStringKey) {
        self.init(isOn: isOn, title: title, note: note) { EmptyView() }
    }
}

/// A tool as a tile: its icon over its name, lit while it's the one in use.
struct PanelTile: View {
    let symbol: String
    let title: String
    var selected = false
    var height: CGFloat = 54
    /// The full name, where the tile has a shorter one.
    var hint: String? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                // As tall for every symbol, so the names of a row of tiles stand on one line.
                Image(systemName: symbol).font(.system(size: 15, weight: .medium)).frame(height: 18)
                Text(title).font(PanelText.tiny).lineLimit(1).allowsTightening(true).minimumScaleFactor(0.8).padding(.horizontal, 2)
            }
            .foregroundStyle(CompositorAppearance.ink.opacity(selected ? 0.95 : 0.78))
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .studioChoice(selected)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint ?? title)
        .accessibilityLabel(hint ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
