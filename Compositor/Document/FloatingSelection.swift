import AppKit

/// Cmd-T with a selection: the selected pixels float on a temporary layer, edited with the
/// normal transform handles, then merge back into their layer. The whole thing is one
/// "Transform Selection" undo step; Escape restores the document exactly.
struct FloatingTransform {
    let sourceID: UUID
    let before: CanvasDocument
    let beforeActive: UUID?
    let original: LayerTransform
    let pixelSize: CGSize
}

extension EditorSession {
    var canTransformSelection: Bool {
        guard !transformPhase.isActive, canEditPixels, !isMaskSelected, let selection, !selection.isEmpty,
              activeLayer?.asset != nil else { return false }
        return true
    }

    /// A selection over one plain image layer, its pixels the target: the Move tool then works on the selected pixels,
    /// not on the layer, as Photoshop's does. Live text and shapes, movies and animations still move whole — cutting
    /// pixels out of one would make plain pixels of it.
    var selectionIsOfPlainPixels: Bool {
        guard transformEdit == nil, !isMaskSelected, selectedLayerIDs.count == 1, let layer = activeLayer, layer.asset != nil,
              !layer.isGroup, layer.adjustment == nil, layer.liveText == nil, layer.liveShape == nil, layer.movie == nil,
              layer.gifAnimation == nil, document?.effectiveVisibleIDs.contains(layer.id) == true else { return false }
        return displayedSelection?.isEmpty == false
    }

    /// Whether a drag or an arrow key with the Move tool would move the selected pixels now.
    var canMoveSelectedPixels: Bool { canTransformSelection && selectionIsOfPlainPixels }

    /// The box the Move tool draws round such a selection: round the selected pixels — what Cmd-T would lift — not round
    /// their layer, as Photoshop's transform controls go round a selection. While a drag moves them, round where they
    /// are now.
    var selectionTransformBox: LayerTransform? {
        guard selectionIsOfPlainPixels, let region = copyRegion(of: displayedSelection) else { return nil }
        return LayerTransform(origin: region.origin, size: region.size)
    }

    /// Cmd-T: transforms the selected pixels when there is a selection, else the layer.
    func transformCommand() {
        if canTransformSelection { Task { await beginSelectionTransform() } }
        else { beginTransform() }
    }

    func beginSelectionTransform() async {
        guard canTransformSelection, let document, let source = activeLayer else { NSSound.beep(); return }
        let lifted: (image: CGImage, region: CGRect)
        do {
            // A 16-bit layer's selection lifts at 16 bits, into a 16-bit floating layer.
            guard let pixels = try renderSelectedPixels(from: source, mask: false, sixteenBit: source.asset?.deep != nil) else {
                NSSound.beep(); return
            }
            lifted = pixels
        } catch { brushError = error.localizedDescription; return }
        let before = settledDocument ?? document, beforeActive = activeLayerID
        // Outer edit: closed by commitTransform (merge) or cancelTransform (restore).
        beginEdit("Transform Selection")
        await clearSelectedPixels()
        let asset = lifted.image.bitsPerComponent > 8
            ? try? DeepLayer.asset(lifted.image, name: "Floating Selection")
            : (try? PixelInvert.thumbnail(of: lifted.image)).map { ImportedImage(image: lifted.image, thumbnail: $0, name: "Floating Selection") }
        guard let index = self.document?.layers.firstIndex(where: { $0.id == source.id }), let asset else {
            replaceDocument(with: before)
            endEdit()
            return
        }
        var floating = ImageLayer(asset: asset, origin: lifted.region.origin)
        floating.name = String(localized: "Floating Selection")
        floating.parentID = source.parentID
        floating.opacity = source.opacity
        floating.blendMode = source.blendMode
        self.document?.layers.insert(floating, at: index + 1)
        activeLayerID = floating.id
        tool = .move
        transformEdit = TransformEdit(layerID: floating.id, draft: floating.transform, persistent: true,
            floating: FloatingTransform(sourceID: source.id, before: before, beforeActive: beforeActive,
                                        original: floating.transform, pixelSize: lifted.region.size))
    }

    /// Maps the original selection to where the floating pixels are now.
    func floatingSelectionTransform(_ edit: TransformEdit) -> CGAffineTransform? {
        guard let floating = edit.floating else { return nil }
        let width = Int(floating.pixelSize.width), height = Int(floating.pixelSize.height)
        return BrushRaster.pixelToDocument(floating.original, width: width, height: height).inverted()
            .concatenating(BrushRaster.pixelToDocument(edit.draft, width: width, height: height))
    }

    /// Composites the transformed pixels back into their layer, moves the selection with
    /// them, and closes the undo step. Synchronous so tool/layer switches and Save can call it.
    func mergeFloatingTransform(_ edit: TransformEdit, _ floating: FloatingTransform) {
        defer { endEdit() }
        do {
            guard edit.draft.isValid, let layers = document?.layers,
                  let floatingAsset = layers.first(where: { $0.id == edit.layerID })?.asset,
                  case let pixels = try DeepLayer.flattened(floatingAsset) ?? floatingAsset.image,
                  let source = layers.first(where: { $0.id == floating.sourceID }) else { throw ProjectError.invalid }
            // A selection bent by the mesh, or distorted, is warped into its new shape first, then merged like any other.
            let mesh = edit.mesh.flatMap { $0.changed ? $0 : nil }
            let placed: (image: CGImage, transform: LayerTransform)
            if let mesh {
                let warped = try DistortWarp.trim(try mesh.warp(pixels, transform: edit.draft, mask: false, limit: nil,
                                                                deep: pixels.bitsPerComponent > 8))
                placed = (warped.image, warped.transform)
            } else if let corners = edit.corners {
                let warped = try DistortWarp.warpTrimmed(pixels, transform: edit.draft, corners: corners,
                                                         sixteenBit: pixels.bitsPerComponent > 8)
                placed = (warped.image, warped.transform)
            } else {
                placed = (pixels, edit.draft)
            }
            let merged = try FloatingMerge.merge(placed.image, transform: placed.transform, into: pixelEditingLayer(for: source))
            let edited = try layerByEditingPixels(source, asset: merged.asset, transform: merged.transform, mask: merged.mask)
            let moved: DocumentSelection?
            if let mesh {
                let placement = BrushRaster.pixelToDocument(floating.original, width: Int(floating.pixelSize.width),
                                                             height: Int(floating.pixelSize.height))
                moved = selection.flatMap { selection in
                    mesh.mapPath(selection.path, pixelToDocument: placement, pixelSize: floating.pixelSize, transform: edit.draft)
                        .map { DocumentSelection(path: $0, antialiased: selection.antialiased, feather: selection.feather) }
                }
            } else if let corners = edit.corners {
                let placement = BrushRaster.pixelToDocument(floating.original, width: Int(floating.pixelSize.width),
                                                             height: Int(floating.pixelSize.height))
                moved = selection.flatMap { selection in
                    DistortWarp.mapPath(selection.path, pixelToDocument: placement, pixelSize: floating.pixelSize,
                                        transform: edit.draft, corners: corners)
                        .map { DocumentSelection(path: $0, antialiased: selection.antialiased, feather: selection.feather) }
                }
            } else {
                moved = floatingSelectionTransform(edit).flatMap { transform -> DocumentSelection? in
                    var matrix = transform
                    guard let selection, let path = selection.path.copy(using: &matrix) else { return nil }
                    return DocumentSelection(path: path, antialiased: selection.antialiased, feather: selection.feather)
                }
            }
            document?.layers.removeAll { $0.id == edit.layerID }
            guard let index = document?.layers.firstIndex(where: { $0.id == source.id }) else { throw ProjectError.invalid }
            document?.layers[index] = edited
            document?.selection = moved
            activeLayerID = source.id
        } catch {
            replaceDocument(with: floating.before)
            activeLayerID = floating.beforeActive
            brushError = error.localizedDescription
        }
    }

    func cancelFloatingTransform(_ floating: FloatingTransform) {
        replaceDocument(with: floating.before)
        activeLayerID = floating.beforeActive
        endEdit()
    }
}

nonisolated enum FloatingMerge {
    /// Draws the floating pixels (with their transform) onto the source layer's own pixel
    /// grid, growing the layer where they now extend past it. A mask grows with it, revealing
    /// the new area.
    static func merge(_ pixels: CGImage, transform: LayerTransform, into source: ImageLayer)
        throws -> (asset: ImportedImage, transform: LayerTransform, mask: LayerMask?) {
        guard let sourceAsset = source.asset else { throw ProjectError.invalid }
        // A 16-bit layer, or 16-bit pixels going in, merge at 16 bits and leave a 16-bit layer (`DeepLayer`).
        let sourceDeep = try DeepLayer.flattened(sourceAsset)
        let sixteenBit = sourceDeep != nil || pixels.bitsPerComponent > 8
        let sourceImage = sourceDeep ?? sourceAsset.image
        let width = sourceImage.width, height = sourceImage.height
        let toDocument = BrushRaster.pixelToDocument(source.transform, width: width, height: height)
        let toPixels = toDocument.inverted()
        let floatingBounds = CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height)
            .applying(BrushRaster.pixelToDocument(transform, width: pixels.width, height: pixels.height)).applying(toPixels)
        let original = CGRect(x: 0, y: 0, width: width, height: height)
        let extent = original.union(floatingBounds).integral
        guard extent.width <= DocumentLimits.maxSideExtent, extent.height <= DocumentLimits.maxSideExtent, extent.width * extent.height <= DocumentLimits.maxSurfaceExtent
        else { throw ProjectError.tooLarge }
        // An HDR layer, or HDR pixels going in, keep light brighter than white.
        let hdr = sourceDeep.map(DeepLayer.isHDR) == true || DeepLayer.isHDR(pixels)
        let context = sixteenBit ? try DeepLayer.context(width: Int(extent.width), height: Int(extent.height), hdr: hdr)
                                 : try BrushRaster.context(width: Int(extent.width), height: Int(extent.height), mask: false)
        let placed = original.offsetBy(dx: -extent.minX, dy: -extent.minY)
        BrushRaster.draw(sourceImage, in: placed, mask: false, context: context)
        context.saveGState()
        context.translateBy(x: -extent.minX, y: -extent.minY)
        context.concatenate(toPixels)
        LayerRenderer.draw(pixels, transform: transform, center: transform.center, in: context)
        context.restoreGState()
        guard let image = context.makeImage() else { throw ExportError.render }
        let asset = sixteenBit ? try DeepLayer.asset(image, name: source.name)
                               : ImportedImage(image: image, thumbnail: try PixelInvert.thumbnail(of: image), name: source.name)
        var merged = source.transform
        merged.size = CGSize(width: extent.width * source.size.width / CGFloat(width),
                             height: extent.height * source.size.height / CGFloat(height))
        let center = CGPoint(x: extent.midX, y: extent.midY).applying(toDocument)
        merged.origin = CGPoint(x: center.x - merged.size.width / 2, y: center.y - merged.size.height / 2)
        var mask = source.mask
        if let current = source.mask, current.placement == nil, extent != original {
            let grown = try BrushRaster.context(width: Int(extent.width), height: Int(extent.height), mask: true)
            grown.setFillColor(gray: 1, alpha: 1)
            grown.fill(CGRect(origin: .zero, size: extent.size))
            BrushRaster.draw(current.asset.image, in: placed, mask: true, context: grown)
            guard let maskImage = grown.makeImage() else { throw ExportError.render }
            mask = current.replacing(try LayerMask.asset(from: maskImage))
        }
        return (asset, merged, mask)
    }
}
