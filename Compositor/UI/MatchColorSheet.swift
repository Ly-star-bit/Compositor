import SwiftUI
import UniformTypeIdentifiers

/// Image › Match Color's panel: where the color comes from, a small picture of it, and how much of it is taken.
struct MatchColorSheet: View {
    let session: EditorSession
    @Bindable var edit: MatchColorEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Give this layer the light and color of another picture, as a Color Lookup layer clipped to it.")
                .noteStyle()
            HStack(spacing: 10) {
                Text("Color From").rowLabel(.body).frame(minWidth: 60, alignment: .leading)
                Picker("Color From", selection: reference) {
                    if edit.reference == nil { Text("None").tag(MatchColorEdit.Reference?.none) }
                    if edit.hasBeneath { Text("Layers Beneath").tag(MatchColorEdit.Reference?.some(.beneath)) }
                    if !edit.layers.isEmpty {
                        Section("Layers") {
                            ForEach(edit.layers, id: \.id) { Text($0.name).tag(MatchColorEdit.Reference?.some(.layer($0.id))) }
                        }
                    }
                    if !edit.projects.isEmpty {
                        Section("Open Projects") {
                            ForEach(edit.projects) { Text($0.title).tag(MatchColorEdit.Reference?.some(.project($0.id))) }
                        }
                    }
                    if let file = edit.file {
                        Section("Image File") { Text(file.lastPathComponent).tag(MatchColorEdit.Reference?.some(.file(file))) }
                    }
                }
                .labelsHidden()
                Button("Image File…") { chooseFile() }.fixedSize()
            }
            .help("Everything beneath the layer suits a person cut out onto a new background; another picture, a set of photos")
            picture
            PanelSliders {
                PanelSlider(title: "Amount", value: amount, range: ColorLookSettings.range, unit: "%")
                    .help("How far toward the other picture’s light and color")
                PanelSlider(title: "Brightness", value: tuning(\.brightness), range: MatchColor.Tuning.brightnessRange)
                    .help("Lighter or darker than the match makes it")
                PanelSlider(title: "Color Strength", value: tuning(\.strength), range: MatchColor.Tuning.strengthRange, unit: "%")
                    .help("How colorful the result is: 0 is black and white, 100 as matched")
                PanelSlider(title: "Skin Protection", value: tuning(\.skinProtection), range: ColorLookSettings.range, unit: "%")
                    .help("Keep skin its own color: it still takes the light, but less of the cast")
            }
            PanelFooter {
                Toggle("Preview", isOn: Binding(get: { edit.showsPreview }, set: { edit.showsPreview = $0; session.updateMatchColor() }))
            } buttons: {
                Button { session.cancelMatchColor() } label: { Text("Cancel").footerTitle() }.configuredNativeShortcut(.escape)
                Button { session.commitMatchColor() } label: { Text("OK").footerTitle() }
                    .configuredNativeShortcut(.return).buttonStyle(.borderedProminent).disabled(!edit.canFinish)
            }
        }
        .padding(24).frame(width: 380).fixedSize()
    }

    /// The reference, or in its place why there is nothing to show; always as tall, so the panel keeps its size.
    private var picture: some View {
        ZStack {
            Color.primary.opacity(0.06)
            if let problem = edit.problem {
                Text(problem).noteStyle().multilineTextAlignment(.center).padding(12)
            } else if let picture = edit.picture {
                Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fit).padding(4)
                    .opacity(edit.isMeasuring ? 0.4 : 1)
            }
            if edit.isMeasuring { ProgressView().controlSize(.small) }
        }
        .frame(height: MatchColorEdit.previewSize.height).frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var reference: Binding<MatchColorEdit.Reference?> {
        Binding(get: { edit.reference }, set: { if let new = $0, new != edit.reference { session.chooseMatchColorReference(new) } })
    }

    private var amount: Binding<Double> {
        Binding(get: { edit.amount }, set: { guard edit.amount != $0 else { return }; edit.amount = $0; session.updateMatchColor() })
    }

    private func tuning(_ key: WritableKeyPath<MatchColor.Tuning, Double>) -> Binding<Double> {
        Binding(get: { edit.tuning[keyPath: key] }, set: { value in
            guard edit.tuning[keyPath: key] != value else { return }
            edit.tuning[keyPath: key] = value
            session.updateMatchColor()
        })
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Choose a picture to take the color of")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.chooseMatchColorReference(.file(url))
    }
}
