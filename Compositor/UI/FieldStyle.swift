import SwiftUI

/// The one look of a box to type into: a soft fill with a hairline round it, and the accent color while it has the
/// keyboard. Its unit, given with `unitSuffix`, is inside the box after the number, so boxes with different units, or
/// none, are as wide and the sliders beside them end at the same place.
struct CompositorFieldStyle: TextFieldStyle {
    /// Beside a slider in a panel: five characters and a unit.
    static let sliderWidth: CGFloat = 64

    func _body(configuration: TextField<Self._Label>) -> some View { FieldBody(field: configuration) }

    private struct FieldBody<Field: View>: View {
        let field: Field
        @Environment(\.fieldUnit) private var unit
        @Environment(\.controlSize) private var controlSize
        @Environment(\.multilineTextAlignment) private var alignment
        @FocusState private var focused: Bool

        var body: some View {
            HStack(spacing: 2) {
                field.textFieldStyle(.plain).focused($focused)
                    .multilineTextAlignment(unit == nil ? alignment : .trailing)
                // Not read out by itself, under the field's own name.
                if let unit { unit.view.foregroundStyle(.secondary).fixedSize().accessibilityHidden(true) }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .frame(minHeight: controlSize == .small || controlSize == .mini ? 20 : 24)
            // The whole box takes the click, its edge and its unit too: never what's behind it.
            .contentShape(Rectangle()).onTapGesture { focused = true }
            .fieldBox(focused: focused)
        }
    }
}

extension TextFieldStyle where Self == CompositorFieldStyle {
    static var compositor: CompositorFieldStyle { CompositorFieldStyle() }
}

/// What stands after the number inside a field.
struct FieldUnit: EnvironmentKey {
    let view: AnyView
    static let defaultValue: FieldUnit? = nil
}

extension EnvironmentValues {
    var fieldUnit: FieldUnit? {
        get { self[FieldUnit.self] }
        set { self[FieldUnit.self] = newValue }
    }
}

extension View {
    /// The box behind a value that takes typing.
    func fieldBox(focused: Bool, radius: CGFloat = PanelCorner.control) -> some View { modifier(FieldBox(focused: focused, radius: radius)) }
}

private struct FieldBox: ViewModifier {
    let focused: Bool
    let radius: CGFloat
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(CompositorAppearance.fieldFill.opacity(isEnabled ? 1 : 0.5), in: shape)
            .overlay {
                shape.strokeBorder(focused ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(CompositorAppearance.fieldEdge.opacity(isEnabled ? 1 : 0.5)),
                                   lineWidth: focused ? 1.5 : 0.5)
                    .allowsHitTesting(false)
            }
    }
}
