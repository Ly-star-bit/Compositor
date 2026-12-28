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
            case .matchColor(let edit): panel.show(title: String(localized: "Match Color"), content: MatchColorSheet(session: session, edit: edit), column: .contents)
            case .refineEdge(let edit): panel.show(title: String(localized: "Select and Mask"), content: RefineEdgeSheet(session: session, edit: edit), column: .contents)
            case .strayHairs(let edit): panel.show(title: String(localized: "Remove Stray Hairs"), content: StrayHairsSheet(session: session, edit: edit), column: .contents)
            case .frequency(let model): panel.show(title: String(localized: "Frequency Separation"), content: FrequencyPreviewSheet(session: session, model: model), column: .contents)
            }
        }
    }
}

/// A slider plus an exact field, in a `PanelRows`.
struct PanelSlider: View {
    let title: LocalizedStringResource
    @Binding var value: Double
    let range: ClosedRange<Double>
    var unit = ""
    var decimals = 0

    var body: some View {
        let step = pow(10, Double(decimals))
        let rounded = Binding(get: { value }, set: { value = min(range.upperBound, max(range.lowerBound, ($0 * step).rounded() / step)) })
        let quiet = value == 0
        HStack(spacing: 10) {
            Text(title).panelRowName(quiet: quiet)
                .scrubbable(sensitivity: 1 / step, value: rounded, range: range)
            AppSlider(value: rounded, in: range, origin: range.contains(0) ? 0 : nil)
                .accessibilityLabel(title)
            TextField(title, value: rounded, format: .number.precision(.fractionLength(0...decimals)))
                .sliderField(unit, quiet: quiet)
                .arrowSteps(ArrowStep.step(in: range), value: { value }, change: { rounded.wrappedValue = $0 })
        }
    }
}
