import SwiftUI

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
                        Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    accessory
                }
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    }
}

extension PanelCard where Accessory == EmptyView {
    init(_ title: LocalizedStringKey? = nil, symbol: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, symbol: symbol, accessory: { EmptyView() }, content: content)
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
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                Text(title).font(.caption2).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.85)
            }
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
