import SwiftUI

/// Shows the panel of the `PanelEdit` that is open, where the other edit dialogs go. Apart from `ContentView`'s own, whose
/// body is as long as the type checker takes.
struct PanelEditPanels: ViewModifier {
    let session: EditorSession
    @State private var panel = FloatingPanelController(name: "panelEdit", sharing: "editPanel")

    func body(content: Content) -> some View {
        content.onChange(of: session.panelEdit == nil) { _, closed in
            guard !closed, let edit = session.panelEdit else { panel.close(); return }
            panel.onClose = { session.cancelPanelEdit() }
            switch edit {
            case .matchColor(let edit): panel.show(title: String(localized: "Match Color"), content: MatchColorSheet(session: session, edit: edit))
            case .refineEdge(let edit): panel.show(title: String(localized: "Select and Mask"), content: RefineEdgeSheet(session: session, edit: edit))
            case .strayHairs(let edit): panel.show(title: String(localized: "Remove Stray Hairs"), content: StrayHairsSheet(session: session, edit: edit))
            }
        }
    }
}

/// Lines up the names of the `PanelSlider`s in it.
struct PanelSliders<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var labelWidth: CGFloat = 60

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .environment(\.panelLabelWidth, labelWidth)
            .onPreferenceChange(PanelLabelWidthKey.self) { labelWidth = max(60, $0) }
    }
}

/// A slider plus an exact field, as the filters' panels have them.
struct PanelSlider: View {
    let title: LocalizedStringResource
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = ""
    var decimals = 0
    @Environment(\.panelLabelWidth) private var labelWidth

    var body: some View {
        let step = pow(10, Double(decimals))
        let rounded = Binding(get: { value }, set: { value = min(range.upperBound, max(range.lowerBound, ($0 * step).rounded() / step)) })
        HStack(spacing: 10) {
            Text(title).rowLabel(.body).fixedSize()
                .background(GeometryReader { Color.clear.preference(key: PanelLabelWidthKey.self, value: $0.size.width) })
                .frame(width: labelWidth, alignment: .leading)
                .scrubbable(sensitivity: 1 / step, value: rounded, range: range)
            AppSlider(value: rounded, in: range)
            TextField(title, value: rounded, format: .number.precision(.fractionLength(0...decimals)))
                .frame(width: CompositorFieldStyle.sliderWidth).textFieldStyle(.compositor).multilineTextAlignment(.trailing)
                .arrowSteps(ArrowStep.step(in: range), value: { value }, change: { rounded.wrappedValue = $0 })
                .unitSuffix(unit)
        }
    }
}

private struct PanelLabelWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct PanelLabelWidth: EnvironmentKey {
    static let defaultValue: CGFloat = 60
}

private extension EnvironmentValues {
    var panelLabelWidth: CGFloat {
        get { self[PanelLabelWidth.self] }
        set { self[PanelLabelWidth.self] = newValue }
    }
}
