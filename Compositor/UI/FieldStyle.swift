import SwiftUI

/// The one look of a box to type into: a well in the plate it lies on, and a light line round it while it has the
/// keyboard. Its unit, given with `unitSuffix`, is inside the box after the number, so boxes with different units, or
/// none, are as wide and the sliders beside them end at the same place.
struct CompositorFieldStyle: TextFieldStyle {
    /// Beside a slider in a panel: five characters and a unit.
    static let sliderWidth: CGFloat = 64

    func _body(configuration: TextField<Self._Label>) -> some View { FieldBody(field: configuration) }

    private struct FieldBody<Field: View>: View {
        let field: Field
        @Environment(\.fieldUnit) private var unit
        @Environment(\.isFieldQuiet) private var quiet
        @Environment(\.font) private var font
        @Environment(\.controlSize) private var controlSize
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.multilineTextAlignment) private var alignment
        @Environment(\.colorScheme) private var colorScheme
        @FocusState private var focused: Bool

        var body: some View {
            HStack(spacing: 2) {
                field.textFieldStyle(.plain).focused($focused)
                    .multilineTextAlignment(unit == nil ? alignment : .trailing)
                    // The digits themselves: a text field keeps its own color, whatever style it's given.
                    .opacity(!quiet || focused ? 1 : colorScheme == .light ? 0.75 : 0.65)
                // Not read out by itself, under the field's own name.
                if let unit { unit.view.foregroundStyle(CompositorAppearance.secondaryText).opacity(isEnabled ? 1 : 0.45).fixedSize().accessibilityHidden(true) }
            }
            .font((font ?? PanelText.row).monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 2)
            // As high as a button of the same size.
            .frame(minHeight: controlSize == .small || controlSize == .mini ? 21 : 25)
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

/// Whether a field's number is one that changes nothing, and so fainter.
private struct IsFieldQuiet: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var isFieldQuiet: Bool {
        get { self[IsFieldQuiet.self] }
        set { self[IsFieldQuiet.self] = newValue }
    }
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
    @Environment(\.isOnFrame) private var isOnFrame

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background((isOnFrame ? CompositorAppearance.frameFieldFill : CompositorAppearance.fieldFill).opacity(isEnabled ? 1 : 0.5), in: shape)
            .overlay {
                shape.strokeBorder(focused ? CompositorAppearance.ink.opacity(0.6) : CompositorAppearance.fieldEdge.opacity(isEnabled ? 1 : 0.5),
                                   lineWidth: focused ? 1 : 0.5)
                    .allowsHitTesting(false)
            }
    }
}
