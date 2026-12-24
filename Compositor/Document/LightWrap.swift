import CoreGraphics
import CoreImage

/// Filter › Light Wrap: how much of the light behind a cut-out spills onto its edges, and how far in, each 0–100.
nonisolated struct LightWrapSettings: Equatable, Sendable {
    var amount: Double = 50
    var width: Double = 30

    var isIdentity: Bool { amount == 0 }

    var normalized: Self {
        var result = self
        result.amount = ImageAdjustmentPixels.clamp(amount, 0...100, 50)
        result.width = ImageAdjustmentPixels.clamp(width, 0...100, 30)
        return result
    }
}

/// What Light Wrap reads of the picture round the layer: everything beneath it, whose light spills onto it, and the
/// layer's own shape as it shows, with its mask, its folders' and what it's clipped to. Drawn away from the main thread
/// when first asked for, and kept while the panel is open so a slider only spreads the light again.
nonisolated final class LightWrapBackdrop: @unchecked Sendable {
    /// Both cover the whole canvas, no larger than `limit` on the longer side: the light is blurred far wider than that.
    struct Pictures: @unchecked Sendable {
        let light: CGImage
        let shape: CGImage
        /// The canvas, in the document.
        let canvas: CGSize
    }
    static let limit: CGFloat = 2048

    private let lock = NSLock()
    private let make: () throws -> Pictures
    private var made: Pictures?

    init(_ make: @escaping @Sendable () throws -> Pictures) { self.make = make }

    /// `beneath`: the layers under the one being lit. `layer`: that layer alone, solid, with those in `masking` there only
    /// for it to be clipped to.
    convenience init(beneath: ProjectSnapshot, layer: ProjectSnapshot, masking: Set<UUID>) {
        self.init {
            try autoreleasepool {
                Pictures(light: try Self.small(try SnapshotCompositor.shown(beneath)),
                         shape: try Self.small(try SnapshotCompositor.composite(layer, masking: masking)),
                         canvas: CGSize(width: beneath.manifest.width, height: beneath.manifest.height))
            }
        }
    }

    func pictures() throws -> Pictures {
        lock.lock(); defer { lock.unlock() }
        if let made { return made }
        let pictures = try make()
        made = pictures
        return pictures
    }

    private static func small(_ image: CGImage) throws -> CGImage {
        let scale = limit / CGFloat(max(image.width, image.height))
        guard scale < 1 else { return image }
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: CGFloat(height)); context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let small = context.makeImage() else { throw ExportError.render }
        return small
    }
}

/// Light Wrap as compositors do it for a subject shot against a screen: the light of the background right behind each
/// edge, blurred, laid over the edge from outside, bright where the background is bright and nothing where it's dark. So a
/// cut-out stands in the light of its new place instead of being pasted on top of it.
nonisolated enum LightWrapping {
    /// How far in the light reaches, as a share of the canvas's longer side, from Width 0 to 100.
    static func widthShare(_ width: Double) -> Double { 0.001 + width / 100 * 0.019 }
    /// How much of the background's light an edge takes at Amount 100.
    static let fullAmount: Double = 2.4

    /// `image`, a layer's pixels lying on the document as `mapping` says (rows top-down), with the light behind it.
    static func apply(to image: CIImage, mapping: CGAffineTransform, backdrop: LightWrapBackdrop, settings: LightWrapSettings) throws -> CIImage {
        let settings = settings.normalized
        guard !settings.isIdentity else { return image }
        let pictures = try backdrop.pictures(), extent = image.extent
        // As they are, not converted: the canvas's colors are the layer's.
        let raw: [CIImageOption: Any] = [.colorSpace: NSNull()]
        let light = CIImage(cgImage: pictures.light, options: raw), shape = CIImage(cgImage: pictures.shape, options: raw)
        let page = light.extent, spread = max(0.5, max(page.width, page.height) * widthShare(settings.width))
        func blurred(_ image: CIImage, _ sigma: CGFloat) -> CIImage { image.applyingGaussianBlur(sigma: sigma).cropped(to: page) }
        // Past the canvas there's neither light nor outside: a subject cut off by the picture's edge isn't lit along it.
        let around = try MetalGlow.around(light, shape: shape)
        let behind = blurred(try MetalGlow.linear(light), spread * 1.5)
        // From the pictures' pixels to the document, then to the layer's; Core Image's rows run up.
        let toLayer = CGAffineTransform(translationX: 0, y: page.height).scaledBy(x: 1, y: -1)
            .concatenating(CGAffineTransform(scaleX: pictures.canvas.width / page.width, y: pictures.canvas.height / page.height))
            .concatenating(mapping.inverted())
            .concatenating(CGAffineTransform(scaleX: 1, y: -1)).concatenating(CGAffineTransform(translationX: 0, y: extent.height))
        let spill = try MetalGlow.spill(behind, over: shape, near: blurred(around, spread), far: blurred(around, spread * 3),
                                        amount: settings.amount / 100 * fullAmount)
        return try MetalGlow.wrap(image, in: spill.transformed(by: toLayer).composited(over: CIImage(color: .clear)).cropped(to: extent))
    }
}

extension EditorSession {
    /// What Light Wrap reads for the layer `id`, or nil with nothing showing beneath it.
    func lightWrapBackdrop(for id: UUID) -> LightWrapBackdrop? {
        guard let document, !visiblePixelLayers(beneath: id, in: document).isEmpty, let beneath = snapshot(under: id),
              let layer = document.layers.first(where: { $0.id == id }) else { return nil }
        // The layer with its folders, solid, and what it is clipped to: how much of it shows, not how it's blended.
        var kept = [layer], masking = Set<UUID>()
        func add(_ next: UUID?) {
            guard let next, !kept.contains(where: { $0.id == next }), let found = document.layers.first(where: { $0.id == next }) else { return }
            kept.append(found)
            if !found.isGroup { masking.insert(next) }
            add(found.parentID); add(found.maskSourceID)
        }
        add(layer.parentID); add(layer.maskSourceID)
        let ids = Set(kept.map(\.id))
        let shown = document.layers.filter { ids.contains($0.id) }.map { layer -> ImageLayer in
            var copy = layer
            copy.opacity = 1; copy.blendMode = .normal; copy.effects = nil
            return copy
        }
        guard let alone = shownSnapshot(of: shown) else { return nil }
        return LightWrapBackdrop(beneath: beneath, layer: alone, masking: masking)
    }
}
