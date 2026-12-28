import SwiftUI

/// Select > Color Range's panel: the eyedroppers, Fuzziness and Invert, with the selection updating on the canvas.
struct ColorRangeSheet: View {
    @Bindable var session: EditorSession
    private var edit: ColorRangeEdit? { session.colorRange }

    var body: some View {
        PanelRows {
            PanelRow("Sample") {
                ForEach(HueSampleMode.allCases, id: \.self) { mode in
                    // Holding Shift or Option lights up the eyedropper a click will use.
                    StudioToolButton(symbol: mode.symbol, badge: mode.badge, isOn: edit?.effectiveMode == mode) { edit?.sampleMode = mode }
                        .help(help(mode))
                        .accessibilityLabel(mode.label)
                }
            }
            preview.rowGap(4)
            Text(edit?.hasColors == true ? "Shift-click adds a color, Option-click takes one away."
                                         : "Click the image to pick the color to select.")
                .noteStyle()
            HStack(spacing: 10) {
                Text("Fuzziness").panelRowName(quiet: fuzziness.wrappedValue == 0)
                    .scrubbable(sensitivity: 1, value: fuzziness, range: ColorRangeEdit.fuzzinessRange)
                AppSlider(value: fuzziness, in: ColorRangeEdit.fuzzinessRange, origin: 0)
                    .accessibilityLabel("Fuzziness")
                TextField("Fuzziness", value: fuzziness, format: .number.precision(.fractionLength(0)))
                    .sliderField(quiet: fuzziness.wrappedValue == 0)
                    .arrowSteps(value: { fuzziness.wrappedValue }, change: {
                        fuzziness.wrappedValue = min(ColorRangeEdit.fuzzinessRange.upperBound,
                                                     max(ColorRangeEdit.fuzzinessRange.lowerBound, $0.rounded()))
                    })
            }
            .help("How far a color may be from the picked ones and still be selected")
            Toggle("Invert", isOn: Binding(get: { edit?.invert ?? false }, set: { edit?.invert = $0; session.updateColorRange() }))
                .help("Select everything except those colors, such as all but a green screen")
            if let error = edit?.error {
                Text(error).font(PanelText.note).foregroundStyle(CompositorAppearance.warning).fixedSize(horizontal: false, vertical: true)
            }
            PanelFooter {
                Button { session.cancelColorRange() } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button { session.commitColorRange() } label: { Text("OK").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.studioPrimary)
            }
            .rowGap()
        }
        .panelFrame(width: 340).fixedSize(horizontal: false, vertical: true)
    }

    /// The selection in black and white, white where selected, shaped like the canvas: black until a color is picked.
    private var preview: some View {
        let image = edit?.image
        let size = image.map { CGSize(width: $0.width, height: $0.height) } ?? ColorRangeEdit.previewSize
        return ZStack {
            Color.black
            if let picture = edit?.preview { Image(decorative: picture, scale: 2).resizable() }
        }
        .aspectRatio(size.width / size.height, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: PanelCorner.small, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: PanelCorner.small, style: .continuous).strokeBorder(CompositorAppearance.swatchEdge, lineWidth: 0.5) }
        .frame(maxWidth: .infinity, maxHeight: 214)
    }

    private var fuzziness: Binding<Double> {
        Binding(get: { edit?.fuzziness ?? 40 }, set: { value in
            let clamped = min(ColorRangeEdit.fuzzinessRange.upperBound, max(ColorRangeEdit.fuzzinessRange.lowerBound, value.rounded()))
            guard let edit, edit.fuzziness != clamped else { return }
            edit.fuzziness = clamped
            session.updateColorRange()
        })
    }

    private func help(_ mode: HueSampleMode) -> LocalizedStringResource {
        switch mode {
        case .replace: "Click the image to select that color"
        case .add: "Click the image to add that color to the selection"
        case .remove: "Click the image to take that color out of the selection"
        }
    }
}
