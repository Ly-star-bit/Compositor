import SwiftUI

/// Open on a Camera Raw layer, the panel says that it is one.
struct CameraRawLayerBar: View {
    let session: EditorSession

    var body: some View {
        if session.editsCameraRawLayer {
            let isClipped = session.document?.layers.first { $0.id == session.adjustmentEditingID }?.maskSourceID != nil
            Label(isClipped ? "Adjustment layer: changes the layer it is clipped to, and stays editable." : "Adjustment layer: changes everything under it, and stays editable.",
                  systemImage: "circle.lefthalf.filled")
                .noteStyle()
                .help("Double-click the layer to open these settings again. Its eye in the Layers panel shows the picture without it.")
        }
    }
}

/// Beside OK, which changes the photo: a way to keep the settings in a layer of their own instead.
struct CameraRawAsLayerButton: View {
    let session: EditorSession
    /// Less room on either side of the name.
    var isTight = false

    var body: some View {
        let problem = session.applyAsLayerProblem
        Button { session.applyCameraRawAsLayer() } label: { Text("Apply as Layer").padding(.horizontal, isTight ? -3 : 0) }
            .disabled(problem != nil)
            .help(problem.flatMap { $0.isEmpty ? nil : $0 }
                  ?? String(localized: "Leave the photo as it is and put these settings in a Camera Raw layer above it, to change at any time. A selection becomes the layer’s mask. Everything but Geometry, which moves pixels, can go along."))
    }
}
