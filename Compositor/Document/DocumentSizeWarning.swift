import CoreGraphics
import Foundation

extension CanvasDocument {
    /// The pixels a save counts against `DocumentLimits.documentPixelBudget` (`ProjectStore.package`): the layers' with
    /// their edited GIF frames', and the masks', which have as much again to themselves.
    var savedPixels: (layers: Int, masks: Int) {
        func size(_ asset: ImportedImage) -> Int { asset.image.width * asset.image.height }
        return layers.reduce(into: (layers: 0, masks: 0)) { total, layer in
            total.layers += layer.asset.map(size) ?? 0
            total.layers += layer.gifAnimation?.framePixels.values.reduce(0) { $0 + size($1) } ?? 0
            total.masks += layer.mask.map { size($0.asset) } ?? 0
        }
    }
    /// The cells its Liquify layers' grids count against `DocumentLimits.liquifyCellBudget`.
    var liquifyCells: Int { layers.reduce(0) { $0 + ($1.adjustment?.liquifySettings?.cells ?? 0) } }
}

extension EditorSession {
    /// Says so when an edit takes the document over what a project can hold, rather than leaving it to the next save, and
    /// in the status bar when it comes near. Called where every edit ends (`endEdit`), so Undo and Redo, which don't end
    /// there, say nothing. The edit stands, and so does everything that would bring the size down again.
    func warnOfSize(since before: CanvasDocument?) {
        guard let document else { return }
        let limit = DocumentLimits.documentPixelBudget, near = limit / 10 * 9
        let now = document.savedPixels, then = before?.savedPixels ?? (layers: 0, masks: 0)
        func megapixels(_ pixels: Int) -> Int { (pixels + 999_999) / 1_000_000 }
        if now.layers > limit, then.layers <= limit {
            sizeWarning = String(localized: "Its layers hold \(megapixels(now.layers)) megapixels, and a project can have \(DocumentLimits.documentBudgetMegapixels). It can’t be saved like this. Merge or delete layers to bring it under; nothing was undone.")
        } else if now.masks > limit, then.masks <= limit {
            sizeWarning = String(localized: "Its layer masks hold \(megapixels(now.masks)) megapixels, and a project can have \(DocumentLimits.documentBudgetMegapixels). It can’t be saved like this. Apply or delete masks to bring it under; nothing was undone.")
        } else if document.liquifyCells > DocumentLimits.liquifyCellBudget, (before?.liquifyCells ?? 0) <= DocumentLimits.liquifyCellBudget {
            sizeWarning = String(localized: "Its Liquify layers take up \(document.liquifyCells * 8 / 1_000_000) MB, and a project’s can take up \(DocumentLimits.liquifyCellBudget * 8 / 1_000_000) MB. It can’t be saved like this. Merge or delete some to bring it under; nothing was undone.")
        } else if max(now.layers, now.masks) >= near, max(then.layers, then.masks) < near {
            say(String(localized: "This project holds \(megapixels(max(now.layers, now.masks))) of the \(DocumentLimits.documentBudgetMegapixels) megapixels it can."))
        }
    }
}
