import CoreGraphics
import Foundation

/// Where a retouch's layers lie: every one of them, pixels, adjustments and folders alike, on the photo it was made for,
/// its mask stretched over it and linked, so the retouch moves, turns, crops and resizes with the photo.
extension ImageLayer {
    /// A layer without pixels, a folder or an adjustment, over `photo` — or over the whole canvas without one.
    init(name: String, over photo: ImageLayer?, canvas: CGSize) {
        self.init(name: name, blankSize: canvas)
        if let photo { transform = photo.transform }
    }

    /// Whether the layer's mask is laid out as `photo`'s pixels are, at whatever size: a mask made for the photo, painted on
    /// or not. One that has grown past the photo, or was made before the photo did, isn't.
    fileprivate func maskCovers(_ photo: ImageLayer) -> Bool {
        guard let mask = mask?.asset.image, let image = photo.asset?.image else { return false }
        if mask.width <= 2, mask.height <= 2 { return true }
        return abs(CGFloat(mask.width) - CGFloat(mask.height) * CGFloat(image.width) / CGFloat(max(1, image.height))) <= 1.5
            || abs(CGFloat(mask.height) - CGFloat(mask.width) * CGFloat(image.height) / CGFloat(max(1, image.width))) <= 1.5
    }
}

extension EditorSession {
    /// `ids` and everything inside the folders among them.
    static func withContents(_ ids: some Sequence<UUID>, in layers: [ImageLayer]) -> Set<UUID> {
        var all = Set(ids), found = true
        while found {
            found = false
            for layer in layers where !all.contains(layer.id) {
                if let parent = layer.parentID, all.contains(parent) { all.insert(layer.id); found = true }
            }
        }
        return all
    }

    /// `layers` without `gone`. The layers clipped to one of those are released, as they are when it is deleted: one left
    /// clipped to a layer that isn't there can't be drawn, and stops the project from being saved.
    static func taking(_ gone: Set<UUID>, outOf layers: [ImageLayer]) -> [ImageLayer] {
        guard !gone.isEmpty else { return layers }
        return layers.compactMap { layer in
            guard !gone.contains(layer.id) else { return nil }
            var layer = layer
            if let source = layer.maskSourceID, gone.contains(source) { layer.maskSourceID = nil }
            return layer
        }
    }

    /// The document's layers set to `layers`, inside an open edit. The active layer among those taken out, `photo` is
    /// selected in its place.
    func installRetouch(_ layers: [ImageLayer], selecting photo: UUID?) {
        document?.layers = layers
        if let active = activeLayerID, !layers.contains(where: { $0.id == active }) {
            activeLayerID = photo.flatMap { id in layers.contains { $0.id == id } ? id : nil } ?? layers.last?.id
        }
    }

    /// `part`, a layer of the retouch on `photo`, laid on the photo where it is now, as parts are made. Its mask keeps its
    /// pixels, painted or not. Projects made before have every mask unlinked on a placement of its own, which stayed behind
    /// when the photo moved (`madeUnlinked`: this is one of those); a mask unlinked since is the user's to place, and stays.
    static func settled(_ part: ImageLayer, on photo: ImageLayer, madeUnlinked: Bool) -> ImageLayer {
        var part = part
        guard var mask = part.mask, mask.asset.image.width > 2 || mask.asset.image.height > 2 else {
            part.transform = photo.transform
            return part
        }
        let place = part.maskTransform
        guard mask.isLinked || madeUnlinked || place.samePlacement(as: photo.transform) else { return part }
        mask.isLinked = true
        if part.maskCovers(photo) {
            mask.placement = nil
            part.transform = photo.transform
        } else if part.asset == nil || part.adjustment != nil {
            // Grown past the photo, or made before the photo grew: it stays where it is on the document.
            mask.placement = nil
            part.transform = place
        } else {
            part.transform = photo.transform
            mask.placement = place.samePlacement(as: photo.transform) ? nil : place
        }
        part.mask = mask
        return part
    }

    /// Whether painting `layer`'s mask leaves it the size of its layer: a retouch's, which lies on its photo and has nothing to
    /// show past it, isn't grown over the canvas as another layer's is.
    static func keepsMaskOnPhoto(_ layer: ImageLayer) -> Bool {
        layer.mask?.isLinked == true && layer.mask?.placement == nil && PortraitRetouchNames.allMarks.contains { layer.name.hasPrefix($0) }
    }

    /// `layers` with the retouch folder `folder` and its parts (the layers marked by one of `marks`) laid on `photo` where
    /// it is now (see `settled`): what Update does before it brings the parts up to date.
    static func settlingRetouch(_ layers: [ImageLayer], folder: UUID, marks: [String], on photo: ImageLayer) -> [ImageLayer] {
        var layers = layers
        let parts = layers.indices.filter { index in
            layers[index].parentID == folder && marks.contains { layers[index].name.hasPrefix($0) }
        }
        let masks = parts.compactMap { layers[$0].mask }.filter { $0.asset.image.width > 2 || $0.asset.image.height > 2 }
        let madeUnlinked = masks.count > 1 && masks.allSatisfy { !$0.isLinked }
        for index in parts { layers[index] = settled(layers[index], on: photo, madeUnlinked: madeUnlinked) }
        if let index = layers.firstIndex(where: { $0.id == folder }) {
            if layers[index].mask == nil {
                layers[index].transform = photo.transform
            } else if madeUnlinked {
                // Its faces' shares, over the canvas as they were made then.
                layers[index].transform = layers[index].maskTransform
                layers[index].mask?.placement = nil
                layers[index].mask?.isLinked = true
            }
        }
        return layers
    }

    /// The retouch layers without pixels, adjustments and folders, that go along when `members` (layers with pixels) are
    /// moved, turned, sized or flipped together, each with the member it goes along with: those selected, or in a selected
    /// folder, that lie exactly on one of the members — the photo they were made for, or another part of the retouch.
    func retouchCompanions(of members: [ImageLayer]) -> [(layer: ImageLayer, with: ImageLayer)] {
        guard let document, !members.isEmpty else { return [] }
        let selected = Self.withContents(selectedLayerIDs, in: document.layers)
        let marks = PortraitRetouchNames.allMarks
        return document.layers.compactMap { layer in
            guard layer.asset == nil, layer.isGroup || layer.adjustment != nil, layer.mask?.isLinked != false, selected.contains(layer.id),
                  marks.contains(where: { layer.name.hasPrefix($0) }),
                  let member = members.first(where: { $0.transform.samePlacement(as: layer.transform) }) else { return nil }
            return (layer, member)
        }
    }
}
