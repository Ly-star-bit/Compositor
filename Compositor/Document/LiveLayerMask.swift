import AppKit

nonisolated enum LiveMaskGraph {
    static func validate(_ layers: [ProjectLayerRecord]) throws {
        var records: [UUID: ProjectLayerRecord] = [:]
        for layer in layers {
            guard records.updateValue(layer, forKey: layer.id) == nil else { throw ProjectError.invalid }
        }
        for layer in layers {
            var path = Set<UUID>(), current: UUID? = layer.id
            while let id = current {
                guard path.count < 256, path.insert(id).inserted, let record = records[id] else { throw ProjectError.invalid }
                if let source = record.maskSourceID {
                    guard !((record.isGroup ?? false)), records[source] != nil, records[source]?.isGroup != true, records[source]?.adjustment == nil else { throw ProjectError.invalid }
                }
                current = record.maskSourceID
            }
        }
    }
}

extension EditorSession {
    func canLinkMask(source: UUID, target: UUID) -> Bool {
        guard canEditLayers, source != target, let layers = document?.layers,
              layers.contains(where: { $0.id == source && !$0.isGroup && $0.adjustment == nil }),
              layers.contains(where: { $0.id == target && !$0.isGroup }) else { return false }
        var records = layers.map(\.hierarchyRecord)
        records[records.firstIndex(where: { $0.id == target })!].maskSourceID = source
        return (try? LiveMaskGraph.validate(records)) != nil
    }
    @discardableResult func linkMask(source: UUID, target: UUID) -> Bool {
        guard canLinkMask(source: source, target: target), let index = document?.layers.firstIndex(where: { $0.id == target }) else { return false }
        guard document?.layers[index].maskSourceID != source else { return true }
        beginEdit("Create Clipping Mask")
        document?.layers[index].maskSourceID = source
        endEdit()
        return true
    }
    /// A layer dropped into the middle of a clipping group joins it, as in Photoshop: dropped between a base and a
    /// layer clipped to it, it is clipped to that base too. Run while the layers are being rearranged, before
    /// `releaseDetachedClipping` — an unclipped layer left in the middle of a group breaks it up instead.
    static func adoptClipping(_ id: UUID, in layers: inout [ImageLayer]) {
        guard let layer = layers.first(where: { $0.id == id }), !layer.isGroup else { return }
        let siblings = layers.filter { $0.parentID == layer.parentID }
        guard let index = siblings.firstIndex(where: { $0.id == id }), index > 0, index + 1 < siblings.count,
              let source = siblings[index + 1].maskSourceID, source != id else { return }
        let below = siblings[index - 1]
        guard below.id == source || below.maskSourceID == source,
              let position = layers.firstIndex(where: { $0.id == id }) else { return }
        layers[position].maskSourceID = source
    }

    func removeLiveMask(from target: UUID) {
        guard canEditLayers, let document else { return }
        guard let targetLayer = document.layers.first(where: { $0.id == target }),
              let source = targetLayer.maskSourceID else { return }
        // Releasing a base releases its clipped children above it that share
        // that base. Releasing a child leaves lower siblings untouched.
        let siblings = document.layers.filter { $0.parentID == targetLayer.parentID }
        guard let targetIndex = siblings.firstIndex(where: { $0.id == target }) else { return }
        let releases = siblings[(targetIndex...)]
            .prefix { $0.id == target || $0.maskSourceID == source }
            .map(\.id)
        beginEdit("Release Clipping Mask")
        for id in releases {
            if let index = self.document?.layers.firstIndex(where: { $0.id == id }) {
                self.document?.layers[index].maskSourceID = nil
            }
        }
        endEdit()
    }
}

/// What `wholeComposite` last made, and everything it was made from.
struct WholeComposite {
    let document: CanvasDocument
    let images: [CGImage?]
    let transforms: [LayerTransform]
    let width: Int, height: Int
    let sixteenBit: Bool, hdr: Bool, previews: Bool
    let image: CGImage
}

nonisolated enum LiveMaskBaker {
    static func bake(_ snapshot: ProjectSnapshot, target: UUID) throws -> ImportedImage? {
        guard let record = snapshot.manifest.layers.first(where: { $0.id == target }), let original = snapshot.images[target] else { return nil }
        let w = original.image.width, h = original.image.height
        let context = try BrushRaster.context(width: w, height: h, mask: false)
        let inverse = BrushRaster.pixelToDocument(record.transform, width: w, height: h).inverted()
        let records = Dictionary(uniqueKeysWithValues: snapshot.manifest.layers.map { ($0.id, $0) })
        let live = LiveMaskRenderer(bounds: CGRect(x: 0, y: 0, width: w, height: h), source: { records[$0]?.maskSourceID }) { id, ctx in
            guard let layer = records[id], let image = snapshot.images[id]?.image else { return }
            if id == target {
                // Bake only the live dependency into pixels; retain the target's raster mask and appearance.
                LayerRenderer.draw(image, transform: LayerTransform(origin: .zero, size: CGSize(width: w, height: h)), center: CGPoint(x: CGFloat(w)/2, y: CGFloat(h)/2), in: ctx)
            } else {
                ctx.saveGState(); ctx.concatenate(inverse)
                LayerRenderer.draw(image, transform: layer.transform, center: layer.transform.center,
                    opacity: layer.effectiveOpacity(in: records),
                    mask: snapshot.mask(for: layer).flatMap { $0.clipImage(placement: $0.placement, over: layer.transform, width: image.width, height: image.height) }, in: ctx)
                ctx.restoreGState()
            }
        }
        live.draw(target, in: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: original.name)
    }
}

extension EditorSession {
    func deleteWithLiveMaskChoice(_ id: UUID) -> Bool { deleteWithLiveMaskChoice([id]) }
    /// When layers being deleted supply live masks to layers that stay, asks whether to bake or unlink,
    /// then deletes them all; returns false, having done nothing, when none do.
    func deleteWithLiveMaskChoice(_ ids: [UUID]) -> Bool {
        let removed = ids.reduce(into: Set<UUID>()) { $0.formUnion(descendantIDs(of: $1).union([$1])) }
        let targets = (document?.layers ?? []).filter { !removed.contains($0.id) && $0.maskSourceID.map(removed.contains) == true }.map(\.id)
        guard !targets.isEmpty else { return false }
        let alert = NSAlert()
        alert.messageText = ids.count == 1 ? String(localized: "This layer supplies a live mask") : String(localized: "These layers supply live masks")
        alert.informativeText = String(localized: "Bake keeps the current masked appearance in the dependent layers’ pixels. Remove Links reveals their pixels. You can undo either choice.")
        alert.addButton(withTitle: String(localized: "Bake and Delete"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Remove Links and Delete"))
        let response = alert.runModal()
        if response == .alertThirdButtonReturn { finishDeletingLayers(ids, baked: [:]); return true }
        guard response == .alertFirstButtonReturn, let snapshot = projectSnapshot() else { return true }
        isProjectBusy = true
        Task {
            defer { isProjectBusy = false }
            do {
                let baked = try await Task.detached(priority: .userInitiated) {
                    var result: [UUID: ImportedImage] = [:]
                    for target in targets { result[target] = try LiveMaskBaker.bake(snapshot, target: target) }
                    return result
                }.value
                finishDeletingLayers(ids, baked: baked)
            } catch { brushError = error.localizedDescription }
        }
        return true
    }
    func finishDeletingLayer(_ id: UUID, baked: [UUID: ImportedImage]) {
        guard let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        let removed = descendantIDs(of: id).union([id])
        beginEdit("Delete Layer")
        document?.layers.removeAll { removed.contains($0.id) }
        for i in document?.layers.indices ?? 0..<0 {
            if let source = document?.layers[i].maskSourceID, removed.contains(source) {
                document?.layers[i].maskSourceID = nil
                if let asset = baked[document!.layers[i].id] {
                    let layer = document!.layers[i]
                    if layer.gifAnimation != nil {
                        // Bake keeps the displayed frame as a still layer once its source is gone.
                        document?.layers[i].gifAnimation = nil
                    }
                    document?.layers[i].asset = asset
                }
            }
        }
        if activeLayerID.map({ removed.contains($0) }) == true {
            let layers = document?.layers ?? []
            activeLayerID = layers.isEmpty ? nil : layers[min(index, layers.count - 1)].id
        }
        endEdit()
    }
    /// Deletes several layers (a folder with its contents) as one undo step.
    func finishDeletingLayers(_ ids: [UUID], baked: [UUID: ImportedImage]) {
        guard ids.count > 1 else { if let id = ids.first { finishDeletingLayer(id, baked: baked) }; return }
        beginEdit("Delete Layers")
        for id in ids { finishDeletingLayer(id, baked: baked) }
        endEdit()
    }
}


extension ImageLayer {
    /// What the mask is past its pixels: its edge's tone (see `LayerMask.background`). An adjustment's hides, as nothing
    /// inside a folder shows past the folder's mask: with no pixels of its own to end at, one made for a photo would
    /// otherwise reach everything beside it.
    var maskBackground: CGFloat {
        adjustment != nil && mask != nil ? 0 : mask.map { LayerMask.background(of: $0.asset.thumbnail) } ?? 1
    }
}

extension EditorSession {
    /// Where an adjustment layer's mask lies: its own place when it has one, else over the layer, each where a transform
    /// in progress takes it. `displayedAdjustmentMask` is what to draw.
    func adjustmentMaskTransform(for layer: ImageLayer) -> LayerTransform {
        displayedMaskPlacement(for: layer) ?? displayedTransform(for: layer)
    }

    /// The document composited whole, at `scale`, for a draw that wants only part of it. Kept while nothing it shows
    /// changes, as the eyedropper asks at every move of the pointer.
    private func wholeComposite(_ document: CanvasDocument, scale: CGFloat, sixteenBit: Bool, hdr: Bool,
                                previews: Bool) -> CGImage? {
        let width = max(1, Int((document.size.width * scale).rounded())), height = max(1, Int((document.size.height * scale).rounded()))
        guard width * height <= DocumentLimits.maxSurfacePixels else { return nil }
        let images = document.layers.map { displayedLayer(for: $0, onCanvas: previews).asset?.image }
        let transforms = document.layers.map { displayedTransform(for: $0) }
        if transformEdit == nil, let last = lastWholeComposite, last.document == document, last.transforms == transforms,
           last.width == width, last.height == height, last.sixteenBit == sixteenBit, last.hdr == hdr, last.previews == previews,
           zip(last.images, images).allSatisfy({ $0 === $1 }) {
            return last.image
        }
        guard let context = try? sixteenBit ? DeepLayer.context(width: width, height: height, hdr: hdr)
                                            : BrushRaster.context(width: width, height: height, mask: false) else { return nil }
        context.scaleBy(x: CGFloat(width) / document.size.width, y: CGFloat(height) / document.size.height)
        drawLiveComposite(document, in: context, sixteenBit: sixteenBit, hdr: hdr, previews: previews)
        guard let image = context.makeImage() else { return nil }
        lastWholeComposite = WholeComposite(document: document, images: images, transforms: transforms, width: width, height: height,
                                            sixteenBit: sixteenBit, hdr: hdr, previews: previews, image: image)
        return image
    }

    /// `sixteenBit`: into a 16-bit context, adjustments and clipping stacks keep 16 bits; with `hdr`, they keep light
    /// brighter than white too. `previews` draws what a color
    /// adjustment or filter is previewing in place of a layer's own pixels, as the canvas does; anything that writes
    /// pixels out wants the committed picture and leaves it off.
    func drawLiveComposite(_ document: CanvasDocument, in context: CGContext, onSurface: Bool = false, sixteenBit: Bool = false,
                           hdr: Bool = false, previews: Bool = false) {
        // Camera Raw reads the whole picture: a part of one (the eyedropper's pixel) is cut from the whole.
        if !onSurface, document.layers.contains(where: { $0.adjustment?.kind == .cameraRaw && $0.isVisible }) {
            let canvas = CGRect(origin: .zero, size: document.size)
            // Never larger than the document: a magnified view (the Clone Stamp's) is magnified from it.
            if !context.boundingBoxOfClipPath.insetBy(dx: -0.5, dy: -0.5).contains(canvas),
               let whole = wholeComposite(document, scale: min(LayerRenderer.deviceScale(of: context), 1),
                                          sixteenBit: sixteenBit, hdr: hdr, previews: previews) {
                BrushRaster.draw(whole, in: canvas, mask: false, context: context)
                return
            }
        }
        if !onSurface, document.layers.contains(where: { $0.adjustment != nil }) {
            AdjustmentSurface.draw(in: context, sixteenBit: sixteenBit, hdr: hdr) {
                self.drawLiveComposite(document, in: $0, onSurface: true, sixteenBit: sixteenBit, hdr: hdr, previews: previews)
            }
            return
        }
        // What the context is drawn at: its own pixels for each of the document's, 1 for a full-size render and less
        // for a copy made smaller (the histogram panel's, a Clone Stamp preview's). Everything worked out in pixels
        // along the way — a clipping stack's surface, an adjustment's blur, a layer's effects — has to follow it, or
        // it comes out as though the picture were that much bigger, and costs a whole picture's worth of memory.
        let scale = LayerRenderer.deviceScale(of: context)
        let records = Dictionary(uniqueKeysWithValues: document.layers.map { ($0.id, $0) })
        let live = LiveMaskRenderer(bounds: context.boundingBoxOfClipPath, source: { records[$0]?.maskSourceID }) { id, ctx in
            guard let layer = records[id] else { return }
            let transform = self.displayedTransform(for: layer)
            // The frame a movie is showing stands in for its layer's pixels, as it does on the canvas.
            let committed = self.displayedLayer(for: layer, onCanvas: previews)
            // What a color adjustment or filter is previewing, in place of the layer's own pixels, as the canvas draws it.
            let displayed = previews ? (self.colorPreviewLayer(for: committed, transform: transform) ?? committed) : committed
            guard let image = displayed.asset?.image else { return }
            let opacity = layer.effectiveOpacity(in: records)
            let mask = displayed.mask?.clipImage(placement: self.displayedMaskPlacement(for: layer), over: transform,
                                                 width: image.width, height: image.height,
                                                 limit: scale < 1 ? CGFloat(max(image.width, image.height)) * scale : nil)
            let effects = scale < 1 ? LayerEffectsRenderer.reduced(image, mask: mask, effects: displayed.effects, scale: scale)
                                    : LayerEffectsRenderer.cached(image, mask: mask, effects: displayed.effects)
            func drawLayer(_ mode: LayerBlendMode, _ target: CGContext) {
                if let effects {
                    let grown = LayerEffectsRenderer.placed(transform, image: effects.image, inset: effects.inset)
                    LayerRenderer.draw(effects.image, transform: grown, center: grown.center, opacity: opacity,
                        blendMode: mode, mask: nil, in: target)
                    return
                }
                LayerRenderer.draw(image, transform: transform, center: transform.center, opacity: opacity,
                    blendMode: mode, mask: mask, in: target)
            }
            let mode = self.displayedBlendMode(for: layer)
            // Core Graphics blends these two wrong; see SeparableBlend.
            if SeparableBlend.needsSurface(mode), SeparableBlend.draw(mode, in: ctx, body: { drawLayer(.normal, $0) }) { return }
            drawLayer(mode, ctx)
        }
        live.sixteenBit = sixteenBit
        live.hdr = hdr
        // The surfaces made along the way, and the adjustments worked out on them, are as small as what they are
        // drawn into; `bounds` is already in the document's own pixels, so nothing maps it there.
        live.resolution = scale
        live.adjustmentScale = scale
        live.adjustmentDocument = document.size
        live.adjustment = { id in records[id].flatMap { $0.adjustment?.placed(by: self.displayedTransform(for: $0)) } }
        live.adjustmentOpacity = { records[$0]?.effectiveOpacity(in: records) ?? 1 }
        live.adjustmentClip = { id, ctx in
            if let layer = records[id], let mask = self.displayedAdjustmentMask(for: layer, distorted: false), let placed = mask.placement {
                FolderMaskClip(image: mask.asset.image, transform: placed).apply(center: placed.center, in: ctx)
            }
        }
        live.adjustmentArea = { id in
            guard let layer = records[id], let mask = self.displayedAdjustmentMask(for: layer, distorted: false), let placed = mask.placement else { return nil }
            return FolderMaskClip(image: mask.asset.image, transform: placed).area(center: placed.center)
        }
        live.prepareStacks(document.renderLayers.map(\.id), parent: { records[$0]?.parentID }, blend: { records[$0].map { self.displayedBlendMode(for: $0) } ?? .normal })
        FolderMaskClip.draw(document.renderLayers.map(\.id), parent: { records[$0]?.parentID }, clip: { id in
            guard let folder = records[id], let image = folder.mask?.enabledImage else { return nil }
            let transform = self.displayedTransform(for: folder)
            let clip = FolderMaskClip(image: image, transform: transform)
            return { clip.apply(center: transform.center, in: $0) }
        }, in: context) { live.drawComposite($0, in: context) }
    }
}


extension EditorSession {
    func canToggleClippingMask(_ id: UUID) -> Bool {
        guard canEditLayers, let layers = document?.layers,
              let layer = layers.first(where: { $0.id == id }), !layer.isGroup else { return false }
        if layer.maskSourceID != nil { return true }
        let siblings = layers.filter { $0.parentID == layer.parentID }
        guard let index = siblings.firstIndex(where: { $0.id == id }), index > 0, !siblings[index-1].isGroup else { return false }
        return canLinkMask(source: siblings[index-1].maskSourceID ?? siblings[index-1].id, target: id)
    }
    /// Option-click clips to the next lower sibling, sharing its base when it is already clipped.
    func toggleClippingMask(_ id: UUID) {
        guard canEditLayers, let layers = document?.layers,
              let layer = layers.first(where: { $0.id == id }), !layer.isGroup else { return }
        if layer.maskSourceID != nil { removeLiveMask(from: id); return }
        let siblings = layers.filter { $0.parentID == layer.parentID }
        guard let index = siblings.firstIndex(where: { $0.id == id }), index > 0 else { return }
        let below = siblings[index-1]
        guard !below.isGroup else { return }
        linkMask(source: below.maskSourceID ?? below.id, target: id)
    }
    /// The layers Create / Release Clipping Mask in the menus works on: the selected ones, or the active one.
    private var clippingTargets: Set<UUID> {
        selectedLayerIDs.union(activeLayerID.map { [$0] } ?? [])
    }
    /// Whether the menus' clipping command releases: every layer it works on is clipped already.
    var releasesSelectedClipping: Bool {
        let targets = clippingTargets
        let layers = document?.layers.filter { targets.contains($0.id) } ?? []
        return !layers.isEmpty && layers.allSatisfy { $0.maskSourceID != nil }
    }
    var selectedClippingTitle: String { releasesSelectedClipping ? String(localized: "Release Clipping Mask") : String(localized: "Create Clipping Mask") }
    var canToggleSelectedClipping: Bool {
        guard canEditLayers else { return false }
        return releasesSelectedClipping || clippedSelection() != nil
    }
    /// Create Clipping Mask for the selected layers, as in Photoshop: each not yet clipped, from the bottom up, is
    /// clipped to the layer below it, or that layer's base if it's clipped, so a run of selected layers all clip to the
    /// layer under the lowest. Nil when one can't be: a folder, or one with no layer below it to clip to.
    private func clippedSelection() -> [ImageLayer]? {
        guard var layers = document?.layers else { return nil }
        let targets = clippingTargets
        guard !targets.isEmpty else { return nil }
        for index in layers.indices where targets.contains(layers[index].id) && layers[index].maskSourceID == nil {
            guard !layers[index].isGroup,
                  let below = layers[..<index].last(where: { $0.parentID == layers[index].parentID }), !below.isGroup else { return nil }
            layers[index].maskSourceID = below.maskSourceID ?? below.id
        }
        guard (try? LiveMaskGraph.validate(layers.map(\.hierarchyRecord))) != nil else { return nil }
        return layers
    }
    /// The menus' Create / Release Clipping Mask: for every selected layer, as one step. Releasing a layer releases the
    /// ones clipped above it to the same base too, as releasing one does.
    func toggleSelectedClipping() {
        guard canToggleSelectedClipping, let document else { return }
        if releasesSelectedClipping {
            var releases = Set<UUID>()
            for target in document.layers where clippingTargets.contains(target.id) {
                let siblings = document.layers.filter { $0.parentID == target.parentID }
                guard let index = siblings.firstIndex(where: { $0.id == target.id }) else { continue }
                releases.formUnion(siblings[index...].prefix { $0.id == target.id || $0.maskSourceID == target.maskSourceID }.map(\.id))
            }
            let layers = document.layers.map { layer in
                var layer = layer
                if releases.contains(layer.id) { layer.maskSourceID = nil }
                return layer
            }
            beginEdit("Release Clipping Mask")
            self.document?.layers = layers
            endEdit()
        } else if let layers = clippedSelection() {
            beginEdit("Create Clipping Mask")
            self.document?.layers = layers
            endEdit()
        }
    }
    /// A moved layer stops clipping when it no longer belongs to the contiguous stack above its base.
    /// Layers duplicated together (`copiesOf`, original to copy) keep their clipping among themselves: a copy of a
    /// layer clipped to another of them clips to that one's copy, and a copy of their base stays a base. Placed one by
    /// one, a base's copy joined the clipping group it landed in, and the clipped copies stayed on the old base.
    func relinkCopiedClipping(_ copiesOf: [UUID: UUID]) {
        guard copiesOf.count > 1, var layers = document?.layers else { return }
        let byID = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        let bases = Set(copiesOf.keys.compactMap { byID[$0]?.maskSourceID }.filter { copiesOf[$0] != nil })
        for (original, copy) in copiesOf {
            guard let index = layers.firstIndex(where: { $0.id == copy }), !layers[index].isGroup else { continue }
            if let source = byID[original]?.maskSourceID, let sourceCopy = copiesOf[source] {
                layers[index].maskSourceID = sourceCopy
            } else if bases.contains(original) {
                layers[index].maskSourceID = nil
            }
        }
        Self.releaseDetachedClipping(in: &layers)
        guard (try? LiveMaskGraph.validate(layers.map(\.hierarchyRecord))) != nil else { return }
        document?.layers = layers
    }

    static func releaseDetachedClipping(in layers: inout [ImageLayer]) {
        let siblings = Dictionary(grouping: layers, by: \.parentID)
        var release = Set<UUID>()
        for stack in siblings.values {
            var base: UUID?
            for layer in stack {
                if let source = layer.maskSourceID {
                    if source != base { release.insert(layer.id); base = layer.id }
                } else { base = layer.isGroup ? nil : layer.id }
            }
        }
        for i in layers.indices where release.contains(layers[i].id) { layers[i].maskSourceID = nil }
    }
}
