import CoreGraphics
import CoreImage
import Foundation

/// Adjustment layers moved with their group. One has no pixels, so it isn't among `groupTransformMembers` and doesn't size
/// the box, but its mask says which part of the picture it changes, and goes where that part goes. Without a mask, or with
/// one of a single tone, it changes the whole canvas and stays as it is.
extension ImageLayer {
    /// Whether the layer is an adjustment of part of the picture, moving with it: its mask is linked and more than one tone.
    var adjustsPart: Bool {
        guard adjustment != nil, let mask, mask.isLinked else { return false }
        return mask.asset.image.width > 1 || mask.asset.image.height > 1
    }
}

nonisolated extension LayerMask {
    /// Whether a mask lying at `place` reaches over all of the canvas.
    fileprivate static func covers(_ canvas: CGSize, at place: LayerTransform) -> Bool {
        let map = place.unitToDocument.inverted()
        let x = 0.5 / max(1, place.size.width), y = 0.5 / max(1, place.size.height)
        return [CGPoint.zero, CGPoint(x: canvas.width, y: 0), CGPoint(x: 0, y: canvas.height), CGPoint(x: canvas.width, y: canvas.height)].allSatisfy {
            let point = $0.applying(map)
            return point.x >= -x && point.x <= 1 + x && point.y >= -y && point.y <= 1 + y
        }
    }

    /// `image`, a mask at `place`, drawn on the `width` × `height` grid `grid` lays on the document. Past its pixels it is
    /// `fill`, or goes on as its edge is.
    private static func drawn(_ image: CGImage, at place: LayerTransform, on grid: LayerTransform, width: Int, height: Int, fill: CGFloat?) throws -> CGImage {
        let source = DownsampleCache.shared.image(image, drawnAt: place.size.width / max(1, grid.size.width) * CGFloat(width) / CGFloat(image.width))
        // Core Image measures y upward.
        let map = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(source.height))
            .concatenating(BrushRaster.pixelToDocument(place, width: source.width, height: source.height))
            .concatenating(BrushRaster.pixelToDocument(grid, width: width, height: height).inverted())
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(height)))
        let mask = CIImage(cgImage: source)
        let laid = fill.map { mask.transformed(by: map).composited(over: CIImage(color: CIColor(red: $0, green: $0, blue: $0))) }
            ?? mask.clampedToExtent().transformed(by: map)
        return try PixelAdjust.render(laid, width: width, height: height, isMask: true)
    }

    private static func inverted(_ image: CGImage) throws -> CGImage {
        try PixelAdjust.render(CIImage(cgImage: image).applyingFilter("CIColorInvert"), width: image.width, height: image.height, isMask: true)
    }

    /// This mask, moved to `place` from over the whole canvas, still over all of it: moved off one edge, the adjustment
    /// would otherwise end in a line there. Itself when it reaches, or lets nothing through at its edge.
    /// `limit`: at most that many pixels across, to be shown meanwhile. Otherwise it's given room past the canvas, so
    /// being nudged on doesn't take new pixels each time.
    fileprivate func reaching(over canvas: CGSize, at place: LayerTransform, fill: CGFloat? = nil, limit: CGFloat? = nil) throws -> LayerMask {
        var result = self
        result.placement = place
        guard !Self.covers(canvas, at: place), Self.edgeReveals(asset.thumbnail) else { return result }
        let page = CGRect(origin: .zero, size: canvas)
        var box = page
        if limit == nil {
            let corners = DistortWarp.corners(of: place), xs = corners.map(\.x), ys = corners.map(\.y)
            let room = page.insetBy(dx: -(canvas.width / 8).rounded(), dy: -(canvas.height / 8).rounded())
                .union(CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)).integral
            if max(room.width, room.height) <= DocumentLimits.maxSideExtent, room.width * room.height <= DocumentLimits.maxSurfaceExtent { box = room }
        }
        let factor = limit.map { min(1, $0 / max(box.width, box.height)) } ?? 1
        let grid = LayerTransform(origin: box.origin, size: box.size, sampling: place.sampling)
        let image = try Self.drawn(asset.image, at: place, on: grid, width: max(1, Int((box.width * factor).rounded(.up))),
                                   height: max(1, Int((box.height * factor).rounded(.up))), fill: fill)
        result = replacing(try Self.asset(from: image))
        result.placement = grid
        return result
    }

    /// Whether any of a mask's edge lets something through, read from its small thumbnail.
    private static func edgeReveals(_ thumbnail: CGImage) -> Bool {
        let width = thumbnail.width, height = thumbnail.height
        guard let context = try? BrushRaster.context(width: width, height: height, mask: true),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return true }
        BrushRaster.draw(thumbnail, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
        let row = context.bytesPerRow
        return (0..<width).contains { data[$0] > 2 || data[(height - 1) * row + $0] > 2 }
            || (0..<height).contains { data[$0 * row] > 2 || data[$0 * row + width - 1] > 2 }
    }

    /// This mask, lying at `place`, taken along as a group's `box` is moved to `draft` and that into `shape`.
    fileprivate func distorted(at place: LayerTransform, box: LayerTransform, draft: LayerTransform, shape: [CGPoint], canvas: CGSize,
                               limit: CGFloat? = nil) throws -> LayerMask {
        let moved = place.following(from: box, to: draft)
        let covers = Self.covers(canvas, at: place), reveals = covers && Self.background(of: asset.thumbnail) > 0
        var image = limit.map { DownsampleCache.shared.image(asset.image, drawnAt: $0 / CGFloat(max(asset.image.width, asset.image.height))) } ?? asset.image
        var from = moved, corners = DistortWarp.carried(moved, by: draft, to: shape)
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let area = (xs.max()! - xs.min()!) * (ys.max()! - ys.min()!)
        // Reaching far past the group, the mask can cross the perspective's horizon, and a folded shape has no perspective:
        // then what lies on the group goes along, and the rest of the mask has no place to go.
        if !DistortWarp.isConvex(shape) || !DistortWarp.isConvex(corners) || area > 4 * max(canvas.width * canvas.height, draft.size.width * draft.size.height) {
            let factor = min(1, (limit ?? DocumentLimits.maxSideExtent) / max(draft.size.width, draft.size.height))
            image = try Self.drawn(image, at: moved, on: draft, width: max(1, Int((draft.size.width * factor).rounded(.up))),
                                   height: max(1, Int((draft.size.height * factor).rounded(.up))), fill: covers ? nil : 0)
            (from, corners) = (draft, shape)
        }
        // Black surrounds what is warped. A mask that reveals is warped inside out, for its surroundings and soft rim to reveal too.
        if reveals { image = try Self.inverted(image) }
        var warped = try DistortWarp.warp(image, transform: from, corners: corners, isMask: true, limit: limit)
        if reveals { warped.image = try Self.inverted(warped.image) }
        let result = replacing(try Self.asset(from: warped.image))
        guard reveals else {
            var result = result
            result.placement = warped.transform
            return result
        }
        return try result.reaching(over: canvas, at: warped.transform, fill: 1, limit: limit)
    }
}

/// The mask an adjustment was last shown through during a transform, reused while the transform and the mask are unchanged.
struct GroupMaskCache {
    let mask: LayerMask
    let draft: LayerTransform
    let corners: [CGPoint]?
    let result: LayerMask
}

extension EditorSession {
    /// The adjustments of part of the picture that go along when `members` (the group's layers with pixels) are moved: those
    /// selected, or in a selected folder. `with`: the member each stays with when the members don't all move alike, one in
    /// the same folder, or the layer it's clipped to; nil when there is no telling.
    func maskedAdjustments(with members: [ImageLayer]) -> [(layer: ImageLayer, with: ImageLayer?)] {
        guard transformsAsGroup, !members.isEmpty, let document else { return [] }
        let parents = Dictionary(uniqueKeysWithValues: document.layers.map { ($0.id, $0.parentID) })
        // The outermost selected folder a layer is in, or the layer itself.
        func owner(_ layer: ImageLayer) -> UUID? {
            var found: UUID?, current: UUID? = layer.id, depth = 0
            while let id = current, depth < 64 {
                if selectedLayerIDs.contains(id) { found = id }
                current = parents[id] ?? nil
                depth += 1
            }
            return found
        }
        var moving: [UUID: ImageLayer] = [:]
        for member in members { if let owner = owner(member), moving[owner] == nil { moving[owner] = member } }
        return document.layers.compactMap { layer in
            guard layer.adjustsPart, let owner = owner(layer) else { return nil }
            return (layer, moving[owner] ?? members.first { $0.id == layer.maskSourceID } ?? (moving.count == 1 ? members.first : nil))
        }
    }

    /// An adjustment layer's enabled mask as it shows, placed on the document: its own, or where and in what shape a
    /// transform of its group in progress has it. The one answer for every way the picture is drawn. A distortion shows on the
    /// canvas alone until it's applied: elsewhere the group's pixels lie undistorted, and so does the mask (`distorted` false).
    func displayedAdjustmentMask(for layer: ImageLayer, distorted: Bool = true) -> LayerMask? {
        guard var mask = layer.mask, mask.isEnabled else { return nil }
        mask.placement = adjustmentMaskTransform(for: layer)
        guard let edit = transformEdit, let group = edit.group, let canvas = document?.size, layer.adjustsPart,
              group.originals[layer.id] != nil else {
            if transformEdit == nil, !groupMaskCache.isEmpty { groupMaskCache = [:] }
            return mask
        }
        let shape = distorted ? edit.corners : nil
        if let cache = groupMaskCache[layer.id], cache.mask == layer.mask, cache.draft == edit.draft, cache.corners == shape { return cache.result }
        let place = layer.maskTransform
        if let corners = shape {
            mask = (try? mask.distorted(at: place, box: group.box, draft: edit.draft, shape: corners, canvas: canvas, limit: 2048)) ?? mask
        } else if let moved = mask.placement, LayerMask.covers(canvas, at: place) {
            mask = (try? mask.reaching(over: canvas, at: moved, limit: 2048)) ?? mask
        }
        groupMaskCache[layer.id] = GroupMaskCache(mask: layer.mask!, draft: edit.draft, corners: shape, result: mask)
        return mask
    }

    /// After a group was moved, inside its edit: the adjustments' masks that covered the canvas in `before` cover it again.
    func keepAdjustmentsReaching(from before: CanvasDocument) {
        let old = Dictionary(uniqueKeysWithValues: before.layers.filter(\.adjustsPart).map { ($0.id, $0.maskTransform) })
        guard !old.isEmpty, let layers = document?.layers else { return }
        for (index, layer) in layers.enumerated() {
            guard let place = old[layer.id], let mask = layer.mask, !place.samePlacement(as: layer.maskTransform),
                  LayerMask.covers(before.size, at: place) else { continue }
            do { setAdjustmentMask(try mask.reaching(over: before.size, at: layer.maskTransform), at: index) }
            catch { brushError = error.localizedDescription }
        }
    }

    /// The layer with `id` distorted with its group, when it's an adjustment of part of the picture; false for any other.
    func distortAdjustment(_ id: UUID, by edit: TransformEdit, corners: [CGPoint]) -> Bool {
        guard let group = edit.group, let document, let index = document.layers.firstIndex(where: { $0.id == id }),
              document.layers[index].adjustsPart, let mask = document.layers[index].mask else { return false }
        do {
            setAdjustmentMask(try mask.distorted(at: document.layers[index].maskTransform, box: group.box, draft: edit.draft,
                                                 shape: corners, canvas: document.size), at: index)
        } catch { brushError = error.localizedDescription }
        return true
    }

    /// Gives the adjustment at `index` a mask placed on the document, the layer lying where its mask does.
    private func setAdjustmentMask(_ mask: LayerMask, at index: Int) {
        guard let place = mask.placement, mask.asset.image !== document?.layers[index].mask?.asset.image else { return }
        var mask = mask
        mask.placement = nil
        document?.layers[index].transform = place
        document?.layers[index].mask = mask
    }
}
