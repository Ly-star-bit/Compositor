import SwiftUI

struct GradientControls: View {
    @Bindable var session: EditorSession

    var body: some View {
        StudioOptionsBar("Gradient", session: session) { options } buttons: {
            if session.gradientEdit != nil {
                HStack(spacing: 8) {
                    Button("Cancel") { session.cancelGradient() }
                    Button("Apply") { Task { await session.commitGradient() } }.buttonStyle(.studioPrimary)
                }
                .padding(.leading, StudioOption.gap)
            }
        }
        .toolHeaderBar().releasesFocusOnCommit(session)
        .disabled(session.showsBusy || !session.hasDocument)
    }

    @StudioOptions var options: [StudioOption] {
        StudioOption("shape", "Shape", rank: 80) {
            CompositorSegmentedPicker("Shape", selection: $session.gradientSettings.shape,
                                     options: GradientShape.allCases) {
                Text($0.rawValue.localized)
            }.fixedSize()
            .help("Linear runs along the line; Radial spreads out from the start point")
        }
        StudioOption("colors", "Colors", rank: 100, flexes: true) {
            HStack(spacing: 8) {
                swatch
                StudioBarMenu(title: "Colors", shows: session.gradientSettings.style.rawValue.localized, least: 90, selection: $session.gradientSettings.style) {
                    ForEach(GradientStyle.allCases, id: \.self) { Text($0.rawValue.localized).tag($0) }
                }
            }
        }
        StudioOption("reverse", rank: 70) { Toggle("Reverse", isOn: $session.gradientSettings.reversed) }
        StudioOption("opacity", rank: 90, naming: .before) {
            Text("Opacity").scrubbable(sensitivity: 0.01, value: $session.gradientSettings.opacity, range: 0.01...1)
        } content: {
            HStack(spacing: 8) {
                AppSlider(value: $session.gradientSettings.opacity, in: 0.01...1).barSlider().accessibilityLabel("Opacity")
                StudioBarField(36, unit: "%") {
                    TextField("Opacity", value: Binding<Double>(get: { Double(session.gradientSettings.opacity * 100) },
                                                                set: { session.gradientSettings.opacity = $0.isFinite ? CGFloat(min(100, max(1, $0)) / 100) : 1 }),
                              format: .number.precision(.fractionLength(0)))
                    .arrowSteps(value: { Double(session.gradientSettings.opacity * 100) },
                                change: { session.gradientSettings.opacity = CGFloat(min(100, max(1, $0)) / 100) })
                    .help("Press 1–9 for 10–90%, 0 for 100%")
                }
            }
        }
        if session.isMaskSelected { .remark("mask", rank: 95, "Mask") }
    }

    /// Current colors, over a checkerboard so transparency reads as transparency.
    private var swatch: some View {
        let colors = session.gradientColors(mask: false).map { Color(cgColor: $0) }
        let shape = RoundedRectangle(cornerRadius: PanelCorner.small, style: .continuous)
        return Canvas { context, size in
            let tile: CGFloat = 4
            for row in 0..<Int(ceil(size.height / tile)) {
                for column in 0..<Int(ceil(size.width / tile)) where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)),
                                 with: .color(.gray.opacity(0.45)))
                }
            }
        }
        .background(.white)
        .overlay { LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing) }
        .clipShape(shape)
        .overlay { shape.strokeBorder(CompositorAppearance.swatchEdge, lineWidth: 1) }
        .frame(width: 48, height: 18)
        .accessibilityHidden(true)
    }
}

/// One-color tool-rail icon: a fade in an outlined square, in the same monochrome style and weight as the SF Symbols beside it.
struct GradientToolIcon: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.foreground)
                .mask { LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing) }
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous)).padding(3)
            RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.foreground, lineWidth: 1.35).padding(1)
        }
        .accessibilityHidden(true)
    }
}
