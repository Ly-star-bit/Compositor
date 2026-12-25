import CoreGraphics
import Foundation

extension EditorSession {
    /// Whether the canvas shows an edit that `scopePicture` can't draw: a stroke, moved pixels, a gradient, text or a shape
    /// not there yet, a layer being bent.
    var hasEditOnlyOnCanvas: Bool {
        brushStroke != nil || warpStroke != nil || pixelMove != nil || gradientEdit != nil || textDraft != nil || shapeDraft != nil
            || transformEdit?.corners != nil || transformEdit?.mesh != nil
    }

    /// The document as the scopes count it: without the layers a panel shows its result in, over red, black or white.
    var scopeDocument: CanvasDocument? {
        let views = viewLayerIDs
        guard !views.isEmpty, var document else { return document }
        document.layers.removeAll { views.contains($0.id) }
        document.compareHidden = []
        return document
    }

    /// The whole picture for the scopes to measure, no larger than `side` on its longest side: a 40-megapixel document costs a
    /// thumbnail's worth of drawing, and a histogram cannot tell the difference.
    func scopePicture(side: CGFloat = 1024) -> CGImage? {
        guard let document = scopeDocument, document.size.width > 0, document.size.height > 0 else { return nil }
        let scale = min(1, side / max(document.size.width, document.size.height))
        let width = max(1, Int((document.size.width * scale).rounded()))
        let height = max(1, Int((document.size.height * scale).rounded()))
        let deep = deepLayers(of: document, scale: scale), hdr = deep.values.contains(where: DeepLayer.isHDR)
        guard let context = deep.isEmpty ? try? BrushRaster.context(width: width, height: height, mask: false)
            : try? DeepLayer.context(width: width, height: height, hdr: hdr) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // What the canvas shows, previews included: a Levels or filter being dragged moves the histogram with it. What Camera
        // Raw's panel paints over its preview isn't in the picture.
        filterEdit?.drawsUnpainted = true
        drawLiveComposite(document, in: context, sixteenBit: !deep.isEmpty, hdr: hdr, previews: true, deep: deep)
        filterEdit?.drawsUnpainted = false
        guard let image = context.makeImage() else { return nil }
        return deep.isEmpty ? image : try? DeepLayer.dithered(image)
    }

    /// The 16-bit and HDR layers an adjustment is drawn over, at their full depth, as the canvas draws them
    /// (`EditorCanvas.gpuLayers`): turned down, light brighter than white comes into the scopes too. Each about as large as it
    /// lands at `scale`, and kept until it's another one.
    private func deepLayers(of document: CanvasDocument, scale: CGFloat) -> [UUID: CGImage] {
        let layers = document.renderLayers, before = scopeCopies
        scopeCopies = [:]
        var result: [UUID: CGImage] = [:]
        for layer in layers[..<(layers.lastIndex { $0.adjustment != nil } ?? 0)] where layer.effects?.visible.isEmpty != false {
            guard let asset = displayedAsset(for: layer, onCanvas: true), asset.deep != nil, colorPreviewImage(for: layer.id) == nil,
                  let full = DeepLayer.canvasImage(asset) else { continue }
            let shown = displayedTransform(for: layer).size.width * scale / CGFloat(full.width)
            guard DownsampleCache.level(for: shown) > 0 else { result[layer.id] = full; continue }
            let width = Int((CGFloat(full.width) * shown).rounded(.up)), height = max(1, Int((CGFloat(full.height) * shown).rounded(.up)))
            if let kept = before[layer.id], kept.source === asset.image, kept.image.width == width {
                scopeCopies[layer.id] = kept
            } else if let context = try? DeepLayer.context(width: width, height: height, hdr: asset.isHDR) {
                context.interpolationQuality = .high
                BrushRaster.draw(full, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
                scopeCopies[layer.id] = context.makeImage().map { ScopeCopy(source: asset.image, image: $0) }
            }
            result[layer.id] = scopeCopies[layer.id]?.image
        }
        return result
    }
    /// A small copy of a layer's 16-bit or HDR pixels, and the 8-bit ones it goes with.
    struct ScopeCopy {
        weak var source: CGImage?
        let image: CGImage
    }
}
