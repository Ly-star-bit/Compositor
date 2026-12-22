import AppKit

extension EditorSession {
    /// What ⌘E merges, in stacking order, and where the result goes; nil when there is nothing to merge.
    /// One layer merges with the layer beneath it in the same folder; several selected layers merge together
    /// (with anything their folders hold); a folder merges its contents, and the folder goes.
    private func mergePlan() -> (ids: [UUID], removed: Set<UUID>, name: String, parent: UUID?, anchor: UUID, action: String)? {
        guard canEditLayers, let document, let active = activeLayer else { return nil }
        let layers = document.layers
        if selectedLayerIDs.count > 1 {
            var picked = selectedLayerIDs
            for id in selectedLayerIDs { picked.formUnion(descendantIDs(of: id)) }
            let ordered = layers.filter { picked.contains($0.id) }
            guard ordered.contains(where: { !$0.isGroup }),
                  let top = ordered.last(where: { selectedLayerIDs.contains($0.id) }) else { return nil }
            return (ordered.map(\.id), picked, top.name, top.parentID, top.id, "Merge Layers")
        }
        if active.isGroup {
            let inside = descendantIDs(of: active.id)
            guard layers.contains(where: { inside.contains($0.id) && !$0.isGroup }) else { return nil }
            let ids = layers.filter { inside.contains($0.id) || $0.id == active.id }.map(\.id)
            return (ids, Set(ids), active.name, active.parentID, active.id, "Merge Group")
        }
        guard let index = layers.firstIndex(where: { $0.id == active.id }),
              let below = layers[..<index].last(where: { $0.parentID == active.parentID }), !below.isGroup else { return nil }
        return ([below.id, active.id], [below.id, active.id], below.name, active.parentID, active.id, "Merge Down")
    }

    var canMergeLayers: Bool { mergePlan() != nil }
    var mergeTitle: String { (mergePlan()?.action ?? "Merge Down").localized }

    /// ⌘E: the layers composited as the canvas shows them — blend modes, opacity, masks, clipping and adjustments
    /// baked in — into one pixel layer, trimmed to what is there, in their place, as one undo step.
    func mergeLayers() {
        commitTransform()
        guard let plan = mergePlan(), let document else { return }
        let layers = document.layers
        let kept = Set(plan.ids)
        // Only the merged layers, cut loose from anything outside the merge.
        let subset = layers.filter { kept.contains($0.id) }.map { layer -> ImageLayer in
            var copy = layer
            if let parent = copy.parentID, !kept.contains(parent) { copy.parentID = nil }
            if let source = copy.maskSourceID, !kept.contains(source) { copy.maskSourceID = nil }
            return copy
        }
        guard let (asset, placed) = composited(subset, of: document, name: plan.name,
                                               sixteenBit: subset.contains { $0.asset?.deep != nil }) else { NSSound.beep(); return }
        var merged = ImageLayer(asset: asset, origin: placed.origin)
        merged.transform = placed
        merged.name = plan.name
        merged.parentID = plan.parent
        var next = layers.filter { !plan.removed.contains($0.id) }
        // Layers clipped to anything that was merged now clip to the result.
        for i in next.indices where next[i].maskSourceID.map(plan.removed.contains) == true { next[i].maskSourceID = merged.id }
        let slot = layers.firstIndex { $0.id == plan.anchor } ?? layers.count
        let insertion = slot - layers[..<slot].filter { plan.removed.contains($0.id) }.count
        next.insert(merged, at: min(max(0, insertion), next.count))
        guard (try? LayerHierarchy.validate(next.map(\.hierarchyRecord))) != nil else { NSSound.beep(); return }
        finishOpacityEdit()
        beginEdit(plan.action)
        self.document?.layers = next
        activeLayerID = merged.id
        endEdit()
    }

    /// `subset` composited as the canvas shows it and trimmed to what is there: a pixel layer's asset and where it goes.
    /// `sixteenBit` (a 16-bit layer among them) draws it at 16 bits from each 16-bit layer's own pixels, and the asset
    /// is a 16-bit layer's (`DeepLayer`).
    private func composited(_ subset: [ImageLayer], of document: CanvasDocument, name: String,
                            sixteenBit: Bool) -> (ImportedImage, LayerTransform)? {
        let canvas = LayerTransform(origin: .zero, size: CGSize(width: document.width, height: document.height))
        if sixteenBit { return try? mergedSixteenBit(subset, document: document, canvas: canvas, name: name) }
        let flat = CanvasDocument(id: document.id, width: document.width, height: document.height,
                                  layers: subset, resolution: document.resolution)
        guard let context = try? BrushRaster.context(width: document.width, height: document.height, mask: false) else { return nil }
        drawLiveComposite(flat, in: context)
        return context.makeImage().flatMap { try? Self.trimmedAsset($0, canvas: canvas, name: name, sixteenBit: false) }
    }

    /// `full`, the layers composited over the whole `canvas`, trimmed to what is there: a pixel layer's asset and where
    /// it goes.
    nonisolated private static func trimmedAsset(_ full: CGImage, canvas: LayerTransform, name: String,
                                                 sixteenBit: Bool) throws -> (ImportedImage, LayerTransform) {
        guard sixteenBit else {
            let trimmed = try PixelFilter.trimmed(full, placed: canvas)
            return (ImportedImage(image: trimmed.image, thumbnail: try PixelAdjust.thumbnail(of: trimmed.image), name: name), trimmed.transform)
        }
        guard let crop = try PixelFilter.trimCrop(try DeepLayer.dithered(full)), let cropped = full.cropping(to: crop) else {
            return (try DeepLayer.asset(full, name: name), canvas)
        }
        return (try DeepLayer.asset(cropped, name: name),
                PixelFilter.trimmedTransform(canvas, crop: crop, width: full.width, height: full.height))
    }

    /// Whether anything shows to stamp: a layer with pixels, visible.
    var canStampVisible: Bool {
        guard canEditLayers, let document, document.layers.count < 10_000 else { return false }
        let visible = document.effectiveVisibleIDs
        return document.layers.contains { $0.asset != nil && !$0.isGroup && visible.contains($0.id) }
    }

    /// Photoshop's Stamp Visible (⌥⇧⌘E): everything that shows, composited as the canvas shows it, as a new pixel layer,
    /// and the layers it came from all left as they were — the whole picture as one layer, to liquify or transform when
    /// it is a stack of retouching. It goes above the active layer, as Photoshop's does, and above anything showing
    /// higher up, outside any folder: under a layer that went into it, that layer would count twice. Its name begins with
    /// a mark of its own, by which the portrait retouch knows it for a photo of its own (`retouch(_:isOf:in:)`).
    /// Composited off the main thread, as an export is: a retouch's layers over a large photo take seconds, which the
    /// window would hang for.
    func stampVisible() async {
        commitTransform()
        endCompare()
        guard canStampVisible, let document, let snapshot = projectSnapshot() else { return }
        let layers = document.layers, visible = document.effectiveVisibleIDs, active = activeLayerID
        let sixteenBit = layers.contains { $0.asset?.deep != nil && visible.contains($0.id) }
        let hdr = layers.contains { $0.asset?.isHDR == true }
        let canvas = LayerTransform(origin: .zero, size: document.size), name = PortraitRetouchNames.stamp
        isProjectBusy = true
        let made: Result<(ImportedImage, LayerTransform), Error> = await Task.detached(priority: .userInitiated) {
            do {
                let rendered = try await ImageExporter.shared.render(snapshot, sixteenBit: sixteenBit, hdr: hdr).image
                // In the layout layers are painted in, which an 8-bit export isn't quite: a stroke copies it byte for byte.
                guard let full = sixteenBit ? rendered : try BrushRaster.copy(rendered).makeImage() else { throw ExportError.render }
                return .success(try Self.trimmedAsset(full, canvas: canvas, name: name, sixteenBit: sixteenBit))
            } catch { return .failure(error) }
        }.value
        isProjectBusy = false
        let asset: ImportedImage, placed: LayerTransform
        switch made {
        case .failure(let error): brushError = error.localizedDescription; return
        case .success(let value): (asset, placed) = value
        }
        // The project may have moved on in the meantime.
        guard let current = self.document, current.id == document.id, current.layers == layers else {
            brushError = String(localized: "The layers changed while they were being stamped. Try again.")
            return
        }
        var stamp = ImageLayer(asset: asset, origin: placed.origin)
        stamp.transform = placed
        // The outermost layer or folder each layer lies in.
        let parents = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0.parentID) })
        func outermost(_ id: UUID) -> UUID {
            var current = id, steps = 0
            while let parent = parents[current] ?? nil, steps < 64 { current = parent; steps += 1 }
            return current
        }
        var under = Set(layers.filter { !$0.isGroup && visible.contains($0.id) }.map { outermost($0.id) })
        if let active { under.insert(outermost(active)) }
        // Above the topmost of those, and above what is clipped to it: a layer put between would break the stack up.
        let outer = layers.filter { $0.parentID == nil }
        var above = (outer.lastIndex { under.contains($0.id) } ?? outer.count - 1) + 1
        while above < outer.count, outer[above].maskSourceID != nil { above += 1 }
        var next = layers
        next.insert(stamp, at: above < outer.count ? layers.firstIndex { $0.id == outer[above].id } ?? layers.count : layers.count)
        guard (try? LayerHierarchy.validate(next.map(\.hierarchyRecord))) != nil else { NSSound.beep(); return }
        beginEdit("Stamp Visible")
        self.document?.layers = next
        activeLayerID = stamp.id
        endEdit()
    }

    /// The merged layers composited at 16 bits, 16-bit layers drawn from their whole 16-bit pixels, trimmed as an 8-bit
    /// merge is: the merged layer's asset and its placement.
    private func mergedSixteenBit(_ subset: [ImageLayer], document: CanvasDocument, canvas: LayerTransform,
                                  name: String) throws -> (ImportedImage, LayerTransform) {
        let deepLayers = try subset.map { layer -> ImageLayer in
            guard let asset = layer.asset, let deep = try DeepLayer.flattened(asset) else { return layer }
            var copy = layer
            copy.asset = ImportedImage(image: deep, thumbnail: asset.thumbnail, name: asset.name)
            return copy
        }
        let flat = CanvasDocument(id: document.id, width: document.width, height: document.height,
                                  layers: deepLayers, resolution: document.resolution)
        // With an HDR layer among them, the merge keeps light brighter than white too.
        let hdr = subset.contains { $0.asset?.isHDR == true }
        let context = try DeepLayer.context(width: document.width, height: document.height, hdr: hdr)
        drawLiveComposite(flat, in: context, sixteenBit: true, hdr: hdr)
        guard let full = context.makeImage() else { throw ExportError.render }
        return try Self.trimmedAsset(full, canvas: canvas, name: name, sixteenBit: true)
    }
}
