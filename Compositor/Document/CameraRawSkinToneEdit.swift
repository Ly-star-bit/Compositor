import AppKit

/// A Camera Raw layer just made for Skin Tone, which its panel starts on as it opens.
struct SkinToneStart {
    let layerID: UUID
    /// Whose skin, by a place on them; nil for everyone's.
    var person: CGPoint?
    /// Those who start left out: the mask of the layer below isn't of them.
    var leftOut: [CGPoint] = []
    /// The picture they were found in: the new layer has the same people in the same places under it. Nil when it hasn't.
    var picture: CameraRawMaskPicture?
}

extension FilterEdit {
    /// The next click on the canvas picks Skin Tone's color.
    var picksSkinTone: Bool { samplesSkinTone && settings.cameraRaw.skinTone != nil }
    /// Whom of several people Skin Tone's controls are for: their number, and what is set for them. Nil for everyone.
    var chosenInSkinTone: (index: Int, person: SkinToneGroup.Person)? {
        guard let index = skinTonePerson, let people = settings.cameraRaw.skinTone?.group?.people, people.indices.contains(index) else { return nil }
        return (index, people[index])
    }
}

/// Skin Tone in the Camera Raw panel: one click finds the skin, masks the layer to it and draws it together, everyone's in a group
/// toward a color of their own.
extension EditorSession {
    /// Why the open panel can't even out skin; nil when it can. A layer can always; the filter does it in a layer it leaves.
    var skinToneProblem: String? { editsCameraRawLayer ? nil : applyAsLayerProblem }

    /// Even Skin Tone: the color of the skin found, everyone's own in a group, and the layer masked to it. Where the layer does
    /// something else already, to more than that skin, and in the filter, which has no mask, it goes in a layer of its own.
    func evenSkinTone() async {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing, !edit.findsSkinTone, skinToneProblem == nil else { return }
        if let masks = edit.cameraRawMask {
            await evenSkin(in: masks, edit)
        } else if !editsCameraRawLayer {
            await evenSkinAsLayer(edit)
        }
    }

    /// Everyone: the open layer, which goes by one person's color, evens everyone's skin, each toward their own.
    func evenEveryone() async {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, !edit.committing, !edit.findsSkinTone, goesByOneOfSeveral else { return }
        await evenSkin(everyones: true, in: masks, edit)
    }

    /// Whether the open layer goes by one color, its mask being skin and nothing else, where several people show some, or others than
    /// the one it's kept to, that no other layer evens.
    var goesByOneOfSeveral: Bool {
        guard let masks = cameraRawMaskEdit, let tone = filterEdit?.settings.cameraRaw.skinTone, tone.group == nil, masks.recipe.base == nil,
              let skin = masks.recipe.skin, let people = masks.people else { return false }
        let bare = Set(people.people.indices).subtracting(masks.withoutSkin), others = bare.subtracting(skin.person.flatMap(people.person).map { [$0] } ?? [])
        return bare.count > 1 && !others.isSubset(of: evenedSkin(but: masks.layerID).flatMap { $0.whose(among: people) })
    }
    /// What the layers other than `id` even.
    private func evenedSkin(but id: UUID) -> [EvenedSkin] { document?.layers.filter { $0.id != id }.compactMap(EvenedSkin.init) ?? [] }

    /// The panel opened on a layer made for Skin Tone: it goes on by itself.
    func startSkinTone() async {
        guard let start = skinToneStart else { return }
        skinToneStart = nil
        guard let edit = filterEdit, let masks = edit.cameraRawMask, masks.layerID == start.layerID else { return }
        if let picture = start.picture { masks.picture.takeFindings(of: picture) }
        await evenSkin(at: start.person, leavingOut: start.leftOut, in: masks, edit)
    }

    // MARK: On a layer

    /// The skin the open layer's mask is for, and its color: of the person at `place`; else of whoever a mask of skin is kept
    /// to, or everyone who shows any of theirs in any other mask, but for those the other layers even while there's anyone else.
    /// `everyones`: of all there are, also where the mask is kept to one. `keepsMask`: it isn't to be kept to one either, where only
    /// one is left. `anywhere`: where that mask has none, in the rest of the picture. `leftOut` are passed over as those evened are.
    private func findSkinTone(at place: CGPoint? = nil, everyones: Bool = false, keepsMask: Bool = false, anywhere: Bool = false, leavingOut leftOut: [CGPoint] = [],
                              in masks: CameraRawMaskEdit) async -> Result<(CameraRawSkinTone.Found, Data), any Error> {
        // What the mask is of may still be on its way.
        while let task = masks.rendering { await task.value }
        let layer = document?.layers.first { $0.id == masks.layerID }, skin = masks.recipe.skin, done = evenedSkin(but: masks.layerID)
        let asked = everyones ? nil : place ?? skin?.person, isOther = skin == nil || masks.recipe.base != nil
        // What a mask was put together with says who it is for, also where it was kept to one of them.
        let mask = asked == nil && isOther && masks.recipe.isEnabled ? layer?.mask : nil, lies = layer?.transform
        let picture = masks.picture, size = masks.size
        return await Task.detached(priority: .userInitiated) {
            Result {
                let within = try mask.flatMap { mask in
                    try lies.flatMap { try CameraRawMaskRender.mask(CameraRawMaskRecipe(base: mask), size: size, place: $0, picture: nil) }
                }
                func find(_ within: CGImage?) throws -> CameraRawSkinTone.Found {
                    try CameraRawSkinTone.find(in: picture, at: asked, within: within, keepsMask: keepsMask) { people in
                        Set(done.flatMap { $0.whose(among: people) } + leftOut.compactMap(people.person))
                    }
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

    private func evenSkin(at place: CGPoint? = nil, leavingOut leftOut: [CGPoint] = [], everyones: Bool = false, in masks: CameraRawMaskEdit, _ edit: FilterEdit) async {
        guard masks.finding == nil, masks.search == nil else { return }
        masks.finding = .skin
        edit.findsSkinTone = true
        edit.skinToneMessage = nil
        let search = Task { @MainActor [weak self] () -> CameraRawSkinTone.Found? in
            defer { masks.finding = nil; edit.findsSkinTone = false }
            // A layer in use is left as it is, its mask too.
            guard let result = await self?.findSkinTone(at: place, everyones: everyones, keepsMask: everyones, anywhere: !edit.settings.cameraRaw.isIdentity,
                                                               leavingOut: leftOut, in: masks),
                  let self, self.filterEdit === edit else { return nil }
            switch result {
            case .failure(let error):
                edit.skinToneMessage = error.localizedDescription
                return nil
            case .success(let (found, sample)):
                masks.sample = sample
                masks.people = found.people
                masks.withoutSkin = Set(found.people.people.indices).subtracting(found.bare)
                guard !everyones || found.group != nil else {
                    edit.skinToneMessage = String(localized: "No one else in the picture shows any skin.")
                    return nil
                }
                let recipe = masks.recipe, keepsToThem = recipe.isEnabled && recipe.base == nil && recipe.skin != nil && (recipe.skin?.person != nil || found.point == nil)
                guard everyones || keepsToThem || edit.settings.cameraRaw.isIdentity else { return found }
                await self.putSkinTone(found, in: masks, edit)
                return nil
            }
        }
        await wait(for: Task { _ = await search.value }, in: masks)
        guard let left = await search.value, filterEdit === edit, !edit.committing else { return }
        guard let document, document.layers.count < 10_000 else { edit.skinToneMessage = ProjectError.tooLarge.localizedDescription; return }
        let below = masks.layerID, picture = edit.renderSettings().cameraRaw.optics.movesPixels ? nil : masks.picture
        await commitFilter()
        // Of several, those the layer's mask is of.
        let leftOut = left.group == nil ? [] : left.bare.subtracting(left.inside).map { left.people.people[$0].point }
        addSkinToneLayer(above: below, mask: nil, at: left.point, leavingOut: leftOut, picture: picture)
    }

    /// A Camera Raw layer right above the one `id`, which its panel opens on to even the skin.
    private func addSkinToneLayer(above id: UUID, mask: LayerMask?, at person: CGPoint?, leavingOut leftOut: [CGPoint] = [], picture: CameraRawMaskPicture?) {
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
        skinToneStart = SkinToneStart(layerID: layer.id, person: person, leftOut: leftOut, picture: picture)
        adjustmentEditingID = layer.id
    }

    /// `found` in the open layer, and its mask on their skin, or on what the mask there was has of it: one step. A mask that
    /// was turned off is on again.
    private func putSkinTone(_ found: CameraRawSkinTone.Found, in masks: CameraRawMaskEdit, _ edit: FilterEdit) async {
        let was = masks.recipe.skin?.person
        var recipe = masks.recipe
        if found.group != nil, var shape = recipe.skin {
            if !recipe.isEnabled { recipe.base = nil }
            // One person's becomes everyone's, within what else there is of a mask.
            if shape.person != nil { shape.person = nil; shape.picture = masks.sample }
            recipe.shape = shape
        } else if recipe.base != nil || recipe.skin == nil || recipe.skin?.person == nil && found.point != nil {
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
        let tone = CameraRawSkinTone(color: found.color, group: found.group)
        joinSkinTone(edit.settings.cameraRaw.skinTone?.finding(found, was: was) ?? tone, in: edit)
    }

    /// The panel's Skin Tone is `tone`, as part of the step just made. Also while OK waits.
    private func joinSkinTone(_ tone: CameraRawSkinTone, in edit: FilterEdit) {
        var settings = edit.settings
        // Others may have come, or gone.
        if tone.group?.map != settings.cameraRaw.skinTone?.group?.map { edit.skinTonePerson = nil }
        settings.cameraRaw.skinTone = tone
        let waits = edit.committing
        edit.committing = false
        edit.restoringSettings = true
        updateFilter(settings, preview: edit.preview)
        edit.restoringSettings = false
        edit.committing = waits
    }

    /// The mask, `before` until then, became another person's skin, or everyone's, or was made anew: colors found by themselves are
    /// found again, in the same step. One picked for one person stays theirs as everyone else comes in.
    func followSkinTone(in masks: CameraRawMaskEdit, from before: CameraRawMaskRecipe) async {
        guard masks.recipe != before, let shape = masks.recipe.shape, shape.kind == .skin else { return }
        let alone = shape.person == nil ? before.skin?.person : nil
        func follows(_ tone: CameraRawSkinTone?) -> Bool { tone.map { $0.isAutomatic || $0.group != nil || alone != nil } ?? false }
        guard let edit = filterEdit, edit.cameraRawMask === masks, follows(edit.settings.cameraRaw.skinTone) else { return }
        edit.skinToneMessage = nil
        let result = await findSkinTone(keepsMask: true, in: masks)
        // Undone or changed meanwhile, it's another's turn.
        guard filterEdit === edit, masks.recipe.shape == shape, let now = edit.settings.cameraRaw.skinTone, follows(now) else { return }
        switch result {
        case .success(let (found, _)):
            guard found.group != nil || now.group != nil || now.isAutomatic else { return }
            let tone = (alone == nil ? now : toneOfAll(in: masks, edit) ?? now).finding(found, was: alone)
            if tone != now { joinSkinTone(tone, in: edit) }
        case .failure(let error): edit.skinToneMessage = error.localizedDescription
        }
    }

    /// The tone for several people as it was before the mask was kept to one of them, or to one after another, with what has been set
    /// for each of those since. Nil when it has been one person's from the start. The panel's undo has it all.
    private func toneOfAll(in masks: CameraRawMaskEdit, _ edit: FilterEdit) -> CameraRawSkinTone? {
        let steps = Array(zip(edit.settingsPast.map(\.cameraRaw.skinTone), masks.past))
        guard let start = steps.lastIndex(where: { $0.0 == nil || $0.0?.group != nil }), var tone = steps[start].0, let group = tone.group else { return nil }
        var before: (tone: CameraRawSkinTone, person: Int)?
        for (one, recipe) in steps[(start + 1)...] {
            guard let one, let person = recipe.skin?.person.flatMap(group.person) else { before = nil; continue }
            if let was = before, was.person == person {
                if one.uniformity != was.tone.uniformity { tone.group?.people[person].uniformity = one.uniformity }
                if one.color != was.tone.color || one.isAutomatic != was.tone.isAutomatic {
                    tone.group?.people[person].color = one.color
                    tone.group?.people[person].isAutomatic = one.isAutomatic
                }
            }
            before = (one, person)
        }
        return tone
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
            addSkinToneLayer(above: made, mask: self.document?.layers[index].mask, at: nil, picture: nil)
            return
        }
        skinToneStart = SkinToneStart(layerID: made, picture: isWhole ? picture : nil)
        adjustmentEditingID = made
    }

    // MARK: Changing it

    /// Everyone's, or that of the one chosen; nil puts it back, to the usual, or to going by everyone's.
    func setSkinToneUniformity(_ value: Double?) {
        let chosen = filterEdit?.chosenInSkinTone?.index
        changeSkinTone { tone in
            if let chosen { tone?.group?.people[chosen].uniformity = value } else { tone?.uniformity = value ?? CameraRawSkinTone.usual }
        }
    }
    /// The skin of the one chosen stays as it is, or is evened again.
    func leaveOutOfSkinTone(_ leavesOut: Bool) {
        guard let chosen = filterEdit?.chosenInSkinTone?.index else { return }
        if leavesOut { putSkinToneEyedropperAway() }
        changeSkinTone { $0?.group?.people[chosen].isLeftOut = leavesOut }
    }
    /// Skin Tone's controls are for person `index` from now on, or for everyone.
    func chooseInSkinTone(_ index: Int?) {
        guard let edit = filterEdit, edit.skinTonePerson != index else { return }
        edit.skinTonePerson = index
        edit.skinToneMessage = nil
        putSkinToneEyedropperAway()
    }
    private func putSkinToneEyedropperAway() {
        guard let edit = filterEdit, edit.samplesSkinTone else { return }
        edit.samplesSkinTone = false
        brushRevision += 1
    }

    /// Takes it out again. The mask stays.
    func removeSkinTone() {
        filterEdit?.samplesSkinTone = false
        filterEdit?.skinToneMessage = nil
        filterEdit?.skinTonePerson = nil
        changeSkinTone { $0 = nil }
        brushRevision += 1
    }

    /// Auto: the color found by itself again, after one was picked; of several people that of the one chosen, or all of theirs.
    func findSkinToneAgain() async {
        guard let edit = filterEdit, let masks = edit.cameraRawMask, !edit.committing, masks.finding == nil, masks.search == nil,
              let tone = edit.settings.cameraRaw.skinTone else { return }
        let chosen = edit.chosenInSkinTone?.index, place = chosen.flatMap { tone.group?.point(of: $0) }
        masks.finding = .skin
        edit.findsSkinTone = true
        edit.skinToneMessage = nil
        edit.samplesSkinTone = false
        brushRevision += 1
        await wait(for: Task { @MainActor [weak self] in
            let result = await self?.findSkinTone(at: place, keepsMask: true, in: masks)
            masks.finding = nil
            edit.findsSkinTone = false
            guard let self, let result, self.filterEdit === edit, var now = edit.settings.cameraRaw.skinTone else { return }
            switch result {
            case .success(let (found, _)):
                if let chosen {
                    guard now.group?.map == tone.group?.map else { return }
                    now.group?.people[chosen].color = found.color
                    now.group?.people[chosen].isAutomatic = true
                } else {
                    now.isAutomatic = true
                    for index in now.group?.people.indices ?? 0..<0 { now.group?.people[index].isAutomatic = true }
                    now = now.finding(found)
                }
                self.recordCameraRawMaskStep()
                self.joinSkinTone(now, in: edit)
            case .failure(CameraRawMaskPicture.Failure.personGone) where chosen != nil:
                edit.skinToneMessage = String(localized: "This person is no longer in the picture.")
            case .failure(let error): edit.skinToneMessage = error.localizedDescription
            }
        }, in: masks)
    }

    /// The color picked at `point` (document pixels) of the picture under the layer, as most of what lies under the pointer has it. Of
    /// several people it is for the one chosen, or with nobody chosen for whoever is there.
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
        let picked = AdjustmentColor(red: color.red, green: color.green, blue: color.blue)
        guard let group = edit.settings.cameraRaw.skinTone?.group else {
            changeSkinTone { $0?.color = picked; $0?.isAutomatic = false }
            return
        }
        guard let person = edit.chosenInSkinTone?.index ?? group.person(at: point) else { return }
        changeSkinTone {
            $0?.group?.people[person].color = picked
            $0?.group?.people[person].isAutomatic = false
            $0?.group?.people[person].isLeftOut = false
        }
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
    /// Of several people, those it evens, by where they are.
    let people: [CGPoint]?
    /// The mask, where it's on, and what takes a place on the document to one on it, 0…1.
    let mask: CGImage?, place: CGAffineTransform

    /// Nil for a layer that evens nobody's.
    @MainActor init?(_ layer: ImageLayer) {
        guard let tone = layer.adjustment?.cameraRawSettings?.skinTone else { return nil }
        people = tone.group.map { group in group.people.indices.filter { tone.uniformity(of: group.people[$0]) > 0 }.map(group.point) }
        person = layer.adjustment?.cameraRawMask?.person
        mask = layer.mask?.isEnabled == true ? layer.mask?.asset.image : nil
        place = layer.maskTransform.unitToDocument.inverted()
    }

    /// Those of `people` it is for, by number: the one it's kept to, or where that isn't known, as with a mask put together or
    /// painted on, whoever it lets a third or more of the middle of the head through of.
    func whose(among people: PeopleInPicture) -> [Int] {
        if let person { return people.person(at: person).map { [$0] } ?? [] }
        let evened = self.people.map { Array(Set($0.compactMap(people.person))) } ?? Array(people.people.indices)
        guard let mask else { return evened }
        return evened.filter { shows(people.people[$0].head, in: mask) }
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
