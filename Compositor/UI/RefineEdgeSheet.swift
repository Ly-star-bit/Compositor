import SwiftUI

/// Select › Select and Mask's panel: what the result shows over, how far to look for hair, and the edge's own sliders.
struct RefineEdgeSheet: View {
    let session: EditorSession
    @Bindable var edit: RefineEdgeEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("View Mode").rowLabel(.body).frame(minWidth: 60, alignment: .leading)
                Picker("View Mode", selection: Binding(get: { edit.view }, set: { edit.view = $0; session.updateRefineEdge() })) {
                    ForEach(RefineEdgeView.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                .help("What the result shows over: the layers as they are, or the layer alone with red over what is hidden, or on black, white or nothing")
                Spacer()
            }
            PanelSliders {
                Text("Edge Detection").groupTitle(PanelText.heading)
                PanelSlider(title: "Radius", value: value(\.radius), range: RefineEdgeSettings.radiusRange, unit: "px")
                    .help("How far from the edge to look for hair and fur, by the colors on either side; 0 leaves the edge as it is")
                Text("Global Refinements").groupTitle(PanelText.heading)
                PanelSlider(title: "Smooth", value: value(\.smooth), range: RefineEdgeSettings.percent)
                    .help("Even out a jagged outline; fine strands go first")
                PanelSlider(title: "Feather", value: value(\.feather), range: RefineEdgeSettings.featherRange, unit: "px", decimals: 1)
                    .help("Soften the edge, inside and out")
                PanelSlider(title: "Contrast", value: value(\.contrast), range: RefineEdgeSettings.percent, unit: "%")
                    .help("Make a soft edge crisper, and clear faint haze")
                PanelSlider(title: "Shift Edge", value: value(\.shiftEdge), range: RefineEdgeSettings.shiftRange, unit: "%")
                    .help("Draw the edge in, to drop a rim of the old background, or let it out")
                Text("Output").groupTitle(PanelText.heading)
                Toggle("Decontaminate Colors", isOn: Binding(get: { edit.settings.decontaminates }, set: { edit.settings.decontaminates = $0; session.updateRefineEdge() }))
                    .disabled(!edit.canDecontaminate)
                    .help("Take the old background’s color out of hair and soft edges")
                PanelSlider(title: "Amount", value: value(\.decontaminateAmount), range: RefineEdgeSettings.percent, unit: "%")
                    .disabled(!edit.settings.decontaminates)
            }
            Text(edit.settings.decontaminates ? "OK makes a new layer with a mask and hides this one." : "OK puts the result in the layer’s mask.")
                .noteStyle()
            if let problem = edit.problem {
                Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            PanelFooter {
                Toggle("Preview", isOn: Binding(get: { edit.showsPreview }, set: { edit.showsPreview = $0; session.updateRefineEdge() }))
            } buttons: {
                if edit.isWorking || edit.isApplying {
                    ProgressView().controlSize(.small)
                    Text(edit.isApplying ? "Applying…" : "Working…").font(PanelText.note).foregroundStyle(CompositorAppearance.secondaryText)
                        .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(-1).help(edit.isApplying ? "Applying…" : "Working…")
                }
                Button { session.cancelRefineEdge() } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button { Task { await session.commitRefineEdge() } } label: { Text("OK").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.borderedProminent).disabled(edit.isApplying)
            }
        }
        .padding(24).frame(width: 380).fixedSize()
    }

    private func value(_ key: WritableKeyPath<RefineEdgeSettings, Double>) -> Binding<Double> {
        Binding(get: { edit.settings[keyPath: key] }, set: { value in
            guard edit.settings[keyPath: key] != value, !edit.isApplying else { return }
            edit.settings[keyPath: key] = value
            session.updateRefineEdge()
        })
    }
}
