import SwiftUI

/// What the panel says and offers about its layer: open as the filter, a way to keep the settings in a layer of their own
/// instead; open on such a layer, that it is one.
struct CameraRawLayerBar: View {
    @Bindable var session: EditorSession

    var body: some View {
        if session.editsCameraRawLayer {
            let isClipped = session.document?.layers.first { $0.id == session.adjustmentEditingID }?.maskSourceID != nil
            Label(isClipped ? "Adjustment layer: changes the layer it is clipped to, and stays editable." : "Adjustment layer: changes everything under it, and stays editable.",
                  systemImage: "circle.lefthalf.filled")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .help("Double-click the layer to open these settings again. Its eye in the Layers panel shows the picture without it.")
        } else if session.filterEdit?.kind == .cameraRaw {
            let problem = session.applyAsLayerProblem
            HStack(spacing: 8) {
                Text(session.selection == nil ? "Changes the layer’s pixels" : "Changes the selected pixels").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Apply as Layer") { session.applyCameraRawAsLayer() }
                    .controlSize(.small)
                    .disabled(problem != nil)
                    .help(problem.flatMap { $0.isEmpty ? nil : $0 }
                          ?? String(localized: "Leave the photo as it is and put these settings in a Camera Raw layer above it, to change at any time. A selection becomes the layer’s mask. Everything but Geometry, which moves pixels, can go along."))
            }
        }
    }
}
