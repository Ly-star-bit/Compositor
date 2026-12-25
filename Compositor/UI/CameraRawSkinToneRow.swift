import SwiftUI

/// Skin Tone in the Camera Raw panel's Color section: a button that evens out the skin by itself, and then how much, and
/// toward which color.
struct CameraRawSkinToneRow: View {
    let session: EditorSession

    private var edit: FilterEdit? { session.filterEdit }

    var body: some View {
        if let edit, !session.editsCameraRawLayer || edit.cameraRawMask != nil {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Skin Tone").font(.subheadline)
                    if edit.findsSkinTone { ProgressView().controlSize(.small) }
                    Spacer(minLength: 0)
                    if let tone = edit.settings.cameraRaw.skinTone { target(tone, edit) } else { start(edit) }
                }
                if let tone = edit.settings.cameraRaw.skinTone {
                    if edit.samplesSkinTone { note("Click evenly lit skin of the color all of it should have.") }
                    RawSliderRow(title: "Uniformity", value: tone.uniformity, range: 0...100, defaultValue: CameraRawSkinTone.usual,
                                 help: "How far the skin is drawn to one color. Light and shade stay; toward 100, freckles and flushed cheeks fade too.",
                                 set: { session.setSkinToneUniformity($0) }, reset: { session.setSkinToneUniformity(CameraRawSkinTone.usual) },
                                 target: "Skin Tone")
                    if session.nextInSkinTone != nil {
                        HStack(spacing: 8) {
                            note("Evens one person’s skin. Everyone else gets a layer of their own.")
                            Spacer(minLength: 0)
                            Button("Next Person") { Task { await session.evenNextPerson() } }
                                .controlSize(.small)
                                .disabled(edit.findsSkinTone || edit.committing)
                                .help("Keep this layer, and even out the next person’s skin in another one above it")
                        }
                    }
                }
                if let message = edit.skinToneMessage {
                    Label(message, systemImage: "exclamationmark.triangle").font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func start(_ edit: FilterEdit) -> some View {
        let problem = session.skinToneProblem
        return Button("Even Skin Tone") { Task { await session.evenSkinTone() } }
            .controlSize(.small)
            .disabled(edit.findsSkinTone || edit.cameraRawMask?.finding != nil || problem != nil)
            .help(problem.flatMap { $0.isEmpty ? nil : $0 } ?? (session.editsCameraRawLayer
                  ? String(localized: "Finds the skin and its own color, and draws reddish, yellowish and pale skin together to it, face and body. In a group it is for one person at a time. A layer that already changes more than that stays as it is, and the skin gets one above it.")
                  : String(localized: "Finds the skin and its own color, and draws reddish, yellowish and pale skin together to it, face and body. This closes the filter and does it in a Camera Raw layer. What is set here is kept, in a Camera Raw layer of its own under that one.")))
    }

    private func target(_ tone: CameraRawSkinTone, _ edit: FilterEdit) -> some View {
        HStack(spacing: 8) {
            ColorSwatch(color: Color(.sRGB, red: tone.color.red, green: tone.color.green, blue: tone.color.blue), size: 18)
                .help("The color the skin is drawn to, as it is in the picture before this panel’s sliders")
                .accessibilityLabel("Color")
            Button {
                edit.samplesSkinTone.toggle()
                session.brushRevision += 1
            } label: { Image(systemName: "eyedropper") }
                .buttonStyle(.borderless)
                .tint(edit.samplesSkinTone ? Color.accentColor : Color.secondary)
                .help("Click the skin all of it should look like.")
                .accessibilityLabel("Eyedropper")
            Button("Auto") { Task { await session.findSkinToneAgain() } }
                .controlSize(.small)
                .disabled(tone.isAutomatic || edit.findsSkinTone)
                .help("Go by the color found in the face again")
            Button("Remove") { session.removeSkinTone() }
                .controlSize(.small)
                .help("Leave the skin as it is. The layer’s mask stays.")
        }
        .disabled(edit.committing)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
