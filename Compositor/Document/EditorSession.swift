import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct ImageLayer: Identifiable, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.name == rhs.name && lhs.isVisible == rhs.isVisible && lhs.transform == rhs.transform
            // Converting to 16 bits keeps the 8-bit picture and only adds the deep pixels, so both are compared.
            && lhs.asset?.image === rhs.asset?.image && lhs.asset?.deep === rhs.asset?.deep && lhs.parentID == rhs.parentID && lhs.isGroup == rhs.isGroup && lhs.opacity == rhs.opacity && lhs.blendMode == rhs.blendMode && lhs.mask == rhs.mask && lhs.maskSourceID == rhs.maskSourceID && lhs.adjustment == rhs.adjustment && lhs.shape == rhs.shape && lhs.text == rhs.text && lhs.effects == rhs.effects
            && lhs.gifAnimation == rhs.gifAnimation && lhs.movie == rhs.movie
    }
    let id: UUID
    var asset: ImportedImage?
    var transform: LayerTransform
    var origin: CGPoint { transform.origin }
    var name: String
    var isVisible = true
    var parentID: UUID?
    var isGroup = false
    var opacity: Double = 1
    var blendMode: LayerBlendMode = .normal
    var maskSourceID: UUID?
    var mask: LayerMask?
    /// Masks scoped to frames in an imported GIF. The frames remain part of this one layer.
    var movie: MovieLink?
    var gifAnimation: GIFAnimation? = nil
    var adjustment: LayerAdjustment?
    /// Set on layers the Shape tool made; see `liveShape`.
    var shape: LayerShape?
    /// A stroke and drop shadow drawn around the layer, kept apart from its pixels.
    var effects: LayerEffects?
    var text: LayerText?
    nonisolated var size: CGSize { transform.size }

    init(asset: ImportedImage, origin: CGPoint) {
        self.id = UUID()
        self.asset = asset
        self.transform = LayerTransform(origin: origin, size: CGSize(width: asset.image.width, height: asset.image.height))
        self.name = ProjectManifest.layerName(asset.name)
    }

    init(name: String, blankSize: CGSize) {
        self.id = UUID()
        self.asset = nil // Allocate pixels when painting begins, not when adding an empty layer.
        self.transform = LayerTransform(origin: .zero, size: blankSize)
        self.name = name
    }

    init(id: UUID, asset: ImportedImage?, name: String, isVisible: Bool, transform: LayerTransform, parentID: UUID? = nil, isGroup: Bool = false, opacity: Double = 1, blendMode: LayerBlendMode = .normal, mask: LayerMask? = nil, maskSourceID: UUID? = nil, adjustment: LayerAdjustment? = nil, shape: LayerShape? = nil, effects: LayerEffects? = nil, text: LayerText? = nil, gifAnimation: GIFAnimation? = nil, movie: MovieLink? = nil) {
        self.movie = movie
        self.id = id
        self.asset = asset
        self.name = name
        self.isVisible = isVisible
        self.transform = transform
        self.parentID = parentID
        self.isGroup = isGroup
        self.opacity = opacity
        self.blendMode = blendMode
        self.mask = mask
        self.gifAnimation = gifAnimation
        self.maskSourceID = maskSourceID
        self.adjustment = adjustment
        self.shape = shape
        self.effects = effects
        self.text = text
    }
}

struct CanvasDocument: Equatable {
    let id: UUID
    let width: Int
    let height: Int
    var resolution: Double = 72
    var layers: [ImageLayer] = [] // Bottom to top.
    /// User-placed alignment lines. Saved with the project; undo covers them.
    var guides: [CanvasGuide] = []
    /// What the first photo imported says of itself, for exports; empty when it says nothing, which later ones don't make
    /// up for. Part of the document so undoing the import takes it back.
    var photo: PhotoMetadata?
    /// Part of the document so undo/redo covers selection changes. Not saved to disk.
    var selection: DocumentSelection?
    /// Layers the canvas leaves out while the photo is held up against its grades and retouch (`beginCompare`): what is drawn only.
    /// Their own visibility isn't touched, nothing of it is saved or exported, and it is emptied before any edit begins,
    /// so no undo step holds it.
    var compareHidden: Set<UUID> = []
    /// Where the canvas has come through crops, turns and resizes, for what was asked for before one and comes back
    /// after it (`AIGeneration`). Undo covers it. Not saved to disk.
    var place = CanvasPlace()
    var size: CGSize { CGSize(width: width, height: height) }
    init(id: UUID = UUID(), width: Int, height: Int, layers: [ImageLayer] = [], resolution: Double = 72, guides: [CanvasGuide] = [], photo: PhotoMetadata? = nil) {
        self.id = id
        self.width = width
        self.height = height
        self.layers = layers
        self.resolution = resolution
        self.guides = guides
        self.photo = photo
    }

    // Geometry limit; raster memory limits will be established with image import.
    static func validDimension(_ value: String) -> Int? {
        guard let n = Int(value.trimmingCharacters(in: .whitespaces)),
              (1...DocumentLimits.maxSide).contains(n) else { return nil }
        return n
    }
}

enum NavigationTool: String, CaseIterable {
    case move, marquee, lasso, wand, crop, brush, spotHealing, cloneStamp, blur, gradient, shape, type, eyedropper, hand, zoom
    /// No tool (A): nothing in the tool rail is selected and canvas clicks do nothing.
    case idle
    /// Tools that paint with the brush tip, sharing its size, hardness, opacity, and keys.
    var isBrushTool: Bool { self == .brush || self == .spotHealing || self == .cloneStamp || self == .blur }
    /// Tools that draw and edit selections, sharing modifiers, moving, and nudging.
    var isSelectionTool: Bool { self == .marquee || self == .lasso || self == .wand }
    var symbol: String { self == .type ? "textformat" : self == .eyedropper ? "eyedropper" : self == .marquee ? "rectangle.dashed" : self == .lasso ? "lasso" : self == .wand ? "wand.and.stars" : self == .brush ? "paintbrush.pointed" : self == .spotHealing ? "bandage" : self == .cloneStamp ? "seal" : self == .blur ? "drop" : self == .gradient ? "square.bottomhalf.filled" : self == .shape ? "square.on.circle" : self == .crop ? "crop" : self == .move ? "arrow.up.left.and.arrow.down.right" : self == .hand ? "hand.raised" : "magnifyingglass" }
    var label: String {
        switch self {
        case .type: String(localized: "Type (T)")
        case .eyedropper: String(localized: "Eyedropper (I)")
        case .marquee: String(localized: "Marquee (M)")
        case .lasso: String(localized: "Lasso (L)")
        case .wand: String(localized: "Magic (W) · Tab switches Wand and Object")
        case .brush: String(localized: "Brush (B) · Eraser (E)")
        case .spotHealing: String(localized: "Spot Healing Brush (J)")
        case .cloneStamp: String(localized: "Clone Stamp (S) · Option-click sets the source")
        case .blur: String(localized: "Smear (R)")
        case .gradient: String(localized: "Gradient (G)")
        case .shape: String(localized: "Shape (U) · Shift-U switches Rectangle/Ellipse")
        case .crop: String(localized: "Crop (C)")
        case .move: String(localized: "Move / Transform (V)")
        case .hand: String(localized: "Hand (H)")
        case .zoom, .idle: String(localized: "Zoom (Z)")
        }
    }
}

private struct GIFLayerTimelineState {
    // History owns deleted animations until Undo expires; previews must not retain their source bytes forever.
    weak var source: GIFSource?
    let geometry: GIFFrameGeometry?
    var selectedFrameIndex: Int
    var sourceFrameIndex: Int
    var displayedAsset: ImportedImage?
    var isPlaying = false
}

@Observable
final class EditorSession {
    var skipsInitialClipboardCanvasSize = false
    var document: CanvasDocument? {
        didSet { if hasDocument != (document != nil) { hasDocument = document != nil } }
    }
    /// Whether a canvas is open, for views that need only that: one reading `document` is updated by every edit to it.
    private(set) var hasDocument = false
    /// Runtime animation data keyed by the imported layer, so switching layers restores that GIF's timeline.
    private var gifTimelinesByLayerID: [UUID: GIFLayerTimelineState] = [:]
    private func gifTimeline(for layer: ImageLayer) -> GIFLayerTimelineState? {
        guard let animation = layer.gifAnimation else { return nil }
        if let state = gifTimelinesByLayerID[layer.id],
           state.source === animation.source, state.geometry == animation.geometry,
           animation.sourceFrameIndex(for: state.selectedFrameIndex) == state.sourceFrameIndex { return state }
        return GIFLayerTimelineState(source: animation.source, geometry: animation.geometry, selectedFrameIndex: animation.selectedFrameIndex,
                                    sourceFrameIndex: animation.sourceFrameIndex(for: animation.selectedFrameIndex) ?? animation.selectedFrameIndex,
                                    displayedAsset: layer.asset)
    }
    var gifTimelineLayerID: UUID? {
        guard let layer = activeLayer, layer.gifAnimation?.source.frames.isEmpty == false else { return nil }
        return layer.id
    }
    var gifTimelineFrames: [GIFTimelineFrame] {
        guard let animation = activeLayer?.gifAnimation else { return [] }
        // The timeline applies timing overrides for playback and needs the source delays for Original.
        return animation.sourceFrames.map { frame in
            GIFTimelineFrame(index: frame.index, thumbnail: animation.framePixels[frame.index]?.thumbnail ?? frame.thumbnail,
                             duration: frame.duration)
        }
    }
    var gifTimelineTiming: GIFFrameTiming { activeLayer?.gifAnimation?.timing ?? GIFFrameTiming() }
    var gifTimelineSelectedFrameIndex: Int {
        activeLayer.flatMap { gifTimeline(for: $0)?.selectedFrameIndex } ?? 0
    }
    var gifTimelineCanEditFrames: Bool { canEditLayers && !gifTimelineIsLoadingFrame }
    /// Timing belongs to the layer and does not depend on the frame being decoded.
    var gifTimelineCanEditTiming: Bool { canEditLayers }
    var gifTimelineIsPlaying: Bool {
        activeLayer.flatMap { gifTimeline(for: $0)?.isPlaying } ?? false
    }
    var gifTimelineCanPlay: Bool { gifTimelineFrames.count > 1 }
    private var isLoadingGIFFrame = false {
        didSet {
            if !isLoadingGIFFrame {
                let waiters = projectWaiters
                projectWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
                resumeFileRequests()
            }
        }
    }
    /// Only timeline controls observe decoding, so they re-enable when it finishes without dimming shared controls.
    var gifTimelineIsLoadingFrame: Bool { isLoadingGIFFrame }
    @ObservationIgnored private var gifFrameSelectionRequestID: UUID?

    /// Frame navigation stays in runtime state; pixel edits are immutable assets stored on the animation.
    /// A shape color being chosen is drawn in place of the committed pixels and is not part of the saved document.
    func displayedAsset(for layer: ImageLayer, onCanvas: Bool = false) -> ImportedImage? {
        if onCanvas, let preview = moviePreview, preview.id == layer.id { return preview.frame }
        let saved = savedAsset(for: layer)
        if let preview = shapeColorPreview, preview.layerID == layer.id, let saved {
            return ImportedImage(image: preview.image, thumbnail: saved.thumbnail, name: saved.name)
        }
        return saved
    }

    /// The asset a save writes: the committed layer, or a GIF frame, never a shape-color preview.
    func savedAsset(for layer: ImageLayer) -> ImportedImage? {
        guard let timeline = gifTimeline(for: layer) else { return layer.asset }
        return layer.gifAnimation?.framePixels[timeline.selectedFrameIndex] ?? timeline.displayedAsset ?? layer.asset
    }

    func displayedLayer(for layer: ImageLayer, onCanvas: Bool = false) -> ImageLayer {
        guard let asset = displayedAsset(for: layer, onCanvas: onCanvas), asset.image !== layer.asset?.image else { return layer }
        var displayed = layer
        displayed.asset = asset
        return displayed
    }

    /// What Hue/Saturation, Levels or a filter is previewing on the layer, if anything.
    func colorPreviewImage(for id: UUID) -> CGImage? {
        filterEdit?.previewImage(for: id) ?? levels?.previewImage(for: id) ?? hueSaturation?.previewImage(for: id)
    }

    /// The layer its effects are made from while Hue/Saturation, Levels or a filter previews on it: the preview's
    /// pixels, drawn at `transform` (grown, for a filter that reaches past the layer's edge). A preview made on a
    /// smaller copy has its effects scaled down with it, so a stroke keeps its width. Nil when nothing previews.
    func colorPreviewLayer(for layer: ImageLayer, transform: LayerTransform) -> ImageLayer? {
        guard let image = colorPreviewImage(for: layer.id), let asset = layer.asset,
              layer.transform.size.width > 0, transform.size.width > 0 else { return nil }
        var previewing = layer
        previewing.asset = ImportedImage(image: image, thumbnail: asset.thumbnail, name: asset.name)
        // The layer's pixels per point, and the preview's: their ratio is how much smaller the preview was made.
        let full = CGFloat(asset.image.width) / layer.transform.size.width
        let shown = CGFloat(image.width) / transform.size.width
        if let effects = layer.effects, abs(shown / full - 1) > 0.001 { previewing.effects = effects.scaled(by: shown / full) }
        return previewing
    }

    func selectedGIFFrameIndex(for layerID: UUID) -> Int? {
        document?.layers.first(where: { $0.id == layerID }).flatMap { gifTimeline(for: $0)?.selectedFrameIndex }
    }

    /// The duplicate shares the clicked frame's raw preview, but owns a new pixel and mask edit target.
    func selectDuplicatedGIFFrame(_ index: Int, for layer: ImageLayer) {
        guard var timeline = gifTimeline(for: layer),
              let sourceIndex = layer.gifAnimation?.sourceFrameIndex(for: index) else { return }
        timeline.selectedFrameIndex = index
        timeline.sourceFrameIndex = sourceIndex
        gifTimelinesByLayerID[layer.id] = timeline
    }

    func currentGIFAnimation(for layer: ImageLayer) -> GIFAnimation? {
        guard var animation = layer.gifAnimation else { return nil }
        animation.selectedFrameIndex = gifTimeline(for: layer)?.selectedFrameIndex ?? animation.selectedFrameIndex
        return animation
    }

    var canvasFocusRequest = 0
    var showsSampleRing = true
    var adjustmentOriginal: LayerAdjustment?
    /// The panel the Filter menu asked a liquify layer to open (`beginAdjustmentEditing`).
    @ObservationIgnored var liquifyEditKind: FilterKind?
    /// The layer made for Camera Raw's Skin Tone that its panel is to start on (`startSkinTone`).
    @ObservationIgnored var skinToneStart: SkinToneStart?
    var adjustmentEditingID: UUID? { didSet { resumeFileRequests() } }
    /// The layer whose effects panel is open.
    var effectsEditing: LayerEffectSelection?
    var effectsEditingOriginal: LayerEffects?
    var effectSelection: LayerEffectSelection?
    @ObservationIgnored var effectsPreviews = EffectsPreviewCache()
    var projectURL: URL?
    /// The image file the document began as, opened or dropped into an empty window: until the document is saved as a
    /// project, Export offers that file's name, folder and format, so editing a PNG and writing it back is quick.
    @ObservationIgnored var sourceImageURL: URL? {
        didSet { if sourceImageURL != oldValue { originalImage = nil } }
    }
    /// That file as it was opened, when Save can write back to it (see `DirectImageSave`).
    @ObservationIgnored var originalImage: DirectImageSave.Original?
    /// What the camera recorded for the picture the document began as, read while that file was open: shown under
    /// the histogram panel, never saved in a project, so a document opened from disk has none.
    var exposureInfo: ExposureInfo?
    /// The status bar's color line: the space the document's pixels are in, and the proof being looked through. An
    /// HDR layer keeps light brighter than white in extended sRGB; a document has no background of its own, so it is
    /// always transparent.
    var colorSpaceSummary: String {
        let visible = document?.effectiveVisibleIDs ?? []
        var parts = [document?.layers.contains { visible.contains($0.id) && $0.asset?.isHDR == true } == true
                     ? String(localized: "Extended sRGB") : "sRGB", String(localized: "Transparent")]
        // What the canvas is showing through: both when both are on, and neither without a profile to convert
        // through, as the canvas then draws the document's own colors.
        if let profile = proofProfile {
            if proofsColors { parts.append(String(localized: "Proofing \(profile.name)")) }
            if showsGamutWarning { parts.append(String(localized: "Gamut Warning")) }
        }
        return parts.joined(separator: " · ")
    }
    /// Where the Layers panel is in its window (top-left origin): a layer dragged in the list stays in the list until
    /// the pointer leaves the panel.
    @ObservationIgnored var layersPanelFrame: CGRect = .zero
    /// Where the panel's blend and opacity controls are, likewise: a row dragged up over them stays the list's, and
    /// above them it leaves the list.
    @ObservationIgnored var layerControlsFrame: CGRect = .zero
    /// A layer drag is under way that may leave the list for the system's drag (above the panel's controls, or out of
    /// the panel): set as the row is picked up, so the controls are ready to take it back for the list if it returns
    /// over them (`LayerDropForwarder`), and cleared as it ends.
    var layerDragIsOutside = false
    /// The list, and the dragged row as it draws it, for `LayerDropForwarder`.
    @ObservationIgnored weak var layerList: NSTableView?
    @ObservationIgnored var layerDragImage: NSImage?
    /// Blocks overlapping edits immediately. Not observed by the UI: controls only dim via
    /// `showsBusy`, after an operation has run long enough to be worth showing, so quick
    /// edits (invert, fills, stroke commits) never flash the interface.
    @ObservationIgnored var isProjectBusy = false {
        didSet {
            if !isProjectBusy {
                let waiters = projectWaiters
                projectWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
            resumeFileRequests()
            updateBusyIndicator()
        }
    }
    /// The last ⌘E still being composited or waiting to be (see `mergeLayers`).
    var merging: Task<Void, Never>?
    /// True once `isProjectBusy` has lasted longer than `busyIndicatorDelay`. Reading it also watches for a quicker
    /// operation ending, which `isProjectBusy`, not observed, can't tell the UI: a menu drawn during a Magic Wand click
    /// that selected what was already selected kept Deselect dimmed, with nothing after it to redraw the menu.
    var showsBusy: Bool { _ = quickOperationsEnded; return busyShowing }
    private var busyShowing = false
    private var quickOperationsEnded = 0
    static let busyIndicatorDelay: Duration = .milliseconds(250)
    @ObservationIgnored private var busyIndicatorTask: Task<Void, Never>?
    private func updateBusyIndicator() {
        if isProjectBusy {
            guard busyIndicatorTask == nil, !busyShowing else { return }
            busyIndicatorTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.busyIndicatorDelay)
                guard let self, !Task.isCancelled, self.isProjectBusy else { return }
                self.busyShowing = true
                self.busyIndicatorTask = nil
            }
        } else {
            if busyIndicatorTask != nil { quickOperationsEnded += 1 }
            busyIndicatorTask?.cancel()
            busyIndicatorTask = nil
            if busyShowing { busyShowing = false }
        }
    }
    private var projectWaiters: [CheckedContinuation<Void, Never>] = []
    private var fileRequestWaiters: [CheckedContinuation<Void, Never>] = []
    var canStartProjectOperation: Bool {
        _ = showsBusy // Re-evaluate in the UI when a long operation starts or ends.
        return selectionAmountOperation == nil && colorRange == nil && panelEdit == nil && textDraft == nil && !isProjectBusy && !isImporting && brushStroke == nil && warpStroke == nil && levels == nil && !showsNewDocument && !showsImporter && renamingLayerID == nil && importError == nil && adjustmentEditingID == nil && !showsConversionSheet && !isLiquifyWorkspaceOpen
    }
    func waitForFileRequest() async {
        while !canStartProjectOperation {
            await withCheckedContinuation { fileRequestWaiters.append($0) }
        }
    }
    private func resumeFileRequests() {
        guard canStartProjectOperation else { return }
        let waiters = fileRequestWaiters
        fileRequestWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }
    func waitForProjectAccess() async {
        while isProjectBusy || isLoadingGIFFrame {
            await withCheckedContinuation { projectWaiters.append($0) }
        }
    }
    var viewport = CanvasViewport()
    var tool: NavigationTool = .move {
        didSet { if tool != oldValue { focusedBrushTipField = nil } }
    }
    var collapsedGroupIDs: Set<UUID> = []
    /// The Layers panel's search text and type filter (see LayerType). Panel state, not saved with the project.
    var layerSearchText = ""
    var layerTypeFilter: Set<LayerType> = []
    var cropRect: CGRect?
    /// Perspective is one of the Crop tool's mutually exclusive frame choices.
    var cropPerspective: Bool { cropRatioChoice == "Perspective" }
    var cropCorners: [CGPoint]?
    var cropRatioChoice = "Free"
    /// The ratio chosen last, which the tool comes back with while the app runs. Perspective isn't one.
    @ObservationIgnored var lastCropRatio = "Free"
    /// The pixels Output Size resamples the crop to; nil until it's first chosen.
    var cropOutput: CGSize?
    /// Straighten: how far the picture is turned under the frame, in degrees clockwise, until the crop is applied.
    var cropAngle = 0.0
    /// The next drag on the canvas is a line along something that should be level or upright.
    var cropStraightens = false
    var cropLine: (start: CGPoint, end: CGPoint)?
    /// The largest frame there was room for, as it was last worked out, to tell whether the frame has been touched since.
    @ObservationIgnored var cropFilled: CGRect?
    /// The frame a turn has moved and made smaller: what was in its middle, on the document, and how large it was.
    @ObservationIgnored var cropBeforeTurn: (shown: CGRect, middle: CGPoint, size: CGSize)?
    var cropError: String?
    @ObservationIgnored var meshCache: MeshCache?
    var transformEdit: TransformEdit? {
        didSet {
            if transformEdit?.mesh == nil { meshCache = nil }
            let phase = TransformPhase(transformEdit)
            if transformPhase != phase { transformPhase = phase }
        }
    }
    /// What the menus and panels need to know of `transformEdit`: they'd be brought up to date at every step of a drag
    /// if they read that, whose draft changes with each.
    private(set) var transformPhase = TransformPhase(nil)
    @ObservationIgnored var distortPreviewCache: [UUID: DistortPreviewCache] = [:]
    @ObservationIgnored var distortEffectsCache: [UUID: DistortEffectsCache] = [:]
    @ObservationIgnored var groupMaskCache: [UUID: GroupMaskCache] = [:]
    @ObservationIgnored var groupLiquifyCache: [UUID: GroupLiquifyCache] = [:]
    /// Document positions a move has just snapped to, drawn as guides while it lasts.
    @ObservationIgnored var snapGuides: (xs: [CGFloat], ys: [CGFloat]) = ([], [])
    /// Pixel gaps the Move tool shows while a layer is dragged, or with Command held over another layer.
    @ObservationIgnored var distanceLines: [DistanceLine] = []
    /// A Move tool resize or rotation in progress: the layer's size or angle, and where the pointer is, in document pixels.
    @ObservationIgnored var resizeSize: (text: String, corner: CGPoint)?
    /// Crop, resize and selection moves follow View › Snap (⇧⌘;) too: they had a Snap item of their own, which left
    /// the View menu with two called Snap.
    var snappingEnabled: Bool {
        get { snapEnabled }
        set { snapEnabled = newValue }
    }
    /// Where the last brush stroke ended, so a Shift-click paints a straight line on from it.
    @ObservationIgnored var lastBrushPoint: (point: CGPoint, layerID: UUID, mask: Bool)?
    /// Where the brush is while Smoothing trails it behind the pointer (see `smoothed`).
    @ObservationIgnored var brushAnchor: CGPoint?
    /// The pointer itself, so a smoothed stroke can catch up to it when the button is released.
    @ObservationIgnored var brushPointer: CGPoint?
    /// The pen's latest pressure in this stroke; 1 for a mouse. Events that carry none (the release) keep it.
    @ObservationIgnored var brushPressure: CGFloat = 1
    /// Every point the stroke in progress has been given, with its pressure, so it can be painted again from the start
    /// (see `restartBrush`).
    @ObservationIgnored var brushInput: [(point: CGPoint, pressure: CGFloat)] = []
    @ObservationIgnored var maskDistortPreviewCache: MaskDistortPreviewCache?
    /// The last rounded rectangle drawn for a transform in progress, by layer, with the size it was drawn at.
    @ObservationIgnored var shapeTransformPreviewCache: [UUID: (size: CGSize, image: CGImage)] = [:]
    var locksTransformRatio = true
    /// Off by default: a Move-tool press drags the active layer; hold Cmd (or turn this on) to pick the layer under the pointer.
    var transformAutoSelect = ToolDefaults.bool("autoSelect", false) { didSet { ToolDefaults.set(transformAutoSelect, "autoSelect") } }
    /// The Move tool's transform box and handles (⌘H). Hidden, a drag anywhere just moves the layer;
    /// a pending ⌘T transform still shows its box.
    var showsTransformControls = ToolDefaults.bool("transformControls", true) { didSet { ToolDefaults.set(showsTransformControls, "transformControls") } }
    /// The selection whose outline ⌘H hid (outside the Move tool). It still limits painting and adjustments; any other
    /// selection, or none, shows its outline again, so a new one is never invisible.
    var hiddenSelectionEdges: DocumentSelection?
    /// The copies an Option-drag made, and what was selected before it, so Escape can take them away again.
    @ObservationIgnored var transformDuplicate: (copies: [UUID], source: Set<UUID>, primary: UUID?)?
    enum BrushTipField { case size, hardness }
    var focusedBrushTipField: BrushTipField?
    var brushSettings = BrushSettings() { didSet { refreshGradient() } }
    var spotHealingMode: SpotHealingMode = .contentAware
    /// Spot Healing: from every visible layer up to the active one rather than the active layer alone.
    var spotHealingSamplesAllLayers = false
    var blurMode: BlurToolMode = .liquify {
        // Blur or Smudge: Liquify's working copy on the GPU can go, as when the tool changes (see `selectTool`).
        didSet {
            if blurMode != .liquify {
                liquifySession?.releaseWorkingCopy()
                smearMode = blurMode
            }
        }
    }
    /// The Smear tool's mode other than Liquify last used, Blur or Smudge: what its button in the tool rail goes back
    /// to, Liquify having a button of its own there.
    @ObservationIgnored var smearMode = BlurToolMode.blur
    /// The Brush's two modes: Paint lays down the foreground color, Erase clears pixels away (B and E).
    var brushMode: BrushToolMode = .paint
    /// The Brush's tip, for painting and erasing alike. Each keeps its own size: a broad airbrush and a fine pen
    /// aren't the same brush resized.
    var brushKind = BrushKind.airbrush {
        didSet {
            guard brushKind != oldValue else { return }
            focusedBrushTipField = nil
            let from = Self.tipFamily(tool, oldValue), to = Self.tipFamily(tool, brushKind)
            if from == .brush { brushKindSizes[oldValue] = brushSettings.diameter }
            switchTip(from: from, to: to)
            if to == .brush, let size = brushKindSizes[brushKind] { brushSettings.diameter = size }
        }
    }
    @ObservationIgnored var brushKindSizes: [BrushKind: CGFloat] = [.pen: 6, .pencil: 4]
    /// The tool rail's icon, which follows the mode a tool is in.
    func symbol(for tool: NavigationTool) -> String {
        tool == .brush && brushMode == .erase ? "eraser" : tool.symbol
    }
    /// The Magic tool's two modes: Wand selects by color, Object traces the object under the pointer (Tab).
    var wandMode: WandMode = .wand
    /// Clone Stamp: the source Option-click set (document pixels), its options, and — once a
    /// stroke has started — the offset from brush to source that aligned strokes keep.
    var cloneSource: CGPoint?
    var cloneSettings = CloneSettings()
    /// The tips (size, hardness, opacity) of the brush families not in use: Clone Stamp, Smear and the Light brush each
    /// keep their own, all starting soft; the other brushes share one. Light's stays out of Spot Healing too.
    enum TipFamily: CaseIterable { case brush, light, clone, smear }
    @ObservationIgnored var parkedBrushTips: [TipFamily: (diameter: CGFloat, hardness: CGFloat, opacity: CGFloat)] = [
        .clone: (40, 0, 1), .smear: (40, 0, 1), .light: (200, 0, 1)
    ]
    static func tipFamily(_ tool: NavigationTool, _ kind: BrushKind) -> TipFamily {
        switch tool {
        case .cloneStamp: .clone
        case .blur: .smear
        case .spotHealing: .brush
        default: kind == .light ? .light : .brush
        }
    }
    private func switchTip(from: TipFamily, to: TipFamily) {
        guard from != to, let parked = parkedBrushTips[to] else { return }
        parkedBrushTips[from] = (brushSettings.diameter, brushSettings.hardness, brushSettings.opacity)
        var settings = brushSettings
        settings.diameter = parked.diameter
        settings.hardness = parked.hardness
        settings.opacity = parked.opacity
        brushSettings = settings
    }
    @ObservationIgnored var cloneOffset: CGSize?
    /// What Clone Stamp copies from, sampling all layers.
    @ObservationIgnored let shownComposite = ShownComposite()
    /// What lies under the layer Spot Healing heals on, sampling all layers.
    @ObservationIgnored let underHealing = ShownComposite()
    /// What the eyedropper reads while the canvas has no picture of a Camera Raw layer yet, or where a filter reads from far
    /// round a pixel (`sampledPicture`).
    @ObservationIgnored var sampledWhole: (snapshot: ProjectSnapshot, image: CGImage)?
    /// What the canvas shows for its Camera Raw layers.
    @ObservationIgnored var cameraRawPictures = CameraRawPictures()
    /// The View menu's scopes, while they are open on this document.
    @ObservationIgnored weak var scopes: DocumentScopes?
    /// What `scopePicture` draws 16-bit and HDR layers from, by layer.
    @ObservationIgnored var scopeCopies: [UUID: ScopeCopy] = [:]
    /// Spot Healing's strokes still being healed (see `heal`).
    @ObservationIgnored var healing: PendingHealing?
    var maskPaintWhite = false { didSet { refreshGradient() } }
    var backgroundColor = PaletteColor.white { didSet { refreshGradient() } }
    var gradientSettings = GradientSettings() { didSet { refreshGradient() } }
    var gradientEdit: GradientEdit?
    var lassoDraft: LassoDraft?
    var lassoKind = LassoKind.freehand
    var marqueeKind = LassoKind.rectangle
    var textDraft: TextDraft? { didSet { if oldValue != nil && textDraft == nil { resumeFileRequests() } } }
    var textDefaults = LayerTextStyle()
    var shapeKind = ShapeKind.rectangle
    /// Corner radius in pixels for rectangles the Shape tool draws; 0 keeps the corners square.
    var shapeCornerRadius: Double = 0
    var shapeSmoothing = false
    /// A Line shape's thickness in document pixels.
    var shapeLineWidth: Double = 4
    /// A Line shape's dash pattern and the finish on its ends (and on each dash).
    var shapeLineStyle = ShapeLineStyle.solid
    var shapeLineCap = ShapeLineCap.square
    /// The next rectangle or ellipse's inside stroke. 0 draws none, which is how every shape started.
    var shapeStrokeWidth: Double = 0
    var shapeStrokeColor = PaletteColor.black
    /// A fill picked in the Shape bar, and the foreground color when it was: the next shape uses it until the
    /// foreground changes. Otherwise the next shape is the foreground color.
    var shapeFillChoice: (fill: PaletteColor, foreground: PaletteColor)?
    /// The layer whose stroke or radius a drag is changing, so the drag is one undo step.
    var shapeStyleEditLayerID: UUID?
    /// The preview drawn while a shape's fill or stroke color is being chosen. Not part of the document or its history.
    var shapeColorPreview: (layerID: UUID, image: CGImage)?
    /// The shape being dragged out with the Shape tool, before it becomes a layer.
    var shapeDraft: ShapeDraft?
    var selectionModeChoice = SelectionMode.replace
    /// Mode implied by the Shift/Option keys currently held, nil when neither is.
    var heldSelectionMode: SelectionMode?
    /// The selection as it was when a drag-move began; the drag is one undo step.
    @ObservationIgnored var selectionMoveOrigin: DocumentSelection?
    var pixelMove: PixelMove?
    @ObservationIgnored var pixelClipboard: PixelClipboard?
    @ObservationIgnored var copiedLayer: CopiedLayer?
    var levels: LevelsEdit? { didSet { resumeFileRequests() } }
    var hueSaturation: HueSaturationEdit?
    /// The open filter (Filter menu), and the settings the next one starts from.
    var filterEdit: FilterEdit?
    var filterSettings = FilterSettings()
    /// What was last applied in any of the window's tabs.
    @ObservationIgnored var filterMemory = FilterMemory()
    /// The filters applied in this tab, whose place on the picture Last Filter keeps.
    @ObservationIgnored var filtersPlaced: Set<FilterKind> = []
    /// What Filter › Last Filter runs again.
    var lastFilter: FilterKind? {
        get { filterMemory.lastFilter }
        set { filterMemory.lastFilter = newValue }
    }
    @ObservationIgnored var hueSaturationTask: Task<Void, Never>?
    /// The newest preview request while one is already rendering.
    @ObservationIgnored var hueSaturationPending: HueSaturationJob?
    /// The armed eyedropper and the targeted-adjustment tool, while the panel is open.
    var hueSampleMode: HueSampleMode?
    var hueTargeting = false
    @ObservationIgnored var hueTargetDrag: HueTargetDrag?
    var selectionAntialiased = true
    /// How far Feather softens the selection's edge each time it is applied, in document pixels.
    var selectionAmountOperation: SelectionAmountOperation? { didSet { resumeFileRequests() } }
    /// Select > Color Range's panel is open; the selection shown is its preview until OK.
    var colorRange: ColorRangeEdit? { didSet { resumeFileRequests() } }
    /// A panel that shows its result in the document itself is open (Match Color…).
    var panelEdit: PanelEdit? { didSet { resumeFileRequests() } }
    /// The dialog whose color the picker is open on (`ColorPickerTarget.dialog`).
    @ObservationIgnored var dialogColorChange: ((PaletteColor) -> Void)?
    /// A dialog with its own zoomable preview (Export JPEG) is open: the View menu's zoom commands zoom that instead.
    @ObservationIgnored var previewZoom: ((PreviewZoomCommand) -> Void)?
    /// The text's style before the font menu started previewing faces on it (see `previewFont`).
    @ObservationIgnored var fontPreviewOriginal: LayerTextStyle?
    var wandSettings = WandSettings()
    var objectSelectionSettings = ObjectSelectionSettings()
    var showsPixelGrid = ToolDefaults.bool("pixelGrid", true) { didSet { ToolDefaults.set(showsPixelGrid, "pixelGrid") } }
    /// View › CMYK › Proof Colors: the canvas as printing through `proofProfile` would show it, on white paper (`CMYK`).
    var proofsColors = false { didSet { if proofsColors, proofProfile == nil { proofProfile = CMYK.chosen }; brushRevision += 1 } }
    /// View › CMYK › Gamut Warning: colors the profile can't print as they are show gray, over the proof or the document's
    /// own colors.
    var showsGamutWarning = false { didSet { if showsGamutWarning, proofProfile == nil { proofProfile = CMYK.chosen }; brushRevision += 1 } }
    /// The CMYK profile proofing and CMYK export use, as View › CMYK › Profile last set it.
    var proofProfile: CMYKProfile? { didSet { CMYK.chosen = proofProfile; brushRevision += 1 } }
    /// Layout grid (View > Show > Grid). Off until turned on; independent of the 800% pixel grid.
    var showsGrid = ToolDefaults.bool("grid", false) { didSet { ToolDefaults.set(showsGrid, "grid") } }
    /// The layout grid's spacing and subdivisions (View > Grid Settings…). The person's, not the project's.
    var layoutGrid = LayoutGrid(spacing: ToolDefaults.int("gridSpacing", 64), subdivisions: ToolDefaults.int("gridSubdivisions", 8)) {
        didSet {
            ToolDefaults.set(layoutGrid.spacing, "gridSpacing")
            ToolDefaults.set(layoutGrid.subdivisions, "gridSubdivisions")
        }
    }
    /// The layout grid's color, line style and opacity (View > Grid Settings…), also the person's.
    var gridAppearance = GridAppearance(
        preset: GridAppearance.Preset(rawValue: ToolDefaults.string("gridColor", "")) ?? .lightGray,
        customColor: PaletteColor(hex: ToolDefaults.string("gridCustomColor", "")) ?? GridAppearance().customColor,
        style: GridAppearance.Style(rawValue: ToolDefaults.string("gridStyle", "")) ?? .lines,
        opacity: ToolDefaults.int("gridOpacity", GridAppearance().opacity)) {
        didSet {
            ToolDefaults.set(gridAppearance.preset.rawValue, "gridColor")
            ToolDefaults.set(gridAppearance.customColor.hex, "gridCustomColor")
            ToolDefaults.set(gridAppearance.style.rawValue, "gridStyle")
            ToolDefaults.set(gridAppearance.opacity, "gridOpacity")
        }
    }
    /// The floating Grid panel previews without writing to the saved tool preferences.
    var gridPreview: (grid: LayoutGrid, appearance: GridAppearance)?
    var visibleGrid: (grid: LayoutGrid, appearance: GridAppearance)? {
        gridPreview ?? (showsGrid ? (layoutGrid, gridAppearance) : nil)
    }
    /// User guides, as View › Show › Guides (⌘;) and ⌘H leave them. Hidden guides do not snap. Turning them on, or making
    /// a guide, also brings them back from ⌘H.
    var showsGuides: Bool {
        get { guidesOn && !extrasHideGuides }
        set { guidesOn = newValue; extrasHideGuides = false }
    }
    private var guidesOn = ToolDefaults.bool("guides", true) { didSet { ToolDefaults.set(guidesOn, "guides") } }
    /// ⌘H's hold on the guides, for the session only, so ⌘; keeps its own setting underneath.
    var extrasHideGuides = false
    /// F: the canvas alone on black, filling the screen, with every panel and bar put away. F again brings them back.
    var canvasOnly = false
    /// Nothing in progress for Escape to cancel (a transform, crop, lasso, shape, gradient, stroke or text), so in
    /// fullscreen it leaves fullscreen instead.
    var escapeHasNothingToCancel: Bool {
        textDraft == nil && levels == nil && brushStroke == nil && warpStroke == nil && lassoDraft == nil
            && shapeDraft == nil && gradientEdit == nil && cropRect == nil && guideDrag == nil && transformEdit == nil
            && pixelMove == nil
    }
    /// Canvas Only can be switched: there's a canvas, and no text layer being typed or dialog open (Hue/Saturation,
    /// Curves, the color picker…) for an F to belong to.
    var canToggleCanvasOnly: Bool {
        document != nil && textDraft == nil && filterEdit == nil && hueSaturation == nil && levels == nil
            && colorPicker == nil && adjustmentEditingID == nil && effectsEditing == nil && colorRange == nil && panelEdit == nil
            && selectionAmountOperation == nil && !isLiquifyWorkspaceOpen
    }
    var showsRulers = ToolDefaults.bool("rulers", false) { didSet { ToolDefaults.set(showsRulers, "rulers") } }
    /// View › Show › Distances: the Move tool's pixel gaps, while dragging and with Command held.
    var showsDistances = ToolDefaults.bool("distances", false) {
        didSet {
            ToolDefaults.set(showsDistances, "distances")
            if !showsDistances { distanceLines = [] }
        }
    }
    /// Master snap switch (View > Snap). On so today's layer/canvas snap keeps working.
    var snapEnabled = ToolDefaults.bool("snap", true) {
        didSet {
            ToolDefaults.set(snapEnabled, "snap")
            if !snapEnabled { snapGuides = ([], []) }
            refreshCanvasPreview?()
        }
    }
    var snapToGuides = ToolDefaults.bool("snapGuides", true) { didSet { ToolDefaults.set(snapToGuides, "snapGuides") } }
    var snapToGrid = ToolDefaults.bool("snapGrid", false) { didSet { ToolDefaults.set(snapToGrid, "snapGrid") } }
    var snapToLayers = ToolDefaults.bool("snapLayers", true) { didSet { ToolDefaults.set(snapToLayers, "snapLayers") } }
    var snapToDocumentBounds = ToolDefaults.bool("snapBounds", true) { didSet { ToolDefaults.set(snapToDocumentBounds, "snapBounds") } }
    var locksGuides = ToolDefaults.bool("lockGuides", false) { didSet { ToolDefaults.set(locksGuides, "lockGuides") } }
    var guideDrag: GuideDrag?
    /// Pixels the Expand, Contract and Feather buttons and commands change the selection by.
    var selectionModifyAmount = 5
    @ObservationIgnored var pendingOpacityDigit: (digit: Int, time: TimeInterval)?
    var colorPicker: ColorPickerState?
    var brushError: String?
    var brushRevision = 0
    /// When the canvas has no layers, Light creates one for the stroke and discards it on cancellation.
    @ObservationIgnored var firstBrushLayerID: UUID?
    /// Not observed by the UI, so controls don't dim for the length of every stroke;
    /// a stroke keeps the settings it started with, so edits made mid-stroke are harmless.
    @ObservationIgnored var brushStroke: BrushStroke? { didSet { resumeFileRequests() } }
    /// A Smudge or Liquify stroke in progress.
    @ObservationIgnored var warpStroke: WarpStroke? { didSet { resumeFileRequests() } }
    /// Liquify's work on a layer across strokes (see `LiquifySession`), kept while the tool is Liquify's.
    @ObservationIgnored var liquifySession: LiquifySession?
    /// Liquify › Show Mesh.
    var showsLiquifyMesh = false
    /// The non-destructive Liquify window is open on this document: its canvas, its edits and its tab wait until it closes.
    var isLiquifyWorkspaceOpen = false { didSet { resumeFileRequests() } }

    var canTransform: Bool {
        guard canEditLayers else { return false }
        // Several selected layers, or a folder's contents, transform together.
        if transformsAsGroup { return !groupTransformMembers.isEmpty }
        return activeLayer?.asset != nil && activeLayer?.isGroup == false && activeLayerID.map { document?.effectiveVisibleIDs.contains($0) == true } == true
    }
    /// Several layers selected, or a folder: the transform moves them (a folder, everything in it) together in one box.
    var transformsAsGroup: Bool { selectedLayerIDs.count > 1 || (selectedLayerIDs.count == 1 && activeLayer?.isGroup == true) }
    /// What a group transform moves: the visible pixel layers selected and inside selected folders.
    var groupTransformMembers: [ImageLayer] {
        guard transformsAsGroup, let document else { return [] }
        let parents = Dictionary(uniqueKeysWithValues: document.layers.map { ($0.id, $0.parentID) })
        let visible = document.effectiveVisibleIDs
        return document.layers.filter { layer in
            guard layer.asset != nil, !layer.isGroup, visible.contains(layer.id) else { return false }
            var current: UUID? = layer.id
            for _ in 0..<64 {
                guard let id = current else { return false }
                if selectedLayerIDs.contains(id) { return true }
                current = parents[id] ?? nil
            }
            return false
        }
    }
    /// The upright box around `groupTransformMembers`.
    var groupTransformBox: LayerTransform? {
        let points = groupTransformMembers.flatMap { DistortWarp.corners(of: $0.transform) }
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return nil }
        return LayerTransform(origin: CGPoint(x: minX, y: minY), size: CGSize(width: max(1, maxX - minX), height: max(1, maxY - minY)))
    }
    func selectLayer(_ id: UUID?) {
        effectSelection = nil
        if id != activeLayerID, !finishText() { return }
        guard brushStroke == nil, warpStroke == nil, levels == nil else { return }
        if id != activeLayerID { commitTransform(); resolveGradient() }
        activeLayerID = id
        revealActiveLayer()
        if tool == .shape { adoptShapeKindFromSelection() }
    }
    func selectTool(_ value: NavigationTool) {
        if tool != value, !finishText() { return }
        guard !refusesStrokes, brushStroke == nil, warpStroke == nil, levels == nil else { return }
        // A crop changes the document's size, under whatever the dialog that is open is made for.
        if value == .crop, tool != value, sayPanelIsOpen() { return }
        if tool != value { commitTransform(); cancelCrop(); resolveGradient(); cancelLasso(); cancelShape() }
        // A Liquify session holds a copy of the layer and its offsets on the GPU: let them go with the tool, keeping the
        // freeze mask for when Liquify comes back to the layer.
        if value != .blur { liquifySession?.releaseWorkingCopy() }
        switchTip(from: Self.tipFamily(tool, brushKind), to: Self.tipFamily(value, brushKind))
        tool = value
        if value == .shape { adoptShapeKindFromSelection() }
        if value.isBrushTool { _ = MetalBrushCoverage.shared }
        if value == .crop, cropRect == nil { beginCrop() }
    }
    /// Starts with the tools' options and the colors of `other`, the tab in use as this one is made. Not the tool, nor what
    /// belongs to a document: the clone source, the selection and how the next one combines with it, the crop's frame,
    /// whether a mask is painted black or white, the words last typed. Those kept across launches (`ToolDefaults`) are
    /// this tab's already.
    func takeToolOptions(of other: EditorSession) {
        guard other !== self else { return }
        brushMode = other.brushMode
        brushKind = other.brushKind
        brushKindSizes = other.brushKindSizes
        // Each family of brushes has a tip of its own: the one in the other tab's hand may be parked here.
        func tip(_ family: TipFamily) -> (diameter: CGFloat, hardness: CGFloat, opacity: CGFloat)? {
            let settings = other.brushSettings
            return family == Self.tipFamily(other.tool, other.brushKind) ? (settings.diameter, settings.hardness, settings.opacity) : other.parkedBrushTips[family]
        }
        let family = Self.tipFamily(tool, brushKind)
        for parked in TipFamily.allCases where parked != family { parkedBrushTips[parked] = tip(parked) }
        var settings = other.brushSettings
        if let tip = tip(family) { (settings.diameter, settings.hardness, settings.opacity) = tip }
        brushSettings = settings
        backgroundColor = other.backgroundColor
        spotHealingMode = other.spotHealingMode
        spotHealingSamplesAllLayers = other.spotHealingSamplesAllLayers
        blurMode = other.blurMode
        smearMode = other.smearMode
        cloneSettings = other.cloneSettings
        gradientSettings = other.gradientSettings
        wandMode = other.wandMode
        wandSettings = other.wandSettings
        objectSelectionSettings = other.objectSelectionSettings
        lassoKind = other.lassoKind
        marqueeKind = other.marqueeKind
        selectionAntialiased = other.selectionAntialiased
        selectionModifyAmount = other.selectionModifyAmount
        textDefaults = other.textDefaults
        textDefaults.content = LayerTextStyle().content
        textDefaults.boxSize = nil
        shapeKind = other.shapeKind
        shapeCornerRadius = other.shapeCornerRadius
        shapeSmoothing = other.shapeSmoothing
        shapeLineWidth = other.shapeLineWidth
        shapeLineStyle = other.shapeLineStyle
        shapeLineCap = other.shapeLineCap
        shapeStrokeWidth = other.shapeStrokeWidth
        shapeStrokeColor = other.shapeStrokeColor
        shapeFillChoice = other.shapeFillChoice
        lastCropRatio = other.lastCropRatio
        cropOutput = other.cropOutput
        locksTransformRatio = other.locksTransformRatio
        showsSampleRing = other.showsSampleRing
    }
    /// Tab steps the current tool through its own modes — the setting sitting at the left of its tool bar. Tools
    /// without modes (Move, Crop, Type, Eyedropper, Hand, Zoom) ignore it.
    func cycleToolMode() {
        guard !isProjectBusy, brushStroke == nil, warpStroke == nil else { return }
        func next<T: CaseIterable & Equatable>(_ value: T) -> T where T.AllCases.Index == Int {
            let all = Array(T.allCases)
            let index = all.firstIndex(of: value) ?? 0
            return all[(index + 1) % all.count]
        }
        switch tool {
        case .marquee: toggleMarqueeKind()
        case .wand: wandMode = next(wandMode)
        case .lasso: toggleLassoKind()
        case .shape: toggleShapeKind()
        case .brush: brushMode = next(brushMode)
        case .blur: blurMode = next(blurMode)
        case .spotHealing: spotHealingMode = next(spotHealingMode)
        case .cloneStamp: cloneSettings.sampleAllLayers.toggle()
        case .gradient: gradientSettings.shape = next(gradientSettings.shape)
        default: break
        }
    }

    func beginTransform(persistent: Bool = true) {
        cancelCrop()
        guard transformEdit == nil, canTransform, let layer = activeLayer else { return }
        tool = .move
        if transformsAsGroup {
            let members = groupTransformMembers
            guard let box = groupTransformBox else { return }
            // A retouch's adjustments and folders have no pixels to size the box by, but go with the photo they lie on, as
            // any other adjustment does with what it's masked to.
            let adjustments = maskedAdjustments(with: members), moving = members + retouchCompanions(of: members).map(\.layer) + adjustments.map(\.layer)
            let companions = Dictionary(adjustments.compactMap { pair in pair.with.map { (pair.layer.id, $0.id) } }, uniquingKeysWith: { first, _ in first })
            transformEdit = TransformEdit(layerID: layer.id, draft: box, persistent: persistent,
                group: TransformGroup(box: box, originals: Dictionary(moving.map { ($0.id, $0.transform) }, uniquingKeysWith: { first, _ in first }), companions: companions))
            return
        }
        // An unlinked mask, when selected, transforms on its own; linked, layer and mask move together.
        let maskAlone = isMaskSelected && selectedMask(for: layer)?.isLinked == false
        transformEdit = TransformEdit(layerID: layer.id, draft: maskAlone ? layer.maskTransform : layer.transform,
                                      persistent: persistent, mask: maskAlone)
    }
    func previewTransform(_ value: LayerTransform) {
        guard value.isValid, transformEdit != nil else { return }
        transformEdit?.draft = value
    }
    /// Option-drag duplicates selected roots with their descendants and drags the copies.
    func beginDuplicateTransform() {
        guard transformDuplicate == nil, let primary = activeLayerID else { return }
        commitTransform()
        guard canTransform else { return }
        let selection = selectedLayerIDs
        // Bottom to top, so the copies keep the order they had.
        let carried = selection.reduce(into: Set<UUID>()) { $0.formUnion(descendantIDs(of: $1)) }
        let targets = (document?.layers ?? []).filter { selection.contains($0.id) && !carried.contains($0.id) }.map(\.id)
        guard !targets.isEmpty else { return }
        beginEdit(targets.count > 1 ? "Duplicate Layers" : "Duplicate Layer")
        // Stacked as Duplicate Layer stacks them: several together above the topmost original.
        duplicateLayers(targets)
        let copies = selectedLayerIDs.subtracting(selection)
        guard !copies.isEmpty else { endEdit(); selectLayers(selection, primary: primary); return }
        transformDuplicate = (Array(copies), selection, primary)
        selectLayers(copies, primary: activeLayerID)
        beginTransform(persistent: true)
    }
    func commitTransform() {
        snapGuides = ([], [])
        blendPreview = nil
        finishOpacityEdit()
        guard let edit = transformEdit else { return }
        defer {
            if transformDuplicate != nil { transformDuplicate = nil; endEdit() }
        }
        transformEdit = nil
        if let floating = edit.floating {
            // Unchanged: restore exactly, so soft selection edges never pick up a seam.
            if edit.draft == floating.original && edit.corners == nil && edit.mesh?.changed != true { cancelFloatingTransform(floating) }
            else { mergeFloatingTransform(edit, floating) }
            return
        }
        if let mesh = edit.mesh {
            if mesh.changed { commitWarp(edit, mesh: mesh); return }
            if activeLayer?.transform == edit.draft { return }
        }
        if edit.mask { commitMaskTransform(edit); return }
        if let corners = edit.corners { commitDistort(edit, corners: corners); return }
        if let group = edit.group {
            guard edit.draft.isValid, let before = document else { return }
            beginEdit("Transform Layers")
            for (id, original) in group.originals {
                guard let index = document?.layers.firstIndex(where: { $0.id == id }) else { continue }
                let moved = original.following(from: group.box, to: edit.draft)
                guard moved.isValid else { continue }
                if let mask = document?.layers[index].mask {
                    document?.layers[index].mask?.placement = mask.placement(movingLayer: original, to: moved)
                }
                document?.layers[index].transform = moved
                redrawShape(at: index)
            }
            keepAdjustmentsReaching(from: before, with: group.companions)
            endEdit()
            return
        }
        guard edit.draft.isValid, let index = document?.layers.firstIndex(where: { $0.id == edit.layerID }) else { return }
        beginEdit("Transform Layer")
        if let mask = document?.layers[index].mask, let old = document?.layers[index].transform {
            document?.layers[index].mask?.placement = mask.placement(movingLayer: old, to: edit.draft)
        }
        document?.layers[index].transform = edit.draft
        redrawShape(at: index)
        endEdit()
    }
    func cancelTransform() {
        snapGuides = ([], [])
        guard let edit = transformEdit else { return }
        transformEdit = nil
        if let duplicate = transformDuplicate {
            let removed = duplicate.copies.reduce(into: Set(duplicate.copies)) { $0.formUnion(descendantIDs(of: $1)) }
            document?.layers.removeAll { removed.contains($0.id) }
            collapsedGroupIDs.subtract(removed)
            selectLayers(duplicate.source, primary: duplicate.primary)
            transformDuplicate = nil
            endEdit()
        }
        if let floating = edit.floating { cancelFloatingTransform(floating) }
    }
    /// Pixels the transform places — what 100% scale draws 1:1. Nil for a layer without pixels.
    var transformPixelSize: CGSize? {
        if let group = transformEdit?.group { return group.box.size }
        if transformEdit == nil, transformsAsGroup { return groupTransformBox?.size }
        if transformTargetsMask { return nil }
        if let floating = transformEdit?.floating { return floating.pixelSize }
        guard let image = activeLayer?.asset?.image else { return nil }
        return CGSize(width: image.width, height: image.height)
    }
    func displayedTransform(for layer: ImageLayer) -> LayerTransform {
        if let pending = pendingTransform(for: layer) { return pending }
        // Content-Aware Fill past the layer's edge previews on the grown layer.
        if let edit = filterEdit, let grown = edit.preparedTransform, edit.previewImage(for: layer.id) != nil { return grown }
        return layer.transform
    }
    /// Whether transforming places only the active layer's mask (an unlinked mask selected in the Layers panel).
    var transformTargetsMask: Bool { transformPhase.isActive ? transformPhase.placesMask : (isMaskSelected && activeLayer.flatMap { selectedMask(for: $0)?.isLinked } == false) }
    /// Where `layer`'s transform handles sit: the pending edit's draft — the layer's or its mask's — else the layer.
    func editedTransform(for layer: ImageLayer) -> LayerTransform {
        if transformEdit?.layerID == layer.id { return transformEdit!.draft }
        if transformEdit == nil, layer.id == activeLayerID, transformsAsGroup, let box = groupTransformBox { return box }
        return layer.id == activeLayerID && transformTargetsMask ? (selectedMask(for: layer)?.placement ?? layer.transform) : layer.transform
    }
    /// A layer's transform under the pending edit: the draft for the edited layer, carried along with the box for
    /// each layer of a group; nil when the edit doesn't move it.
    func pendingTransform(for layer: ImageLayer) -> LayerTransform? {
        guard let edit = transformEdit, !edit.mask else { return nil }
        if let group = edit.group { return group.originals[layer.id].map { $0.following(from: group.box, to: edit.draft) } }
        return edit.layerID == layer.id ? edit.draft : nil
    }
    /// Option-arrow with the Move tool: a copy of the selected layers, moved by the arrow's step, as an Option-drag
    /// makes, in one undo step.
    func duplicateAndNudgeLayer(dx: CGFloat, dy: CGFloat) {
        beginDuplicateTransform()
        guard transformDuplicate != nil else { return }
        nudgeLayer(dx: dx, dy: dy)
        commitTransform()
    }
    func nudgeLayer(dx: CGFloat, dy: CGFloat) {
        guard transformEdit?.mesh == nil else { return }
        let alreadyEditing = transformEdit != nil
        if !alreadyEditing { beginTransform(persistent: false) } else { recordTransformStep() }
        guard var value = transformEdit?.draft else { return }
        value.origin.x += dx
        value.origin.y += dy
        previewTransform(value)
        if let corners = transformEdit?.corners { previewCorners(corners.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }) }
        if !alreadyEditing { commitTransform() }
    }
    var showsNewDocument = false { didSet { resumeFileRequests() } }
    var showsImporter = false { didSet { resumeFileRequests() } }
    var isImporting = false { didSet { resumeFileRequests() } }
    var importError: String? { didSet { resumeFileRequests() } }
    /// Shown in the status bar for a few seconds (`say`).
    var notice: EditorNotice?
    /// An edit took the document over the size a project can have (`warnOfSize`).
    var sizeWarning: String?
    var showsConversionSheet = false { didSet { resumeFileRequests() } }
    var conversionRequest: PSDConversionRequest?
    /// Tests assign this to skip the conversion sheet.
    @ObservationIgnored var confirmConversions: (([PSDConversion]) async -> Bool)?
    /// The RAW file being developed, the settings the sheet is editing (see RawImporter), and the RAW files it came with.
    var rawDevelop: (url: URL, settings: RawDevelopSettings, raws: RawSeries)?
    var showsRawDevelop = false { didSet { resumeFileRequests() } }
    /// Import was pressed and the full frame is developing: the sheet stays up, showing that, until the layer is in.
    var rawImporting = false
    /// Camera Raw… was pressed: once the import is done, the Camera Raw Filter opens on the RAW's layer.
    @ObservationIgnored private var rawOpensCameraRaw = false
    @ObservationIgnored private var cameraRawAfterImport: UUID?
    @ObservationIgnored private var rawContinuation: CheckedContinuation<RawDevelopSettings?, Never>?
    /// Tests assign this to develop without a sheet.
    @ObservationIgnored var confirmRawDevelop: ((URL, RawDevelopSettings) async -> RawDevelopSettings?)?

    /// Puts the develop sheet up and waits for the choice; nil means the import was cancelled.
    func developRaw(_ url: URL, of raws: RawSeries) async -> RawDevelopSettings? {
        if let confirmRawDevelop { return await confirmRawDevelop(url, RawImporter.Queue.shared.asShot(url) ?? RawDevelopSettings()) }
        // Up at once: the match to the camera's preview is worked out behind the sheet (`refreshPreview`).
        var starting = await RawImporter.Queue.shared.starting(url) ?? RawDevelopSettings()
        starting.matchesPreview = UserDefaults.standard.object(forKey: RawDevelopSheet.matchesPreviewKey) as? Bool ?? true
        let chosen = await withCheckedContinuation { continuation in
            rawContinuation = continuation
            rawDevelop = (url, starting, raws)
            showsRawDevelop = true
        }
        // Import may be pressed before it's done.
        guard let chosen else { return nil }
        return await RawImporter.Queue.shared.calibrated(chosen, for: url)
    }
    /// `forTheRest`: the RAW files still waiting are developed with these settings too, with no sheet of their own. They
    /// don't open in Camera Raw: that's for the one it was asked for on.
    func finishRawDevelop(_ settings: RawDevelopSettings?, openingCameraRaw: Bool = false, forTheRest: Bool = false) {
        rawOpensCameraRaw = settings != nil && openingCameraRaw
        if forTheRest, let settings { rawDevelop?.raws.settings = settings }
        // Importing, the sheet waits for the develop to finish (see `endRawDevelop`); cancelling closes it now.
        if settings != nil, rawContinuation != nil { rawImporting = true } else { endRawDevelop() }
        let continuation = rawContinuation
        rawContinuation = nil
        continuation?.resume(returning: settings)
    }
    /// Closes the develop sheet once the RAW is in, or when it was cancelled.
    func endRawDevelop() {
        showsRawDevelop = false
        rawImporting = false
        if let url = rawDevelop?.url { Task { await RawImporter.Queue.shared.release(url) } }
        rawDevelop = nil
    }
    @ObservationIgnored private var conversionContinuation: CheckedContinuation<Bool, Never>?
    /// Cancel pressed while a Photoshop file was still being read.
    @ObservationIgnored private var conversionCancelled = false
    var opacityEditLayerID: UUID?
    var blendPreview: (layerID: UUID, mode: LayerBlendMode)?
    @ObservationIgnored var refreshCanvasPreview: (() -> Void)?
    var isMaskSelected = false {
        didSet {
            if !isMaskSelected {
                viewsMaskAlone = false
            }
        }
    }
    /// Option-click on a mask thumbnail: the canvas shows the targeted mask by itself, in grayscale, so it can be
    /// painted with nothing else in the way, as in Photoshop. Targeting the layer's pixels, or another layer, ends it.
    var viewsMaskAlone = false
    /// The layer whose mask the canvas is showing by itself; nil for the ordinary composite.
    var maskAloneLayer: ImageLayer? {
        guard viewsMaskAlone, isMaskSelected, let layer = activeLayer, let mask = selectedMask(for: layer) else { return nil }
        var displayed = displayedLayer(for: layer)
        displayed.mask = mask
        return displayed
    }
    var selectedLayerIDs: Set<UUID> = []
    var activeLayerID: UUID? {
        didSet {
            if activeLayerID != oldValue { isMaskSelected = false }
            selectedLayerIDs = activeLayerID.map { [$0] } ?? []
        }
    }
    var renamingLayerID: UUID? { didSet { resumeFileRequests() } }
    /// Not in Canvas Only: the name is typed in the Layers panel, which that takes away, and everything else would wait for it.
    var canRenameLayer: Bool { canEditLayers && activeLayer != nil && !canvasOnly }
    let history = DocumentHistory()
    var isModified: Bool { history.isModified }
    var canUseHistory: Bool {
        _ = showsBusy
        return selectionAmountOperation == nil && colorRange == nil && panelEdit == nil && textDraft == nil && !isProjectBusy && !isImporting && brushStroke == nil && warpStroke == nil && levels == nil && !showsNewDocument && !showsImporter && renamingLayerID == nil && importError == nil && !transformPhase.isActive && !showsConversionSheet && !isLiquifyWorkspaceOpen
    }
    var canUndo: Bool { transformPhase.canStepBack || (healing != nil && brushStroke == nil) || (canUseHistory && (history.canUndo || gradientEdit != nil)) }
    var canRedo: Bool { canUseHistory && history.canRedo }

    func undo() {
        // With the transform box up, Undo takes back the last handle adjustment, as Photoshop's Edit › Undo does.
        if transformEdit?.history.isEmpty == false { undoTransformStep(); return }
        // The last thing done is the stroke still being healed.
        if healing != nil { giveUpHealing(); return }
        // A shape color that was only being previewed is not an edit, so it gets out of the way first.
        cancelShapeColorPreview()
        // Like Photoshop, the first Undo discards a pending gradient.
        if gradientEdit != nil { cancelGradient(); return }
        guard canUndo, let snapshot = history.undo() else { return }
        restore(snapshot)
    }

    func redo() {
        cancelShapeColorPreview()
        guard canRedo, let snapshot = history.redo() else { return }
        restore(snapshot)
    }

    func restore(_ snapshot: DocumentHistory.Snapshot) {
        cancelCrop()
        cancelGradient()
        // A different canvas, or this one at another size (a rotation), is fitted to the window again.
        let changedCanvas = document?.id != snapshot.document?.id || document?.size != snapshot.document?.size
        let keepMaskTarget = isMaskSelected && activeLayerID == snapshot.activeLayerID
        replaceDocument(with: snapshot.document)
        // The compare view is the canvas's own, never a step's.
        if document?.compareHidden.isEmpty == false { document?.compareHidden = [] }
        activeLayerID = snapshot.activeLayerID
        isMaskSelected = keepMaskTarget && activeLayer?.mask != nil
        if changedCanvas, let document { viewport.fit(documentSize: document.size) }
    }

    /// Nestable transaction boundary; future tools can group a complete gesture.
    func beginEdit(_ name: String) {
        endCompare()
        history.begin(name, document: settledDocument, selection: activeLayerID)
    }

    func endEdit() {
        let before = history.endingEditBefore
        if let before { keepLayerDepths(since: before); keepCameraRawMasks(since: before) }
        history.end(document: settledDocument, selection: activeLayerID)
        if !history.isEditing { warnOfSize(since: before) }
        gifTimelinesByLayerID = gifTimelinesByLayerID.filter { $0.value.source != nil }
    }
    var activeLayer: ImageLayer? { document?.layers.first { $0.id == activeLayerID } }
    func selectedMask(for layer: ImageLayer) -> LayerMask? {
        layer.mask
    }
    /// How the Layers panel looks: grayed for what lasts (a dialog, a pending transform, crop or gradient, a long
    /// operation), but not for what only lasts while the mouse is down (a stroke, a move or Auto Select drag, moving
    /// pixels) or for a moment's work, which flashed the whole panel gray for a frame. `canEditLayers` still blocks
    /// layer changes through all of them; the panel's actions check it themselves.
    var layersLookEditable: Bool {
        selectionAmountOperation == nil && colorRange == nil && panelEdit == nil && textDraft == nil && hasDocument && !showsBusy
            && !isImporting && !showsNewDocument && !showsImporter && renamingLayerID == nil
            && !transformPhase.isPersistent && cropRect == nil && gradientEdit == nil && !isLiquifyWorkspaceOpen
            && hueSaturation == nil && levels == nil && filterEdit == nil && adjustmentEditingID == nil
    }
    var canEditLayers: Bool { !transformPhase.isActive && canEditLayersOnceTransformCommitted }
    /// As `canEditLayers`, but for a command that commits a pending transform first, so a move in progress doesn't
    /// stop it.
    var canEditLayersOnceTransformCommitted: Bool {
        _ = showsBusy
        return selectionAmountOperation == nil && colorRange == nil && panelEdit == nil && textDraft == nil && hasDocument && brushStroke == nil && warpStroke == nil && !isProjectBusy && !isImporting && !showsNewDocument && !showsImporter && renamingLayerID == nil && cropRect == nil && gradientEdit == nil && pixelMove == nil && hueSaturation == nil && levels == nil && filterEdit == nil && adjustmentEditingID == nil && !isLiquifyWorkspaceOpen
    }

    /// The title of the dialog that holds up everything else until its OK or Cancel; nil with none open.
    var openPanelTitle: String? {
        if isLiquifyWorkspaceOpen { return String(localized: "Liquify") }
        if let colorPicker { return colorPicker.target.title }
        if let selectionAmountOperation { return (selectionAmountOperation.rawValue + " Selection").localized }
        if colorRange != nil { return String(localized: "Color Range") }
        if let panelEdit { return panelEdit.name.localized }
        if let effectsEditing { return effectsEditing.kind.rawValue.localized }
        if levels != nil { return String(localized: "Levels") }
        if hueSaturation != nil { return String(localized: "Hue/Saturation") }
        if let filterEdit { return filterEdit.kind.rawValue.localized }
        // Its panel is on its way.
        return adjustmentEditingID.flatMap { id in document?.layers.first { $0.id == id }?.adjustment?.kind.title }
    }
    /// Says why nothing happened: a panel is open, and which. False with none, and nothing said.
    @discardableResult
    func sayPanelIsOpen() -> Bool {
        guard let openPanelTitle else { return false }
        say(String(localized: "Choose OK or Cancel in the “\(openPanelTitle)” panel first."))
        return true
    }

    /// Where a new layer goes in `layers`: just above the active layer, or with a folder selected, at the top of the
    /// folder — just above its last (topmost) contents. With nothing active, on top.
    func newLayerIndex(in layers: [ImageLayer]) -> Int {
        var insertion = layers.firstIndex { $0.id == activeLayerID }.map { $0 + 1 } ?? layers.count
        if activeLayer?.isGroup == true, let folder = activeLayerID {
            let parents = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0.parentID) })
            func isInside(_ id: UUID) -> Bool {
                var parent = parents[id] ?? nil
                var steps = 0
                while let current = parent, steps < 64 {
                    if current == folder { return true }
                    parent = parents[current] ?? nil
                    steps += 1
                }
                return false
            }
            if let topmost = layers.lastIndex(where: { isInside($0.id) }) { insertion = max(insertion, topmost + 1) }
        }
        return insertion
    }

    func addBlankLayer() {
        guard canEditLayers, let document else { return }
        var layer = ImageLayer(name: nextLayerName(), blankSize: document.size)
        layer.parentID = activeLayer?.isGroup == true ? activeLayerID : activeLayer?.parentID
        if let parent = layer.parentID { collapsedGroupIDs.remove(parent) }
        let insertion = newLayerIndex(in: document.layers)
        var layers = document.layers
        layers.insert(layer, at: insertion)
        // Added in the middle of a clipping group, it joins the group.
        Self.adoptClipping(layer.id, in: &layers)
        beginEdit("New Blank Layer")
        defer { endEdit() }
        self.document?.layers = layers
        activeLayerID = layer.id
    }

    func deleteLayer(_ id: UUID) {
        guard canEditLayers, document?.layers.contains(where: { $0.id == id }) == true else { return }
        guard !deleteWithLiveMaskChoice(id) else { return }
        finishDeletingLayer(id, baked: [:])
    }

    func deleteActiveLayer() {
        if let activeLayerID { deleteLayer(activeLayerID) }
    }

    /// Deletes every selected layer as one undo step (a selected folder takes its contents); with one
    /// layer selected, just that one.
    func deleteSelectedLayers() {
        guard canEditLayers, let document else { return }
        // Captured first: deleting moves the active layer, which resets the selection.
        let ids = document.layers.map(\.id).filter(selectedLayerIDs.contains)
        guard ids.count > 1 else { deleteActiveLayer(); return }
        guard !deleteWithLiveMaskChoice(ids) else { return }
        finishDeletingLayers(ids, baked: [:])
    }

    func renameLayer(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isProjectBusy, !isImporting, !name.isEmpty, let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        beginEdit("Rename Layer")
        defer { endEdit() }
        document?.layers[index].name = name
    }

    func toggleLayerVisibility(_ id: UUID) {
        guard canEditLayers, let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        if let stack = hiddenClippingStack(of: id) {
            beginEdit("Show Layers")
            defer { endEdit() }
            for layer in stack { setVisibilityInSwipe(layer, visible: true) }
            return
        }
        beginEdit(document?.layers[index].isVisible == true ? "Hide Layer" : "Show Layer")
        defer { endEdit() }
        document?.layers[index].isVisible.toggle()
    }

    /// A clipped layer whose base is hidden doesn't show, whatever its own eye says; its eye shows the whole stack
    /// again, as in Photoshop: the base and every layer clipped to it. Nil when `id` isn't such a layer.
    func hiddenClippingStack(of id: UUID) -> [UUID]? {
        guard let layers = document?.layers, let layer = layers.first(where: { $0.id == id }),
              let base = layer.maskSourceID, let baseLayer = layers.first(where: { $0.id == base }),
              baseLayer.parentID == layer.parentID, !baseLayer.isVisible else { return nil }
        return [base] + layers.filter { $0.maskSourceID == base && $0.parentID == baseLayer.parentID }.map(\.id)
    }

    /// Hide Layer / Show Layer, from the menus: the selected layers all hidden, or with the active one hidden, all
    /// shown, as one undo step.
    func toggleSelectedLayersVisibility() {
        guard canEditLayers, let active = activeLayer else { return }
        let ids = selectedLayerIDs.union([active.id])
        let visible = !active.isVisible
        beginEdit((visible ? "Show " : "Hide ") + (selectedLayerIDs.count > 1 ? "Layers" : "Layer"))
        defer { endEdit() }
        guard let layers = document?.layers else { return }
        document?.layers = layers.map { layer in
            var layer = layer
            if ids.contains(layer.id) { layer.isVisible = visible }
            return layer
        }
    }
    /// The menus' name for `toggleSelectedLayersVisibility`.
    var visibilityTitle: String {
        switch (activeLayer?.isVisible == false, selectedLayerIDs.count > 1) {
        case (true, true): String(localized: "Show Layers")
        case (true, false): String(localized: "Show Layer")
        case (false, true): String(localized: "Hide Layers")
        case (false, false): String(localized: "Hide Layer")
        }
    }

    /// Photoshop's eye swipe: pressing an eye shows or hides that layer, and dragging over other eyes gives them the
    /// same state, all as one undo step (`beginEdit` at the press, `endEdit` when the button comes up).
    func beginVisibilitySwipe(_ id: UUID) -> Bool? {
        guard canEditLayers, let layer = document?.layers.first(where: { $0.id == id }) else { return nil }
        if let stack = hiddenClippingStack(of: id) {
            beginEdit("Show Layers")
            for layer in stack { setVisibilityInSwipe(layer, visible: true) }
            return true
        }
        let visible = !layer.isVisible
        beginEdit(visible ? "Show Layer" : "Hide Layer")
        setVisibilityInSwipe(id, visible: visible)
        return visible
    }
    func setVisibilityInSwipe(_ id: UUID, visible: Bool) {
        guard let index = document?.layers.firstIndex(where: { $0.id == id }),
              document?.layers[index].isVisible != visible else { return }
        document?.layers[index].isVisible = visible
    }
    func endVisibilitySwipe() { endEdit() }

    func reorderLayers(from offsets: IndexSet, to destination: Int) {
        guard canEditLayers, var layers = document?.layers.reversed().map({ $0 }),
              offsets.allSatisfy({ layers.indices.contains($0) }), (0...layers.count).contains(destination) else { return }
        // List order is top-to-bottom; the compositor stores bottom-to-top.
        layers.move(fromOffsets: offsets, toOffset: destination)
        beginEdit("Reorder Layers")
        defer { endEdit() }
        document?.layers = layers.reversed()
    }

    func canMoveActiveLayer(by offset: Int) -> Bool {
        guard canEditLayers, let activeLayer else { return false }
        let siblings = document?.layers.filter { $0.parentID == activeLayer.parentID } ?? []
        guard let index = siblings.firstIndex(where: { $0.id == activeLayer.id }) else { return false }
        return siblings.indices.contains(index + offset)
    }
    func moveActiveLayer(by offset: Int) {
        guard canMoveActiveLayer(by: offset), let activeLayer, let layers = document?.layers else { return }
        let siblings = layers.filter { $0.parentID == activeLayer.parentID }
        guard let index = siblings.firstIndex(where: { $0.id == activeLayer.id }),
              let a = layers.firstIndex(where: { $0.id == activeLayer.id }),
              let b = layers.firstIndex(where: { $0.id == siblings[index + offset].id }) else { return }
        beginEdit("Reorder Layers")
        document?.layers.swapAt(a, b)
        endEdit()
    }
    var moviePlayback: (id: UUID, player: AVPlayer)?
    var moviePreview: (id: UUID, frame: ImportedImage)?

    private struct ImportRequest {
        let files: [(url: URL, scoped: Bool)]
        let directSave: Bool
        let point: CGPoint?
        let raws: RawSeries
        let rawOverrides: ((RawDevelopSettings) throws -> RawDevelopSettings)?
        let completion: CheckedContinuation<String?, Never>
    }
    private var pendingImports: [ImportRequest] = []

    /// `raws`: the RAW files these came with, when they're brought in one at a time. `allowDirectSave`: false for a
    /// temporary copy, which Save must not write back to.
    func importImages(_ urls: [URL], at point: CGPoint? = nil, raws: RawSeries? = nil, allowDirectSave: Bool = true) async {
        // A folder brings in the images directly inside it, in name order. Its sandbox grant covers them, so it's
        // held until they're all in.
        var folders: [URL] = []
        var empty: [String] = []
        let urls = urls.flatMap { url -> [URL] in
            guard ImageFolder.matches(url) else { return [url] }
            if url.startAccessingSecurityScopedResource() { folders.append(url) }
            let images = ImageFolder.images(in: url)
            if images.isEmpty { empty.append(url.lastPathComponent) }
            return images
        }
        defer { for folder in folders { folder.stopAccessingSecurityScopedResource() } }
        if !empty.isEmpty {
            let message = empty.map { String(localized: "“\($0)” has no images to import.") }.joined(separator: "\n")
            importError = [importError, message].compactMap { $0 }.joined(separator: "\n\n")
        }
        guard !urls.isEmpty else { return }
        if brushStroke != nil { await finishBrush() }
        cancelCrop()
        commitTransform()
        _ = await enqueueImport(urls, at: point, directSave: allowDirectSave && folders.isEmpty && urls.count == 1
            && DirectImageSave.isEnabled, raws: raws ?? RawSeries(urls), rawOverrides: nil)
    }

    /// A single unattended import. Keep the overrides with this request, so a drop
    /// queued behind it still gets its own sheet. Report errors to the caller.
    func importRaw(_ url: URL, overrides: @escaping (RawDevelopSettings) throws -> RawDevelopSettings) async -> String? {
        guard RawImporter.matches(url) else { return "The raw option requires a RAW image." }
        return await enqueueImport([url], at: nil, raws: RawSeries([url]), rawOverrides: overrides)
    }

    private func enqueueImport(_ urls: [URL], at point: CGPoint?, directSave: Bool = false, raws: RawSeries,
                               rawOverrides: ((RawDevelopSettings) throws -> RawDevelopSettings)?) async -> String? {
        // Hold sandbox grants while requests wait behind an in-progress decode.
        let files = urls.map { (url: $0, scoped: $0.startAccessingSecurityScopedResource()) }
        await waitForProjectAccess()
        return await withCheckedContinuation { completion in
            pendingImports.append(ImportRequest(files: files, directSave: directSave, point: point, raws: raws, rawOverrides: rawOverrides, completion: completion))
            if !isImporting {
                isImporting = true
                Task { await drainImports() }
            }
        }
    }

    private func drainImports() async {
        var failures: [String] = []
        while !pendingImports.isEmpty {
          let request = pendingImports.removeFirst()
          var original: DirectImageSave.Source?
          var rawError: String?
          let psdOnly = request.files.allSatisfy { PSDReader.matches($0.0) }
          beginEdit(psdOnly ? "Import Photoshop File" : "Import")
          // No document: the first successful image determines the canvas, regardless of drop point.
          let point = document == nil ? nil : request.point
          for (url, scoped) in request.files {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            // A CMYK file making a new document: its profile is kept and chosen, for proofing and for CMYK export when
            // it's asked for.
            let type = UTType(filenameExtension: url.pathExtension)
            let isMovie = type?.conforms(to: .quickTimeMovie) == true || type?.conforms(to: .mpeg4Movie) == true
            let startsDocument = document == nil
            let layersBefore = document?.layers.count ?? 0
            var psdProfile: CMYKProfile?
            var rawLensCorrected: Bool?
            defer {
                if let document, document.photo == nil, document.layers.count > layersBefore, PhotoMetadata.isPhoto(type) {
                    var photo = PhotoMetadata.read(from: url)
                    if document.layers.count == layersBefore + 1, let image = activeLayer?.asset?.image {
                        photo.frame = CGSize(width: image.width, height: image.height)
                    }
                    photo.rawLensCorrected = rawLensCorrected
                    self.document?.photo = photo
                }
                if startsDocument, document != nil {
                    if projectURL == nil { sourceImageURL = url; beganFromFile?(url) }
                    // Read while the file's sandbox grant is still held: this defer runs before the one that drops it.
                    exposureInfo = ExposureInfo.read(from: url)
                    if !isMovie, let profile = psdProfile ?? CMYK.profile(ofImageAt: url) { proofProfile = CMYK.adopt(profile) }
                }
            }
            do {
                guard url.isFileURL else { throw ImageImportError.unsupported }
                let usedPixels = document?.layers.reduce(0) { total, layer in
                    total + (layer.asset.map { $0.image.width * $0.image.height } ?? 0)
                        + (layer.gifAnimation?.framePixels.values.reduce(0) { $0 + $1.image.width * $1.image.height } ?? 0)
                } ?? 0
                if isMovie {
                    let (movie, frame) = try await MovieFramePicker.open(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    insert(frame, centeredAt: point, movie: movie)
                } else if RawImporter.matches(url) {
                    request.raws.reach()
                    guard let size = await RawImporter.Queue.shared.pixelSize(url) else { throw ImageImportError.unreadable }
                    guard size.width <= DocumentLimits.maxSide, size.height <= DocumentLimits.maxSide,
                          size.width * size.height <= DocumentLimits.documentPixelBudget - usedPixels else { throw ImageImportError.tooLarge }
                    let settings: RawDevelopSettings
                    if let overrides = request.rawOverrides {
                        guard let asShot = await RawImporter.Queue.shared.asShot(url) else { throw ImageImportError.unreadable }
                        settings = try overrides(asShot)
                    } else if let shared = request.raws.settings {
                        guard let asShot = await RawImporter.Queue.shared.asShot(url) else { throw ImageImportError.unreadable }
                        settings = shared.onAnotherPhoto(asShot)
                    } else {
                        guard let chosen = await developRaw(url, of: request.raws) else { continue }
                        settings = chosen
                    }
                    defer { if rawImporting { endRawDevelop() } }
                    rawLensCorrected = settings.supportsLensCorrection && settings.lensCorrection
                    // Off the main actor, layer and all, or pressing Import freezes the window.
                    insert(try await RawImporter.Queue.shared.layer(url, settings: settings), centeredAt: point)
                    if rawOpensCameraRaw { cameraRawAfterImport = activeLayerID }
                    rawOpensCameraRaw = false
                } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .svg) == true {
                    let asset = try await ImageImporter.shared.decodeSVG(url, fitting: document?.size,
                                                                         remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    insert(asset, centeredAt: point)
                } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .gif) == true {
                    let imported = try await ImageImporter.shared.importGIF(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    var candidate = ImageLayer(asset: imported.asset, origin: .zero)
                    candidate.gifAnimation = imported.animation
                    guard canRetainGIFSources(in: (document?.layers ?? []) + [candidate]) else { throw ImageImportError.tooLarge }
                    insert(imported.asset, centeredAt: point, gifAnimation: imported.animation)
                } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
                    // Every page, each its own layer with page 1 on top, fitted to the canvas. A new canvas is the
                    // first page at 300 DPI, so it keeps the page's print size.
                    let pages = try await ImageImporter.shared.decodePDF(url, fitting: document?.size,
                                                                         remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    if document == nil, let first = pages.first {
                        document = CanvasDocument(width: first.image.width, height: first.image.height,
                                                  resolution: ImageImporter.pdfResolution)
                        viewport.fit(documentSize: document!.size)
                    }
                    for page in pages.reversed() { insert(page, centeredAt: point) }
                } else if PSDReader.matches(url) {
                    beginPSDReading(title: String(localized: "Open “\(url.lastPathComponent)”?"), confirmTitle: String(localized: "Import"))
                    let imported: PSDImport
                    do {
                        let parsed = try await ImageImporter.shared.loadPhotoshop(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                        // Artboards each open as a document of their own, in tabs the workspace makes.
                        if let boards = parsed.artboards(), !boards.isEmpty, let opensArtboard {
                            endPSDReading()
                            for board in boards { await opensArtboard(board.document, board.name) }
                            continue
                        }
                        psdProfile = parsed.cmykProfile
                        // Only a background: Photoshop writes no layer records, just the merged image, so that is
                        // what comes in, as one layer.
                        if parsed.layers.isEmpty {
                            endPSDReading()
                            let asset = try await ImageImporter.shared.decode(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels,
                                                                              flattenedPhotoshop: true)
                            insert(asset, centeredAt: point)
                            continue
                        }
                        let assets = try await ImageImporter.shared.photoshopAssets(parsed)
                        imported = try PSDDocumentBuilder.makeImport(parsed, assets: assets)
                    } catch {
                        endPSDReading()
                        throw error
                    }
                    if !(await finishPSDReading(imported.conversions)) { continue }
                    try insertPhotoshop(imported, named: url.deletingPathExtension().lastPathComponent, centeredAt: point)
                } else if startsDocument, request.directSave, DirectImageSave.format(for: url) != nil {
                    let (asset, source) = try await ImageImporter.shared.openImage(url, remainingPixels: DocumentLimits.documentPixelBudget)
                    insert(asset)
                    original = source
                } else {
                    let asset = try await ImageImporter.shared.decode(url, remainingPixels: DocumentLimits.documentPixelBudget - usedPixels)
                    insert(asset, centeredAt: point)
                }
            } catch {
                let message = "\(url.lastPathComponent): \(error.localizedDescription)"
                if request.rawOverrides != nil { rawError = message }
                else { failures.append(message) }
            }
          }
          endEdit()
          if let original, let document, let layer = document.layers.first, let image = layer.asset?.image {
              originalImage = DirectImageSave.Original(source: original, image: image, transform: layer.transform,
                                                       size: document.size, resolution: document.resolution)
              history.markSaved()
          }
          request.completion.resume(returning: rawError)
        }
        isImporting = false
        if !failures.isEmpty { importError = failures.joined(separator: "\n\n") }
        if let layer = cameraRawAfterImport {
            cameraRawAfterImport = nil
            if document?.layers.contains(where: { $0.id == layer }) == true {
                selectLayer(layer)
                beginFilter(.cameraRaw)
            }
        }
    }

    func insert(_ asset: ImportedImage, centeredAt point: CGPoint? = nil, gifAnimation: GIFAnimation? = nil, movie: MovieLink? = nil) {
        beginEdit("Import")
        defer { endEdit() }
        if document == nil {
            document = CanvasDocument(width: asset.image.width, height: asset.image.height)
            viewport.fit(documentSize: document!.size)
        }
        guard let document else { return }
        let center = point ?? CGPoint(x: CGFloat(document.width) / 2, y: CGFloat(document.height) / 2)
        var layer = ImageLayer(asset: asset, origin: CGPoint(
            x: floor(center.x - CGFloat(asset.image.width) / 2),
            y: floor(center.y - CGFloat(asset.image.height) / 2)))
        layer.gifAnimation = gifAnimation
        layer.movie = movie
        layer.parentID = activeLayer?.isGroup == true ? activeLayerID : activeLayer?.parentID
        if let parent = layer.parentID { collapsedGroupIDs.remove(parent) }
        self.document?.layers.append(layer)
        activeLayerID = layer.id
    }

    func clearGIFTimeline() {
        gifTimelinesByLayerID.removeAll()
        isLoadingGIFFrame = false
        gifFrameSelectionRequestID = nil
    }

    func toggleGIFPlayback(for layerID: UUID) {
        guard activeLayerID == layerID,
              let layer = activeLayer,
              var timeline = gifTimeline(for: layer), gifTimelineCanPlay || timeline.isPlaying else { return }
        timeline.isPlaying.toggle()
        gifTimelinesByLayerID[layerID] = timeline
    }

    func stopGIFPlayback(for layerID: UUID) {
        guard var timeline = gifTimelinesByLayerID[layerID], timeline.isPlaying else { return }
        timeline.isPlaying = false
        gifTimelinesByLayerID[layerID] = timeline
    }

    func pauseGIFForEditing(for layerID: UUID) {
        stopGIFPlayback(for: layerID)
        guard activeLayerID == layerID, activeLayer?.gifAnimation != nil else { return }
        // An in-flight playback decode must not change the target underneath a new stroke.
        gifFrameSelectionRequestID = nil
        isLoadingGIFFrame = false
    }

    func selectGIFTimelineFrame(_ index: Int) async {
        guard let layerID = gifTimelineLayerID,
              let layer = activeLayer, let animation = layer.gifAnimation, let timeline = gifTimeline(for: layer),
              animation.containsFrame(index),
              document?.layers.contains(where: { $0.id == layerID }) == true,
              canEditLayers || isLoadingGIFFrame else { return }
        guard index != timeline.selectedFrameIndex || isLoadingGIFFrame else { return }

        let requestID = UUID()
        gifFrameSelectionRequestID = requestID
        isLoadingGIFFrame = true
        defer {
            if gifFrameSelectionRequestID == requestID {
                isLoadingGIFFrame = false
                gifFrameSelectionRequestID = nil
            }
        }

        do {
            // Cache the source pixels separately so undoing an edit can reveal the original frame.
            var sourceAnimation = animation
            sourceAnimation.framePixels = [:]
            let asset = try await ImageImporter.shared.decodeGIFFrame(sourceAnimation, index: index, name: layer.name)
            guard !Task.isCancelled, gifFrameSelectionRequestID == requestID,
                  let currentLayer = document?.layers.first(where: { $0.id == layerID }),
                  var currentTimeline = gifTimeline(for: currentLayer),
                  currentLayer.gifAnimation?.sourceFrameIndex(for: index) == animation.sourceFrameIndex(for: index),
                  currentTimeline.source === animation.source, currentTimeline.geometry == animation.geometry else { return }
            currentTimeline.selectedFrameIndex = index
            currentTimeline.sourceFrameIndex = animation.sourceFrameIndex(for: index) ?? index
            currentTimeline.displayedAsset = asset
            gifTimelinesByLayerID[layerID] = currentTimeline
            refreshCanvasPreview?()
        } catch {
            guard gifFrameSelectionRequestID == requestID else { return }
            importError = String(localized: "Couldn’t read GIF frame \(String(index + 1)): \(error.localizedDescription)")
        }
    }

    /// The UI task owns playback's lifetime. Only per-layer runtime previews change, together after decoding.
    /// Puts the sheet up before the file is read, so a big PSD doesn't leave the click unanswered.
    /// `finishPSDReading` fills it in, or takes it away when there is nothing to report.
    func beginPSDReading(title: String, confirmTitle: String) {
        guard confirmConversions == nil else { return }
        conversionCancelled = false
        conversionRequest = PSDConversionRequest(title: title, confirmTitle: confirmTitle, conversions: [], isReading: true)
        showsConversionSheet = true
    }
    func finishPSDReading(_ conversions: [PSDConversion]) async -> Bool {
        if let confirmConversions {
            if conversions.isEmpty { return true }
            return await confirmConversions(conversions)
        }
        if conversionCancelled { endPSDReading(); return false }
        guard !conversions.isEmpty else { endPSDReading(); return true }
        return await withCheckedContinuation { continuation in
            conversionContinuation = continuation
            conversionRequest?.conversions = conversions
            conversionRequest?.isReading = false
        }
    }
    /// Takes the sheet away without an answer: nothing to report, or the read failed.
    func endPSDReading() {
        guard conversionContinuation == nil else { return }
        showsConversionSheet = false
        conversionRequest = nil
    }
    func confirmPSDConversions(_ conversions: [PSDConversion], title: String, confirmTitle: String) async -> Bool {
        if let confirmConversions { return await confirmConversions(conversions) }
        return await withCheckedContinuation { continuation in
            conversionContinuation = continuation
            conversionRequest = PSDConversionRequest(title: title, confirmTitle: confirmTitle, conversions: conversions)
            showsConversionSheet = true
        }
    }

    func finishConversion(_ confirmed: Bool) {
        if !confirmed, conversionRequest?.isReading == true { conversionCancelled = true }
        showsConversionSheet = false
        conversionRequest = nil
        let continuation = conversionContinuation
        conversionContinuation = nil
        continuation?.resume(returning: confirmed)
    }

    /// Opens each artboard of a Photoshop file as a document of its own; set by the workspace, which makes the tabs.
    /// Without it (no workspace), a file with artboards imports as one canvas, as one without them does.
    @ObservationIgnored var opensArtboard: ((PSDDocument, String) async -> Void)?
    /// Told of the file a document began as; set by the workspace, which keeps the list of recent ones.
    @ObservationIgnored var beganFromFile: ((URL) -> Void)?
    /// The layer list's Export Layers as PNGs…; set by the project controller, which shows the panels.
    @ObservationIgnored var exportsLayers: (() async -> Void)?
    /// While Volumetric Light's depth model is downloading or loading, the first time it's used (`DepthModel`).
    var preparingDepth = false
    /// Lighting Effects' detailed shape model is downloading or loading (`NormalModel`).
    var preparingShape = false
    /// Lighting Effects layers whose pictures the canvas is having read, or couldn't be (`readLightingLayer`).
    @ObservationIgnored var lightingReads: Set<UUID> = []
    /// Set while Convert to 8-Bit ends its edit, so `keepLayerDepths` lets it make 16-bit layers 8-bit.
    @ObservationIgnored var convertsToEightBit = false

    /// One Photoshop artboard's layers as this tab's document, after the conversion report when there's anything in it.
    func importArtboard(_ parsed: PSDDocument, named name: String) async {
        do {
            beginPSDReading(title: String(localized: "Open “\(name)”?"), confirmTitle: String(localized: "Import"))
            let imported: PSDImport
            do {
                let assets = try await ImageImporter.shared.photoshopAssets(parsed)
                imported = try PSDDocumentBuilder.makeImport(parsed, assets: assets)
            } catch {
                endPSDReading()
                throw error
            }
            guard await finishPSDReading(imported.conversions) else { return }
            let startsDocument = document == nil
            try insertPhotoshop(imported, named: name)
            if startsDocument, let profile = parsed.cmykProfile { proofProfile = CMYK.adopt(profile) }
        } catch {
            importError = [importError, "\(name): \(error.localizedDescription)"].compactMap { $0 }.joined(separator: "\n\n")
        }
    }

    func insertPhotoshop(_ imported: PSDImport, named: String, centeredAt point: CGPoint? = nil) throws {
        beginEdit("Import Photoshop File")
        defer { endEdit() }
        var incoming = imported.layers
        let wrapping = document != nil
        let added = incoming.count + (wrapping ? 1 : 0)
        if (document?.layers.count ?? 0) + added > 10_000 { throw ImageImportError.tooLarge }
        if document == nil {
            document = CanvasDocument(width: imported.width, height: imported.height, layers: incoming, resolution: imported.resolution)
            viewport.fit(documentSize: document!.size)
            activeLayerID = incoming.last(where: { $0.parentID == nil })?.id ?? incoming.last?.id
            return
        }
        guard document != nil else { return }
        var group = ImageLayer(name: ProjectManifest.layerName(named), blankSize: document!.size)
        group.isGroup = true
        group.parentID = activeLayer?.isGroup == true ? activeLayerID : activeLayer?.parentID
        if let point {
            let box = incoming.filter { !$0.isGroup }.reduce(CGRect.null) { $0.union(CGRect(origin: $1.origin, size: $1.size)) }
            if !box.isNull, !box.isInfinite, !box.isEmpty, box.origin.x.isFinite, box.origin.y.isFinite {
                let dx = point.x - box.midX, dy = point.y - box.midY
                for index in incoming.indices {
                    incoming[index].transform.origin.x += dx
                    incoming[index].transform.origin.y += dy
                }
            }
        }
        for index in incoming.indices where incoming[index].parentID == nil {
            incoming[index].parentID = group.id
        }
        self.document?.layers.append(group)
        self.document?.layers.append(contentsOf: incoming)
        if let parent = group.parentID { collapsedGroupIDs.remove(parent) }
        collapsedGroupIDs.remove(group.id)
        activeLayerID = group.id
    }

    /// `emptyLayer` starts the canvas with a selected blank "Layer 1", as File > New does.
    /// `background`: white or black fills the first layer, named Background as in Photoshop; nil leaves it transparent.
    func createDocument(width: Int, height: Int, emptyLayer: Bool = false, resolution: Double = 72, background: CGColor? = nil) {
        guard !isProjectBusy, !isImporting, (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height) else { return }
        commitTransform()
        beginEdit("New Canvas")
        defer { endEdit() }
        var document = CanvasDocument(width: width, height: height, resolution: (1...9600).contains(resolution) ? resolution : 72)
        let layer = emptyLayer ? Self.firstLayer(size: document.size, background: background) : nil
        if let layer { document.layers = [layer] }
        clearGIFTimeline()
        self.document = document
        activeLayerID = layer?.id
        renamingLayerID = nil
        viewport.fit(documentSize: document.size)
        showsNewDocument = false
    }

    /// A new canvas's layer: empty, or filled with the background color in full-size pixels, so painting on it keeps
    /// every pixel's detail.
    private static func firstLayer(size: CGSize, background: CGColor?) -> ImageLayer {
        guard let background, let context = try? BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
        else { return ImageLayer(name: DefaultName.layer(1), blankSize: size) }
        context.setFillColor(background)
        context.fill(CGRect(origin: .zero, size: size))
        guard let image = context.makeImage(), let thumbnail = try? PixelAdjust.thumbnail(of: image)
        else { return ImageLayer(name: DefaultName.layer(1), blankSize: size) }
        var layer = ImageLayer(name: String(localized: "Background"), blankSize: size)
        layer.asset = ImportedImage(image: image, thumbnail: thumbnail, name: layer.name)
        return layer
    }

    func fit() {
        guard let document else { return }
        viewport.fit(documentSize: document.size, enlarging: true)
    }

    func zoom(to value: CGFloat, anchor: CGPoint? = nil) {
        guard let document else { return }
        viewport.setZoom(value, anchoredAt: anchor ?? viewport.center, documentSize: document.size)
    }

    /// Step through stable keyboard zoom levels while keeping the viewport center fixed.
    enum PreviewZoomCommand { case zoomIn, zoomOut, fit, actual }

    func zoomKeyboard(by step: Int) {
        guard let document, step != 0 else { return }
        let target = viewport.keyboardZoomTarget(by: step)
        guard target != viewport.zoom else { return }
        viewport.setZoom(target, anchoredAt: viewport.center, documentSize: document.size)
    }
}
