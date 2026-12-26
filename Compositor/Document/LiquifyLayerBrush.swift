import AppKit

/// Liquify's brush on a liquify layer. It works as it does on a photo (`beginWarp`), on a copy of the picture under the
/// layer as the layer's face and body warps leave it; the layer keeps only how far things moved, on its field's grid, and
/// is drawn from that. The photo under it is never touched.
extension EditorSession {
    /// The picture under `id`, as the canvas shows it: the layers below, the folders and live masks they're drawn
    /// through, and nothing else. `onCanvas`: with what only the canvas shows (see `shownSnapshot`). `hidden`: a layer to
    /// leave out.
    func snapshot(under id: UUID, onCanvas: Bool = false, without hidden: UUID? = nil) -> ProjectSnapshot? {
        guard let document else { return nil }
        let entries = LayerHierarchy.entries(document.layers.map(\.hierarchyRecord))
        var kept = Set(entries.prefix { $0.layer.id != id }.map(\.layer.id))
        kept.formUnion(document.layers.filter(\.isGroup).map(\.id))
        // Live masks take their coverage from layers that may be anywhere.
        var sources = document.layers.filter { kept.contains($0.id) }.compactMap(\.maskSourceID)
        while let source = sources.popLast() {
            guard kept.insert(source).inserted else { continue }
            if let next = document.layers.first(where: { $0.id == source })?.maskSourceID { sources.append(next) }
        }
        kept.remove(id)
        if let hidden { kept.remove(hidden) }
        return shownSnapshot(of: document.layers.filter { kept.contains($0.id) }, onCanvas: onCanvas)
    }

    /// The picture as it shows with `id` and the layers below it, and nothing above: what a new liquify layer placed
    /// just over `id` will reshape.
    func snapshot(through id: UUID, onCanvas: Bool = false) -> ProjectSnapshot? {
        guard let document else { return nil }
        let entries = LayerHierarchy.entries(document.layers.map(\.hierarchyRecord))
        guard let at = entries.firstIndex(where: { $0.layer.id == id }) else { return nil }
        var kept = Set(entries[0...at].map(\.layer.id))
        kept.formUnion(document.layers.filter(\.isGroup).map(\.id))
        var sources = document.layers.filter { kept.contains($0.id) }.compactMap(\.maskSourceID)
        while let source = sources.popLast() {
            guard kept.insert(source).inserted else { continue }
            if let next = document.layers.first(where: { $0.id == source })?.maskSourceID { sources.append(next) }
        }
        return shownSnapshot(of: document.layers.filter { kept.contains($0.id) }, onCanvas: onCanvas)
    }

    /// The liquify layer Liquify's window would edit now: the active one, or the nearest shown one above the active
    /// layer, so a click on the photo beneath a liquify layer opens that layer instead of changing the photo's pixels.
    func liquifyWorkspaceTarget() -> UUID? {
        guard let document, let active = activeLayer else { return nil }
        if !isMaskSelected, active.isLiquifyLayer { return active.id }
        let entries = LayerHierarchy.entries(document.layers.map(\.hierarchyRecord))
        guard let at = entries.firstIndex(where: { $0.layer.id == active.id }) else { return nil }
        let visible = document.effectiveVisibleIDs
        for entry in entries[(at + 1)...] {
            guard entry.layer.adjustment?.kind == .liquify, entry.layer.maskSourceID == nil, visible.contains(entry.layer.id) else { continue }
            return entry.layer.id
        }
        return nil
    }

    /// Liquify's brush down on the active liquify layer.
    func beginLiquifyLayerStroke(at point: CGPoint, pressure: CGFloat?) {
        guard canEditLayers, brushStroke == nil, warpStroke == nil, let active = activeLayer, let document,
              var adjustment = active.adjustment else { return }
        if blurMode != .liquify {
            brushError = String(localized: "Smudge and Blur work on a layer’s pixels. On a liquify layer, choose Liquify.")
            return
        }
        if selectedLayerIDs.count != 1 || !document.effectiveVisibleIDs.contains(active.id) || selection?.isEmpty == true {
            brushError = String(localized: "Select just the liquify layer, shown, with something selected if there’s a selection.")
            return
        }
        if active.maskSourceID != nil {
            brushError = String(localized: "A clipped liquify layer can’t be brushed. Release its clipping mask first.")
            return
        }
        guard MetalWarp.pipelines != nil else {
            brushError = String(localized: "Brushing a liquify layer needs the graphics processor, which isn’t available.")
            return
        }
        guard MetalWarp.fits(width: document.width, height: document.height) else {
            brushError = String(localized: "A liquify layer can be brushed on canvases up to \(DocumentLimits.maxTextureSide) pixels a side.")
            return
        }
        finishOpacityEdit()
        let size = document.size
        var settings = adjustment.liquifySettings ?? LiquifyLayerSettings(canvas: size)
        var transform = displayedTransform(for: active)
        // A layer that no longer covers the canvas is laid over it again, so the brush is kept wherever it goes.
        if !LiquifyLayerSettings.covers(transform, canvas: size) {
            settings = settings.regridded(over: size, from: settings.placement(transform))
            transform = LayerTransform(origin: .zero, size: size, sampling: transform.sampling)
        }
        guard let under = snapshot(under: active.id) else { return }
        let earlier = liquifySession
        let continuing = earlier.flatMap { session in
            !session.released && session.layerID == active.id && session.canvas == size && session.transform == transform
                && session.field === settings.brush && session.warps == (settings.face, settings.body)
                && session.under?.shows(theSameAs: under) == true ? session : nil
        }
        // Nor are the Camera Raw layers under it graded again, which took most of a second: the canvas has their pictures.
        let graded = cameraRawPictures.nearest(under.manifest.layers, in: document)
        do {
            let picture: CGImage
            if let continuing {
                picture = continuing.original
            } else {
                var warps = settings
                warps.setBrush(nil)
                warps.placement = warps.placement(transform)
                adjustment.liquifySettings = warps
                picture = try adjustment.liquify(try SnapshotCompositor.composite(under, made: graded.made), region: nil, document: size)
            }
            var layer = active
            layer.transform = transform
            let stroke = try WarpStroke(layer: layer, image: picture, transform: LayerTransform(origin: .zero, size: size),
                                        canvas: size, mode: .liquify, settings: brushSettings,
                                        freeze: try selection?.clip(canvas: size), reusing: continuing?.warp)
            guard stroke.gpu != nil else {
                brushError = String(localized: "Brushing a liquify layer needs the graphics processor, which isn’t available.")
                return
            }
            if continuing == nil {
                if let brush = settings.brush {
                    var placed = settings
                    placed.placement = settings.placement(transform)
                    let map = placed.placed(over: size)
                    guard stroke.load(brush, toCell: LiquifyLayerSettings.six(map.inverted()), fromCell: LiquifyLayerSettings.four(map))
                    else { throw ProjectError.tooLarge }
                }
                // The freeze mask goes on from the session before, if it was this layer's, here, on this canvas.
                let mask = earlier.flatMap { $0.placed(layer, transform: transform, canvas: size) ? $0.freezeMask : nil }
                if let mask { stroke.gpu?.adopt(freezeMask: mask) }
                // The layer's own pixels stay as they are; its blank asset's image tells whether anything replaced them.
                let session = LiquifySession(layerID: layer.id, transform: transform, canvas: size, original: picture,
                                             warp: stroke.gpu, layerImage: active.asset?.image)
                session.field = settings.brush
                session.warps = (settings.face, settings.body)
                // One started from settings that have changed since is for this stroke alone.
                session.under = graded.isExact ? under : nil
                liquifySession = session
                if mask != nil { session.refreshOverlays(mesh: showsLiquifyMesh) }
            }
            start(stroke, at: point, pressure: pressure, on: layer.id)
        } catch { brushError = error.localizedDescription }
    }

    /// The stroke done: how far it moved things goes into the layer's field, as one step to undo.
    func finishLiquifyLayerStroke(_ warp: WarpStroke) {
        let session = liquifySession.flatMap { $0.layerID == warp.layer.id ? $0 : nil }
        defer { if showsLiquifyMesh { session?.refreshOverlays(mesh: true) } }
        guard let touched = warp.touched else { return }
        guard let session, let gpu = warp.gpu, let document, let index = document.layers.firstIndex(where: { $0.id == warp.layer.id }),
              var adjustment = document.layers[index].adjustment, adjustment.kind == .liquify else {
            liquifySession = nil
            return
        }
        let size = document.size, transform = warp.layer.transform
        var settings = adjustment.liquifySettings ?? LiquifyLayerSettings(canvas: size)
        if !LiquifyLayerSettings.covers(document.layers[index].transform, canvas: size) {
            settings = settings.regridded(over: size, from: settings.placement(document.layers[index].transform))
        }
        let region = touched.integral.intersection(CGRect(origin: .zero, size: size))
        guard !region.isNull, !region.isEmpty, let moves = gpu.offsets(in: region) else {
            liquifySession = nil
            return
        }
        settings.placement = settings.placement(transform)
        settings.takeBrushMoves(moves, region: region, canvas: size)
        settings.placement = nil
        settings.succeed(adjustment.liquifySettings)
        adjustment.liquifySettings = settings
        beginEdit(warp.mode == .liquify && warp.liquify != .push ? warp.liquify.rawValue : warp.mode.rawValue)
        self.document?.layers[index].place(at: transform)
        updateAdjustment(warp.layer.id, value: adjustment)
        endEdit()
        session.field = settings.brush
        session.touched = session.touched.map { $0.union(touched) } ?? touched
    }

    /// Restore All for a liquify layer: every brush move gone, its face and body warps kept.
    var canRestoreLiquifyLayer: Bool {
        canEditLayers && brushStroke == nil && warpStroke == nil && activeLayer?.adjustment?.liquifySettings?.brush != nil
    }
    func restoreLiquifyLayer() {
        guard canRestoreLiquifyLayer, let layer = activeLayer, var adjustment = layer.adjustment,
              var settings = adjustment.liquifySettings else { return }
        let session = currentLiquifySession
        settings.setBrush(nil)
        adjustment.liquifySettings = settings
        beginEdit("Restore All")
        updateAdjustment(layer.id, value: adjustment)
        endEdit()
        if let session {
            session.warp?.restoreAll()
            session.field = nil
            session.touched = nil
            session.refreshOverlays(mesh: showsLiquifyMesh)
        }
    }
}
