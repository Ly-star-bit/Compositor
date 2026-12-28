import SwiftUI

/// Shared metrics keep tool switching from changing typography or canvas layout.
enum ToolHeaderStyle {
    static let height: CGFloat = 40
    /// A box or a button in it, and a button with a sign alone.
    static let controlHeight: CGFloat = 25
    /// Every option's, the highest's: all centered in as much, the words in them are on one line.
    static let rowHeight: CGFloat = 26
    static let iconWidth: CGFloat = 28
    static let titleFont = PanelText.heading
    static let controlFont = PanelText.row
    /// A number box sized for three digits and a percent sign, at 7.6 points a digit and a field's 12 points of padding.
    static let percent: CGFloat = 50
}

/// Related icon buttons joined into one plate.
struct ToolHeaderPill<Content: View>: View {
    var segmentWidth = ToolHeaderStyle.iconWidth
    @ViewBuilder let content: Content
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 0) { content }
        .buttonStyle(ToolHeaderPillButtonStyle(width: segmentWidth))
        // Fainter while disabled, as the system's own buttons go, so a dimmed pill doesn't stand out from them.
        .background(Studio.raised.opacity(isEnabled ? 1 : 0.5))
        .clipShape(RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous))
        .overlay { StudioEdge(shape: RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)) }
    }
}

private struct ToolHeaderPillButtonStyle: ButtonStyle {
    let width: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.4)
            .frame(width: width, height: ToolHeaderStyle.controlHeight)
            .contentShape(Rectangle())
            .background(CompositorAppearance.ink.opacity(configuration.isPressed ? 0.14 : 0))
    }
}

extension View {
    /// The tool's name in the middle over the rail, so its options start where the canvas does.
    func toolTitle() -> some View {
        font(ToolHeaderStyle.titleFont).lineLimit(1).minimumScaleFactor(0.75)
            .padding(.horizontal, 7).frame(width: ToolRailLayout.width)
    }

    /// A unit ("%", "px") after the number, inside its field; an empty one leaves the field without.
    func unitSuffix(_ unit: String) -> some View {
        environment(\.fieldUnit, unit.isEmpty ? nil : FieldUnit(view: AnyView(Text(unit))))
    }

    func toolHeaderBar() -> some View {
        font(ToolHeaderStyle.controlFont)
            .toggleStyle(.studio)
            .controlSize(.regular)
            .environment(\.isOnFrame, true)
            .frame(height: ToolHeaderStyle.height)
            .fixedSize(horizontal: false, vertical: true)
    }
}
