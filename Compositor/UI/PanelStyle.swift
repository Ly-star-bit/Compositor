import SwiftUI

/// The corners in use: small wells and thumbnails, fields and tiles, cards. Push buttons, menus and segments are capsules.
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
        font(PanelText.row).lineLimit(1).minimumScaleFactor(0.8).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(held ? Color.accentColor.opacity(0.3) : CompositorAppearance.ink.opacity(0.09), in: Capsule())
            .contentShape(Capsule())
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
        VStack(spacing: 14) {
            Divider()
            HStack(spacing: 8) {
                leading
                Spacer(minLength: 12)
                buttons
            }
            .frame(minHeight: 24)
        }
        .padding(.top, 2)
    }
}

extension View {
    /// The name of a button at a `PanelFooter`'s right, so Cancel and OK are as wide as each other.
    func footerTitle() -> some View { frame(minWidth: 42) }
}

extension PanelFooter where Leading == EmptyView {
    init(@ViewBuilder buttons: () -> Buttons) { self.init(leading: { EmptyView() }, buttons: buttons) }
}

/// The retouch panels' building blocks: cards that hold what belongs together under a small heading, rows that switch a
/// part on beside its icon and a line on what it does, and tiles for tools.
struct PanelCard<Content: View, Accessory: View>: View {
    let title: LocalizedStringKey?
    let symbol: String?
    let accessory: Accessory
    let content: Content

    init(_ title: LocalizedStringKey? = nil, symbol: String? = nil, @ViewBuilder accessory: () -> Accessory,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 6) {
                    if let symbol {
                        // As wide for every symbol, so the cards' titles start at the same place.
                        Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).frame(width: 16)
                    }
                    Text(title).font(PanelText.heading).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    accessory
                }
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: PanelCorner.card, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: PanelCorner.card, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

extension PanelCard where Accessory == EmptyView {
    init(_ title: LocalizedStringKey? = nil, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, accessory: { EmptyView() }, content: content)
    }
}

/// A panel's pages in one row, the one shown on a lighter plate, as a segmented control's are: for more pages than one
/// of those has room for.
struct PanelTabs<Page: Hashable>: View {
    @Binding var selection: Page
    let options: [Page]
    let title: (Page) -> String

    var body: some View {
        EvenlyPadded(spacing: 2) {
            ForEach(options, id: \.self) { page in
                let selected = selection == page
                Button { selection = page } label: {
                    Text(title(page)).font(selected ? PanelText.note.weight(.semibold) : PanelText.note).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 24)
                        .background(selected ? CompositorAppearance.ink.opacity(0.14) : .clear, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(CompositorAppearance.ink.opacity(0.06), in: Capsule())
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
        return CGSize(width: widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths(bounds.width, subviews)) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: .init(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

/// An icon on a soft square of its color, marking one part of a panel.
struct PanelIcon: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 26

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
    }
}

/// A part to switch on: its icon, its name and what it does, and a switch; what it takes, under it while it's on.
struct PanelSwitchRow<Detail: View>: View {
    @Binding var isOn: Bool
    let symbol: String
    let tint: Color
    let title: LocalizedStringKey
    let note: LocalizedStringKey
    let detail: Detail

    init(isOn: Binding<Bool>, symbol: String, tint: Color, title: LocalizedStringKey, note: LocalizedStringKey,
         @ViewBuilder detail: () -> Detail) {
        _isOn = isOn
        self.symbol = symbol
        self.tint = tint
        self.title = title
        self.note = note
        self.detail = detail()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                PanelIcon(symbol: symbol, tint: isOn ? tint : .secondary, size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium))
                    Text(note).noteStyle()
                }
                Spacer(minLength: 8)
                Toggle(isOn: $isOn) { Text(title) }
                    .toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
            .contentShape(Rectangle())
            .onTapGesture { isOn.toggle() }
            if isOn { detail.padding(.leading, 34) }
        }
    }
}

extension PanelSwitchRow where Detail == EmptyView {
    init(isOn: Binding<Bool>, symbol: String, tint: Color, title: LocalizedStringKey, note: LocalizedStringKey) {
        self.init(isOn: isOn, symbol: symbol, tint: tint, title: title, note: note) { EmptyView() }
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
                Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                Text(title).font(PanelText.tiny).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
            }
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint ?? title)
        .accessibilityLabel(hint ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
