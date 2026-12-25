import CoreGraphics
import Foundation

/// A project's layers drawn into one picture, away from the canvas: what an export, a stamp, a merge or a selection made
/// from the whole picture works from. Core Graphics draws on one core, and a retouch's layers over a large photo took it
/// seconds, so the picture is drawn in strips, each on a core of its own. A strip draws the same layers in the same
/// places and keeps only its own rows, so together they are the picture drawn whole.
nonisolated struct SnapshotCompositor {
    /// Smaller pictures are drawn whole: they take no time, and the strips would cost more than they save.
    static let minimumPixels = 2_000_000
    /// The fewest rows worth a strip.
    static let minimumRows = 64
    /// Rows drawn past a strip's own at either end and then left out: scaling a layer up, Core Graphics works out the last
    /// rows it is asked for without the ones after them.
    static let overlap = 16
    /// What the pixels made for every layer before the strips start may come to, in bytes: drawn whole, only one layer's
    /// are kept at a time.
    static let preparedBudget = 1 << 30

    /// A layer's pixels ready to draw: its effects around them, or its own with the mask they're drawn through.
    private struct Picture {
        let image: CGImage
        let mask: CGImage?
        let effects: (image: CGImage, inset: CGFloat)?
    }

    private let snapshot: ProjectSnapshot
    private let sixteenBit: Bool
    private let hdr: Bool
    private let records: [UUID: ProjectLayerRecord]
    /// The layers that show, bottom to top.
    private var visible: [UUID]
    /// What the layers are drawn over: a picture of the region, made at the same depth.
    private var below: CGImage?
    /// Camera Raw layers' pictures worked out already, each in its place in the document, and at this depth.
    private var made: [UUID: (image: CGImage, frame: CGRect)] = [:]
    /// HDR layers drawn without their light brighter than white, as nothing over them recolors it.
    private var clipped: Set<UUID> = []

    /// `region` of the document (all of it, when left out) flattened: at 8 bits a channel; with `sixteenBit` at 16; and
    /// with `hdr` too in half floats, keeping light brighter than white. Where strips can be used there is one for each
    /// of `cores`, or as many as `strips` says, for the tests that check any number comes out alike. `below`: the region of
    /// the layers under these, composited already. `made`: the pictures of Camera Raw layers there are (`picture(under:)`).
    /// `clipping`: HDR layers to cut off at white before anything is drawn over them. `masking`: layers not drawn, there only
    /// for the ones clipped to them.
    static func composite(_ snapshot: ProjectSnapshot, region: CGRect? = nil, sixteenBit: Bool = false, hdr: Bool = false,
                          over below: CGImage? = nil, made: [UUID: (image: CGImage, frame: CGRect)] = [:], clipping: Set<UUID> = [],
                          masking: Set<UUID> = [],
                          cores: Int = ProcessInfo.processInfo.activeProcessorCount, strips: Int? = nil) throws -> CGImage {
        for layer in snapshot.manifest.layers {
            guard layer.imageFile == nil || snapshot.images[layer.id] != nil,
                  layer.maskFile == nil || snapshot.masks[layer.id] != nil else { throw ProjectError.missingImage }
        }
        try LiveMaskGraph.validate(snapshot.manifest.layers)
        let region = region ?? CGRect(x: 0, y: 0, width: snapshot.manifest.width, height: snapshot.manifest.height)
        return try autoreleasepool {
            var compositor = SnapshotCompositor(snapshot, sixteenBit: sixteenBit, hdr: hdr && sixteenBit)
            compositor.below = below
            compositor.made = made
            compositor.clipped = clipping
            compositor.visible.removeAll(where: masking.contains)
            return try compositor.composite(region, cores: cores, strips: strips)
        }
    }

    /// `region` of the document (all of it, when left out) flattened as the canvas shows it, at 8 bits a channel or 16: an
    /// adjustment over an HDR layer works on the light it has brighter than white, and only what comes of it is cut off
    /// at white. Without such a layer it's `composite`'s.
    static func shown(_ snapshot: ProjectSnapshot, region: CGRect? = nil, sixteenBit: Bool = false,
                      cores: Int = ProcessInfo.processInfo.activeProcessorCount) throws -> CGImage {
        let (recolored, others) = brightLayers(snapshot)
        guard !recolored.isEmpty else { return try composite(snapshot, region: region, sixteenBit: sixteenBit, cores: cores) }
        let flat = try composite(snapshot, region: region, sixteenBit: true, hdr: true, clipping: others, cores: cores)
        return try autoreleasepool { sixteenBit ? try DeepLayer.image(flat) : try DeepLayer.dithered(flat) }
    }

    /// The HDR layers that show, in two: those with an adjustment drawn over them, whose brighter light the canvas uses
    /// too (`EditorCanvas.gpuLayers`), and the others.
    static func brightLayers(_ snapshot: ProjectSnapshot) -> (recolored: Set<UUID>, others: Set<UUID>) {
        guard snapshot.images.values.contains(where: \.isHDR) else { return ([], []) }
        let visible = LayerHierarchy.visibleLayers(snapshot.manifest.layers)
        let top = visible.lastIndex { $0.adjustment != nil } ?? 0
        func bright(_ layers: ArraySlice<ProjectLayerRecord>) -> Set<UUID> {
            Set(layers.map(\.id).filter { snapshot.images[$0]?.isHDR == true })
        }
        return (bright(visible[..<top]), bright(visible[top...]))
    }

    /// What the Camera Raw layer `id` works on, and where that lies in the document: everything under it, or with the
    /// layer clipped, its base (all of it, past the canvas's edges too) and what is clipped to that under it. `made`: the
    /// pictures of other Camera Raw layers that stand, so they aren't worked out again. Nil when it isn't in the snapshot.
    static func picture(under id: UUID, in snapshot: ProjectSnapshot, sixteenBit: Bool, hdr: Bool,
                        made: [UUID: (image: CGImage, frame: CGRect)] = [:]) throws -> (image: CGImage, frame: CGRect)? {
        try LiveMaskGraph.validate(snapshot.manifest.layers)
        return try autoreleasepool {
            var compositor = SnapshotCompositor(snapshot, sixteenBit: sixteenBit, hdr: hdr && sixteenBit)
            compositor.made = made
            guard let index = compositor.visible.firstIndex(of: id) else { return nil }
            let page = CGRect(x: 0, y: 0, width: snapshot.manifest.width, height: snapshot.manifest.height)
            if let base = compositor.records[id]?.maskSourceID {
                return try compositor.renderer(page, of: compositor.visible, pictures: [:]).picture(under: id, clippedTo: base)
            }
            compositor.visible = Array(compositor.visible[..<index])
            return (try compositor.composite(page, cores: ProcessInfo.processInfo.activeProcessorCount, strips: nil), page)
        }
    }

    private init(_ snapshot: ProjectSnapshot, sixteenBit: Bool, hdr: Bool) {
        self.snapshot = snapshot
        self.sixteenBit = sixteenBit
        self.hdr = hdr
        records = Dictionary(uniqueKeysWithValues: snapshot.manifest.layers.map { ($0.id, $0) })
        visible = LayerHierarchy.visibleLayers(snapshot.manifest.layers).map(\.id)
    }

    private func composite(_ region: CGRect, cores: Int, strips wanted: Int?) throws -> CGImage {
        let page = CGRect(x: 0, y: 0, width: snapshot.manifest.width, height: snapshot.manifest.height)
        // A Camera Raw layer goes by the whole picture, so a part of it is cut from the whole.
        if below == nil, region != page, visible.contains(where: { records[$0]?.adjustment?.kind == .cameraRaw && records[$0]?.maskSourceID == nil }) {
            let whole = try composite(page, cores: cores, strips: wanted), part = try context(width: Int(region.width), height: Int(region.height))
            BrushRaster.draw(whole, in: page.offsetBy(dx: -region.minX, dy: -region.minY), mask: false, context: part)
            guard let image = part.makeImage() else { throw ExportError.render }
            return image
        }
        let width = Int(region.width), height = Int(region.height)
        let count = min(height, wanted ?? (width * height < Self.minimumPixels ? 1
            : max(1, min(cores, height / Self.minimumRows))))
        // Bottom to top: layers a strip can draw as the whole does, in strips; the ones between them, which work a pixel
        // out from others around it or from where it lies, at once over all of it.
        var drawn: CGImage?
        for run in count > 1 ? runs : [(visible, false)] {
            drawn = try autoreleasepool {
                try run.inStrips ? strips(of: run.ids, over: drawn ?? below, region, count: count) : whole(of: run.ids, over: drawn ?? below, region)
            }
        }
        return try drawn ?? whole(of: [], over: below, region)
    }

    private func whole(of ids: [UUID], over below: CGImage?, _ region: CGRect) throws -> CGImage {
        let whole = try context(width: Int(region.width), height: Int(region.height))
        draw(ids, in: region, of: region, over: below, pictures: [:], in: whole)
        guard let image = whole.makeImage() else { throw ExportError.render }
        return image
    }

    private func strips(of ids: [UUID], over below: CGImage?, _ region: CGRect, count: Int) throws -> CGImage {
        let width = Int(region.width), height = Int(region.height)
        let whole = try context(width: width, height: height)
        guard let data = whole.data else { throw ExportError.render }
        nonisolated(unsafe) let pixels = data
        let rowBytes = whole.bytesPerRow
        let strips = (0..<count).map { height * $0 / count..<height * ($0 + 1) / count }
        let drawn = strips.map { max(0, $0.lowerBound - Self.overlap)..<min(height, $0.upperBound + Self.overlap) }
        // Made before any is drawn, so running out of memory throws here. Each is one strip's alone.
        nonisolated(unsafe) let contexts = try drawn.map { try context(width: width, height: $0.count) }
        let pictures = prepare(ids)
        DispatchQueue.concurrentPerform(iterations: count) { index in
            autoreleasepool {
                let context = contexts[index], rows = drawn[index], own = strips[index]
                draw(ids, in: CGRect(x: region.minX, y: region.minY + CGFloat(rows.lowerBound), width: region.width, height: CGFloat(rows.count)),
                     of: region, over: below, pictures: pictures, in: context)
                guard let from = context.data else { return }
                memcpy(pixels + own.lowerBound * rowBytes, from + (own.lowerBound - rows.lowerBound) * rowBytes, own.count * rowBytes)
            }
        }
        guard let image = whole.makeImage() else { throw ExportError.render }
        return image
    }

    /// A clear context with the first row at the top, in the layout layers are kept in: Core Graphics copies their pixels
    /// into it as they are, where drawing part of a layer into any other can change them by a level.
    private func context(width: Int, height: Int) throws -> CGContext {
        sixteenBit ? try DeepLayer.context(width: width, height: height, hdr: hdr) : try BrushRaster.context(width: width, height: height, mask: false)
    }

    /// The layers that show in runs, bottom to top, and whether strips of each, drawn apart, come out as the run drawn
    /// whole does: nothing in it works a pixel out from others around it or from where it lies, which a strip can't see
    /// past its rows, and the pixels every strip needs aren't more than can be kept at once. A layer stays with the ones
    /// clipped to it.
    private var runs: [(ids: [UUID], inStrips: Bool)] {
        var runs: [(ids: [UUID], inStrips: Bool)] = []
        for id in visible {
            let inStrips = records[id]?.adjustment?.kind.isPerPixel ?? true
            if let source = records[id]?.maskSourceID, let last = runs.indices.last, let base = runs[last].ids.firstIndex(of: source) {
                guard runs[last].inStrips, !inStrips else { runs[last].ids.append(id); continue }
                // The whole stack goes with it.
                let stack = runs[last].ids[base...] + [id]
                runs[last].ids.removeSubrange(base...)
                if runs[last].ids.isEmpty { runs.removeLast() }
                runs.append((Array(stack), false))
            } else if let last = runs.indices.last, runs[last].inStrips == inStrips {
                runs[last].ids.append(id)
            } else {
                runs.append(([id], inStrips))
            }
        }
        for index in runs.indices where runs[index].inStrips { runs[index].inStrips = fits(runs[index].ids) }
        return runs
    }

    private func fits(_ ids: [UUID]) -> Bool {
        let made = ids.reduce(0) { total, id in
            guard let layer = records[id], let asset = snapshot.images[id] else { return total }
            let pixels = asset.image.width * asset.image.height
            return total + (sixteenBit && asset.deep != nil && (asset.raster != nil || clipped.contains(id)) ? pixels * 8 : 0)
                + (layer.effects?.visible.isEmpty == false ? pixels * 4 : 0)
        }
        return made <= Self.preparedBudget
    }

    /// What every strip needs of each layer, worked out once before they start: left to them, each would lay out a
    /// painted 16-bit layer, or draw a large layer's effects, all over again for itself.
    private func prepare(_ ids: [UUID]) -> [UUID: Picture] {
        var pictures: [UUID: Picture] = [:]
        for id in Set(ids + ids.compactMap { records[$0]?.maskSourceID }) { pictures[id] = picture(of: id) }
        // The halvings and extents drawing looks up, found here once rather than by every strip at the same moment.
        let drawn = pictures.map { (records[$0.key]?.transform, $0.value) }
        let masks = snapshot.manifest.layers.compactMap { snapshot.mask(for: $0)?.enabledImage }
        DispatchQueue.concurrentPerform(iterations: drawn.count + masks.count) { index in
            guard index < drawn.count else { _ = MaskExtent.extent(of: masks[index - drawn.count]); return }
            guard let transform = drawn[index].0 else { return }
            let picture = drawn[index].1
            _ = LayerRenderer.reduced(picture.effects?.image ?? picture.image, width: transform.size.width, device: 1, sampling: transform.sampling)
            if let mask = picture.mask {
                _ = MaskExtent.extent(of: LayerRenderer.reduced(mask, width: transform.size.width, device: 1, sampling: transform.sampling).image)
            }
        }
        return pictures
    }

    private func pixels(of asset: ImportedImage, _ id: UUID) -> CGImage {
        guard sixteenBit, let deep = try? DeepLayer.flattened(asset) else { return asset.image }
        return clipped.contains(id) ? (try? DeepLayer.image(deep)) ?? asset.image : deep
    }

    private func picture(of id: UUID) -> Picture? {
        guard let layer = records[id], let asset = snapshot.images[id] else { return nil }
        let image = pixels(of: asset, id)
        let mask = snapshot.mask(for: layer).flatMap { $0.clipImage(placement: $0.placement, over: layer.transform, width: image.width, height: image.height) }
        return Picture(image: image, mask: mask, effects: LayerEffectsRenderer.cached(image, mask: mask, effects: layer.effects))
    }

    /// Draws `ids` in `bounds` of the document, some rows of `region`, into `context`, whose pixels are those rows, over
    /// `below`. `pictures`: the layers' that were worked out beforehand; any other's is as it is drawn, and let go again.
    private func draw(_ ids: [UUID], in bounds: CGRect, of region: CGRect, over below: CGImage?, pictures: [UUID: Picture], in context: CGContext) {
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        if let below { BrushRaster.draw(below, in: region, mask: false, context: context) }
        let live = renderer(bounds, of: ids, pictures: pictures)
        FolderMaskClip.draw(ids, parent: { records[$0]?.parentID }, clip: { id in
            guard let folder = records[id], let image = snapshot.mask(for: folder)?.enabledImage else { return nil }
            let clip = FolderMaskClip(image: image, transform: folder.transform)
            return { clip.apply(center: folder.transform.center, in: $0) }
        }, in: context) { live.drawComposite($0, in: context) }
    }

    private func renderer(_ bounds: CGRect, of ids: [UUID], pictures: [UUID: Picture]) -> LiveMaskRenderer {
        let live = LiveMaskRenderer(bounds: bounds, source: { records[$0]?.maskSourceID }) { id, target in
            guard let layer = records[id], let picture = pictures[id] ?? picture(of: id) else { return }
            let opacity = layer.effectiveOpacity(in: records)
            func drawLayer(_ mode: LayerBlendMode, _ into: CGContext) {
                if let effects = picture.effects {
                    let grown = LayerEffectsRenderer.placed(layer.transform, image: effects.image, inset: effects.inset)
                    LayerRenderer.draw(effects.image, transform: grown, center: grown.center,
                        opacity: opacity, blendMode: mode, mask: nil, in: into)
                    return
                }
                LayerRenderer.draw(picture.image, transform: layer.transform, center: layer.transform.center,
                    opacity: opacity, blendMode: mode, mask: picture.mask, in: into)
            }
            let mode = layer.blendMode ?? .normal
            // Core Graphics blends these two wrong; see SeparableBlend.
            if SeparableBlend.needsSurface(mode), SeparableBlend.draw(mode, in: target, body: { drawLayer(.normal, $0) }) { return }
            drawLayer(mode, target)
        }
        live.sixteenBit = sixteenBit
        live.hdr = hdr
        live.adjustmentDocument = CGSize(width: snapshot.manifest.width, height: snapshot.manifest.height)
        live.adjustment = { records[$0]?.drawnAdjustment }
        live.adjustmentOpacity = { records[$0]?.effectiveOpacity(in: records) ?? 1 }
        live.adjustmentClip = { id, ctx in
            if let layer = records[id], let image = snapshot.mask(for: layer)?.enabledImage {
                let placed = layer.maskPlacement ?? layer.transform
                FolderMaskClip(image: image, transform: placed).apply(center: placed.center, in: ctx)
            }
        }
        live.adjustmentArea = { id in
            guard let layer = records[id], let image = snapshot.mask(for: layer)?.enabledImage else { return nil }
            let placed = layer.maskPlacement ?? layer.transform
            return FolderMaskClip(image: image, transform: placed).area(center: placed.center)
        }
        live.page = CGRect(x: 0, y: 0, width: snapshot.manifest.width, height: snapshot.manifest.height)
        live.frame = { id in
            guard let layer = records[id] else { return nil }
            return LiveMaskRenderer.frame(of: layer.transform, effects: layer.effects, image: snapshot.images[id]?.image,
                                          document: CGSize(width: snapshot.manifest.width, height: snapshot.manifest.height))
        }
        live.drawPicture = { id, target in
            guard let layer = records[id], layer.effects?.visible.isEmpty != false, let asset = snapshot.images[id] else { return false }
            let image = pixels(of: asset, id)
            LayerRenderer.draw(image, transform: layer.transform, center: layer.transform.center, in: target)
            return true
        }
        live.made = { made[$0] }
        live.prepareStacks(ids, parent: { records[$0]?.parentID }, blend: { records[$0]?.blendMode ?? .normal })
        return live
    }
}

extension EditorSession {
    /// `layers` of the document (all of them, when left out) as the canvas shows them, to be composited away from the main
    /// thread: the picture `drawLiveComposite` draws. Unlike `projectSnapshot`, which a save writes, it holds what is only
    /// being shown: a blend mode being tried, a shape's color being chosen, layers held back to compare. `onCanvas`: for a
    /// picture only the canvas shows, with the frame a movie is showing too.
    func shownSnapshot(of layers: [ImageLayer]? = nil, onCanvas: Bool = false) -> ProjectSnapshot? {
        guard let document else { return nil }
        var images: [UUID: ImportedImage] = [:]
        var masks: [UUID: ImportedImage] = [:]
        let records = (layers ?? document.layers).map { layer -> ProjectLayerRecord in
            var shown = displayedLayer(for: layer, onCanvas: onCanvas)
            shown.transform = displayedTransform(for: layer)
            shown.mask?.placement = displayedMaskPlacement(for: layer)
            if layer.adjustment != nil, transformEdit?.group != nil, let mask = displayedAdjustmentMask(for: layer, distorted: false) { shown.mask = mask }
            if layer.adjustment?.kind == .cameraRaw { shown.adjustment = displayedAdjustment(for: layer) }
            shown.blendMode = displayedBlendMode(for: layer)
            shown.isVisible = layer.isVisible && !document.compareHidden.contains(layer.id)
            images[layer.id] = shown.asset
            masks[layer.id] = shown.mask?.asset
            var record = shown.hierarchyRecord
            record.effects = shown.effects
            return record
        }
        return ProjectSnapshot(manifest: ProjectManifest(resolution: document.resolution, documentID: document.id, width: document.width,
            height: document.height, activeLayerID: activeLayerID, layers: records), images: images, masks: masks)
    }
}
