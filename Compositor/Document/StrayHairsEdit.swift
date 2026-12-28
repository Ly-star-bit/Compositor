import AppKit
import Observation

/// Filter › Remove Stray Hairs's open panel. The new layer it makes shows in the document itself.
@MainActor @Observable
final class StrayHairsEdit {
    var settings = StrayHairsSettings()
    var showsPreview = true
    /// Something is still being worked out for the sliders as they are.
    fileprivate(set) var isWorking = false
    /// OK was pressed, and waits for that.
    fileprivate(set) var isApplying = false
    /// The sliders wait for the hair to be found.
    fileprivate(set) var isReady = false
    fileprivate(set) var problem: String?
    /// What the result leaves out, or that there is none.
    fileprivate(set) var note: String?

    @ObservationIgnored let layerID: UUID
    @ObservationIgnored let start: PanelEditStart
    /// The layer the strands' backdrop goes to.
    @ObservationIgnored let madeID = UUID()
    @ObservationIgnored fileprivate let input: StrayHairsInput
    @ObservationIgnored fileprivate var wanted = 0
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    @ObservationIgnored fileprivate var shown: StrayHairsInput.Result?

    var canFinish: Bool { isReady && (isWorking || shown?.mask != nil) && !isApplying }

    fileprivate init(layerID: UUID, start: PanelEditStart, input: StrayHairsInput) {
        self.layerID = layerID
        self.start = start
        self.input = input
    }

    /// Until everything asked for so far has been worked out and shown.
    func settle() async { await task?.value }
}

/// What the panel works from, and what it has worked out. Only the edit's one task calls it, a step at a time.
nonisolated private final class StrayHairsInput: @unchecked Sendable {
    struct Result {
        /// The new layer's pixels and mask; nil when nothing is to be taken out.
        var asset: ImportedImage?
        var mask: ImportedImage?
        var busy: Double
    }
    let source: ImportedImage
    let selection: SelectionClip?
    let pixelToDocument: CGAffineTransform
    /// Finds the people and their hair.
    let find: Finder
    typealias Finder = @Sendable (CGImage, CGImage?) throws -> StrayHairs.Heads
    private var selected: CGImage?
    private var heads: StrayHairs.Heads?
    private var lines: (thickness: Double, distance: Double, lines: StrayHairs.Lines)?
    private var cleared: ImportedImage?

    init(source: ImportedImage, selection: SelectionClip?, pixelToDocument: CGAffineTransform, find: @escaping Finder) {
        self.source = source
        self.selection = selection
        self.pixelToDocument = pixelToDocument
        self.find = find
    }

    /// Finds the hair, and says how wide its strands are likely to be.
    func prepare() throws -> Double {
        try autoreleasepool {
            if let selection {
                selected = try PixelAdjust.coverage(selection, width: source.image.width, height: source.image.height, pixelToDocument: pixelToDocument)
            }
            let heads = try find(source.image, selected)
            self.heads = heads
            return StrayHairs.thickness(forUnit: heads.unit)
        }
    }

    func result(_ settings: StrayHairsSettings) throws -> Result {
        try autoreleasepool {
            guard let heads else { throw ExportError.render }
            let found: StrayHairs.Lines
            if let lines, lines.thickness == settings.thickness, lines.distance == settings.distance { found = lines.lines } else {
                found = try StrayHairs.lines(about: heads, thickness: settings.thickness, distance: settings.distance)
                lines = (settings.thickness, settings.distance, found)
                cleared = nil
            }
            guard let marks = try StrayHairs.marks(found, amount: settings.amount) else { return Result(busy: found.busy) }
            if cleared == nil {
                // At the layer's depth: what is copied from it keeps its 16 bits.
                cleared = try DeepLayer.restored(StrayHairs.cleared(found, in: heads), over: source, name: source.name)
            }
            let mask = try StrayHairs.mask(marks, of: found, in: heads, selected: selected)
            return Result(asset: cleared, mask: try LayerMask.asset(from: mask), busy: found.busy)
        }
    }
}

extension EditorSession {
    private var strayHairsEdit: StrayHairsEdit? {
        if case .strayHairs(let edit) = panelEdit { edit } else { nil }
    }

    var canRemoveStrayHairs: Bool { canEditLayers && effectsEditing == nil && activeLayer != nil && selectedLayerIDs.count == 1 }

    /// Opens Filter › Remove Stray Hairs on the active layer: only within the selection, if there is one.
    func beginRemoveStrayHairs(finding find: @escaping @Sendable (CGImage, CGImage?) throws -> StrayHairs.Heads = { try StrayHairs.heads(in: $0, selected: $1) }) {
        guard canRemoveStrayHairs, let document, let start = panelEditStart, let layer = activeLayer else { return }
        guard document.effectiveVisibleIDs.contains(layer.id), let asset = displayedAsset(for: layer), layer.gifAnimation == nil, layer.movie == nil else {
            brushError = String(localized: "Remove Stray Hairs works on a visible layer with a photo. Choose one first.")
            return
        }
        guard document.layers.count < 10_000 else { return }
        let selected = selection.flatMap { $0.isEmpty ? nil : try? $0.clip(canvas: document.size) }
        let input = StrayHairsInput(source: asset, selection: selected,
                                    pixelToDocument: BrushRaster.pixelToDocument(layer.transform, width: asset.image.width, height: asset.image.height),
                                    find: find)
        let edit = StrayHairsEdit(layerID: layer.id, start: start, input: input)
        beginPanelEdit(.strayHairs(edit))
        edit.isWorking = true
        edit.task = Task {
            let found = await Task.detached(priority: .userInitiated) { Result { try input.prepare() } }.value
            guard strayHairsEdit === edit else { return }
            switch found {
            case .failure(let error):
                edit.problem = error.localizedDescription
                edit.isWorking = false
            case .success(let thickness):
                edit.settings.thickness = thickness
                edit.isReady = true
                await followStrayHairs(edit)
            }
        }
    }

    /// Works out the strands anew for the panel's sliders and shows the result. While that is being done further changes only
    /// ask for another round.
    func updateStrayHairs() {
        guard let edit = strayHairsEdit, edit.isReady else { return }
        edit.wanted += 1
        guard !edit.isWorking else { return }
        edit.isWorking = true
        edit.task = Task { await followStrayHairs(edit) }
    }

    private func followStrayHairs(_ edit: StrayHairsEdit) async {
        var done: Int?
        while strayHairsEdit === edit, done != edit.wanted {
            let round = edit.wanted, input = edit.input, settings = edit.settings
            let made = await Task.detached(priority: .userInitiated) { Result { try input.result(settings) } }.value
            guard strayHairsEdit === edit else { return }
            switch made {
            case .success(let result):
                edit.problem = nil
                edit.shown = result
                edit.note = result.mask == nil ? String(localized: "No stray hairs were found.")
                    : result.busy > 0.06 ? String(localized: "The background is busy in places. Strands that can’t be told from it were left alone.") : nil
                showStrayHairs()
            case .failure(let error):
                edit.problem = error.localizedDescription
                edit.shown = nil
            }
            done = round
        }
        edit.isWorking = false
    }

    /// The layers with the new one above the photo, clipped to it: the photo's own mask and opacity then hold for it too.
    private func layersWithStrayHairs(_ edit: StrayHairsEdit) -> [ImageLayer]? {
        guard let result = edit.shown, let asset = result.asset, let mask = result.mask,
              let index = edit.start.layers.firstIndex(where: { $0.id == edit.layerID }) else { return nil }
        var layers = edit.start.layers
        let photo = layers[index]
        layers.insert(ImageLayer(id: edit.madeID, asset: asset, name: String(localized: "Stray Hairs Removed"), isVisible: true, transform: photo.transform,
                                 parentID: photo.parentID, mask: LayerMask(asset: mask), maskSourceID: photo.maskSourceID ?? photo.id), at: index + 1)
        return layers
    }

    /// Puts the result as it is in the document, or takes it out while the panel's Preview is off.
    func showStrayHairs() {
        guard let edit = strayHairsEdit else { return }
        document?.layers = (edit.showsPreview ? layersWithStrayHairs(edit) : nil) ?? edit.start.layers
        brushRevision += 1
    }

    /// OK, once the sliders as they are have been worked out: the new layer's mask is left selected, to paint strands back
    /// with black or more of them away with white.
    func commitRemoveStrayHairs() async {
        guard let edit = strayHairsEdit, edit.canFinish else { return }
        edit.isApplying = true
        await edit.settle()
        guard strayHairsEdit === edit else { return }
        guard let layers = layersWithStrayHairs(edit) else {
            edit.isApplying = false
            return
        }
        document?.layers = layers
        activeLayerID = edit.madeID
        isMaskSelected = true
        finishPanelEdit()
    }

    func cancelRemoveStrayHairs() {
        guard let edit = strayHairsEdit else { return }
        cancelPanelEdit(to: edit.start)
    }
}
