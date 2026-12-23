import CoreGraphics
import Foundation

/// Spot Healing with Sample set to All Layers, worked out away from the main thread once the stroke ends: the spot is
/// rebuilt from the picture the layer and those below it make, and what comes out is what the layer has to hold for that
/// picture to come out healed, so an empty layer over the photo can hold the healing. What lies above isn't read: it goes
/// on showing over the healed spot once, as it did over the old.
nonisolated struct LayersHealing: @unchecked Sendable {
    /// The layers under these as one picture, which stays as it is from one stroke to the next; nil when there are none
    /// that can be kept so.
    let under: ShownComposite.Work?
    /// The layers over that picture, up to the one being healed on; and the same with that one lying over the spot alone and
    /// holding nothing yet, to see what comes out of what it holds.
    let shown: ProjectSnapshot
    let spare: ProjectSnapshot
    let layer: UUID
    /// How far past a part of the picture the layers read to work it out; nil when they take all of it.
    let margin: CGFloat?
    /// In the document, whole pixels: what the stroke covers, and that with room for the kernel's patch search.
    let spot: CGRect
    let region: CGRect
    let coverage: [BrushPatch]
    let pixelToDocument: CGAffineTransform
    /// A 16-bit layer stays one, and an empty one takes the depth of what it is healed from.
    let sixteenBit: Bool
    let mode: SpotHealingMode
    let opacity: CGFloat
    /// Through another blend mode no pixels of the layer's may give the picture wanted: it gets the healed picture itself,
    /// as in Photoshop.
    let solves: Bool
    let seed = UInt32.random(in: .min ... .max)

    /// What the layer is to be painted with at `spot`. `replacing`: in place of what it holds rather than over it, the
    /// stroke's opacity already in it.
    func patch() throws -> (image: CGImage, replacing: Bool) {
        let width = Int(region.width), height = Int(region.height)
        let composite = try part(region, of: shown, over: try below(region, sixteenBit: sixteenBit), sixteenBit: sixteenBit)
        let picture = try BrushRaster.copy(sixteenBit ? DeepLayer.dithered(composite) : composite)
        let before = try Self.part(spot, of: picture, at: region)
        try Task.checkCancellation()

        let painted = try BrushRaster.context(width: width, height: height, mask: true), hole = try BrushRaster.context(width: width, height: height, mask: true)
        painted.translateBy(x: -region.minX, y: -region.minY)
        painted.concatenate(pixelToDocument)
        for tile in coverage { BrushRaster.fill(CGColor(gray: 1, alpha: 1), coverage: tile.image, in: tile.rect, alpha: 1, context: painted) }
        guard let rgba = picture.data?.assumingMemoryBound(to: UInt8.self), let gray = painted.data?.assumingMemoryBound(to: UInt8.self),
              let marked = hole.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        // Rebuilt in full wherever the brush touched, however faintly: its coverage comes in as the patch is painted. On a
        // layer turned or scaled the patch is resampled, which reads a pixel past that.
        let map = pixelToDocument, whole = map.a == 1 && map.b == 0 && map.c == 0 && map.d == 1
        heal_hole(gray, marked, width, height, whole ? 0 : 1)
        guard spot_heal(rgba, marked, width, height, picture.bytesPerRow, 1, Int32(SpotHealingMode.allCases.firstIndex(of: mode) ?? 0), seed) == 0 else {
            throw ProjectError.tooLarge
        }
        try Task.checkCancellation()
        let healed = try Self.part(spot, of: picture, at: region)
        let isClear = try Self.isClear(healed) || Self.isClear(before)
        if solves { try fit(healed, before: isClear ? before : nil) }
        guard let patch = healed.makeImage() else { throw ExportError.render }
        return (patch, solves && isClear)
    }

    /// `healed`, the picture wanted at `spot`, turned into the pixels the layer needs for it (`heal_through_layer`), with its
    /// opacity, its mask and its folders' as they are.
    private func fit(_ healed: CGContext, before: CGContext?) throws {
        let below = try below(spot, sixteenBit: false)
        func picture(_ level: CGFloat?) throws -> CGContext {
            var images = spare.images
            if let level {
                let context = try BrushRaster.context(width: Int(spot.width), height: Int(spot.height), mask: false)
                context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
                context.fill(CGRect(origin: .zero, size: spot.size))
                guard let image = context.makeImage() else { throw ExportError.render }
                images[layer] = ImportedImage(image: image, thumbnail: image, name: "")
            }
            return try BrushRaster.copy(try part(spot, of: ProjectSnapshot(manifest: spare.manifest, images: images, masks: spare.masks),
                                                 over: below, sixteenBit: false))
        }
        let black = try picture(0), white = try picture(1), under = try before.map { _ in try picture(nil) }
        func bytes(_ context: CGContext) throws -> UnsafeMutablePointer<UInt8> {
            guard let data = context.data else { throw ExportError.render }
            return data.assumingMemoryBound(to: UInt8.self)
        }
        try withExtendedLifetime((black, white, under, before)) {
            heal_through_layer(try bytes(healed), try before.map(bytes), try bytes(black), try bytes(white), try under.map(bytes),
                               healed.width, healed.height, healed.bytesPerRow, Float(opacity))
        }
    }

    /// What has to be composited for `rect` to come out as it is in the whole picture.
    private func read(_ rect: CGRect) -> CGRect {
        let canvas = CGRect(x: 0, y: 0, width: shown.manifest.width, height: shown.manifest.height)
        return margin.map { rect.insetBy(dx: -$0, dy: -$0).integral.intersection(canvas) } ?? canvas
    }

    /// The picture the layers of `snapshot` are drawn over, as far as `rect` takes. The kept one when it is there; when
    /// it isn't, that much is composited here, unless it takes all of it: that is waited for, and there for the next stroke.
    private func below(_ rect: CGRect, sixteenBit: Bool) throws -> CGImage? {
        guard let under else { return nil }
        let read = read(rect)
        if margin == nil { under.finish() }
        if let whole = sixteenBit ? under.deep : under.image {
            guard let part = whole.cropping(to: read) else { throw ExportError.render }
            return part
        }
        guard margin != nil else { throw ExportError.render }
        return try SnapshotCompositor.composite(under.snapshot, region: read, sixteenBit: sixteenBit)
    }

    private func part(_ rect: CGRect, of snapshot: ProjectSnapshot, over below: CGImage?, sixteenBit: Bool) throws -> CGImage {
        let read = read(rect)
        let image = try SnapshotCompositor.composite(snapshot, region: read, sixteenBit: sixteenBit, over: below)
        guard read != rect else { return image }
        guard let part = image.cropping(to: rect.offsetBy(dx: -read.minX, dy: -read.minY)) else { throw ExportError.render }
        return part
    }

    private static func part(_ rect: CGRect, of context: CGContext, at region: CGRect) throws -> CGContext {
        guard let image = context.makeImage() else { throw ExportError.render }
        let part = try BrushRaster.context(width: Int(rect.width), height: Int(rect.height), mask: false)
        BrushRaster.draw(image, in: region.offsetBy(dx: -rect.minX, dy: -rect.minY), mask: false, context: part)
        return part
    }

    /// Whether any of it isn't opaque.
    private static func isClear(_ context: CGContext) throws -> Bool {
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        return withExtendedLifetime(context) { (0..<context.width * context.height).contains { data[$0 * 4 + 3] != 255 } }
    }
}

extension CanvasDocument {
    /// The layers without those drawn over the last of `ids`: what these lie on, and themselves. Nil when none of them
    /// shows.
    func layers(through ids: Set<UUID>) -> [ImageLayer]? {
        let drawn = hierarchy.drawn
        guard let top = drawn.lastIndex(where: ids.contains) else { return nil }
        let above = Set(drawn[(top + 1)...])
        return layers.filter { !above.contains($0.id) }
    }

    /// `layers(through:)` one layer in two: `under`, whose picture can be kept and any part of it taken for that part of the
    /// whole, and `over`, drawn over it with every part anew. `margin`: how far past a part of the picture they read; nil
    /// when they take all of it.
    func layersToHeal(on id: UUID) -> (under: [ImageLayer], over: [ImageLayer], margin: CGFloat?)? {
        guard var layers = layers(through: [id]), let own = layers.firstIndex(where: { $0.id == id }) else { return nil }
        // Its effects are drawn round whatever it holds, the healing too: not to be healed into it as well.
        layers[own].effects = nil
        let byID = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        let drawn = hierarchy.drawn.filter { byID[$0] != nil }, place = Dictionary(uniqueKeysWithValues: drawn.enumerated().map { ($1, $0) })
        let adjustments = drawn.map { byID[$0]?.drawnAdjustment }
        let reach = adjustments.reduce(0) { $0 + ($1?.samplingMargin ?? 0) }
        // A Vignette frames what it is worked out on, which has to be the canvas.
        let margin = reach >= max(size.width, size.height) || adjustments.contains { $0?.kind == .vignette } ? nil : reach
        var split = drawn.count - 1
        if margin != nil, let first = adjustments.firstIndex(where: { $0.map { !$0.kind.comesOutAlikeInParts } ?? false }) { split = min(split, first) }
        /// The layers whose coverage `id` is drawn through, itself first.
        func sources(_ id: UUID) -> [UUID] {
            var chain = [id]
            while let next = byID[chain.last!]?.maskSourceID, byID[next] != nil, !chain.contains(next) { chain.append(next) }
            return chain
        }
        // Drawn through one another, clipped or linked, layers aren't parted.
        var moved = true
        while moved {
            moved = false
            for (index, id) in drawn.enumerated() {
                let lowest = sources(id).compactMap { place[$0] }
                guard let low = lowest.min(), let high = lowest.max(), min(low, index) < split, max(high, index) >= split else { continue }
                split = min(low, index)
                moved = true
            }
        }
        func part(_ ids: ArraySlice<UUID>) -> [ImageLayer] {
            let kept = Set(ids.flatMap(sources))
            return layers.filter { $0.isGroup || kept.contains($0.id) }
        }
        return (split > 0 ? part(drawn[..<split]) : [], part(drawn[split...]), margin)
    }
}

nonisolated private extension AdjustmentKind {
    /// Worked out on part of the picture, that part comes out byte for byte as in the whole. The blurs, rounding on their
    /// way, may be a level off.
    var comesOutAlikeInParts: Bool { isPerPixel || self == .grain || self == .addNoise }
}

/// Spot Healing's work on the pixels of the layer painted alone.
nonisolated struct LayerHealing: @unchecked Sendable {
    let raster: RasterSnapshot?
    let source: CGImage?
    /// In the stroke's grid: where the layer's pixels lie, what the stroke covers, and that with room for the patch search.
    let sourceRect: CGRect
    let painted: CGRect
    let region: CGRect
    let coverage: [BrushPatch]
    let mode: SpotHealingMode
    let opacity: CGFloat
    let seed = UInt32.random(in: .min ... .max)

    /// The painted area rebuilt from nearby texture (`HealPixels.c`), with the rest of `region` as it was. Nil when the layer
    /// is empty under the stroke and healing left it so.
    func patch() throws -> CGImage? {
        let width = Int(region.width), height = Int(region.height)
        let pixels = try BrushRaster.context(width: width, height: height, mask: false)
        let placed = sourceRect.offsetBy(dx: -region.minX, dy: -region.minY)
        if let raster { raster.draw(in: placed, context: pixels) }
        else if let source { BrushRaster.draw(source, in: placed, mask: false, context: pixels) }
        let painting = try BrushRaster.context(width: width, height: height, mask: true)
        for tile in coverage { BrushRaster.draw(tile.image, in: tile.rect.offsetBy(dx: -region.minX, dy: -region.minY), mask: true, context: painting) }
        try Task.checkCancellation()
        guard let rgba = pixels.data, let gray = painting.data else { throw ExportError.render }
        // Whether any of the painted box shows.
        func shows() -> Bool {
            let box = painted.intersection(region)
            guard !box.isEmpty else { return false }
            var edges = [Int](repeating: 0, count: 4)
            let start = Int(box.minY - region.minY) * pixels.bytesPerRow + Int(box.minX - region.minX) * 4
            brush_alpha_bounds(rgba.assumingMemoryBound(to: UInt8.self) + start, Int(box.width), Int(box.height), pixels.bytesPerRow, &edges)
            return edges[2] > edges[0]
        }
        let had = shows()
        guard spot_heal(rgba.assumingMemoryBound(to: UInt8.self), gray.assumingMemoryBound(to: UInt8.self), width, height, pixels.bytesPerRow,
                        Float(opacity), Int32(SpotHealingMode.allCases.firstIndex(of: mode) ?? 0), seed) == 0 else { throw ProjectError.tooLarge }
        try Task.checkCancellation()
        guard had || shows() else { return nil }
        guard let healed = pixels.makeImage() else { throw ExportError.render }
        return healed
    }
}
