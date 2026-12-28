import SwiftUI

/// The head of one of Camera Raw's sections: its name after the chevron that opens it, a dot while something in it is
/// changed, and at the right what goes for the whole section, as its eye and its reset.
struct RawSectionHead<Accessory: View>: View {
    let title: String
    let isOpen: Bool
    var isChanged = false
    let toggle: () -> Void
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 0) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .foregroundStyle(CompositorAppearance.secondaryText)
                        .frame(width: 10).padding(.trailing, 8)
                    Text(title).font(PanelText.heading).foregroundStyle(CompositorAppearance.ink.opacity(isOpen ? 0.92 : 0.78))
                    if isChanged { Circle().fill(Studio.mark).frame(width: 5, height: 5).padding(.leading, 7) }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            accessory
        }
        .frame(height: isOpen ? 29 : 24.5)
    }
}

/// An eyedropper among Camera Raw's rows: a plain sign, and a lit button with a line round it while it waits for its click.
struct RawEyedropper: View {
    let isArmed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "eyedropper").font(.system(size: 13)).foregroundStyle(CompositorAppearance.ink.opacity(isArmed ? 0.92 : 0.72))
                .frame(width: 28, height: 22)
                .background {
                    if isArmed {
                        let shape = RoundedRectangle(cornerRadius: PanelCorner.control, style: .continuous)
                        shape.fill(Studio.chosen).strokeBorder(Studio.mark, lineWidth: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(RawEyedropperStyle())
    }
}

private struct RawEyedropperStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1) }
}
