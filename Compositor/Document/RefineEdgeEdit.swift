import AppKit
import Observation

/// What Select and Mask shows the result over.
nonisolated enum RefineEdgeView: String, CaseIterable, Sendable {
    case layers = "On Layers"
    case overlay = "Red Overlay"
    case black = "On Black"
    case white = "On White"
    case checkerboard = "Checkerboard"
    var title: String { rawValue.localized }
}

/// Select › Select and Mask's open panel. The mask being made shows in the document itself; the other views put the layer
/// alone over a plain backdrop, in layers of the panel's own that the Layers panel doesn't list and that go with it.
@MainActor @Observable
final class RefineEdgeEdit {
    var settings: RefineEdgeSettings
    var view = RefineEdgeView.layers
    var showsPreview = true
    /// Something is still being worked out for the sliders as they are.
    fileprivate(set) var isWorking = false
    /// OK was pressed, and waits for that.
    fileprivate(set) var isApplying = false
    var problem: String?
    /// Whether the layer has pixels to take a backdrop's color out of; an adjustment or a folder has only its mask.
    let canDecontaminate: Bool

    @ObservationIgnored let layerID: UUID
    @ObservationIgnored let start: PanelEditStart
    /// The panel's own layers, while a view needs them.
    @ObservationIgnored fileprivate(set) var viewLayerIDs: Set<UUID> = []
    @ObservationIgnored fileprivate let input: RefineEdgeInput
    @ObservationIgnored fileprivate var wanted = 0
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
    @ObservationIgnored fileprivate var shown: RefineEdgeInput.Result?

    fileprivate init(layerID: UUID, start: PanelEditStart, settings: RefineEdgeSettings, canDecontaminate: Bool, input: RefineEdgeInput) {
        self.layerID = layerID
        self.start = start
        self.settings = settings
        self.canDecontaminate = canDecontaminate
        self.input = input
    }

    /// Until everything asked for so far has been worked out and shown.
    func settle() async { await task?.value }
}

/// What the panel works from, and what it has worked out. Only the edit's one task calls it, a step at a time.
nonisolated private final class RefineEdgeInput: @unchecked Sendable {
    enum Source {
        case image(CGImage)
        /// The picture shown, for a mask with no pixels of its own under it, laid into the mask's grid.
        case shown(ProjectSnapshot)
    }
    struct Result {
        var mask: CGImage
        /// What the overlay lies on.
        var hidden: CGImage?
        /// The layer's pixels without the old backdrop's color.
        var clean: CGImage?
        /// The mask with its thumbnail for the Layers panel.
        var asset: ImportedImage
        /// What a mask without pixels of its own is refined by.
        var picture: CGImage
        var isFull: Bool
    }
    let source: Source
    let width: Int, height: Int
    /// The layer's mask, over its whole grid, and the selection: what either hides is hidden.
    let mask: CGImage?
    let selection: SelectionClip?
    let pixelToDocument: CGAffineTransform
    /// Large layers are worked out at this size first, to follow a slider.
    static let quickSide: CGFloat = 1600
    private var prepared: (image: CGImage, mask: CGImage)?
    private var quick: (image: CGImage, mask: CGImage)?
    private var fullMatte: (radius: Double, matte: CGImage)?
    private var quickMatte: (radius: Double, matte: CGImage)?

    init(source: Source, width: Int, height: Int, mask: CGImage?, selection: SelectionClip?, pixelToDocument: CGAffineTransform) {
        self.source = source
        self.width = width
        self.height = height
        self.mask = mask
        self.selection = selection
        self.pixelToDocument = pixelToDocument
    }

    /// Whether the full size takes long enough for a smaller one to go first.
    func needsQuick(_ settings: RefineEdgeSettings) -> Bool {
        CGFloat(max(width, height)) > Self.quickSide * 1.5 && fullMatte?.radius != settings.radius
    }

    func result(_ settings: RefineEdgeSettings, full: Bool, view: RefineEdgeView) throws -> Result {
        try autoreleasepool {
            let whole = try prepare()
            let pair: (image: CGImage, mask: CGImage)
            if full { pair = whole } else {
                pair = try quick ?? (RefineEdge.reduced(whole.image, limit: Self.quickSide, isMask: false),
                                     RefineEdge.reduced(whole.mask, limit: Self.quickSide, isMask: true))
                quick = pair
            }
            let scale = Double(pair.image.width) / Double(width)
            let matte: CGImage
            if let made = full ? fullMatte : quickMatte, made.radius == settings.radius { matte = made.matte } else {
                matte = settings.radius > 0 ? try RefineEdge.matte(image: pair.image, mask: pair.mask, radius: max(1, settings.radius * scale)) : pair.mask
                if full { fullMatte = (settings.radius, matte) } else { quickMatte = (settings.radius, matte) }
            }
            let mask = try RefineEdge.adjusted(matte, settings: settings, scale: scale, width: width, height: height)
            var clean: CGImage?
            if settings.decontaminates { clean = try RefineEdge.decontaminated(pair.image, matte: matte, settings: settings, scale: scale) }
            return Result(mask: mask, hidden: view == .overlay ? try RefineEdge.inverted(mask) : nil, clean: clean,
                          asset: try LayerMask.asset(from: mask), picture: whole.image, isFull: full)
        }
    }

    private func prepare() throws -> (image: CGImage, mask: CGImage) {
        if let prepared { return prepared }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let image: CGImage
        switch source {
        case .image(let pixels): image = pixels
        case .shown(let snapshot):
            let picture = try SnapshotCompositor.composite(snapshot)
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            context.concatenate(pixelToDocument.inverted())
            BrushRaster.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height), mask: false, context: context)
            guard let laid = context.makeImage() else { throw ExportError.render }
            image = laid
        }
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(bounds)
        if let selection {
            let coverage = try PixelAdjust.coverage(selection, width: width, height: height, pixelToDocument: pixelToDocument)
            context.translateBy(x: 0, y: bounds.maxY)
            context.scaleBy(x: 1, y: -1)
            context.clip(to: bounds, mask: coverage)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -bounds.maxY)
        }
        if let mask { LayerMask.drawSmooth(mask, in: bounds, hardEdged: true, context: context) } else {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
        }
        guard let start = context.makeImage() else { throw ExportError.render }
        prepared = (image, start)
        return (image, start)
    }
}

extension EditorSession {
    private var refineEdgeEdit: RefineEdgeEdit? {
        if case .refineEdge(let edit) = panelEdit { edit } else { nil }
    }

    var canRefineEdge: Bool { canEditLayers && effectsEditing == nil && activeLayer != nil && selectedLayerIDs.count == 1 }

    /// Opens Select › Select and Mask on the active layer's mask or, with a selection, on what it would cut the layer to.
    func beginRefineEdge() {
        guard canRefineEdge, let document, let start = panelEditStart, let layer = activeLayer else { return }
        guard document.effectiveVisibleIDs.contains(layer.id) else {
            brushError = String(localized: "This layer is hidden. Show it first, to see its edge.")
            return
        }
        let selected = selection.flatMap { $0.isEmpty ? nil : try? $0.clip(canvas: document.size) }
        let hasMask = layer.mask.map { $0.asset.image.width > 1 || $0.asset.image.height > 1 } ?? false
        guard selected != nil || hasMask else {
            brushError = String(localized: "There is no edge to refine yet. Make a selection first, as with Select › Subject, or give the layer a mask.")
            return
        }
        let asset = displayedAsset(for: layer)
        let width = asset?.image.width ?? Int(layer.size.width.rounded()), height = asset?.image.height ?? Int(layer.size.height.rounded())
        guard asset != nil || layer.isGroup || layer.adjustment != nil, width > 0, height > 0, width * height <= DocumentLimits.maxSurfacePixels else {
            brushError = String(localized: "This layer has no pixels for an edge.")
            return
        }
        let source: RefineEdgeInput.Source
        if let asset { source = .image(asset.image) } else {
            // The whole picture, without what this very mask does to it.
            var shown = document.layers
            for i in shown.indices where shown[i].id == layer.id {
                if layer.isGroup { shown[i].mask = nil } else { shown[i].isVisible = false }
            }
            guard let snapshot = shownSnapshot(of: shown) else { return }
            source = .shown(snapshot)
        }
        var mask = layer.mask
        mask?.isEnabled = true
        let input = RefineEdgeInput(source: source, width: width, height: height,
                                    mask: mask?.clipImage(placement: mask?.placement, over: layer.transform, width: width, height: height),
                                    selection: selected, pixelToDocument: BrushRaster.pixelToDocument(layer.transform, width: width, height: height))
        var settings = RefineEdgeSettings()
        settings.radius = RefineEdgeSettings.radius(forWidth: width, height: height)
        let edit = RefineEdgeEdit(layerID: layer.id, start: start, settings: settings,
                                  canDecontaminate: asset != nil && layer.gifAnimation == nil && layer.movie == nil, input: input)
        beginPanelEdit(.refineEdge(edit))
        // Its ants would run along the old edge.
        self.document?.selection = nil
        updateRefineEdge()
    }

    /// Works the mask out anew for the panel's sliders and shows it, large layers at a smaller size first. While that is
    /// being done further changes only ask for another round.
    func updateRefineEdge() {
        guard let edit = refineEdgeEdit else { return }
        edit.wanted += 1
        guard !edit.isWorking else { return }
        edit.isWorking = true
        edit.task = Task {
            var done = 0
            while refineEdgeEdit === edit, done != edit.wanted {
                let round = edit.wanted, input = edit.input, settings = edit.settings, view = edit.view
                if !edit.isApplying, input.needsQuick(settings) {
                    let quick = await Task.detached(priority: .userInitiated) { try? input.result(settings, full: false, view: view) }.value
                    guard refineEdgeEdit === edit else { return }
                    if let quick { showRefineEdge(quick, for: edit) }
                    // Full size once the slider rests.
                    if edit.wanted == round, !edit.isApplying { try? await Task.sleep(for: .milliseconds(200)) }
                    if edit.wanted != round { continue }
                }
                let full = await Task.detached(priority: .userInitiated) { Result { try input.result(settings, full: true, view: view) } }.value
                guard refineEdgeEdit === edit else { return }
                switch full {
                case .success(let result):
                    edit.problem = nil
                    showRefineEdge(result, for: edit)
                case .failure(let error):
                    edit.problem = error.localizedDescription
                    edit.isApplying = false
                }
                done = round
            }
            edit.isWorking = false
        }
    }

    /// Shows a result in the document, over the backdrop chosen.
    private func showRefineEdge(_ result: RefineEdgeInput.Result, for edit: RefineEdgeEdit) {
        edit.shown = result
        var layers = edit.start.layers
        guard let size = document?.size, let index = layers.firstIndex(where: { $0.id == edit.layerID }) else { return }
        let target = layers[index]
        edit.viewLayerIDs = []
        guard edit.showsPreview else {
            document?.layers = layers
            document?.compareHidden = []
            brushRevision += 1
            return
        }
        let mask = LayerMask(asset: result.asset, isEnabled: true, placement: nil, isLinked: target.mask?.isLinked ?? true)
        layers[index].mask = mask
        if let clean = result.clean, let old = layers[index].asset {
            layers[index].asset = ImportedImage(image: clean, thumbnail: old.thumbnail, name: old.name)
        }
        guard edit.view != .layers else {
            document?.layers = layers
            document?.compareHidden = []
            brushRevision += 1
            return
        }
        // The layer alone, as it is before folders, blending and what is clipped to it.
        func plain(_ gray: CGFloat, red: Bool = false) -> ImportedImage? {
            guard let context = try? BrushRaster.context(width: 1, height: 1, mask: false) else { return nil }
            context.setFillColor(red: red ? 1 : gray, green: gray, blue: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            return context.makeImage().map { ImportedImage(image: $0, thumbnail: $0, name: "") }
        }
        var added: [ImageLayer] = []
        func add(_ asset: ImportedImage?, at transform: LayerTransform, mask: LayerMask?, opacity: Double = 1) {
            guard let asset else { return }
            added.append(ImageLayer(id: UUID(), asset: asset, name: "", isVisible: true, transform: transform, opacity: opacity, mask: mask))
        }
        let canvas = LayerTransform(origin: .zero, size: size)
        // Under the overlay, the picture as it is: the colors carried on past the edge aren't meant to be seen.
        let picture = (edit.view == .overlay ? target : layers[index]).asset ?? ImportedImage(image: result.picture, thumbnail: result.picture, name: "")
        if edit.view == .black || edit.view == .white { add(plain(edit.view == .white ? 1 : 0), at: canvas, mask: nil) }
        add(picture, at: target.transform, mask: edit.view == .overlay ? nil : mask)
        if edit.view == .overlay, let hidden = result.hidden {
            add(plain(0, red: true), at: target.transform, mask: LayerMask(asset: ImportedImage(image: hidden, thumbnail: hidden, name: "")), opacity: 0.5)
        }
        edit.viewLayerIDs = Set(added.map(\.id))
        document?.layers = layers + added
        document?.compareHidden = Set(layers.map(\.id))
        brushRevision += 1
    }

    /// OK, once the sliders as they are have been worked out at full size: the mask goes to the layer or, with the colors
    /// decontaminated, to a new layer above it, and the layer itself is hidden, as in Photoshop.
    func commitRefineEdge() async {
        guard let edit = refineEdgeEdit, !edit.isApplying else { return }
        edit.isApplying = true
        updateRefineEdge()
        await edit.settle()
        guard refineEdgeEdit === edit, edit.isApplying else { return }
        guard let result = edit.shown, result.isFull, let index = edit.start.layers.firstIndex(where: { $0.id == edit.layerID }) else {
            edit.isApplying = false
            return
        }
        var layers = edit.start.layers
        let target = layers[index]
        let mask = LayerMask(asset: result.asset, isEnabled: true, placement: nil, isLinked: target.mask?.isLinked ?? true)
        var active = target.id
        if let clean = result.clean, let old = displayedAsset(for: target) {
            // At the layer's depth: 16-bit pixels stay but for the edge's, whose colors are new.
            let made = await Task.detached(priority: .userInitiated) { Result { try DeepLayer.restored(clean, over: old, name: old.name) } }.value
            guard refineEdgeEdit === edit else { return }
            guard case .success(let asset) = made, layers.count < 10_000 else {
                if case .failure(let error) = made { edit.problem = error.localizedDescription }
                edit.isApplying = false
                return
            }
            let copy = ImageLayer(id: UUID(), asset: asset, name: DefaultName.copy(of: target.name), isVisible: true, transform: target.transform,
                                  parentID: target.parentID, opacity: target.opacity, blendMode: target.blendMode, mask: mask,
                                  maskSourceID: target.maskSourceID, effects: target.effects)
            for i in layers.indices where layers[i].maskSourceID == target.id { layers[i].maskSourceID = copy.id }
            layers[index].isVisible = false
            layers.insert(copy, at: index + 1)
            active = copy.id
        } else {
            layers[index].mask = mask
        }
        document?.layers = layers
        document?.compareHidden = []
        document?.selection = nil
        let keepsTarget = active == target.id
        activeLayerID = active
        isMaskSelected = keepsTarget && edit.start.isMaskSelected
        finishPanelEdit()
    }

    func cancelRefineEdge() {
        guard let edit = refineEdgeEdit else { return }
        cancelPanelEdit(to: edit.start)
    }
}
