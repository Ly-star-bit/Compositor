import SwiftUI

/// Filter › Remove Stray Hairs's panel.
struct StrayHairsSheet: View {
    let session: EditorSession
    @Bindable var edit: StrayHairsEdit

    var body: some View {
        PanelRows {
            Group {
                PanelSlider(title: "Amount", value: value(\.amount), range: StrayHairsSettings.percent, unit: "%")
                    .help("From only the plainest single strands to nearly all, and closer to the hair")
                PanelSlider(title: "Strand Thickness", value: value(\.thickness), range: StrayHairsSettings.thicknessRange, unit: "px", decimals: 1)
                    .help("The widest strand taken out; wider locks stay")
                PanelSlider(title: "Distance", value: value(\.distance), range: StrayHairsSettings.percent, unit: "%")
                    .help("How far from the hair to look; 100 is about a head’s width")
            }
            .disabled(!edit.isReady)
            if let text = edit.problem ?? edit.note {
                Text(text).font(PanelText.note).foregroundStyle(edit.problem == nil ? AnyShapeStyle(CompositorAppearance.secondaryText) : AnyShapeStyle(CompositorAppearance.warning)).fixedSize(horizontal: false, vertical: true)
            }
            PanelFooter {
                Toggle("Preview", isOn: Binding(get: { edit.showsPreview }, set: { edit.showsPreview = $0; session.showStrayHairs() }))
                StudioInfo("Takes flyaway strands out of the background, onto a new layer. The photo stays as it is.")
            } buttons: {
                if edit.isWorking || edit.isApplying {
                    ProgressView().controlSize(.small)
                    Text(edit.isReady ? "Working…" : "Finding the hair…").font(PanelText.note).foregroundStyle(CompositorAppearance.secondaryText)
                        .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(-1).help(edit.isReady ? "Working…" : "Finding the hair…")
                }
                Button { session.cancelRemoveStrayHairs() } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button { Task { await session.commitRemoveStrayHairs() } } label: { Text("OK").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.studioPrimary).disabled(!edit.canFinish)
            }
            .rowGap()
        }
        .panelFrame(width: 380).fixedSize(horizontal: false, vertical: true)
    }

    private func value(_ key: WritableKeyPath<StrayHairsSettings, Double>) -> Binding<Double> {
        Binding(get: { edit.settings[keyPath: key] }, set: { value in
            guard edit.settings[keyPath: key] != value, !edit.isApplying else { return }
            edit.settings[keyPath: key] = value
            session.updateStrayHairs()
        })
    }
}
