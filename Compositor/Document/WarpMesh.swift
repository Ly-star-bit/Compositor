import AppKit

/// A 3 × 3 grid of cells: sixteen anchors, each carrying the Bézier handles of the two grid lines through it, as
/// Photoshop's Warp draws it. An anchor moves on its own and its handles go with it; a handle bends the lines through
/// its anchor; a drag on the picture itself carries the anchors round it along. Anchor offsets are in document
/// pixels; handles are in the box's own units, so they travel with the box and with their anchor.
nonisolated struct WarpMesh: Equatable {
    typealias Vector = SIMD2<Double>
    enum DragTarget { case control(Int), surface(CGPoint), puppet(Int) }
    /// A puppet pin: a place on the surface (`unit`, in the box) and how far it has been dragged, in document pixels.
    struct PuppetPin: Equatable {
        var unit: CGPoint
        var offset: Vector
    }
    static let corners = [0, 3, 12, 15]
    /// An anchor's four handles, in this order: toward the anchor before it along its row, toward the one after it,
    /// then before it along its column, and after it. Controls 16…79 of `controls(_:)`.
    static func handle(_ anchor: Int, _ kind: Int) -> Int { 16 + anchor * 4 + kind }
    /// The same handle's place among the handles themselves, which are kept without the anchors' sixteen.
    private static func slot(_ anchor: Int, _ kind: Int) -> Int { anchor * 4 + kind }
    static func anchor(of index: Int) -> Int { (index - 16) / 4 }
    static func kind(of index: Int) -> Int { (index - 16) % 4 }
    /// Whether a control index is one a drag can take: an anchor, or a handle that points into the box — the ones at
    /// the ends of a grid line have no neighbor to reach toward.
    static func exists(_ index: Int) -> Bool {
        if index < 16 { return index >= 0 }
        guard index < 80 else { return false }
        let anchor = anchor(of: index)
        switch kind(of: index) {
        case 0: return anchor % 4 > 0
        case 1: return anchor % 4 < 3
        case 2: return anchor / 4 > 0
        default: return anchor / 4 < 3
        }
    }
    /// The handle opposite `index` on the same line — the one that keeps that line smooth through the anchor — or
    /// nil where the line ends at the box's edge.
    static func opposite(_ index: Int) -> Int? {
        guard index >= 16, index < 80 else { return nil }
        let anchor = anchor(of: index)
        switch kind(of: index) {
        case 0: return anchor % 4 < 3 ? handle(anchor, 1) : nil
        case 1: return anchor % 4 > 0 ? handle(anchor, 0) : nil
        case 2: return anchor / 4 < 3 ? handle(anchor, 3) : nil
        default: return anchor / 4 > 0 ? handle(anchor, 2) : nil
        }
    }
    /// A third of the way to the next anchor, which is a third of the box away: the grid as it starts, straight.
    private static let reach = 1.0 / 9
    private static let plain: [Vector] = (0..<16).flatMap { anchor -> [Vector] in
        let column = anchor % 4, row = anchor / 4
        return [Vector(column > 0 ? -reach : 0, 0), Vector(column < 3 ? reach : 0, 0),
                Vector(0, row > 0 ? -reach : 0), Vector(0, row < 3 ? reach : 0)]
    }
    /// How far from the grabbed place an anchor still follows a drag on the picture, in the box's units: most of
    /// two cells.
    private static let falloff = 0.6
    private var nodes = Array(repeating: Vector.zero, count: 16)
    private var grips = WarpMesh.plain
    var pins: Set<Int> = []
    /// Puppet pins, over whatever the grid has done: a pin dragged carries the picture round it, the other pins hold their
    /// places, and everything between follows as rigidly as it can — turning and shifting, never stretching more than it
    /// must (rigid moving least squares).
    private(set) var puppet: [PuppetPin] = []
    /// Whether a click places a puppet pin and a drag moves one, instead of bending the grid.
    var usesPuppet = false
    var changed: Bool {
        nodes.contains { $0 != .zero } || grips != Self.plain || puppet.contains { $0.offset != .zero }
    }

    private static func bezier(_ a: Vector, _ b: Vector, _ c: Vector, _ d: Vector, _ t: Double) -> Vector {
        let r: Double = 1 - t
        let w0: Double = r * r * r, w1: Double = 3 * r * r * t, w2: Double = 3 * r * t * t, w3: Double = t * t * t
        return a * w0 + b * w1 + c * w2 + d * w3
    }

    /// A document offset in the box's own units: `LayerTransform` is affine, so one point's difference is every point's.
    private static func unit(_ delta: Vector, in transform: LayerTransform) -> Vector {
        let from = transform.unit(.zero), to = transform.unit(CGPoint(x: delta.x, y: delta.y))
        return Vector(to.x - from.x, to.y - from.y)
    }

    private func anchors(_ transform: LayerTransform) -> [Vector] {
        nodes.indices.map { i in
            let p = transform.point(CGPoint(x: Double(i % 4) / 3, y: Double(i / 4) / 3))
            return Vector(p.x + nodes[i].x, p.y + nodes[i].y)
        }
    }

    /// Each handle's reach from its anchor, in document pixels.
    private func reaches(_ transform: LayerTransform) -> [Vector] {
        let origin = transform.point(.zero)
        return grips.map { grip in
            let p = transform.point(CGPoint(x: grip.x, y: grip.y))
            return Vector(p.x - origin.x, p.y - origin.y)
        }
    }

    /// Where (u, v) lands by the grid alone, before the puppet pins: the cell's four edges as cubic Béziers, blended
    /// across it (a Coons patch). Neighboring cells share an edge's curve and its handles, so the surface stays smooth
    /// across it.
    private func meshed(_ u: Double, _ v: Double, anchors: [Vector], reaches: [Vector]) -> Vector {
        let u = min(1, max(0, u)), v = min(1, max(0, v))
        let x = min(2, Int(u * 3)), y = min(2, Int(v * 3))
        let s: Double = u * 3 - Double(x), t: Double = v * 3 - Double(y)
        let s1: Double = 1 - s, t1: Double = 1 - t
        let i = y * 4 + x
        func edge(_ a: Int, _ b: Int, _ leaving: Int, _ arriving: Int, _ p: Double) -> Vector {
            let from = anchors[a], to = anchors[b]
            return Self.bezier(from, from + reaches[Self.slot(a, leaving)], to + reaches[Self.slot(b, arriving)], to, p)
        }
        let top = edge(i, i + 1, 1, 0, s), bottom = edge(i + 4, i + 5, 1, 0, s)
        let left = edge(i, i + 4, 3, 2, t), right = edge(i + 1, i + 5, 3, 2, t)
        let c00 = anchors[i] * (s1 * t1), c10 = anchors[i + 1] * (s * t1)
        let c01 = anchors[i + 4] * (s1 * t), c11 = anchors[i + 5] * (s * t)
        var point = top * t1 + bottom * t
        point += left * s1 + right * s
        point -= c00 + c10 + c01 + c11
        return point
    }

    /// A control dragged by `delta` (document pixels). An anchor carries its handles with it; a handle bends the line
    /// through its anchor, and with `unified` its opposite turns and stretches with it, so the line stays smooth
    /// through the anchor.
    func moved(_ index: Int, by delta: Vector, in transform: LayerTransform, unified: Bool = true) -> Self {
        var result = self
        if index < 16 {
            guard !pins.contains(index) else { return self }
            result.nodes[index] += delta
            return result
        }
        guard Self.exists(index), !pins.contains(Self.anchor(of: index)) else { return self }
        result.grips[index - 16] += Self.unit(delta, in: transform)
        if unified, let other = Self.opposite(index) { result.grips[other - 16] = -result.grips[index - 16] }
        return result
    }

    /// The sixteen anchors, then each anchor's four handle tips.
    func controls(_ transform: LayerTransform) -> [CGPoint] {
        let anchors = anchors(transform), reaches = reaches(transform)
        var points = anchors.map { CGPoint(x: $0.x, y: $0.y) }
        points.reserveCapacity(80)
        for anchor in anchors.indices {
            for kind in 0..<4 {
                let reach = reaches[Self.slot(anchor, kind)]
                points.append(CGPoint(x: anchors[anchor].x + reach.x, y: anchors[anchor].y + reach.y))
            }
        }
        return points
    }

    func moved(_ target: DragTarget, by delta: Vector, in transform: LayerTransform, unified: Bool = true) -> Self {
        switch target {
        case .control(let index): return moved(index, by: delta, in: transform, unified: unified)
        case .puppet(let index):
            guard puppet.indices.contains(index) else { return self }
            var result = self
            result.puppet[index].offset += delta
            return result
        case .surface(let spot):
            let u = min(1, max(0, Double(spot.x))), v = min(1, max(0, Double(spot.y)))
            // The anchors round the grabbed place follow it, the nearest most, and the place itself goes the whole way.
            var weights = [Double](repeating: 0, count: 16)
            for i in nodes.indices where !pins.contains(i) {
                let dx = Double(i % 4) / 3 - u, dy = Double(i / 4) / 3 - v
                let far = (dx * dx + dy * dy) / (Self.falloff * Self.falloff)
                weights[i] = far < 1 ? (1 - far) * (1 - far) : 0
            }
            guard weights.contains(where: { $0 > 0 }) else { return self }
            let before = meshed(u, v, anchors: anchors(transform), reaches: reaches(transform))
            var result = self
            for i in nodes.indices { result.nodes[i] += delta * weights[i] }
            let after = result.meshed(u, v, anchors: result.anchors(transform), reaches: result.reaches(transform))
            let raw = after - before, length = (raw * raw).sum()
            guard length > 1e-12 else { return self }
            // Scaled so the grabbed place lands under the pointer, however far the anchors had to go for it.
            let gain = min(4, max(0, (delta * raw).sum() / length))
            result = self
            for i in nodes.indices { result.nodes[i] += delta * (weights[i] * gain) }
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

    /// The overlay and the raster sample this same surface.
    func grid(_ transform: LayerTransform, divisions: Int) -> [CGPoint] {
        var points: [CGPoint] = []
        points.reserveCapacity((divisions + 1) * (divisions + 1))
        // Untouched, the grid is the box itself: its points exactly, with no arithmetic to drift.
        if !changed {
            for row in 0...divisions {
                for column in 0...divisions {
                    points.append(transform.point(CGPoint(x: Double(column) / Double(divisions), y: Double(row) / Double(divisions))))
                }
            }
            return points
        }
        let anchors = anchors(transform), reaches = reaches(transform)
        let pulls = pulls(anchors: anchors, reaches: reaches)
        for row in 0...divisions {
            let v = Double(row) / Double(divisions)
            for column in 0...divisions {
                let moved = Self.puppetMoved(meshed(Double(column) / Double(divisions), v, anchors: anchors, reaches: reaches), pulls)
                points.append(CGPoint(x: moved.x, y: moved.y))
            }
        }
        return points
    }

    /// The pins as pulls: where each one's place lies by the grid, and where it has been dragged to.
    private func pulls(anchors: [Vector], reaches: [Vector]) -> [(from: Vector, to: Vector)] {
        puppet.map { pin in
            let from = meshed(Double(pin.unit.x), Double(pin.unit.y), anchors: anchors, reaches: reaches)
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
        let anchors = anchors(transform), reaches = reaches(transform)
        return pulls(anchors: anchors, reaches: reaches).map { CGPoint(x: $0.to.x, y: $0.to.y) }
    }

    /// A pin put on the surface at `unit` (a place in the box, as `surfacePoint` finds it under the pointer), holding that
    /// place where it lies now: placing a pin moves nothing. Its index.
    @discardableResult mutating func addPuppetPin(at unit: CGPoint, transform: LayerTransform) -> Int {
        let anchors = anchors(transform), reaches = reaches(transform)
        let from = meshed(Double(unit.x), Double(unit.y), anchors: anchors, reaches: reaches)
        let now = Self.puppetMoved(from, pulls(anchors: anchors, reaches: reaches))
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
        let toPixels = pixelToDocument.inverted()
        let anchors = anchors(transform), reaches = reaches(transform), pulls = pulls(anchors: anchors, reaches: reaches)
        func carry(_ point: CGPoint) -> CGPoint {
            let pixel = point.applying(toPixels)
            var u = Double(pixel.x / pixelSize.width), v = Double(pixel.y / pixelSize.height)
            if transform.flipX { u = 1 - u }
            if transform.flipY { v = 1 - v }
            let moved = Self.puppetMoved(meshed(u, v, anchors: anchors, reaches: reaches), pulls)
            return CGPoint(x: moved.x, y: moved.y)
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
        let phase = transformPhase
        guard phase.isActive else { return canTransform || canTransformSelection }
        // Selected pixels being transformed (⌘T with a selection) take the mesh too, as Photoshop's Warp does.
        return phase.layerID == layer.id && !phase.isDistorted && !phase.hasMesh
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
