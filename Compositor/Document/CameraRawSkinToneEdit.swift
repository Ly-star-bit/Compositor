import AppKit

/// A Camera Raw layer just made for Skin Tone, which its panel starts on as it opens.
struct SkinToneStart {
    let layerID: UUID
    /// Whose skin, by a place on them; nil for whoever shows the most.
    var person: CGPoint?
    var uniformity = CameraRawSkinTone.usual
    /// The picture they were found in: the new layer has the same people in the same places under it. Nil when it hasn't.
    var picture: CameraRawMaskPicture?
}

extension FilterEdit {
    /// The next click on the canvas picks Skin Tone's color.
    var picksSkinTone: Bool { samplesSkinTone && settings.cameraRaw.skinTone != nil }
}

/// Skin Tone in the Camera Raw panel: one click finds the skin, masks the layer to it and draws it together.
extension EditorSession {
    /// Why the open panel can't even out skin; nil when it can. A layer can always; the filter does it in a layer it leaves.
    var skinToneProblem: String? { editsCameraRawLayer ? nil : applyAsLayerProblem }

    /// Even Skin Tone: the color of the skin found and the layer masked to it, one person's in a group. Where the layer does
    /// something else already, to more than that skin, and in the filter, which has no mask, it goes in a layer of its own.
    func evenSkinTone() async {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing, !edit.findsSkinTone, skinToneProblem == nil else { return }
        if let masks = edit.cameraRawMask {
            await evenSkin(in: masks, edit)
        } else if !editsCameraRawLayer {
            await evenSkinAsLayer(edit)
        }
    }

    /// Next Person: the same for `nextInSkinTone`, in a layer above this one.
    func evenNextPerson() async {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, !edit.committing, !edit.findsSkinTone, let next = nextInSkinTone else { return }
        await evenSkin(at: next.point, uniformity: edit.settings.cameraRaw.skinTone?.uniformity ?? CameraRawSkinTone.usual, inNewLayer: true, in: masks, edit)
    }

    /// The first from the left whose skin no layer evens yet, where the open layer evens one of several.
    var nextInSkinTone: PeopleInPicture.Person? {
        guard let masks = cameraRawMaskEdit, filterEdit?.settings.cameraRaw.skinTone != nil, let person = masks.recipe.skin?.person,
              let people = masks.people, people.people.count > 1 else { return nil }
        let done = Set(evenedSkin.flatMap { $0.whose(among: people) } + [people.person(at: person)].compactMap { $0 })
        return people.people.indices.first { !done.contains($0) && !masks.withoutSkin.contains($0) }.map { people.people[$0] }
    }
    private var evenedSkin: [EvenedSkin] { document?.layers.compactMap(EvenedSkin.init) ?? [] }

    /// The panel opened on a layer made for Skin Tone: it goes on by itself.
    func startSkinTone() async {
        guard let start = skinToneStart else { return }
        skinToneStart = nil
        guard let edit = filterEdit, let masks = edit.cameraRawMask, masks.layerID == start.layerID else { return }
        if let picture = start.picture { masks.picture.takeFindings(of: picture) }
        await evenSkin(at: start.person, uniformity: start.uniformity, in: masks, edit)
    }

    // MARK: On a layer

    /// The skin the open layer's mask is for, and its color: of the person at `place`; else of whoever a mask of skin is kept
    /// to, or whoever shows the most of theirs in any other mask, past those the layers `done` even while there's anyone else.
    /// `anywhere`: where that mask has none, in the rest of the picture.
    private func findSkinTone(at place: CGPoint? = nil, after done: [EvenedSkin] = [], anywhere: Bool = false, in masks: CameraRawMaskEdit) async -> Result<(CameraRawSkinTone.Found, Data), any Error> {
        // What the mask is of may still be on its way.
        while let task = masks.rendering { await task.value }
        let layer = document?.layers.first { $0.id == masks.layerID }, skin = masks.recipe.skin
        let asked = place ?? skin?.person, isOther = skin == nil || masks.recipe.base != nil
        let mask = asked == nil && isOther && masks.recipe.isEnabled ? layer?.mask : nil, lies = layer?.transform
        let picture = masks.picture, size = masks.size
        return await Task.detached(priority: .userInitiated) {
            Result {
                let within = try mask.flatMap { mask in
                    try lies.flatMap { try CameraRawMaskRender.mask(CameraRawMaskRecipe(base: mask), size: size, place: $0, picture: nil) }
                }
                func find(_ within: CGImage?) throws -> CameraRawSkinTone.Found {
                    try CameraRawSkinTone.find(in: picture, at: asked, within: within) { people in Set(done.flatMap { $0.whose(among: people) }) }
                }
                do { return (try find(within), try picture.sample()) } catch CameraRawSkinTone.Failure.outside where anywhere {
                    return (try find(nil), try picture.sample())
                }
            }
        }.value
    }

    /// `search` is what OK waits for until it's over.
    private func wait(for search: Task<Void, Never>, in masks: CameraRawMaskEdit) async {
        masks.search = search
        await search.value
        if masks.search == search { masks.search = nil }
    }

    private func evenSkin(at place: CGPoint? = nil, uniformity: Double = CameraRawSkinTone.usual, inNewLayer: Bool = false,
                          in masks: CameraRawMaskEdit, _ edit: FilterEdit) async {
        guard masks.finding == nil, masks.search == nil else { return }
        masks.finding = .skin
        edit.findsSkinTone = true
        edit.skinToneMessage = nil
        let search = Task { @MainActor [weak self] () -> CameraRawSkinTone.Found? in
            defer { masks.finding = nil; edit.findsSkinTone = false }
            // A layer in use is left as it is, its mask too.
            guard let result = await self?.findSkinTone(at: place, after: self?.evenedSkin ?? [], anywhere: !edit.settings.cameraRaw.isIdentity, in: masks),
                  let self, self.filterEdit === edit else { return nil }
            switch result {
            case .failure(let error):
                edit.skinToneMessage = error.localizedDescription
                // Not asked for again.
                if inNewLayer, let place, let person = masks.people?.person(at: place) { masks.withoutSkin.insert(person) }
                return nil
            case .success(let (found, sample)):
                masks.sample = sample
                masks.people = found.people
                masks.withoutSkin = Set(found.people.people.indices).subtracting(found.bare)
                let recipe = masks.recipe, keepsToThem = recipe.isEnabled && recipe.base == nil && recipe.skin != nil && (recipe.skin?.person != nil || found.point == nil)
                guard !inNewLayer, keepsToThem || edit.settings.cameraRaw.isIdentity else { return found }
                await self.putSkinTone(found, uniformity: uniformity, in: masks, edit)
                return nil
            }
        }
        await wait(for: Task { _ = await search.value }, in: masks)
        guard let left = await search.value, filterEdit === edit, !edit.committing else { return }
        guard let document, document.layers.count < 10_000 else { edit.skinToneMessage = ProjectError.tooLarge.localizedDescription; return }
        let below = masks.layerID, picture = edit.renderSettings().cameraRaw.optics.movesPixels ? nil : masks.picture
        await commitFilter()
        addSkinToneLayer(above: below, mask: nil, at: left.point, uniformity: uniformity, picture: picture)
    }

    /// A Camera Raw layer right above the one `id`, which its panel opens on to even the skin.
    private func addSkinToneLayer(above id: UUID, mask: LayerMask?, at person: CGPoint?, uniformity: Double, picture: CameraRawMaskPicture?) {
        guard filterEdit == nil, adjustmentEditingID == nil, canEditLayers, let document, document.layers.count < 10_000,
              let index = document.layers.firstIndex(where: { $0.id == id }) else { return }
        var layer = ImageLayer(name: "Skin Tone".localized, blankSize: document.size), adjustment = LayerAdjustment(kind: .cameraRaw)
        adjustment.resolvedNoiseSeed = .random(in: .min ... .max)
        layer.adjustment = adjustment
        layer.mask = mask
        layer.parentID = document.layers[index].parentID
        layer.maskSourceID = document.layers[index].maskSourceID
        beginEdit("New Camera Raw Adjustment")
        self.document?.layers.insert(layer, at: index + 1)
        activeLayerID = layer.id
        endEdit()
        skinToneStart = SkinToneStart(layerID: layer.id, person: person, uniformity: uniformity, picture: picture)
        adjustmentEditingID = layer.id
    }

    /// `found` in the open layer, and its mask on their skin, or on what the mask there was has of it: one step. A mask that
    /// was turned off is on again.
    private func putSkinTone(_ found: CameraRawSkinTone.Found, uniformity: Double, in masks: CameraRawMaskEdit, _ edit: FilterEdit) async {
        var recipe = masks.recipe
        if recipe.base != nil || recipe.skin == nil || recipe.skin?.person == nil && found.point != nil {
            var shape = CameraRawMaskSource(kind: .skin)
            shape.person = found.point
            shape.picture = masks.sample
            // Skin alone, of everyone, is only kept to them.
            let isSkin = recipe.base == nil && recipe.skin != nil
            recipe = CameraRawMaskRecipe(base: isSkin || !recipe.isEnabled ? nil : document?.layers.first { $0.id == masks.layerID }?.mask, shape: shape, combination: .intersect)
        }
        recipe.isEnabled = true
        edit.samplesSkinTone = false
        recordCameraRawMaskStep()
        masks.recipe = recipe
        masks.putEyedropperAway()
        renderCameraRawMask()
        while let task = masks.rendering { await task.value }
        guard filterEdit === edit, masks.recipe == recipe else { return }
        if masks.showsMaskMeanwhile { masks.showsMask = false; masks.showsMaskMeanwhile = false }
        edit.setShows(.color, true)
        joinSkinTone(CameraRawSkinTone(color: found.color, uniformity: uniformity), in: edit)
    }

    /// The panel's Skin Tone is `tone`, as part of the step just made. Also while OK waits.
    private func joinSkinTone(_ tone: CameraRawSkinTone, in edit: FilterEdit) {
        var settings = edit.settings
        settings.cameraRaw.skinTone = tone
        let waits = edit.committing
        edit.committing = false
        edit.restoringSettings = true
        updateFilter(settings, preview: edit.preview)
        edit.restoringSettings = false
        edit.committing = waits
    }

    /// The mask became another person's skin, or was made anew: a color found by itself is found again, in the same step.
    func followSkinTone(in masks: CameraRawMaskEdit) async {
        guard let edit = filterEdit, edit.cameraRawMask === masks, edit.settings.cameraRaw.skinTone?.isAutomatic == true,
              let shape = masks.recipe.shape, shape.kind == .skin else { return }
        edit.skinToneMessage = nil
        let result = await findSkinTone(in: masks)
        // Undone or changed meanwhile, it's another's turn.
        guard filterEdit === edit, masks.recipe.shape == shape, var now = edit.settings.cameraRaw.skinTone, now.isAutomatic else { return }
        switch result {
        case .success(let (found, _)):
            now.color = found.color
            if now != edit.settings.cameraRaw.skinTone { joinSkinTone(now, in: edit) }
        case .failure(let error): edit.skinToneMessage = error.localizedDescription
        }
    }

    // MARK: From the filter

    /// The filter's settings are left in a layer above the photo, as Apply as Layer leaves them, and the skin is evened there, or
    /// above it when it does something already. Not before there is skin to even.
    private func evenSkinAsLayer(_ edit: FilterEdit) async {
        guard let document else { return }
        edit.findsSkinTone = true
        edit.skinToneMessage = nil
        let picture = edit.photo
        // What is found in it holds for the layer's picture too where the photo is the canvas, pixel for pixel.
        let isWhole = LayerTransform(origin: .zero, size: document.size).samePlacement(as: edit.transform)
            && picture.width == document.width && picture.height == document.height
        // The selection becomes the layer's mask.
        let selection = edit.selection, lies = edit.transform
        let result = await Task.detached(priority: .userInitiated) {
            Result {
                try CameraRawSkinTone.find(in: picture, within: try selection.map {
                    try LayerMask.selecting($0, over: lies, width: picture.width, height: picture.height).asset.image
                })
            }
        }.value
        edit.findsSkinTone = false
        guard filterEdit === edit, !edit.committing else { return }
        if case .failure(let error) = result { edit.skinToneMessage = error.localizedDescription; return }
        let isEmpty = edit.renderSettings().cameraRaw.isIdentity, before = Set(document.layers.map(\.id))
        applyCameraRawAsLayer(named: isEmpty ? "Skin Tone".localized : nil)
        guard filterEdit == nil, canEditLayers, let made = activeLayerID, !before.contains(made),
              let index = self.document?.layers.firstIndex(where: { $0.id == made }) else { return }
        guard isEmpty else {
            addSkinToneLayer(above: made, mask: self.document?.layers[index].mask, at: nil, uniformity: CameraRawSkinTone.usual, picture: nil)
            return
        }
        skinToneStart = SkinToneStart(layerID: made, picture: isWhole ? picture : nil)
        adjustmentEditingID = made
    }

    // MARK: Changing it

    func setSkinToneUniformity(_ value: Double) { changeSkinTone { $0?.uniformity = value } }

    /// Takes it out again. The mask stays.
    func removeSkinTone() {
        filterEdit?.samplesSkinTone = false
        filterEdit?.skinToneMessage = nil
        changeSkinTone { $0 = nil }
        brushRevision += 1
    }

    /// Auto: the color found by itself again, after one was picked.
    func findSkinToneAgain() async {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, !edit.committing, masks.finding == nil, masks.search == nil,
              edit.settings.cameraRaw.skinTone != nil else { return }
        masks.finding = .skin
        edit.findsSkinTone = true
        edit.skinToneMessage = nil
        edit.samplesSkinTone = false
        brushRevision += 1
        await wait(for: Task { @MainActor [weak self] in
            let result = await self?.findSkinTone(in: masks)
            masks.finding = nil
            edit.findsSkinTone = false
            guard let self, let result, self.filterEdit === edit, var tone = edit.settings.cameraRaw.skinTone else { return }
            switch result {
            case .success(let (found, _)):
                tone.color = found.color
                tone.isAutomatic = true
                self.recordCameraRawMaskStep()
                self.joinSkinTone(tone, in: edit)
            case .failure(let error): edit.skinToneMessage = error.localizedDescription
            }
        }, in: masks)
    }

    /// The color picked at `point` (document pixels) of the picture under the layer, as most of what lies under the pointer has it.
    func sampleSkinTone(at point: CGPoint) {
        guard let edit = filterEdit, edit.picksSkinTone, !edit.committing, let masks = edit.cameraRawMask,
              CGRect(origin: .zero, size: masks.size).contains(point) else { return }
        let reach = min(24, max(2, 5 / max(viewport.pointsPerPixel, 0.001)))
        guard let color = Self.typicalColor(of: masks.picture.image, at: point, reach: Int(reach.rounded())) else { return }
        guard max(color.red, color.green, color.blue) - min(color.red, color.green, color.blue) > 0.02 else {
            edit.skinToneMessage = String(localized: "That spot has hardly any color. Click evenly lit skin.")
            return
        }
        edit.skinToneMessage = nil
        changeSkinTone { $0?.color = AdjustmentColor(red: color.red, green: color.green, blue: color.blue); $0?.isAutomatic = false }
    }

    private func changeSkinTone(_ change: (inout CameraRawSkinTone?) -> Void) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, edit.settings.cameraRaw.skinTone != nil else { return }
        var settings = edit.settings
        change(&settings.cameraRaw.skinTone)
        updateFilter(settings, preview: edit.preview)
    }
}

private nonisolated extension CameraRawMaskRecipe {
    /// The mask of skin this is, or keeps what is under it to; nil for any other, which may show more than skin.
    var skin: CameraRawMaskSource? {
        guard let shape, shape.kind == .skin, !shape.isInverted, base == nil || combination == .intersect && !isInverted else { return nil }
        return shape
    }
}

/// A layer that evens someone's skin, for telling whose.
private nonisolated struct EvenedSkin: Sendable {
    /// Whom its mask is kept to, where the layer remembers it.
    let person: CGPoint?
    /// The mask, where it's on, and what takes a place on the document to one on it, 0…1.
    let mask: CGImage?, place: CGAffineTransform

    /// Nil for a layer that evens nobody's.
    @MainActor init?(_ layer: ImageLayer) {
        guard layer.adjustment?.cameraRawSettings?.skinTone != nil else { return nil }
        person = layer.adjustment?.cameraRawMask?.person
        mask = layer.mask?.isEnabled == true ? layer.mask?.asset.image : nil
        place = layer.maskTransform.unitToDocument.inverted()
    }

    /// Those of `people` it is for, by number: the one it's kept to, or where that isn't known, as with a mask put together or
    /// painted on, whoever it lets a third or more of the middle of the head through of.
    func whose(among people: PeopleInPicture) -> [Int] {
        if let person { return people.person(at: person).map { [$0] } ?? [] }
        guard let mask else { return Array(people.people.indices) }
        return people.people.indices.filter { shows(people.people[$0].head, in: mask) }
    }
    private func shows(_ head: CGRect, in mask: CGImage) -> Bool {
        var shown = 0
        for down: CGFloat in [-0.15, 0, 0.15] { for across: CGFloat in [-0.15, 0, 0.15] {
            let at = CGPoint(x: head.midX + head.width * across, y: head.midY + head.height * down).applying(place)
            guard at.x >= 0, at.y >= 0, at.x < 1, at.y < 1 else { continue }
            let spot = CGRect(x: Int(at.x * CGFloat(mask.width)), y: Int(at.y * CGFloat(mask.height)), width: 1, height: 1)
            if let pixel = mask.cropping(to: spot), let value = try? FaceMasks.plane(of: pixel, width: 1, height: 1).data[0], value > 127 { shown += 1 }
        } }
        return shown >= 3
    }
}
