import CoreGraphics
import Foundation

/// A photo as a retouch is made from it: its own pixels, with what was healed on layers of their own right above it laid
/// over them, so a smoothed or blurred copy over those layers has the healing in it. Pixels only are worked out off the main
/// thread; with nothing healed that way they are the photo's own pictures, untouched.
nonisolated struct HealedPhoto: @unchecked Sendable {
    nonisolated struct Healing {
        let id: UUID
        let asset: ImportedImage
        let transform: LayerTransform
        let opacity: Double
        let mask: LayerMask?
        /// Clipped to the photo: nothing of it shows past the photo's own pixels.
        let isClipped: Bool
    }
    let id: UUID
    let asset: ImportedImage
    let transform: LayerTransform
    /// Bottom to top.
    let healing: [Healing]

    /// Nil for a layer without pixels.
    @MainActor init?(_ photo: ImageLayer, in layers: [ImageLayer]) {
        guard let asset = photo.asset else { return nil }
        id = photo.id
        self.asset = asset
        transform = photo.transform
        healing = Self.healingLayers(on: photo, in: layers).compactMap { layer in
            layer.asset.map { Healing(id: layer.id, asset: $0, transform: layer.transform, opacity: layer.opacity, mask: layer.mask?.isEnabled == true ? layer.mask : nil, isClipped: layer.maskSourceID != nil) }
        }
    }

    /// The layer a retouch goes above: the last healed on, or the photo.
    var top: UUID { healing.last?.id ?? id }

    /// The photo's 8-bit pixels, and its 16-bit ones where it has them. An HDR photo is worked on as its 8-bit copy.
    func pixels() throws -> (image: CGImage, deep: CGImage?) {
        let wide = try DeepLayer.flattened(asset).flatMap { DeepLayer.isHDR($0) ? nil : $0 }
        guard !healing.isEmpty else { return (asset.image, wide) }
        return try autoreleasepool {
            let context = try wide.map(DeepLayer.canonical) ?? BrushRaster.copy(asset.image)
            let toPhoto = BrushRaster.pixelToDocument(transform, width: context.width, height: context.height).inverted()
            for layer in healing { try draw(layer, toPhoto: toPhoto, sixteenBit: wide != nil, in: context) }
            guard let healed = context.makeImage() else { throw ExportError.render }
            return wide == nil ? (healed, nil) : (try DeepLayer.dithered(healed), healed)
        }
    }

    private func draw(_ layer: Healing, toPhoto: CGAffineTransform, sixteenBit: Bool, in context: CGContext) throws {
        let image = sixteenBit ? try DeepLayer.flattened(layer.asset) ?? layer.asset.image : layer.asset.image
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let place = BrushRaster.pixelToDocument(layer.transform, width: image.width, height: image.height).concatenating(toPhoto)
        /// Pixel on pixel, as healed over a photo at its own size, mirrored or not, they are taken as they are.
        func isWhole(_ value: CGFloat) -> Bool { abs(value - value.rounded()) < 0.001 }
        let isStraight = abs(abs(place.a) - 1) < 0.00001 && abs(abs(place.d) - 1) < 0.00001 && abs(place.b) < 0.00001 && abs(place.c) < 0.00001
            && isWhole(place.tx) && isWhole(place.ty)
        context.saveGState()
        context.concatenate(isStraight ? CGAffineTransform(a: place.a.rounded(), b: 0, c: 0, d: place.d.rounded(), tx: place.tx.rounded(), ty: place.ty.rounded()) : place)
        context.setAlpha(layer.opacity)
        context.setBlendMode(layer.isClipped ? .sourceAtop : .normal)
        context.interpolationQuality = isStraight ? .none : .high
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        if let mask = layer.mask?.clipImage(placement: layer.mask?.placement, over: layer.transform, width: image.width, height: image.height) {
            context.clip(to: bounds, mask: mask)
        }
        context.draw(image, in: bounds)
        context.restoreGState()
    }

    // MARK: What was healed

    /// The layers known to be healing: Spot Healing or Clone Stamp began on them while they were empty, or worked on them while
    /// they were healing already. For this run of the app only: in a project opened again they are known by how they look.
    @MainActor private static var known: Set<UUID> = []

    @MainActor static func isHealed(_ layer: ImageLayer) { known.insert(layer.id) }

    /// Whether `layer`, over `photo` in the same folder, is the photo patched, and not a picture of its own, a person cut out or
    /// a logo. What is healed along the edge of someone cut out is partly beside them.
    @MainActor static func isHealing(_ layer: ImageLayer, on photo: ImageLayer) -> Bool {
        let cover = PhotoCover.of(layer, on: photo)
        return cover.isAlike || known.contains(layer.id) && cover.isPartlyOver && cover.share < 0.5
    }

    /// The layers healed on right above `photo`, bottom to top, shown as they are. The first layer that is anything else ends
    /// them, a retouch's folder or a logo; a hidden or an empty one is passed over.
    @MainActor static func healingLayers(on photo: ImageLayer, in layers: [ImageLayer]) -> [ImageLayer] {
        guard photo.asset != nil, let at = layers.firstIndex(where: { $0.id == photo.id }) else { return [] }
        var result: [ImageLayer] = []
        for layer in layers[(at + 1)...] {
            guard layer.parentID == photo.parentID, !layer.isGroup else { break }
            if layer.asset == nil, layer.adjustment == nil, layer.text == nil, layer.shape == nil, !EditorSession.isRetouch(layer, in: layers) { continue }
            // With something clipped to it, it isn't only what it holds.
            guard EditorSession.isPhoto(layer, in: layers), !EditorSession.isStamp(layer), layer.blendMode == .normal,
                  layer.effects?.visible.isEmpty != false, layer.maskSourceID == nil || layer.maskSourceID == photo.id,
                  !layers.contains(where: { $0.maskSourceID == layer.id }), isHealing(layer, on: photo) else { break }
            if layer.isVisible, layer.opacity > 0 { result.append(layer) }
        }
        return result
    }
}

/// How a layer of pixels lies on a photo under it: whether it is a few bits over it, as healing on an empty layer leaves, or a
/// picture of its own.
nonisolated struct PhotoCover {
    /// How much of it has the photo under it, 0–1.
    var over = 0.0
    /// How much of the photo it covers, 0–1.
    var share = 1.0
    /// How far its colors are from the photo's under them, in levels.
    var apart = 255.0

    var isOver: Bool { over >= 0.9 }
    var isPartlyOver: Bool { over >= 0.3 }
    /// A little of it that looks like what it covers, which someone cut out and laid on another picture doesn't, nor a logo.
    var isAlike: Bool { isOver && share < 0.1 && apart < 16 }

    private final class Known {
        weak var layer: CGImage?, photo: CGImage?
        let place: LayerTransform, photoPlace: LayerTransform, cover: PhotoCover
        init(_ layer: ImageLayer, _ photo: ImageLayer, _ cover: PhotoCover) {
            self.layer = layer.asset?.thumbnail; self.photo = photo.asset?.thumbnail
            place = layer.transform; photoPlace = photo.transform; self.cover = cover
        }
    }
    /// Asked for at each redraw of a panel, so the last few are kept.
    @MainActor private static var known: [Known] = []

    @MainActor static func of(_ layer: ImageLayer, on photo: ImageLayer) -> PhotoCover {
        guard let own = layer.asset?.thumbnail, let under = photo.asset?.thumbnail else { return PhotoCover() }
        if let found = known.last(where: { $0.layer === own && $0.photo === under && $0.place == layer.transform && $0.photoPlace == photo.transform }) { return found.cover }
        let cover = measure(own, layer.transform, on: under, photo.transform)
        if known.count >= 256 { known.removeFirst(128) }
        known.append(Known(layer, photo, cover))
        return cover
    }

    private static func measure(_ own: CGImage, _ place: LayerTransform, on under: CGImage, _ photoPlace: LayerTransform) -> PhotoCover {
        var result = PhotoCover()
        result.share = PortraitPixels.coverage(own) * Double(place.size.width * place.size.height) / Double(max(1, photoPlace.size.width * photoPlace.size.height))
        // More of it can't be a trace, whatever it looks like.
        guard result.share < 0.5 else { return result }
        // The layer in the middle of a small grid, half its size again round it, and the photo under all of that.
        let side = 48, grid = CGAffineTransform(translationX: 0.5, y: 0.5).concatenating(CGAffineTransform(scaleX: CGFloat(side) / 2, y: CGFloat(side) / 2))
        func drawn(_ image: CGImage, _ map: CGAffineTransform) -> [UInt8]? {
            guard let context = try? BrushRaster.context(width: side, height: side, mask: false) else { return nil }
            context.interpolationQuality = .medium
            context.concatenate(map)
            context.translateBy(x: 0, y: 1)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            guard let data = context.data else { return nil }
            return withExtendedLifetime(context) { Array(UnsafeRawBufferPointer(start: data, count: side * side * 4)) }
        }
        let toGrid = place.unitToDocument.inverted().concatenating(grid)
        guard let top = drawn(own, grid), let base = drawn(under, photoPlace.unitToDocument.concatenating(toGrid)) else { return result }
        var amount = 0, covered = 0, apart = 0
        for y in 0..<side { for x in 0..<side {
            let i = (y * side + x) * 4, alpha = Int(top[i + 3])
            guard alpha > 0 else { continue }
            amount += alpha
            covered += min(alpha, Int(base[i + 3]))
            for channel in 0..<3 {
                // A level is lost to rounding, which in a faint trace is a great deal of it.
                apart += max(0, abs(Int(top[i + channel]) - Int(base[i + channel]) * alpha / 255) - 1)
            }
        } }
        // Too little of it to see at that size: a trace, of which nothing speaks against the photo's being under it.
        guard amount > 0 else { result.over = result.share < 0.02 ? 1 : 0; result.apart = 0; return result }
        result.over = Double(covered) / Double(amount)
        result.apart = Double(apart) * 255 / Double(amount * 3)
        return result
    }
}

/// What a retouch was made from, known by the pictures themselves and not kept alive by it: the photo's, and those healed on over
/// it, with where they lie on the photo and how they show. Where the photo and its healing lie on the canvas is no part of it.
nonisolated struct RetouchSource {
    private struct Healing {
        weak var image: CGImage?, mask: CGImage?
        let hasMask: Bool, opacity: Double, isClipped: Bool
        /// On the photo, as shares of its sides.
        let place: CGAffineTransform, maskPlace: CGAffineTransform
    }
    let photo: UUID
    private weak var image: CGImage?
    private let healing: [Healing]

    init(_ source: HealedPhoto) {
        photo = source.id
        image = source.asset.image
        let toPhoto = source.transform.unitToDocument.inverted()
        healing = source.healing.map { layer in
            Healing(image: layer.asset.image, mask: layer.mask?.asset.image, hasMask: layer.mask != nil, opacity: layer.opacity, isClipped: layer.isClipped,
                    place: layer.transform.unitToDocument.concatenating(toPhoto),
                    maskPlace: (layer.mask?.placement ?? layer.transform).unitToDocument.concatenating(toPhoto))
        }
    }

    /// Whether both are the same pixels.
    func isSame(as other: RetouchSource) -> Bool {
        func isNear(_ a: CGAffineTransform, _ b: CGAffineTransform) -> Bool {
            [a.a - b.a, a.b - b.b, a.c - b.c, a.d - b.d, a.tx - b.tx, a.ty - b.ty].allSatisfy { abs($0) < 0.00001 }
        }
        guard let image, image === other.image, photo == other.photo, healing.count == other.healing.count else { return false }
        return zip(healing, other.healing).allSatisfy { a, b in
            a.image != nil && a.image === b.image && a.hasMask == b.hasMask && a.mask === b.mask && (!a.hasMask || a.mask != nil && isNear(a.maskPlace, b.maskPlace))
                && a.opacity == b.opacity && a.isClipped == b.isClipped && isNear(a.place, b.place)
        }
    }
}

/// What each Auto Portrait and makeup was made from, for the panel to say when the photo has changed since. A build is known by
/// the pictures in its folder, so an undo to an earlier one brings back what that was made from, and in a project opened
/// again nothing is known. For this run of the app only.
@MainActor final class RetouchSourceMemory {
    static let shared = RetouchSourceMemory()
    private final class Picture {
        weak var image: CGImage?
        init(_ image: CGImage) { self.image = image }
    }
    private struct Build { let folder: UUID, pictures: [Picture], source: RetouchSource }
    /// The latest last.
    private var builds: [Build] = []

    private static func pictures(in folder: UUID, of layers: [ImageLayer]) -> [CGImage] {
        layers.filter { $0.parentID == folder }.flatMap { [$0.asset?.image, $0.mask?.asset.image].compactMap { $0 } }
    }

    /// The retouch in `folder` has just been made, or brought up to date, from `source`.
    func remember(_ folder: UUID, in layers: [ImageLayer], madeFrom source: HealedPhoto) {
        builds.removeAll { build in !build.pictures.contains { $0.image != nil } }
        builds.append(Build(folder: folder, pictures: Self.pictures(in: folder, of: layers).map(Picture.init), source: RetouchSource(source)))
        if builds.count > 200 { builds.removeFirst(100) }
    }

    /// What the retouch in `folder` was made from as it is now: by the build most of its pictures are from, the latest of those
    /// that share them. Nil when none of them is known.
    func source(of folder: UUID, in layers: [ImageLayer]) -> RetouchSource? {
        let own = builds.filter { $0.folder == folder }
        guard !own.isEmpty else { return nil }
        let now = Set(Self.pictures(in: folder, of: layers).map(ObjectIdentifier.init))
        var best: (count: Int, source: RetouchSource)?
        for build in own {
            let count = build.pictures.reduce(0) { $0 + ($1.image.map { now.contains(ObjectIdentifier($0)) } == true ? 1 : 0) }
            if count > 0, count >= best?.count ?? 0 { best = (count, build.source) }
        }
        return best?.source
    }
}

extension EditorSession {
    /// `photo` as a retouch is made from it now.
    func healedPhoto(_ photo: ImageLayer) -> HealedPhoto? { HealedPhoto(photo, in: document?.layers ?? []) }

    /// Whether `source`, which `photo` was when work on it began, is what it is still, in the same place.
    func isStill(_ source: HealedPhoto, _ photo: ImageLayer) -> Bool {
        guard let now = document?.layers.first(where: { $0.id == photo.id }), pixelEditTargetMatches(now, original: photo),
              let made = healedPhoto(pixelEditingLayer(for: now)) else { return false }
        return RetouchSource(source).isSame(as: RetouchSource(made))
    }

    /// Whether the photo, with what was healed over it, isn't what the Auto Portrait on it was made from any more.
    var isAutoPortraitBehind: Bool { autoPortraitFolder.map(isBehind) ?? false }
    /// The same for the makeup, whose masks are of the faces where they were.
    var isMakeupBehind: Bool { makeupFolder.map(isBehind) ?? false }

    private func isBehind(_ folder: ImageLayer) -> Bool {
        guard let layers = document?.layers, let made = RetouchSourceMemory.shared.source(of: folder.id, in: layers),
              let photo = retouchPhotoLayer, photo.id == made.photo, let now = healedPhoto(pixelEditingLayer(for: photo)) else { return false }
        return !made.isSame(as: RetouchSource(now))
    }
}
