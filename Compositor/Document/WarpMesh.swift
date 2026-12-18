import AppKit

/// Offsets in document pixels. Four corners carry the surface, eight tangents bend its
/// edges, and each intersection can move locally without disturbing the other nodes.
nonisolated struct WarpMesh: Equatable {
    typealias Vector = SIMD2<Double>
    enum DragTarget { case control(Int), surface(CGPoint), puppet(Int) }
    /// A puppet pin: a place on the surface (`unit`, in the box) and how far it has been dragged, in document pixels.
    struct PuppetPin: Equatable {
        var unit: CGPoint
        var offset: Vector
    }
    static let corners = [0, 3, 12, 15]
    static let anchors = [0, 3, 12, 15, 0, 12, 3, 15]
    static let ends = [3, 0, 15, 12, 12, 0, 15, 3]
    private var nodes = Array(repeating: Vector.zero, count: 16)
    private var bends = Array(repeating: Vector.zero, count: 8)
    private var surface = Array(repeating: Vector.zero, count: 4)
    var pins: Set<Int> = []
    /// Puppet pins, over whatever the grid has done: a pin dragged carries the picture round it, the other pins hold their
    /// places, and everything between follows as rigidly as it can — turning and shifting, never stretching more than it
    /// must (rigid moving least squares).
    private(set) var puppet: [PuppetPin] = []
    /// Whether a click places a puppet pin and a drag moves one, instead of bending the grid.
    var usesPuppet = false
    var changed: Bool {
        nodes.contains { $0 != .zero } || bends.contains { $0 != .zero } || surface.contains { $0 != .zero }
            || puppet.contains { $0.offset != .zero }
    }

    /// The corner patch, its four edge curves, and the smooth interior bend.
    private func base(_ u: Double, _ v: Double) -> Vector {
        func curve(_ i: Int, _ t: Double) -> Vector {
            (bends[i] * (1 - t) + bends[i + 1] * t) * (3 * t * (1 - t))
        }
        let top = nodes[0] * (1 - u) + nodes[3] * u
        let bottom = nodes[12] * (1 - u) + nodes[15] * u
        // A tangent bends its full edge, with cubic falloff toward the opposite edge.
        func falloff(_ t: Double) -> Double { t * t * t }
        let edges = top * (1 - v) + bottom * v
            + curve(0, u) * falloff(1 - v) + curve(2, u) * falloff(v)
            + curve(4, v) * falloff(1 - u) + curve(6, v) * falloff(u)
        return edges + Self.surfaceOffset(surface, u, v)
    }

    /// The four interior control weights of a bicubic Bézier patch vanish on the perimeter.
    private static func surfaceWeights(_ u: Double, _ v: Double) -> SIMD4<Double> {
        let envelope = 9 * u * (1 - u) * v * (1 - v)
        return SIMD4((1 - u) * (1 - v), u * (1 - v), (1 - u) * v, u * v) * envelope
    }

    private static func surfaceOffset(_ offsets: [Vector], _ u: Double, _ v: Double) -> Vector {
        let w = surfaceWeights(u, v)
        let top = offsets[0] * w.x + offsets[1] * w.y
        let bottom = offsets[2] * w.z + offsets[3] * w.w
        return top + bottom
    }

    private func residuals() -> [Vector] {
        nodes.indices.map { nodes[$0] - base(Double($0 % 4) / 3, Double($0 / 4) / 3) }
    }

    /// Indices 0…15 are intersections, 16…23 are tangent grips. Show grips halfway
    /// to their control points so they don't sit on the intersections of a straight grid.
    func moved(_ index: Int, by delta: Vector) -> Self {
        guard !pins.contains(index) else { return self }
        var result = self
        if index < 16 { result.nodes[index] += delta }
        else { result.bends[index - 16] += delta * 2 }
        if index >= 16 || Self.corners.contains(index) {
            let local = residuals()
            for i in nodes.indices where !Self.corners.contains(i) && !pins.contains(i) {
                result.nodes[i] = result.base(Double(i % 4) / 3, Double(i / 4) / 3) + local[i]
            }
        }
        return result
    }

    func controls(_ transform: LayerTransform) -> [CGPoint] {
        var points = nodes.indices.map { i in
            let p = transform.point(CGPoint(x: Double(i % 4) / 3, y: Double(i / 4) / 3))
            return CGPoint(x: p.x + nodes[i].x, y: p.y + nodes[i].y)
        }
        for i in bends.indices {
            let a = points[Self.anchors[i]], b = points[Self.ends[i]]
            points.append(CGPoint(x: a.x + (b.x - a.x) / 6 + bends[i].x / 2,
                                  y: a.y + (b.y - a.y) / 6 + bends[i].y / 2))
        }
        return points
    }

    func moved(_ target: DragTarget, by delta: Vector) -> Self {
        switch target {
        case .control(let index): return moved(index, by: delta)
        case .puppet(let index):
            guard puppet.indices.contains(index) else { return self }
            var result = self
            result.puppet[index].offset += delta
            return result
        case .surface(let unit):
            let u = unit.x, v = unit.y
            let edges: [(bend: Int, along: Double, toward: Double, first: Int, second: Int)] = [
                (0, u, 1 - v, 0, 1), (2, u, v, 2, 3), (4, v, 1 - u, 0, 2), (6, v, u, 1, 3)
            ]
            let shares = edges.map { Self.smooth(max(0, 2 * $0.toward - 1)) }
            let edgeShare = shares.reduce(0, +)
            let weights = Self.surfaceWeights(u, v)
            // Follow the grab point through the interior and blend toward an edge bend near the perimeter.
            let strength = max((weights * weights).sum(), 1.0 / 32)
            var result = self
            for i in result.surface.indices {
                result.surface[i] += delta * (max(0, 1 - edgeShare) * weights[i] / strength)
            }
            for ((bend, along, toward, first, second), share) in zip(edges, shares) where share > 0 {
                let curve = 3 * along * (1 - along)
                // Move the two tangents and the adjacent interior controls together.
                let profile = toward * toward * (toward + 6 * (1 - toward))
                let weights = SIMD2(1 - along, along)
                let gain = share / (max(1, edgeShare) * max(curve * profile * (weights * weights).sum(), 1.0 / 8))
                let a = delta * (gain * weights.x), b = delta * (gain * weights.y)
                result.bends[bend] += a
                result.bends[bend + 1] += b
                result.surface[first] += a * 2
                result.surface[second] += b * 2
            }
            let local = residuals()
            for i in nodes.indices where !Self.corners.contains(i) && !pins.contains(i) {
                result.nodes[i] = result.base(Double(i % 4) / 3, Double(i / 4) / 3) + local[i]
            }
            return result
        }
    }

    /// Find the undeformed coordinates under a point on the current surface.
    func surfacePoint(at point: CGPoint, transform: LayerTransform) -> CGPoint? {
        let divisions = 12, stride = divisions + 1
        let points = grid(transform, divisions: divisions)
        func hit(_ a: Int, _ b: Int, _ c: Int) -> CGPoint? {
            let p = points[a], q = points[b], r = points[c]
            let ab = Vector(q.x - p.x, q.y - p.y), ac = Vector(r.x - p.x, r.y - p.y)
            let ap = Vector(point.x - p.x, point.y - p.y)
            let area = ab.x * ac.y - ab.y * ac.x
            guard abs(area) > 1e-9 else { return nil }
            let v = (ap.x * ac.y - ap.y * ac.x) / area
            let w = (ab.x * ap.y - ab.y * ap.x) / area
            guard v >= 0, w >= 0, v + w <= 1 else { return nil }
            let u = 1 - v - w
            let column = Double(a % stride) * u + Double(b % stride) * v + Double(c % stride) * w
            let row = Double(a / stride) * u + Double(b / stride) * v + Double(c / stride) * w
            return CGPoint(x: min(1, max(0, column / Double(divisions))),
                           y: min(1, max(0, row / Double(divisions))))
        }
        // Match the rasterizer's draw order when a folded mesh covers a point more than once.
        for row in (0..<divisions).reversed() {
            for column in (0..<divisions).reversed() {
                let i = row * stride + column
                if let unit = hit(i, i + stride + 1, i + stride) ?? hit(i, i + 1, i + stride + 1) { return unit }
            }
        }
        return nil
    }

    private static func smooth(_ t: Double) -> Double { t * t * (3 - 2 * t) }

    /// Smoothstep gives local edits a zero slope at cell boundaries, preserving the
    /// tangents of the underlying patch. The overlay and raster sample this same surface.
    func grid(_ transform: LayerTransform, divisions: Int) -> [CGPoint] {
        let local = residuals(), pulls = handles(transform, local: local)
        var points: [CGPoint] = []
        points.reserveCapacity((divisions + 1) * (divisions + 1))
        for row in 0...divisions {
            let v = Double(row) / Double(divisions)
            for column in 0...divisions {
                points.append(placed(Double(column) / Double(divisions), v, transform: transform, local: local, handles: pulls))
            }
        }
        return points
    }

    /// Where the unit point (u, v) of the box lands on the surface; `local` is `residuals()` and `handles` the pins' pulls
    /// (`handles(_:local:)`), each worked out once for many points.
    private func placed(_ u: Double, _ v: Double, transform: LayerTransform, local: [Vector], handles: [(from: Vector, to: Vector)]) -> CGPoint {
        let moved = Self.puppetMoved(meshed(u, v, transform: transform, local: local), handles)
        return CGPoint(x: moved.x, y: moved.y)
    }

    /// Where (u, v) lands by the grid alone, before the puppet pins.
    private func meshed(_ u: Double, _ v: Double, transform: LayerTransform, local: [Vector]) -> Vector {
        let y = min(2, Int(v * 3)), x = min(2, Int(u * 3))
        let t = Self.smooth(v * 3 - Double(y)), s = Self.smooth(u * 3 - Double(x)), i = y * 4 + x
        let top = local[i] * (1 - s) + local[i + 1] * s
        let bottom = local[i + 4] * (1 - s) + local[i + 5] * s
        let offset = base(u, v) + top * (1 - t) + bottom * t
        let p = transform.point(CGPoint(x: u, y: v))
        return Vector(p.x + offset.x, p.y + offset.y)
    }

    /// The pins as pulls: where each one's place lies by the grid, and where it has been dragged to.
    private func handles(_ transform: LayerTransform, local: [Vector]) -> [(from: Vector, to: Vector)] {
        puppet.map { pin in
            let from = meshed(min(1, max(0, Double(pin.unit.x))), min(1, max(0, Double(pin.unit.y))), transform: transform, local: local)
            return (from, from + pin.offset)
        }
    }

    /// `point` carried by `handles`, each a place and where it is held: rigid moving least squares (Schaefer, McPhail and
    /// Warren, 2006). Every handle's own place lands exactly where it is held; a point between them takes the turn and
    /// shift that best fit the handles, the near ones counting most (by 1 / distance²), with no scaling — so a pin dragged
    /// swings what is round it instead of smearing it. One handle alone shifts everything; none, or none moved, nothing.
    static func puppetMoved(_ point: Vector, _ handles: [(from: Vector, to: Vector)]) -> Vector {
        guard !handles.isEmpty, handles.contains(where: { $0.from != $0.to }) else { return point }
        if handles.count == 1 { return point + (handles[0].to - handles[0].from) }
        var weights: [Double] = []
        weights.reserveCapacity(handles.count)
        var total = 0.0, fromMiddle = Vector.zero, toMiddle = Vector.zero
        for handle in handles {
            let apart = handle.from - point
            let distance = (apart * apart).sum()
            if distance < 1e-12 { return handle.to }
            let weight = 1 / distance
            weights.append(weight)
            total += weight
            fromMiddle += handle.from * weight
            toMiddle += handle.to * weight
        }
        fromMiddle /= total
        toMiddle /= total
        let reach = point - fromMiddle
        var turned = Vector.zero
        for (handle, weight) in zip(handles, weights) {
            let from = handle.from - fromMiddle, to = handle.to - toMiddle
            // `from` against `reach`, along it and across it: the handle's share of the turn that takes `from` to `to`.
            let along = from.x * reach.x + from.y * reach.y, across = from.y * reach.x - from.x * reach.y
            turned += Vector(to.x * along + to.y * across, to.y * along - to.x * across) * weight
        }
        let length = (turned * turned).sum().squareRoot()
        // Handles that cancel out leave no turn to read: the shift alone.
        guard length > 1e-12 else { return point + (toMiddle - fromMiddle) }
        return turned * ((reach * reach).sum().squareRoot() / length) + toMiddle
    }

    /// Where each puppet pin is now, in document pixels.
    func puppetPoints(_ transform: LayerTransform) -> [CGPoint] {
        handles(transform, local: residuals()).map { CGPoint(x: $0.to.x, y: $0.to.y) }
    }

    /// A pin put on the surface at `unit` (a place in the box, as `surfacePoint` finds it under the pointer), holding that
    /// place where it lies now: placing a pin moves nothing. Its index.
    @discardableResult mutating func addPuppetPin(at unit: CGPoint, transform: LayerTransform) -> Int {
        let local = residuals()
        let from = meshed(min(1, max(0, Double(unit.x))), min(1, max(0, Double(unit.y))), transform: transform, local: local)
        let now = Self.puppetMoved(from, handles(transform, local: local))
        puppet.append(PuppetPin(unit: unit, offset: now - from))
        return puppet.count - 1
    }

    /// Takes a pin out: what it held goes where the remaining pins put it.
    mutating func removePuppetPin(_ index: Int) {
        guard puppet.indices.contains(index) else { return }
        puppet.remove(at: index)
    }

    /// A selection's outline carried through the warp, as the pixels it was drawn round are: `path` in document pixels,
    /// round pixels lifted to `pixelSize` and first placed by `pixelToDocument`, now warped in `transform`'s box. Straight
    /// runs are carried as short steps, so they bend with the mesh as the pixels beside them do.
    func mapPath(_ path: CGPath, pixelToDocument: CGAffineTransform, pixelSize: CGSize, transform: LayerTransform) -> CGPath? {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let toPixels = pixelToDocument.inverted(), local = residuals(), pulls = handles(transform, local: local)
        func carry(_ point: CGPoint) -> CGPoint {
            let pixel = point.applying(toPixels)
            var u = Double(pixel.x / pixelSize.width), v = Double(pixel.y / pixelSize.height)
            if transform.flipX { u = 1 - u }
            if transform.flipY { v = 1 - v }
            return placed(min(1, max(0, u)), min(1, max(0, v)), transform: transform, local: local, handles: pulls)
        }
        // A forty-eighth of the box at most between points: the mesh's own cells are a third of it.
        let step = max(1, max(pixelSize.width, pixelSize.height) / 48)
        let result = CGMutablePath()
        var current = CGPoint.zero, start = CGPoint.zero
        func line(to end: CGPoint) {
            let pieces = max(1, min(4096, Int((hypot(end.x - current.x, end.y - current.y) / step).rounded(.up))))
            for piece in 1...pieces {
                let t = CGFloat(piece) / CGFloat(pieces)
                result.addLine(to: carry(CGPoint(x: current.x + (end.x - current.x) * t, y: current.y + (end.y - current.y) * t)))
            }
            current = end
        }
        path.flattened(threshold: 0.25).applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint:
                current = element.points[0]
                start = current
                result.move(to: carry(current))
            case .addLineToPoint: line(to: element.points[0])
            case .closeSubpath:
                if current != start { line(to: start) }
                result.closeSubpath()
            // A flattened path has no curves left.
            default: break
            }
        }
        return result
    }

    func warp(_ image: CGImage, transform: LayerTransform, mask: Bool, limit: CGFloat?, deep: Bool) throws
        -> (image: CGImage, transform: LayerTransform) {
        let divisions = limit == nil ? 144 : 48
        let points = grid(transform, divisions: divisions)
        guard points.allSatisfy({ abs($0.x) <= 1_000_000 && abs($0.y) <= 1_000_000 }) else { throw ProjectError.invalid }
        let xs = points.map(\.x), ys = points.map(\.y)
        let left = floor(xs.min()!), top = floor(ys.min()!)
        let size = CGSize(width: ceil(xs.max()!) - left, height: ceil(ys.max()!) - top)
        guard size.width >= 1, size.height >= 1, size.width <= DocumentLimits.maxSideExtent,
              size.height <= DocumentLimits.maxSideExtent, size.width * size.height <= DocumentLimits.maxSurfaceExtent
        else { throw ProjectError.tooLarge }
        let placed = LayerTransform(origin: CGPoint(x: left, y: top), size: size, sampling: transform.sampling)
        if mask, image.width == 1, image.height == 1 { return (image, placed) }
        let scale = min(1, (limit ?? max(size.width, size.height)) / max(size.width, size.height))
        let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
        let hdr = deep && DeepLayer.isHDR(image)
        func context(_ width: Int, _ height: Int) throws -> CGContext {
            deep ? try DeepLayer.context(width: width, height: height, hdr: hdr)
                 : try BrushRaster.context(width: width, height: height, mask: mask)
        }
        let source = limit == nil ? image : DownsampleCache.shared.image(image, drawnAt: max(CGFloat(w) / CGFloat(image.width), CGFloat(h) / CGFloat(image.height)))
        let input = try context(source.width, source.height)
        BrushRaster.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height), mask: mask, context: input)
        let output = try context(w, h)
        guard let from = input.data, let into = output.data else { throw ExportError.render }
        var vertices: [SIMD4<Double>] = []
        for (i, point) in points.enumerated() {
            let u = Double(i % (divisions + 1)) / Double(divisions)
            let v = Double(i / (divisions + 1)) / Double(divisions)
            vertices.append(SIMD4((point.x - left) * Double(w) / size.width, (point.y - top) * Double(h) / size.height,
                                  (transform.flipX ? 1 - u : u) * Double(source.width),
                                  (transform.flipY ? 1 - v : v) * Double(source.height)))
        }
        withExtendedLifetime(input) {
            mesh_raster(from, Int32(source.width), Int32(source.height), into, Int32(w), Int32(h), vertices, Int32(divisions),
                        mask ? 1 : 4, deep, hdr, transform.sampling == .nearest)
        }
        guard let result = output.makeImage() else { throw ExportError.render }
        return (result, placed)
    }
}

extension EditorSession {
    var canStartWarp: Bool {
        guard !transformsAsGroup, !transformTargetsMask, let layer = activeLayer, layer.asset != nil,
              layer.gifAnimation == nil, layer.movie == nil else { return false }
        guard let edit = transformEdit else { return canTransform || canTransformSelection }
        // Selected pixels being transformed (⌘T with a selection) take the mesh too, as Photoshop's Warp does.
        return edit.layerID == layer.id && edit.corners == nil && edit.mesh == nil
    }

    /// Warp: with a selection, its pixels are lifted as ⌘T lifts them and the mesh goes over them; without one, over the
    /// layer. During a transform already begun, the mesh takes it over where it stands.
    func beginWarp() {
        guard canStartWarp else { return }
        if transformEdit == nil, canTransformSelection {
            Task { await beginSelectionWarp() }
            return
        }
        if transformEdit == nil { beginTransform() }
        startMesh()
    }

    /// The selected pixels lifted, and the mesh over them.
    func beginSelectionWarp() async {
        await beginSelectionTransform()
        startMesh()
    }

    /// Puppet Warp: the mesh as Warp begins it, worked by pins — click to place them, drag one and the picture follows
    /// while the others hold their places.
    func beginPuppetWarp() {
        guard canStartWarp else { return }
        if transformEdit == nil, canTransformSelection {
            Task {
                await beginSelectionWarp()
                transformEdit?.mesh?.usesPuppet = true
            }
            return
        }
        if transformEdit == nil { beginTransform() }
        startMesh()
        transformEdit?.mesh?.usesPuppet = true
    }

    private func startMesh() {
        guard let edit = transformEdit, edit.corners == nil, edit.mesh == nil, !edit.mask, edit.group == nil else { return }
        transformEdit = TransformEdit(layerID: edit.layerID, draft: edit.draft, persistent: true, floating: edit.floating, mesh: WarpMesh())
    }

    /// A linked mask with its own placement first needs to be in the layer's coordinates.
    private func meshMask(_ layer: ImageLayer, limit: CGFloat?) throws -> CGImage? {
        guard var mask = layer.mask, mask.isLinked, let asset = layer.asset else { return nil }
        mask.isEnabled = true
        guard let image = mask.clipImage(placement: mask.placement, over: layer.transform,
                                        width: asset.image.width, height: asset.image.height, limit: limit)
        else { throw ExportError.render }
        return image
    }

    func meshPreview(for layer: ImageLayer) -> (image: CGImage, mask: CGImage?, transform: LayerTransform)? {
        guard let edit = transformEdit, edit.layerID == layer.id, let mesh = edit.mesh, mesh.changed,
              let image = layer.asset?.image else { return nil }
        if let cache = meshCache, cache.mesh == mesh, cache.draft == edit.draft, cache.image === image,
           cache.mask == layer.mask { return cache.result }
        let limit: CGFloat = 1280
        guard let warped = try? mesh.warp(image, transform: edit.draft, mask: false, limit: limit, deep: false) else { return nil }
        var mask: CGImage?
        if let original = layer.mask, original.isEnabled {
            if let linked = try? meshMask(layer, limit: limit) {
                mask = try? mesh.warp(linked, transform: edit.draft, mask: true, limit: limit, deep: false).image
            } else {
                mask = original.clipImage(placement: original.placement ?? layer.transform, over: warped.transform,
                                          width: warped.image.width, height: warped.image.height)
            }
        }
        var result = (warped.image, mask, warped.transform)
        if let effects = layer.effects, !effects.visible.isEmpty {
            let scale = CGFloat(warped.image.width) / warped.transform.size.width
            if let rendered = try? LayerEffectsRenderer.render(warped.image, mask: mask, effects: effects.scaled(by: scale)) {
                let grown = LayerEffectsRenderer.placed(warped.transform, image: rendered.image, inset: rendered.inset)
                result = (rendered.image, nil, grown)
            }
        }
        meshCache = MeshCache(mesh: mesh, draft: edit.draft, image: image, mask: layer.mask, result: result)
        return result
    }

    func commitWarp(_ edit: TransformEdit, mesh: WarpMesh) {
        guard let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }),
              let layer = document?.layers[index], let source = layer.asset else { return }
        do {
            let deep = try DeepLayer.flattened(source)
            let full = try mesh.warp(deep ?? source.image, transform: edit.draft, mask: false, limit: nil, deep: deep != nil)
            let warped = try DistortWarp.trim(full)
            let asset = deep == nil ? ImportedImage(image: warped.image, thumbnail: try PixelAdjust.thumbnail(of: warped.image), name: layer.name)
                                    : try DeepLayer.asset(warped.image, name: layer.name)
            var mask = layer.mask
            if let linked = try meshMask(layer, limit: nil) {
                let moved = try mesh.warp(linked, transform: edit.draft, mask: true, limit: nil, deep: false).image
                if moved !== linked {
                    guard let cropped = moved.cropping(to: warped.crop) else { throw ExportError.render }
                    mask = LayerMask(asset: try LayerMask.asset(from: cropped), isEnabled: layer.mask?.isEnabled ?? true)
                }
            } else if mask?.placement == nil {
                mask?.placement = layer.transform
            }
            beginEdit("Warp Layer")
            document?.layers[index].asset = asset
            document?.layers[index].transform = warped.transform
            document?.layers[index].mask = mask
            endEdit()
        } catch { brushError = error.localizedDescription }
    }
}

struct MeshCache {
    let mesh: WarpMesh
    let draft: LayerTransform
    let image: CGImage
    let mask: LayerMask?
    let result: (image: CGImage, mask: CGImage?, transform: LayerTransform)
}
