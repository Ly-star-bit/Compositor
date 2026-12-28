import SwiftUI

/// One effect's controls, bound to the layer that opened the panel. Changes preview on the canvas.
struct EffectsSheet: View {
    @Bindable var session: EditorSession
    let kind: LayerEffectKind

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch kind {
            case .stroke: stroke
            case .shadow: shadow
            case .colorOverlay: colorOverlay
            case .innerShadow: innerShadow
            case .outerGlow: outerGlow
            case .innerGlow: innerGlow
            case .fill: fill
            }
            PanelFooter {
                Button { session.finishEffectsEditing(commit: false) } label: { Text("Cancel").footerTitle() }
                    .configuredNativeShortcut(.escape)
                Button { session.finishEffectsEditing(commit: true) } label: { Text("OK").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.borderedProminent)
            }
        }
        .padding(24).frame(width: 380).fixedSize()
        // The picker previews its working color on the layer while it is open.
        .onChange(of: session.colorPicker?.color) { _, _ in session.previewEffectColor() }
    }

    @ViewBuilder private var stroke: some View {
        if let effect = session.editingEffects.stroke {
            colorRow(.stroke)
            slider("Size", value: Binding(get: { effect.size }, set: { size in
                session.changeEffects { $0.stroke?.size = size }
            }), range: 0...20, inputRange: 0...StrokeEffect.maxSize, unit: "px")
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.stroke?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
            HStack(spacing: 10) {
                Text("Position").rowLabel(.body).frame(width: 60, alignment: .leading)
                CompositorSegmentedPicker("Position", selection: Binding(get: { effect.inside }, set: { inside in
                    session.changeEffects { $0.stroke?.inside = inside }
                }),
                                         options: [false, true]) {
                    $0 ? Text("Inside") : Text("Outside")
                }.fixedSize()
                Spacer()
            }
        }
    }

    @ViewBuilder private var shadow: some View {
        if let effect = session.editingEffects.shadow {
            colorRow(.shadow)
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.shadow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
            slider("Angle", value: Binding(get: { effect.angle }, set: { angle in
                session.changeEffects { $0.shadow?.angle = angle }
            }), range: -180...180, unit: "°")
            slider("Distance", value: Binding(get: { effect.distance }, set: { distance in
                session.changeEffects { $0.shadow?.distance = distance }
            }), range: 0...100, inputRange: 0...5000, unit: "px")
            slider("Blur", value: Binding(get: { effect.blur }, set: { blur in
                session.changeEffects { $0.shadow?.blur = blur }
            }), range: 0...100, inputRange: 0...500, unit: "px")
        }
    }

    @ViewBuilder private var colorOverlay: some View {
        if let effect = session.editingEffects.colorOverlay {
            colorRow(.colorOverlay)
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.colorOverlay?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    @ViewBuilder private var innerShadow: some View {
        if let effect = session.editingEffects.innerShadow {
            colorRow(.innerShadow)
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.innerShadow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
            slider("Angle", value: Binding(get: { effect.angle }, set: { angle in
                session.changeEffects { $0.innerShadow?.angle = angle }
            }), range: -180...180, unit: "°")
            slider("Distance", value: Binding(get: { effect.distance }, set: { distance in
                session.changeEffects { $0.innerShadow?.distance = distance }
            }), range: 0...50, inputRange: 0...5000, unit: "px")
            slider("Blur", value: Binding(get: { effect.blur }, set: { blur in
                session.changeEffects { $0.innerShadow?.blur = blur }
            }), range: 0...100, inputRange: 0...500, unit: "px")
        }
    }

    @ViewBuilder private var outerGlow: some View {
        if let effect = session.editingEffects.outerGlow {
            colorRow(.outerGlow)
            slider("Size", value: Binding(get: { effect.size }, set: { size in
                session.changeEffects { $0.outerGlow?.size = size }
            }), range: 0...100, inputRange: 0...500, unit: "px")
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.outerGlow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    @ViewBuilder private var innerGlow: some View {
        if let effect = session.editingEffects.innerGlow {
            colorRow(.innerGlow)
            slider("Size", value: Binding(get: { effect.size }, set: { size in
                session.changeEffects { $0.innerGlow?.size = size }
            }), range: 0...100, inputRange: 0...500, unit: "px")
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.innerGlow?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    @ViewBuilder private var fill: some View {
        if let effect = session.editingEffects.fill {
            slider("Opacity", value: Binding(get: { CGFloat(effect.opacity * 100) }, set: { value in
                session.changeEffects { $0.fill?.opacity = Double(value) / 100 }
            }), range: 0...100, unit: "%")
        }
    }

    /// The effect's color, its swatch where the sliders start.
    private func colorRow(_ kind: LayerEffectKind) -> some View {
        HStack(spacing: 10) {
            Text("Color").rowLabel(.body).frame(width: 60, alignment: .leading)
            swatch(kind)
            Spacer()
        }
    }

    /// The effect's color, opened in the app's own picker.
    private func swatch(_ kind: LayerEffectKind) -> some View {
        let color = session.editingEffects.color(kind)
        return Button { session.openEffectColorPicker(kind) } label: {
            ColorSwatch(color: Color(red: Double(color?.red ?? 0), green: Double(color?.green ?? 0), blue: Double(color?.blue ?? 0)))
        }
        .buttonStyle(.plain)
        .help(String(localized: "\(kind.title) color"))
        .accessibilityLabel(String(localized: "\(kind.title) color"))
    }

    private func slider(_ title: LocalizedStringResource, value: Binding<CGFloat>, range: ClosedRange<CGFloat>,
                        inputRange: ClosedRange<CGFloat>? = nil, unit: String) -> some View {
        let limits = inputRange ?? range
        let setAmount: (Double) -> Void = { amount in
            guard amount.isFinite else { return }
            value.wrappedValue = min(limits.upperBound, max(limits.lowerBound, CGFloat(amount)))
        }
        return HStack(spacing: 10) {
            Text(title).rowLabel(.body).frame(width: 60, alignment: .leading)
                .scrubbable(sensitivity: 1, value: value, range: limits)
            // A manually entered larger value stays intact; only the thumb is pinned
            // to the end of the slider until the user drags it again.
            AppSlider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, value.wrappedValue)) },
                                  set: { value.wrappedValue = $0 }), in: range)
            TextField(String(localized: title), value: Binding(get: { Double(value.wrappedValue) },
                                            set: setAmount),
                      format: .number.precision(.fractionLength(0)))
                .frame(width: CompositorFieldStyle.sliderWidth).textFieldStyle(.compositor).multilineTextAlignment(.trailing)
                .arrowSteps(value: { Double(value.wrappedValue) },
                            change: setAmount)
                .unitSuffix(unit)
        }
    }
}
