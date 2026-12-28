import CoreGraphics
import Foundation

/// A command whose panel stays open beside the canvas while its result shows in the document itself: OK keeps that as one
/// undo step, Cancel puts the layers back. Only one is open at a time, and nothing else edits the document meanwhile.
enum PanelEdit {
    case matchColor(MatchColorEdit)
    case refineEdge(RefineEdgeEdit)
    case strayHairs(StrayHairsEdit)
    case frequency(FrequencyPreviewModel)

    /// The panel's title, and what the undo step is called.
    var name: String {
        switch self {
        case .matchColor: "Match Color"
        case .refineEdge: "Select and Mask"
        case .strayHairs: "Remove Stray Hairs"
        case .frequency: "Frequency Separation"
        }
    }
}

/// The layers as they were when a panel opened, for Cancel.
struct PanelEditStart {
    let documentID: UUID
    let layers: [ImageLayer]
    let activeLayerID: UUID?
    let isMaskSelected: Bool
    let selection: DocumentSelection?
}

extension EditorSession {
    /// Opens `edit`'s panel, and the undo step its changes go into.
    func beginPanelEdit(_ edit: PanelEdit) {
        // The layers it starts from and puts back are without what an open effects panel is trying out.
        finishEffectsEditing(commit: false)
        beginEdit(edit.name)
        panelEdit = edit
    }

    /// Closes the panel, its changes kept.
    func finishPanelEdit() {
        endEdit()
        panelEdit = nil
        canvasFocusRequest += 1
        brushRevision += 1
    }

    /// Closes the panel with the layers as they were, which leaves no undo step.
    func cancelPanelEdit(to start: PanelEditStart) {
        if document?.id == start.documentID {
            var before = document
            before?.layers = start.layers
            before?.compareHidden = []
            before?.selection = start.selection
            replaceDocument(with: before)
            activeLayerID = start.activeLayerID
            isMaskSelected = start.isMaskSelected
        }
        finishPanelEdit()
    }

    /// The layers an open panel shows its result in, with the picture's own hidden: Select and Mask's, over red, black or white.
    var viewLayerIDs: Set<UUID> {
        guard case .refineEdge(let edit) = panelEdit else { return [] }
        return edit.viewLayerIDs
    }

    /// The layers the Layers panel lists: all but the ones an open panel shows its result in.
    var listedLayers: [ImageLayer] {
        guard let layers = document?.layers else { return [] }
        let views = viewLayerIDs
        return views.isEmpty ? layers : layers.filter { !views.contains($0.id) }
    }

    var panelEditStart: PanelEditStart? {
        settledDocument.map { PanelEditStart(documentID: $0.id, layers: $0.layers, activeLayerID: activeLayerID, isMaskSelected: isMaskSelected,
                                       selection: $0.selection) }
    }

    /// The panel's Cancel, Escape and close button.
    func cancelPanelEdit() {
        switch panelEdit {
        case .matchColor: cancelMatchColor()
        case .refineEdge: cancelRefineEdge()
        case .strayHairs: cancelRemoveStrayHairs()
        // It has only looked.
        case .frequency: finishPanelEdit()
        case nil: break
        }
    }
}
