import CoreGraphics
import Foundation

/// Film simulation's side of the document: the layer a render reads, and the render put back as a layer.
extension EditorSession {
    /// The active image layer as a film render would read it; nil when there is none to read: a folder, an adjustment,
    /// a blank or hidden layer, live text or a live shape, a GIF or movie (a still film layer over it would freeze it),
    /// or pixels floating in a transform. The pixels are the layer's own, without its mask or effects: 8 bits, or 16
    /// for a 16-bit layer, paint included. An HDR layer is clipped to white, as Convert to 16-Bit clips it.
    func filmLayerSource() -> FilmLayerSource? {
        guard let document, let layer = activeLayer, let asset = layer.asset, !layer.isGroup, layer.adjustment == nil,
              layer.liveText == nil, layer.liveShape == nil, layer.gifAnimation == nil, layer.movie == nil,
              transformEdit?.floating == nil, document.effectiveVisibleIDs.contains(layer.id) else { return nil }
        do {
            var image = try DeepLayer.flattened(asset) ?? asset.image
            if DeepLayer.isHDR(image) { image = try DeepLayer.image(image) }
            return FilmLayerSource(layerID: layer.id, name: layer.name, image: image)
        } catch { return nil }
    }

    /// Adds a render as a new layer, one undo step: over `source`'s layer, placed as it is; a render of another shape
    /// (the film edge) is fitted inside that layer's frame. With no `source` (a RAW file opened in the window), or with
    /// its layer gone since it was read, the render goes into the current document as an import does, or into a new one.
    ///
    /// Over its source the new layer takes that layer's opacity, blend mode, clipping and mask, and a selection limits
    /// it as it limits a filter, by way of the mask, so the whole render is kept. Effects stay the source's own: copied,
    /// a drop shadow would fall twice. A fitted render's mask stays where it was on the document. Over a layer that
    /// others are clipped to, it joins them, and the stack gives it that layer's mask, opacity and blend mode.
    ///
    /// The layer is 16-bit when the source or any layer of the document is, and with no source, as a RAW import's is.
    func addFilmLayer(_ image: CGImage, named name: String, from source: FilmLayerSource?) throws {
        if !isProjectBusy && !isImporting { commitTransform(); cancelCrop(); cancelLasso() }
        guard document == nil ? !isProjectBusy && !isImporting : canEditLayers else {
            throw FilmError(message: String(localized: "Finish the current edit, then add the film layer."))
        }
        let layers = document?.layers ?? []
        let usedPixels = layers.reduce(0) { total, layer in
            total + (layer.asset.map { $0.image.width * $0.image.height } ?? 0)
                + (layer.gifAnimation?.framePixels.values.reduce(0) { $0 + $1.image.width * $1.image.height } ?? 0)
        }
        guard image.width <= DocumentLimits.maxSide, image.height <= DocumentLimits.maxSide,
              image.width * image.height <= DocumentLimits.documentPixelBudget - usedPixels,
              layers.count < 10_000 else { throw ImageImportError.tooLarge }

        let sixteenBit = (source.map { $0.image.bitsPerComponent > 8 } ?? true) || layers.contains { $0.asset?.deep != nil }
        let asset: ImportedImage
        if sixteenBit {
            asset = try DeepLayer.asset(image, name: name)
        } else {
            let pixels = try DeepLayer.dithered(image)
            asset = ImportedImage(image: pixels, thumbnail: try PixelAdjust.thumbnail(of: pixels), name: name)
        }

        var layer = ImageLayer(asset: asset, origin: .zero)
        var next = layers
        if let source, let index = layers.firstIndex(where: { $0.id == source.layerID }) {
            let original = layers[index]
            let pixels = original.asset?.image ?? source.image
            // A render at another size of the same shape, give or take a rounded pixel, covers the layer exactly.
            let fitted = abs(Double(image.width) * Double(pixels.height) / Double(pixels.width) - Double(image.height)) > 1.5
            layer.transform = fitted ? Self.filmFrame(width: image.width, height: image.height, inside: original.transform,
                                                      holding: pixels) : original.transform
            layer.parentID = original.parentID
            // Applied again to a layer clipped to the source, any of these would count twice.
            let above = layers[(index + 1)...].first { $0.parentID == original.parentID }
            if original.maskSourceID == nil, above?.maskSourceID == original.id {
                layer.maskSourceID = original.id
            } else {
                layer.opacity = original.opacity
                layer.blendMode = original.blendMode
                layer.maskSourceID = original.maskSourceID
                layer.mask = original.mask
                // A 1 × 1 mask looks the same anywhere. Any other would stretch over a new shape, so it stays where it
                // was; one covering a layer that is now at another size moves to the new pixel grid.
                if let mask = original.mask, mask.asset.image.width > 1 || mask.asset.image.height > 1 {
                    if fitted {
                        layer.mask?.placement = mask.placement ?? original.transform
                    } else if mask.placement == nil, image.width != pixels.width || image.height != pixels.height {
                        layer.mask = mask.replacing(try Self.filmMask(mask, width: image.width, height: image.height))
                    }
                }
            }
            if let selection, let size = document?.size {
                guard !selection.isEmpty else { throw FilmError(message: String(localized: "The selection is empty.")) }
                layer.mask = try Self.filmMask(layer.mask, limitedTo: selection.clip(canvas: size), over: layer.transform,
                                               width: image.width, height: image.height)
            }
            next.insert(layer, at: index + 1)
        } else if let document {
            layer.transform.origin = CGPoint(x: floor(CGFloat(document.width - image.width) / 2),
                                             y: floor(CGFloat(document.height - image.height) / 2))
            layer.parentID = activeLayer?.isGroup == true ? activeLayerID : activeLayer?.parentID
            next.insert(layer, at: newLayerIndex(in: next))
        } else {
            next = [layer]
        }
        // Added in the middle of a clipping group, it joins the group.
        Self.adoptClipping(layer.id, in: &next)

        beginEdit("Film Simulation")
        defer { endEdit() }
        if document == nil {
            document = CanvasDocument(width: image.width, height: image.height, layers: next)
            viewport.fit(documentSize: document!.size)
            showsNewDocument = false
        } else {
            document?.layers = next
        }
        if let parent = layer.parentID { collapsedGroupIDs.remove(parent) }
        activeLayerID = layer.id
    }

    /// Where a render of another shape goes over a layer at `placed` holding `pixels`: stretched as that layer is,
    /// then fitted inside its box about its center, turned and flipped with it.
    private static func filmFrame(width: Int, height: Int, inside placed: LayerTransform, holding pixels: CGImage) -> LayerTransform {
        let wide = CGFloat(width) * placed.size.width / CGFloat(pixels.width)
        let tall = CGFloat(height) * placed.size.height / CGFloat(pixels.height)
        let scale = min(placed.size.width / wide, placed.size.height / tall)
        var result = placed
        result.size = CGSize(width: max(1, wide * scale), height: max(1, tall * scale))
        result.origin = CGPoint(x: placed.center.x - result.size.width / 2, y: placed.center.y - result.size.height / 2)
        return result
    }

    /// `mask`'s pixels resampled to a `width` × `height` grid.
    private static func filmMask(_ mask: LayerMask, width: Int, height: Int) throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.interpolationQuality = .high
        LayerMask.drawSmooth(mask.asset.image, in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return try LayerMask.asset(from: image)
    }

    /// A mask in the `width` × `height` grid of a layer at `transform`, showing what `mask` shows there, inside `clip` only.
    private static func filmMask(_ mask: LayerMask?, limitedTo clip: SelectionClip, over transform: LayerTransform,
                                 width: Int, height: Int) throws -> LayerMask {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(bounds)
        let toDocument = BrushRaster.pixelToDocument(transform, width: width, height: height)
        context.concatenate(toDocument.inverted())
        clip.apply(to: context)
        context.concatenate(toDocument)
        if let shown = mask?.clipImage(placement: mask?.placement, over: transform, width: width, height: height) {
            BrushRaster.draw(shown, in: bounds, mask: true, context: context)
        } else {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
        }
        guard let image = context.makeImage() else { throw ExportError.render }
        return LayerMask(asset: try LayerMask.asset(from: image), isLinked: mask?.isLinked ?? true)
    }
}
