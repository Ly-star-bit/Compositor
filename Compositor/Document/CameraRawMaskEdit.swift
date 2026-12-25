import AppKit

/// The Mask section of the Camera Raw panel while it's open on a layer: the mask being made, and what has been undone
/// and could be done again. The layer has the mask drawn last; the panel's Cancel puts back the one it opened with.
@Observable
final class CameraRawMaskEdit {
    let layerID: UUID
    /// The document's size, which every mask made here covers.
    let size: CGSize
    @ObservationIgnored let picture: CameraRawMaskPicture
    /// The mask as the panel opened, and what it was made from.
    let opening: Drawn

    /// What the handles and the sliders show: the layer's mask is this, or is about to be.
    var recipe: CameraRawMaskRecipe
    /// How the next shape goes together with the mask, chosen in the section.
    var combination = CameraRawMaskCombination.new
    /// The recipes before each step of the panel's undo and those undone, one for each of `FilterEdit.settingsPast` and
    /// `settingsFuture`.
    @ObservationIgnored var past: [CameraRawMaskRecipe] = []
    @ObservationIgnored var future: [CameraRawMaskRecipe] = []

    /// A few averages of the picture underneath, to tell whether it's still the one a mask was made from.
    var sample: Data?
    /// The kind being looked for in the picture, which takes a moment.
    var finding: CameraRawMaskSource.Kind?
    /// Why the last thing asked for couldn't be done.
    var message: String?
    /// Color Range's eyedropper: a click on the canvas picks its color. A new range waits for that click to be made.
    var samplesColor = false
    var startsColorRange = false

    /// Show Mask: the mask in red over the canvas.
    var showsMask = false
    /// It came on by itself, as the layer changes nothing yet and the mask could not be seen; it goes with the first
    /// change to the sliders.
    @ObservationIgnored var showsMaskMeanwhile = false
    @ObservationIgnored var overlay: (mask: CGImage, image: CGImage)?
    /// The section is folded away: the canvas shows no handles.
    var isFolded = false

    /// The handle being dragged on the canvas.
    @ObservationIgnored var drag: CameraRawMaskHandles.Drag?
    /// Drawing the newest recipe; a change that comes meanwhile waits for it rather than stopping it, so a drag keeps
    /// the canvas following.
    @ObservationIgnored var rendering: Task<Void, Never>?
    @ObservationIgnored var wanted: CameraRawMaskRecipe?
    /// Looking for a subject, a person or a part of people, up to its mask being drawn.
    @ObservationIgnored var search: Task<Void, Never>?
    /// Masks drawn lately, so stepping back to one shows it at once, the very same.
    @ObservationIgnored private var drawn: [Drawn] = []
    struct Drawn {
        let recipe: CameraRawMaskRecipe
        let mask: LayerMask?
    }

    init(layer: ImageLayer, size: CGSize, picture: CameraRawMaskPicture) {
        layerID = layer.id
        self.size = size
        self.picture = picture
        let source = layer.mask == nil ? nil : layer.adjustment?.cameraRawMask
        let recipe = CameraRawMaskRecipe(base: source == nil ? layer.mask : nil, shape: source, isEnabled: layer.mask?.isEnabled ?? true)
        self.recipe = recipe
        opening = Drawn(recipe: recipe, mask: layer.mask)
    }

    /// The mask drawn from `recipe` before; nil when it has to be drawn.
    func known(_ recipe: CameraRawMaskRecipe) -> Drawn? {
        if recipe == opening.recipe { return opening }
        if recipe.shape == nil, recipe.base == nil || !recipe.isInverted { return Drawn(recipe: recipe, mask: recipe.base) }
        return drawn.last { $0.recipe == recipe }
    }
    /// What to draw for `recipe`. A mask made from the picture and only turned round since the panel opened is that mask
    /// turned round: made again, from a picture that may have changed, it would be another.
    func drawing(_ recipe: CameraRawMaskRecipe) -> CameraRawMaskRecipe {
        guard let shape = recipe.shape, recipe.base == nil, shape.kind.readsPicture, let mask = opening.mask, var made = opening.recipe.shape else { return recipe }
        made.isInverted.toggle()
        return made == shape ? CameraRawMaskRecipe(base: mask, isInverted: true, isEnabled: recipe.isEnabled) : recipe
    }
    func remember(_ made: Drawn) {
        drawn.append(made)
        if drawn.count > 3 { drawn.removeFirst() }
    }

    var hasMask: Bool { recipe.base != nil || recipe.shape != nil }
    /// The mask was made from a picture that has changed since.
    var isOutdated: Bool {
        guard let shape = recipe.shape, shape.kind.readsPicture, let was = shape.picture, let sample else { return false }
        return !CameraRawMaskPicture.matches(was, sample)
    }

    /// Before a change to the mask, or to the settings (`ofSettings`), which the mask is part of the same step as. With
    /// something to see on the picture, the red that came on by itself goes.
    func recordStep(ofSettings: Bool = false) {
        past.append(recipe)
        future.removeAll()
        if ofSettings, showsMaskMeanwhile { showsMask = false; showsMaskMeanwhile = false }
    }
    func stepBack() {
        guard let before = past.popLast() else { return }
        future.append(recipe)
        recipe = before
        putEyedropperAway()
    }
    func stepForward() {
        guard let after = future.popLast() else { return }
        past.append(recipe)
        recipe = after
        putEyedropperAway()
    }
    /// The eyedropper goes with the color range it picks for.
    func putEyedropperAway() {
        startsColorRange = false
        if recipe.shape?.kind != .color { samplesColor = false }
    }
}

extension EditorSession {
    /// The Mask section's state, while the Camera Raw panel is open on a layer.
    var cameraRawMaskEdit: CameraRawMaskEdit? { filterEdit?.cameraRawMask }
    private var maskedCameraRawLayer: ImageLayer? {
        guard let id = cameraRawMaskEdit?.layerID else { return nil }
        return document?.layers.first { $0.id == id }
    }

    /// The panel opens on the layer `id`; `edit` has the picture underneath it.
    func beginCameraRawMask(_ edit: FilterEdit, on id: UUID) {
        guard edit.kind == .cameraRaw, let document, let layer = document.layers.first(where: { $0.id == id }) else { return }
        guard let under = try? CameraRawMaskPicture(edit.original.image, at: edit.transform, on: document.size) else { return }
        let masks = CameraRawMaskEdit(layer: layer, size: document.size, picture: under)
        edit.cameraRawMask = masks
        let picture = masks.picture
        Task { [weak masks] in
            masks?.sample = await Task.detached(priority: .userInitiated) { try? picture.sample() }.value
        }
    }

    // MARK: What the section's buttons do

    /// A new mask of `kind`, or, with `how`, one put together with the mask that is there. Color Range waits for a color.
    func makeCameraRawMask(_ kind: CameraRawMaskSource.Kind, _ how: CameraRawMaskCombination = .new) async {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, !edit.committing, masks.finding == nil else { return }
        masks.message = nil
        masks.samplesColor = kind == .color
        masks.startsColorRange = kind == .color
        brushRevision += 1
        guard kind != .color else { return }
        await addCameraRawMask(.starting(kind, on: masks.size), how)
    }

    /// `shape` made the mask, or put together with it, once what it shows has been found in the picture.
    private func addCameraRawMask(_ shape: CameraRawMaskSource, _ how: CameraRawMaskCombination) async {
        guard let masks = cameraRawMaskEdit else { return }
        let search = Task { @MainActor [weak self] in
            guard let self else { return }
            if shape.kind.findsSubject {
                masks.finding = shape.kind
                let picture = masks.picture
                masks.message = await Task.detached(priority: .userInitiated) { () -> String? in
                    do { _ = try picture.cutout(shape.kind); return nil } catch { return error.localizedDescription }
                }.value
                masks.finding = nil
                guard masks.message == nil else { return }
            }
            await self.putCameraRawMask(shape, how, in: masks)
        }
        masks.search = search
        await search.value
        masks.search = nil
    }

    private func putCameraRawMask(_ shape: CameraRawMaskSource, _ how: CameraRawMaskCombination, in masks: CameraRawMaskEdit) async {
        // What is there may still be on its way: the shape goes together with that, not with the one before it.
        while let task = masks.rendering { await task.value }
        if shape.kind.readsPicture, masks.sample == nil {
            let picture = masks.picture
            masks.sample = await Task.detached(priority: .userInitiated) { try? picture.sample() }.value
        }
        guard let edit = filterEdit, edit.cameraRawMask === masks else { return }
        var shape = shape
        if shape.kind.readsPicture { shape.picture = masks.sample }
        var recipe = CameraRawMaskRecipe(shape: shape)
        if how != .new, let mask = maskedCameraRawLayer?.mask {
            recipe.base = mask
            recipe.combination = how
        }
        // Nothing to see it by yet: the red shows where it lies.
        let unseen = edit.settings.cameraRaw.isIdentity && !masks.showsMask
        changeCameraRawMaskRecipe(recipe)
        if unseen { masks.showsMask = true; masks.showsMaskMeanwhile = true }
    }

    /// The shape changed by its sliders or its handles.
    func changeCameraRawMask(_ change: (inout CameraRawMaskSource) -> Void) {
        guard let masks = cameraRawMaskEdit, var shape = masks.recipe.shape else { return }
        change(&shape)
        guard shape != masks.recipe.shape, shape.isValid else { return }
        if shape.kind.readsPicture, !shape.kind.findsSubject { shape.picture = masks.sample ?? shape.picture }
        var recipe = masks.recipe
        recipe.shape = shape
        changeCameraRawMaskRecipe(recipe)
    }

    func invertCameraRawMask() {
        guard let masks = cameraRawMaskEdit, masks.hasMask else { return }
        var recipe = masks.recipe
        if recipe.base == nil { recipe.shape?.isInverted.toggle() } else { recipe.isInverted.toggle() }
        changeCameraRawMaskRecipe(recipe)
    }

    /// Takes the mask away: the layer changes all of the picture again.
    func removeCameraRawMask() {
        guard let masks = cameraRawMaskEdit, masks.hasMask else { return }
        masks.message = nil
        changeCameraRawMaskRecipe(CameraRawMaskRecipe())
        masks.putEyedropperAway()
    }

    /// Makes a mask that was found in the picture, or a range of it, again from the picture as it is now underneath.
    func updateCameraRawMask() async {
        guard let masks = cameraRawMaskEdit, let shape = masks.recipe.shape, shape.kind.readsPicture, masks.finding == nil else { return }
        masks.message = nil
        // Under it, whatever it was put together with stays.
        guard masks.recipe.base != nil else { await addCameraRawMask(shape, .new); return }
        changeCameraRawMask { $0.picture = masks.sample }
    }

    /// Color Range's color, from a click on the canvas at `point` (document pixels), of the picture underneath.
    func sampleCameraRawMaskColor(at point: CGPoint) {
        guard let masks = cameraRawMaskEdit, masks.samplesColor, filterEdit?.committing == false,
              CGRect(origin: .zero, size: masks.size).contains(point) else { return }
        guard let color = try? masks.picture.color(at: point) else { return }
        pickCameraRawMaskColor(color)
    }
    /// Color Range's color, for a new range or the one being changed.
    func pickCameraRawMaskColor(_ color: AdjustmentColor) {
        guard let masks = cameraRawMaskEdit else { return }
        guard masks.startsColorRange || masks.recipe.shape?.kind != .color else {
            changeCameraRawMask { $0.color = color }
            return
        }
        masks.startsColorRange = false
        var shape = CameraRawMaskSource(kind: .color)
        shape.color = color
        let how = masks.combination
        Task { await addCameraRawMask(shape, how) }
    }

    /// The app's color picker on Color Range's color, the mask following as it's chosen. All of it is one step.
    func openCameraRawMaskColorPicker() {
        guard colorPicker == nil, let edit = filterEdit, let masks = edit.cameraRawMask, let shape = masks.recipe.shape, shape.kind == .color else { return }
        masks.samplesColor = false
        let before = masks.recipe, steps = edit.settingsPast.count
        openDialogColorPicker(title: CameraRawMaskSource.Kind.color.rawValue, color: PaletteColor(red: shape.color.red, green: shape.color.green, blue: shape.color.blue)) { [weak self] color in
            guard let self, self.filterEdit === edit, masks.recipe.shape?.kind == .color else { return }
            // The steps this picker has made so far, back to one.
            if edit.settingsPast.count > steps, masks.recipe != before {
                edit.settingsPast.removeLast()
                masks.past.removeLast()
                masks.recipe = before
                // Its step gone, the next color makes one again, in the same press or another.
                edit.changePress = nil
            }
            guard AdjustmentColor(color) != before.shape?.color else { self.renderCameraRawMask(); return }
            self.changeCameraRawMask { $0.color = AdjustmentColor(color) }
        }
    }

    /// Brush: closes the panel, keeping what was set in it, and picks the Brush with the layer's mask to paint on. Without a
    /// mask there's a black one to start from, so the adjustment shows only where it's painted.
    func paintCameraRawMask() async {
        guard let masks = cameraRawMaskEdit, masks.finding == nil, filterEdit?.committing == false else { return }
        let id = masks.layerID
        if !masks.hasMask, let black = LayerMask.solid(revealing: false) {
            changeCameraRawMaskRecipe(CameraRawMaskRecipe(base: black))
        }
        await commitFilter()
        guard filterEdit == nil, let layer = document?.layers.first(where: { $0.id == id }), layer.mask != nil else { return }
        selectTool(.brush)
        guard tool == .brush else { return }
        selectLayerTarget(id, mask: true)
        guard isMaskSelected else { return }
        // Turned off, a mask can't be painted on.
        if layer.mask?.isEnabled == false { toggleLayerMask() }
        brushMode = .paint
        maskPaintWhite = true
    }

    /// Show Mask on or off, by hand: it stays as it's put.
    func showCameraRawMask(_ shows: Bool) {
        guard let masks = cameraRawMaskEdit else { return }
        masks.showsMask = shows
        masks.showsMaskMeanwhile = false
        makeCameraRawMaskOverlay()
    }

    // MARK: Drawing and undo

    /// A step of the panel's undo, joined with the one before it in the same press as the settings' are.
    private func changeCameraRawMaskRecipe(_ recipe: CameraRawMaskRecipe) {
        guard let masks = cameraRawMaskEdit, recipe != masks.recipe else { return }
        recordCameraRawMaskStep()
        masks.recipe = recipe
        renderCameraRawMask()
    }
    private func recordCameraRawMaskStep() {
        guard let edit = filterEdit, let masks = edit.cameraRawMask else { return }
        let press = MouseGesture.current
        if press == nil || press != edit.changePress {
            edit.settingsPast.append(edit.settings)
            edit.settingsFuture.removeAll()
            masks.recordStep()
        }
        edit.changePress = press
    }

    /// Puts the mask `recipe` asks for on the layer: at once when it was drawn before, else as soon as it is drawn.
    func renderCameraRawMask() {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, let layer = maskedCameraRawLayer else { return }
        brushRevision += 1
        if masks.rendering == nil, let known = masks.known(masks.recipe) {
            putCameraRawMask(known)
            return
        }
        masks.wanted = masks.recipe
        guard masks.rendering == nil else { return }
        let size = masks.size, picture = masks.picture, place = layer.transform, isLinked = masks.opening.mask?.isLinked ?? true
        masks.rendering = Task { @MainActor [weak self, weak masks] in
            while let masks, let recipe = masks.wanted {
                masks.wanted = nil
                let shows = masks.showsMask, drawing = masks.drawing(recipe)
                let result = await Task.detached(priority: .userInitiated) { () -> Result<(LayerMask?, CGImage?), any Error> in
                    Result {
                        guard let image = try CameraRawMaskRender.mask(drawing, size: size, place: place, picture: picture) else { return (nil, nil) }
                        return (LayerMask(asset: try LayerMask.asset(from: image), isEnabled: recipe.isEnabled, isLinked: isLinked), shows ? try CameraRawMaskRender.overlay(image) : nil)
                    }
                }.value
                guard let self, self.filterEdit === edit else { break }
                switch result {
                case .success(let (mask, red)):
                    var mask = mask
                    let page = LayerTransform(origin: .zero, size: size)
                    mask?.placement = page.samePlacement(as: place) ? nil : page
                    let made = CameraRawMaskEdit.Drawn(recipe: recipe, mask: mask)
                    masks.remember(made)
                    if let red, let mask { masks.overlay = (mask.asset.image, red) }
                    self.putCameraRawMask(made)
                case .failure(let error): masks.message = error.localizedDescription
                }
            }
            masks?.rendering = nil
        }
    }

    private func putCameraRawMask(_ made: CameraRawMaskEdit.Drawn) {
        guard let masks = cameraRawMaskEdit, let index = document?.layers.firstIndex(where: { $0.id == masks.layerID }) else { return }
        document?.layers[index].mask = made.mask
        document?.layers[index].adjustment?.cameraRawMask = made.recipe.source
        if made.mask == nil, activeLayerID == masks.layerID { isMaskSelected = false }
        brushRevision += 1
        makeCameraRawMaskOverlay()
    }

    /// The red for the layer's mask, when Show Mask is on and it's still that of another.
    private func makeCameraRawMaskOverlay() {
        brushRevision += 1
        guard let edit = filterEdit, let masks = edit.cameraRawMask, masks.showsMask, let mask = maskedCameraRawLayer?.mask?.asset.image,
              masks.overlay?.mask !== mask else { return }
        Task { @MainActor [weak self] in
            let red = await Task.detached(priority: .userInitiated) { try? CameraRawMaskRender.overlay(mask) }.value
            guard let self, self.filterEdit === edit, let red, self.maskedCameraRawLayer?.mask?.asset.image === mask else { return }
            masks.overlay = (mask, red)
            self.brushRevision += 1
        }
    }

    /// Before OK: what is still being looked for or drawn is waited for, so the layer has it.
    func settleCameraRawMask() async {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, masks.search != nil || masks.rendering != nil else { return }
        edit.committing = true
        await masks.search?.value
        while let task = masks.rendering { await task.value }
        edit.committing = false
    }

    /// The panel closes. Cancel puts the mask it opened with back; its source comes back with the layer's settings.
    func finishCameraRawMask(commit: Bool) {
        guard let edit = filterEdit, let masks = edit.cameraRawMask else { return }
        if colorPicker?.target == .dialog(title: CameraRawMaskSource.Kind.color.rawValue) { closeColorPicker(commit: commit) }
        guard !commit, let index = document?.layers.firstIndex(where: { $0.id == masks.layerID }) else { return }
        document?.layers[index].mask = masks.opening.mask
    }

    /// `value`, the panel's settings for a layer, with what the layer's mask is made from now, which the panel's own copy
    /// of the layer doesn't follow.
    func withCameraRawMask(_ value: LayerAdjustment) -> LayerAdjustment {
        guard let layer = maskedCameraRawLayer else { return value }
        var value = value
        value.cameraRawMask = layer.adjustment?.cameraRawMask
        return value
    }

    // MARK: Masks changed any other way

    /// Invert, on the mask of the layer at `index`: all of it (`whole`), which turns its source round too, or only inside a
    /// selection, which no source describes. With the panel open on that layer, it's a step there.
    func cameraRawMaskInverted(at index: Int, whole: Bool) {
        guard let layer = document?.layers[index], layer.adjustment?.kind == .cameraRaw else { return }
        if whole { document?.layers[index].adjustment?.cameraRawMask?.isInverted.toggle() } else { document?.layers[index].adjustment?.cameraRawMask = nil }
        guard let masks = cameraRawMaskEdit, masks.layerID == layer.id else { return }
        recordCameraRawMaskStep()
        if !whole { masks.recipe = CameraRawMaskRecipe(base: layer.mask, isEnabled: layer.mask?.isEnabled ?? true) }
        else if masks.recipe.base == nil { masks.recipe.shape?.isInverted.toggle() }
        else { masks.recipe.isInverted.toggle() }
        masks.remember(CameraRawMaskEdit.Drawn(recipe: masks.recipe, mask: layer.mask))
        renderCameraRawMask()
    }

    /// As an edit ends: a mask no longer the one its source describes drops the source, or redrawing it later would lose
    /// what was done to it. What turns, crops or sizes the canvas has carried the source along already, and what changed
    /// it knowingly has set it.
    func keepCameraRawMasks(since before: CanvasDocument) {
        guard let layers = document?.layers, layers.contains(where: { $0.adjustment?.cameraRawMask != nil }) else { return }
        for (index, layer) in layers.enumerated() {
            guard let source = layer.adjustment?.cameraRawMask else { continue }
            if !describes(source, layer, since: before) { document?.layers[index].adjustment?.cameraRawMask = nil }
        }
    }
    private func describes(_ source: CameraRawMaskSource, _ layer: ImageLayer, since before: CanvasDocument) -> Bool {
        guard let mask = layer.mask else { return false }
        func same(_ old: ImageLayer) -> Bool {
            old.mask?.asset.image === mask.asset.image && old.maskTransform.samePlacement(as: layer.maskTransform)
        }
        if let old = before.layers.first(where: { $0.id == layer.id }) {
            // The canvas made larger to the right or below leaves everything where it was.
            return old.adjustment?.cameraRawMask != source || document?.place != before.place || document?.size != before.size || same(old)
        }
        // A copy made here, or brought from another project: that one lies where its shape says only if it still covers
        // the canvas from its corner.
        return before.layers.contains { $0.adjustment?.cameraRawMask == source && same($0) }
            || layer.maskTransform.origin == .zero && layer.maskTransform.rotation == 0
    }
}

