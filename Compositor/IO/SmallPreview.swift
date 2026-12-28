import CoreGraphics
import Foundation

nonisolated extension QuickLookImages {
    /// Where a project keeps its preview.
    static let path = "QuickLook/Preview.jpg"
}

extension ImageExporter {
    /// For the pictures nobody waits for: `shared` stays free for exports.
    static let previews = ImageExporter()

    /// The Space-bar preview made small from the start: the layers that show are shrunk first and the small document
    /// flattened, in a fraction of the time and memory. What a filter does from pixel to pixel comes out a little different,
    /// which at this size doesn't show. Nil for a canvas that is a sliver, or when it can't be drawn.
    func smallQuickLookImages(_ snapshot: ProjectSnapshot) async -> QuickLookImages? {
        let manifest = snapshot.manifest, longest = max(manifest.width, manifest.height)
        guard min(manifest.width, manifest.height) * 32 >= longest else { return nil }
        let scale = min(1, 1024 / CGFloat(longest))
        do {
            let size = ImageSizeOptions(width: max(1, Int((CGFloat(manifest.width) * scale).rounded())),
                                        height: max(1, Int((CGFloat(manifest.height) * scale).rounded())), resolution: manifest.resolution ?? 72)
            let less = try Self.shrunk(snapshot, scale: scale), resized = try await ImageResizer().resize(less, to: size)
            let image = try SnapshotCompositor.shown(Self.withEffects(of: snapshot, shrunk: less, in: resized), cores: max(1, ProcessInfo.processInfo.activeProcessorCount / 4))
            return QuickLookImages(preview: try scaledJPEG(image, longSide: 1024))
        } catch { return nil }
    }

    /// `snapshot` with only the layers its picture takes, each in the same place with about as many pixels as it has at
    /// `scale`. Shrunk here rather than by `LayerRenderer`, which keeps what it shrinks for the next time it's drawn.
    private static func shrunk(_ snapshot: ProjectSnapshot, scale: CGFloat) throws -> ProjectSnapshot {
        let layers = snapshot.manifest.layers
        // A clipped layer needs its base, shown or not.
        let used = Set(LayerHierarchy.visibleLayers(layers).map(\.id)).union(layers.compactMap(\.maskSourceID))
        var manifest = snapshot.manifest
        manifest.layers = layers.filter { $0.isGroup == true || used.contains($0.id) }
        var images: [UUID: ImportedImage] = [:], masks: [UUID: ImportedImage] = [:]
        for layer in manifest.layers {
            try Task.checkCancellation()
            images[layer.id] = try snapshot.images[layer.id].map { try shrunk($0, over: layer.transform.size, scale: scale) }
            masks[layer.id] = try snapshot.masks[layer.id].map { try shrunk($0, over: (layer.maskPlacement ?? layer.transform).size, scale: scale) }
        }
        return ProjectSnapshot(manifest: manifest, images: images, masks: masks)
    }

    /// `small` with the layers that have effects on their own pixels and in their own box, scaled, turned and flipped, as they
    /// are in the document: the effects are drawn on those pixels, and go along.
    private static func withEffects(of snapshot: ProjectSnapshot, shrunk: ProjectSnapshot, in small: ProjectSnapshot) -> ProjectSnapshot {
        var manifest = small.manifest, images = small.images, masks = small.masks
        let sx = CGFloat(small.manifest.width) / CGFloat(snapshot.manifest.width), sy = CGFloat(small.manifest.height) / CGFloat(snapshot.manifest.height)
        for (index, layer) in shrunk.manifest.layers.enumerated() {
            guard let effects = layer.effects, !effects.visible.isEmpty, let full = snapshot.images[layer.id], let less = shrunk.images[layer.id] else { continue }
            var box = layer.transform
            box.size = CGSize(width: box.size.width * sx, height: box.size.height * sy)
            box.origin = CGPoint(x: layer.transform.center.x * sx - box.size.width / 2, y: layer.transform.center.y * sy - box.size.height / 2)
            manifest.layers[index].transform = box
            manifest.layers[index].effects = effects.scaled(by: CGFloat(less.image.width) / CGFloat(full.image.width))
            images[layer.id] = less
            masks[layer.id] = shrunk.masks[layer.id]
        }
        return ProjectSnapshot(manifest: manifest, images: images, masks: masks)
    }

    private static func shrunk(_ asset: ImportedImage, over size: CGSize, scale: CGFloat) throws -> ImportedImage {
        let full = CGSize(width: asset.image.width, height: asset.image.height)
        let share = min(1, scale * max(size.width / full.width, size.height / full.height))
        guard share < 1 || asset.raster != nil else { return asset }
        return try autoreleasepool {
            let width = max(1, Int((full.width * share).rounded(.up))), height = max(1, Int((full.height * share).rounded(.up)))
            func draw(_ image: CGImage, in context: CGContext) throws -> CGImage {
                context.interpolationQuality = .high
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                guard let small = context.makeImage() else { throw ExportError.render }
                return small
            }
            if let deep = try DeepLayer.flattened(asset) {
                return try DeepLayer.asset(try draw(deep, in: try DeepLayer.context(width: width, height: height, hdr: DeepLayer.isHDR(deep))), name: asset.name)
            }
            var image = asset.image
            // A painted layer's pieces are drawn together for this alone: reading its `image` would leave the whole grid in
            // memory for as long as it's the document's.
            if let raster = asset.raster, !raster.hasMaterializedPixels {
                let whole = try BrushRaster.context(width: raster.width, height: raster.height, mask: raster.isMask)
                raster.draw(in: CGRect(origin: .zero, size: full), context: whole)
                guard let drawn = whole.makeImage() else { throw ExportError.render }
                image = drawn
            }
            let small = try draw(image, in: try BrushRaster.context(width: width, height: height, mask: image.colorSpace?.model == .monochrome))
            return ImportedImage(image: small, thumbnail: asset.thumbnail, name: asset.name)
        }
    }
}
