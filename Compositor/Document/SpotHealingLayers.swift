import AppKit

/// Spot Healing's strokes sampling all layers that have ended and not landed in their layers yet: the first is being worked
/// out away from the main thread (`LayersHealing`), and those laid meanwhile wait for it. The canvas shows them all.
@MainActor final class PendingHealing {
    struct Stroke {
        var stroke: BrushStroke
        let input: [(point: CGPoint, pressure: CGFloat)]
    }
    var strokes: [Stroke]
    /// The document the first is worked out from.
    let document: CanvasDocument
    fileprivate var work: Task<(image: CGImage, replacing: Bool), Error>?

    fileprivate init(_ strokes: [Stroke], document: CanvasDocument) {
        self.strokes = strokes
        self.document = document
    }
    fileprivate func last(on id: UUID) -> BrushStroke? { strokes.last { $0.stroke.layer.id == id }?.stroke }
}

extension EditorSession {
    /// Busy with something a stroke can't be laid during, as it can while the one before it is being healed.
    var refusesStrokes: Bool { isProjectBusy && healing == nil }

    /// Whether Spot Healing can lay another stroke, to be healed once the ones before it are.
    var canQueueHealing: Bool {
        guard healing != nil, tool == .spotHealing, brushStroke == nil, !isMaskSelected, selectedLayerIDs.count == 1, let layer = activeLayer
        else { return false }
        return !layer.isGroup && layer.adjustment == nil && selection?.isEmpty != true && document?.effectiveVisibleIDs.contains(layer.id) == true
    }

    /// The stroke the canvas shows on layer `id`: the one being laid, or the last still to be healed, each with those
    /// before it under it.
    func strokeShown(on id: UUID) -> BrushStroke? {
        brushStroke?.layer.id == id ? brushStroke : healing?.last(on: id)
    }

    /// Has the picture under the active layer made while Spot Healing is at rest, so a stroke finds it there.
    func prepareHealing() {
        guard tool == .spotHealing, spotHealingSamplesAllLayers, !isMaskSelected, let layer = activeLayer, let document,
              let parts = document.layersToHeal(on: layer.id) else { return }
        _ = pictureUnder(parts.under, layer: layer, retrying: false)
    }

    private func pictureUnder(_ layers: [ImageLayer], layer: ImageLayer, retrying: Bool) -> ShownComposite.Work? {
        guard !layers.isEmpty, let shown = shownSnapshot(of: layers) else { return nil }
        return underHealing.work(of: shown, sixteenBit: healsSixteenBit(layer), retrying: retrying)
    }

    /// A 16-bit layer stays one, and an empty one takes the depth of what it is healed from.
    private func healsSixteenBit(_ layer: ImageLayer) -> Bool {
        layer.asset.map { $0.deep != nil } ?? (document?.layers(through: [layer.id]) ?? []).contains { sampled in
            sampled.isVisible && document?.compareHidden.contains(sampled.id) == false && displayedLayer(for: sampled).asset?.deep != nil
        }
    }

    /// Everything healing `stroke` takes, as it is now. Nil when nothing was painted on the canvas.
    private func layersHealing(_ stroke: BrushStroke) -> LayersHealing? {
        let layer = stroke.layer
        guard let document, let painted = stroke.paintedArea, let parts = document.layersToHeal(on: layer.id),
              let index = parts.over.firstIndex(where: { $0.id == layer.id }), let shown = shownSnapshot(of: parts.over) else { return nil }
        let canvas = CGRect(origin: .zero, size: document.size)
        let spot = painted.applying(stroke.pixelToDocument).integral.insetBy(dx: -2, dy: -2).intersection(canvas)
        guard spot.width >= 1, spot.height >= 1 else { return nil }
        // Room for the kernel's patch search, as in `BrushStroke.heal`, and nothing further is composited.
        let reach = (max(spot.width, spot.height) + 32) * 3.2
        var spare = parts.over
        // A mask lying with its layer stays where it is as the layer's pixels are swapped for the spot's.
        if let mask = spare[index].mask, mask.placement == nil {
            let place = spare[index].transform
            spare[index].mask?.placement = place
        }
        spare[index].transform = LayerTransform(origin: spot.origin, size: spot.size)
        spare[index].gifAnimation = nil
        spare[index].asset = nil
        guard let empty = shownSnapshot(of: spare) else { return nil }
        return LayersHealing(under: pictureUnder(parts.under, layer: layer, retrying: true), shown: shown, spare: empty, layer: layer.id,
                             margin: parts.margin, spot: spot, region: spot.insetBy(dx: -reach, dy: -reach).integral.intersection(canvas),
                             coverage: stroke.paintedCoverage, pixelToDocument: stroke.pixelToDocument, sixteenBit: healsSixteenBit(layer),
                             mode: stroke.settings.healingMode, opacity: stroke.settings.opacity,
                             solves: displayedBlendMode(for: layer) == .normal)
    }

    /// A stroke has ended that samples all layers, or that was laid while another was being healed: it goes on showing
    /// until it lands, as one undo step, with the project busy. Those before it land first.
    func heal(_ stroke: BrushStroke, input: [(point: CGPoint, pressure: CGFloat)]) throws {
        let ended = PendingHealing.Stroke(stroke: stroke, input: input)
        if let healing { healing.strokes.append(ended) } else { try healNext(of: [ended]) }
    }

    private func healNext(of strokes: [PendingHealing.Stroke]) throws {
        guard let stroke = strokes.first?.stroke, let document else { return }
        guard stroke.settings.healsFromAllLayers else {
            // The options bar was set back to This Layer in the meantime.
            try stroke.heal()
            if !stroke.patches.isEmpty { try commitPaintSnapshot(stroke) }
            return try healNext(after: strokes)
        }
        guard let work = layersHealing(stroke) else { return try healNext(after: strokes) }
        let pending = PendingHealing(strokes, document: document)
        let making = Task.detached(priority: .userInitiated) { try work.patch() }
        pending.work = making
        healing = pending
        isProjectBusy = true
        Task { [weak self] in
            let made = await making.result
            self?.land(made, of: pending, sixteenBit: work.sixteenBit, at: work.spot)
        }
    }

    /// The strokes after the first of `strokes`, which has landed, laid again on the layer as it is now.
    private func healNext(after strokes: [PendingHealing.Stroke]) throws {
        guard strokes.count > 1 else { return }
        var next: [PendingHealing.Stroke] = []
        for waiting in strokes.dropFirst() {
            let earlier = next.last { $0.stroke.layer.id == waiting.stroke.layer.id }?.stroke
            next.append(.init(stroke: try laidAgain(waiting.stroke, waiting.input, over: earlier, ended: true), input: waiting.input))
        }
        try healNext(of: next)
    }

    private func land(_ made: Result<(image: CGImage, replacing: Bool), Error>, of pending: PendingHealing, sixteenBit: Bool, at spot: CGRect) {
        // Given up in the meantime.
        guard healing === pending else { return }
        healing = nil
        defer {
            if healing == nil { isProjectBusy = false }
            brushRevision += 1
        }
        do {
            // Another project: nothing of this one's is left to heal.
            if let document, document.id == pending.document.id, let stroke = pending.strokes.first?.stroke {
                guard document.size == pending.document.size, document.layers == pending.document.layers else { throw LayersChanged() }
                let patch = try made.get()
                try stroke.paintHealed(patch.image, at: spot, replacing: patch.replacing, sixteenBit: sixteenBit)
                try commitPaintSnapshot(stroke)
                try healNext(after: pending.strokes)
            }
        } catch { brushError = error.localizedDescription }
        // One still being laid goes on, on the layer as it is now.
        if let stroke = brushStroke, stroke.settings.healing {
            do { brushStroke = try laidAgain(stroke, brushInput, over: healing?.last(on: stroke.layer.id), ended: false) } catch { cancelBrush() }
        }
        prepareHealing()
    }

    private struct LayersChanged: LocalizedError {
        var errorDescription: String? { String(localized: "The layers changed in the meantime. Try again.") }
    }

    /// `stroke`, whose points were `input`, laid on its layer as it is now, showing over `earlier`.
    private func laidAgain(_ stroke: BrushStroke, _ input: [(point: CGPoint, pressure: CGFloat)], over earlier: BrushStroke?,
                           ended: Bool, onGPU: Bool = true) throws -> BrushStroke {
        guard let layer = document?.layers.first(where: { $0.id == stroke.layer.id }) else { throw LayersChanged() }
        let fresh = try makeRasterEdit(for: layer, settings: stroke.settings, useGPU: onGPU && stroke.usesGPU)
        fresh.selectionClip = stroke.selectionClip
        if let earlier { fresh.show(over: earlier) }
        do {
            try fresh.replay(input)
            if ended { try fresh.flush() }
        } catch is MetalBrushCoverage.Failed where onGPU && stroke.usesGPU {
            return try laidAgain(stroke, input, over: earlier, ended: ended, onGPU: false)
        }
        return fresh
    }

    /// Undo, or Esc, while strokes are still to be healed: the last of them is taken back.
    func giveUpHealing() {
        guard let healing, brushStroke == nil else { return }
        healing.strokes.removeLast()
        if healing.strokes.isEmpty {
            healing.work?.cancel()
            self.healing = nil
            isProjectBusy = false
        }
        brushRevision += 1
    }

    /// Waits until every stroke has been healed.
    func healingLanded() async {
        while healing != nil { await waitForProjectAccess() }
    }
}
