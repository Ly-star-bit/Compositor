import AppKit

extension EditorSession {
    /// Whether Edit Adjustment has something to open for the active layer: Invert has no settings.
    var activeAdjustmentHasPanel: Bool { activeLayer?.adjustment.map { $0.kind != .invert } ?? false }

    /// Uses the ordinary color editors, but sends their changes to layer metadata.
    /// The source is only for the histogram and sampling; it never replaces layer pixels.
    func beginAdjustmentEditing(_ id: UUID) async {
        // Not over a layer effect's panel, which would be left without a place, its effect unsaved.
        if effectsEditing != nil, adjustmentEditingID == id, adjustmentOriginal == nil {
            adjustmentEditingID = nil
            sayPanelIsOpen()
            return
        }
        guard adjustmentEditingID == id, adjustmentOriginal == nil,
              levels == nil, hueSaturation == nil, filterEdit == nil,
              let snapshot = projectSnapshot(),
              let index = snapshot.manifest.layers.firstIndex(where: { $0.id == id }),
              let original = snapshot.manifest.layers[index].adjustment else { return }
        // Nothing to open: held as being edited, it would keep the document from being changed, saved or closed with no
        // panel to end that.
        guard original.kind != .invert else {
            adjustmentEditingID = nil
            return
        }
        let manifest = snapshot.manifest
        let source = Self.snapshot(snapshot, under: id)
        do {
            var layer: ImageLayer
            if original.kind == .cameraRaw, let input = try await cameraRawInput(under: id) {
                layer = ImageLayer(asset: input.asset, origin: input.frame.origin)
            } else {
                let raster = try await ImageExporter.shared.render(source)
                layer = ImageLayer(asset: ImportedImage(image: raster.image, thumbnail: try PixelAdjust.thumbnail(of: raster.image), name: "Adjustment input"),
                                   origin: .zero)
            }
            guard !Task.isCancelled, adjustmentEditingID == id, adjustmentOriginal == nil, let asset = layer.asset else { return }
            var original = original
            let liquifyKind = liquifyEditKind
            liquifyEditKind = nil
            switch original.kind {
            case .liquify:
                let canvas = CGSize(width: manifest.width, height: manifest.height)
                if original.liquifySettings == nil { original.liquifySettings = LiquifyLayerSettings(canvas: canvas) }
                // Opened from the Filter menu, the panel asked for; opened from the layer, what it holds.
                let warps = original.liquifySettings
                let kind = liquifyKind ?? (warps?.face != nil ? .faceLiquify : warps?.body != nil ? .bodyLiquify : nil)
                guard let kind,
                      let edit = try liquifyEdit(for: original, of: manifest.layers[index], on: layer, kind: kind, canvas: canvas) else {
                    adjustmentEditingID = nil
                    return
                }
                filterEdit = edit
            case .lighting:
                filterEdit = try lightingEdit(for: original, on: layer, canvas: CGSize(width: manifest.width, height: manifest.height))
            case .invert: break
            case .levels:
                let edit = try LevelsEdit(layer: layer, selection: nil)
                edit.settings = original.levels
                levels = edit
                let job = edit.previewJob
                edit.histogramTask = Task { @MainActor [weak self, weak edit] in
                    let bins = await Task.detached(priority: .userInitiated) { try? LevelsFilter.histogram(job) }.value
                    guard let self, let edit, self.levels === edit, !Task.isCancelled else { return }
                    if let bins { edit.histogram = bins }
                    edit.histogramReady = true
                }
            case .hsv:
                let edit = try HueSaturationEdit(layerID: layer.id, original: asset, selection: nil, transform: layer.transform)
                edit.settings = original.resolvedHSV
                hueSaturation = edit
            case .curves, .exposure, .gradientMap, .grain, .blackWhite, .colorBalance, .gaussianBlur, .motionBlur, .addNoise,
                 .progressiveBlur, .bloomGlow, .rgbSplit, .vignette, .lensEffects, .tonalContrast, .sharpen, .reduceNoise, .colorLookup, .cameraRaw:
                var settings = original.filterLayer.applied(to: FilterSettings())
                settings.curves = original.curves
                settings.exposure = original.exposure
                settings.gradientMap = original.gradientMap
                settings.grain = original.grain
                settings.blackWhite = original.blackWhite
                settings.colorBalance = original.colorBalance
                settings.colorLook = original.colorLook
                settings.cameraRaw = original.cameraRaw
                settings.radius = original.gaussianRadius
                settings.angle = original.resolvedMotionAngle
                settings.distance = original.resolvedMotionDistance
                settings.amount = original.resolvedNoiseAmount
                settings.gaussian = original.resolvedNoiseGaussian
                settings.monochromatic = original.resolvedNoiseMonochromatic
                let edit = try FilterEdit(kind: original.kind.filterKind ?? .curves, layer: layer, selection: nil, settings: settings)
                if original.kind == .cameraRaw { edit.seed = original.resolvedNoiseSeed; edit.keepsGeometry = false }
                filterEdit = edit
                measureCurvesHistogram(edit)
                beginCameraRawMask(edit, on: id)
            }
            adjustmentOriginal = original
            beginEdit("Edit \(original.kind.rawValue) Adjustment")
            if original.kind == .lighting, let filterEdit { readLighting(for: filterEdit, opening: true) }
            // Its panel works on the filter's own preview: the histogram, the readout and what's clipped come from it.
            if original.kind == .cameraRaw, let filterEdit {
                cameraRawPictures.beginEditing(id)
                prepareQuickPreviews(of: filterEdit)
                updateFilter(filterEdit.settings, preview: true)
            }
        } catch {
            guard adjustmentEditingID == id else { return }
            adjustmentEditingID = nil
            brushError = error.localizedDescription
        }
    }

    private var editedAdjustment: LayerAdjustment? {
        guard var value = adjustmentOriginal else { return nil }
        switch value.kind {
        case .liquify:
            guard let filterEdit else { return nil }
            value.take(filterEdit.settings, kind: filterEdit.kind, faces: filterEdit.liquifyFaces, bodies: filterEdit.liquifyBodies)
        case .lighting:
            guard let filterEdit else { return nil }
            var lighting = value.lighting
            lighting.relight = filterEdit.settings.relight
            if let read = filterEdit.lighting { (lighting.analysis, lighting.place) = (read.analysis, read.place) }
            value.lighting = lighting
        // Nothing to carry back: Invert has no settings.
        case .invert: break
        case .levels:
            guard let levels else { return nil }
            value.levels = levels.settings
        case .hsv:
            guard let hueSaturation else { return nil }
            value.hsvSettings = hueSaturation.settings
        case .curves, .exposure, .gradientMap, .grain, .blackWhite, .colorBalance, .gaussianBlur, .motionBlur, .addNoise,
             .progressiveBlur, .bloomGlow, .rgbSplit, .vignette, .lensEffects, .tonalContrast, .sharpen, .reduceNoise, .colorLookup, .cameraRaw:
            guard let filterEdit else { return nil }
            switch value.kind {
            case .exposure: value.exposure = filterEdit.settings.exposure
            case .gradientMap: value.gradientMap = filterEdit.settings.gradientMap
            case .grain: value.grain = filterEdit.settings.grain
            case .blackWhite: value.blackWhite = filterEdit.settings.blackWhite
            case .colorBalance: value.colorBalance = filterEdit.settings.colorBalance
            case .gaussianBlur: value.gaussianRadius = filterEdit.settings.radius
            case .motionBlur:
                value.resolvedMotionAngle = filterEdit.settings.angle
                value.resolvedMotionDistance = filterEdit.settings.distance
            case .addNoise:
                value.resolvedNoiseAmount = filterEdit.settings.amount
                value.resolvedNoiseGaussian = filterEdit.settings.gaussian
                value.resolvedNoiseMonochromatic = filterEdit.settings.monochromatic
            case .progressiveBlur, .bloomGlow, .rgbSplit: value.filterLayer = FilterLayerSettings(filterEdit.settings)
            case .vignette: value.filterLayer.vignette = VignetteLayerSettings(filterEdit.settings)
            case .tonalContrast: value.filterLayer.tonal = TonalLayerSettings(filterEdit.settings)
            case .lensEffects: value.filterLayer.lens = filterEdit.settings.lens.normalized
            case .sharpen: value.filterLayer.sharpen = SharpenLayerSettings(filterEdit.settings)
            case .reduceNoise: value.filterLayer.reduceNoise = ReduceNoiseLayerSettings(filterEdit.settings)
            case .colorLookup: value.colorLook = filterEdit.settings.colorLook
            // As the filter's OK, without the sections whose eye is closed.
            case .cameraRaw: value.cameraRaw = filterEdit.renderSettings().cameraRaw.asLayer
            default: value.curves = filterEdit.settings.curves
            }
        }
        return value
    }

    /// Whether the Camera Raw panel is open on a layer with changes not OK'd yet: unsaved work, though no edit has ended.
    var holdsCameraRawWork: Bool {
        guard let original = adjustmentOriginal, original.kind == .cameraRaw, let edit = filterEdit, let value = editedAdjustment else { return false }
        // Settings in a section whose eye is closed aren't in `value`.
        if withCameraRawMask(value) != original || edit.settings.cameraRaw.asLayer != original.cameraRaw { return true }
        guard let masks = edit.cameraRawMask else { return false }
        return masks.search != nil || masks.rendering != nil
            || document?.layers.first { $0.id == masks.layerID }?.mask != masks.opening.mask
    }
    /// The layer that panel is open on, as its OK would leave it; nil with nothing to OK.
    var cameraRawWork: ImageLayer? {
        guard holdsCameraRawWork, let value = editedAdjustment, var layer = document?.layers.first(where: { $0.id == adjustmentEditingID }) else { return nil }
        layer.adjustment = withCameraRawMask(value)
        return layer
    }
    /// That panel is open with nothing under way in it: no drag of a mask's handle, no mask or preview still being made.
    var restsInCameraRawPanel: Bool {
        guard adjustmentOriginal?.kind == .cameraRaw, let edit = filterEdit, !edit.committing, edit.previewTask == nil,
              colorPicker == nil, !isProjectBusy else { return false }
        return edit.cameraRawMask.map { $0.search == nil && $0.rendering == nil && $0.drag == nil } ?? true
    }

    @discardableResult
    func previewAdjustmentEditing(preview: Bool) -> Bool {
        guard let id = adjustmentEditingID, let original = adjustmentOriginal,
              let value = editedAdjustment else { return false }
        updateAdjustment(id, value: withCameraRawMask(preview ? value : original))
        return true
    }

    /// OK keeps editable settings; Cancel (including the window close button) restores them.
    @discardableResult
    func finishAdjustmentEditing(commit: Bool) -> Bool {
        guard let id = adjustmentEditingID, let original = adjustmentOriginal else { return false }
        finishCameraRawMask(commit: commit)
        updateAdjustment(id, value: commit ? withCameraRawMask(editedAdjustment ?? original) : original)
        if commit, original.kind == .liquify { document?.layers.first { $0.id == id }?.adjustment?.liquifySettings?.succeed(original.liquifySettings) }
        levels?.previewTask?.cancel()
        levels?.histogramTask?.cancel()
        filterEdit?.previewTask?.cancel()
        filterEdit?.lightingTask?.cancel()
        if original.kind == .cameraRaw, let edit = filterEdit {
            let shown = edit.isPainted ? nil : edit.livePart?.settings ?? (edit.preparedIsGrade ? edit.preparedSettings : nil), shows = shown?.cameraRaw == edit.renderSettings().cameraRaw
            cameraRawPictures.endEditing(id, cancelled: !commit, preview: shows ? edit.preparedPreview ?? edit.previewSource : nil, part: edit.livePart,
                                         isQuick: edit.showsQuick, at: edit.transform)
            edit.quick.close()
            // What another layer can be given of it: Skin Tone is of whoever this one's mask is on.
            var grade = edit.renderSettings().cameraRaw.asLayer, was = original.cameraRaw
            grade.skinTone = nil
            was.skinTone = nil
            if commit, grade != was, !grade.isIdentity, let document { filterMemory.remember(grade, inLayerOf: document.id) }
            if edit.previewJob.cameraRawUsesGPU { Task.detached(priority: .utility) { MetalCameraRawLookup.shared?.discardBuffers() } }
        }
        hueSaturationTask?.cancel()
        hueSaturationPending = nil
        hueSampleMode = nil
        hueTargeting = false
        hueTargetDrag = nil
        levels = nil
        hueSaturation = nil
        filterEdit = nil
        endEdit()
        adjustmentOriginal = nil
        adjustmentEditingID = nil
        canvasFocusRequest += 1
        brushRevision += 1
        return true
    }
}
