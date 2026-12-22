import AppKit

extension EditorSession {
    /// Uses the ordinary color editors, but sends their changes to layer metadata.
    /// The source is only for the histogram and sampling; it never replaces layer pixels.
    func beginAdjustmentEditing(_ id: UUID) async {
        guard adjustmentEditingID == id, adjustmentOriginal == nil,
              levels == nil, hueSaturation == nil, filterEdit == nil,
              let snapshot = projectSnapshot(),
              let index = snapshot.manifest.layers.firstIndex(where: { $0.id == id }),
              let original = snapshot.manifest.layers[index].adjustment else { return }
        var manifest = snapshot.manifest
        // Keep records for live-mask references and group ancestry, but exclude the
        // adjustment itself and everything above it from the sampling image.
        let underneath = Set(LayerHierarchy.entries(manifest.layers).prefix { $0.layer.id != id }.map { $0.layer.id })
        // Camera Raw previews from exactly what the layer reads.
        let wholeInput = original.kind == .cameraRaw ? snapshot : nil
        for i in manifest.layers.indices where manifest.layers[i].isGroup != true && !underneath.contains(manifest.layers[i].id) {
            manifest.layers[i].isVisible = false
        }
        let source = ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: snapshot.masks,
                                     animations: snapshot.animations)
        do {
            let picture: CGImage
            if let wholeInput {
                picture = try await Task.detached(priority: .userInitiated) { try wholeInput.input(of: id) }.value
            } else {
                picture = try await ImageExporter.shared.render(source).image
            }
            guard !Task.isCancelled, adjustmentEditingID == id, adjustmentOriginal == nil else { return }
            let asset = ImportedImage(image: picture, thumbnail: try PixelAdjust.thumbnail(of: picture), name: "Adjustment input")
            let layer = ImageLayer(asset: asset, origin: .zero)
            var original = original
            let liquifyKind = liquifyEditKind
            liquifyEditKind = nil
            switch original.kind {
            case .liquify:
                let canvas = CGSize(width: manifest.width, height: manifest.height)
                if original.liquifySettings == nil { original.liquifySettings = LiquifyLayerSettings(canvas: canvas) }
                // Opened from the Filter menu, the panel asked for; opened from the layer, what it holds.
                let warps = original.liquifySettings
                guard let kind = liquifyKind ?? (warps?.face != nil ? .faceLiquify : warps?.body != nil ? .bodyLiquify : nil),
                      let edit = try liquifyEdit(for: original, of: manifest.layers[index], on: layer, kind: kind, canvas: canvas) else {
                    adjustmentEditingID = nil
                    return
                }
                filterEdit = edit
            case .cameraRaw:
                var settings = FilterSettings()
                settings.cameraRaw = original.cameraRaw.settings
                let edit = try FilterEdit(kind: .cameraRaw, layer: layer, selection: nil, settings: settings)
                edit.seed = original.cameraRaw.seed
                edit.keepsGeometry = false
                filterEdit = edit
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
                 .progressiveBlur, .bloomGlow, .rgbSplit, .vignette, .lensEffects, .tonalContrast, .sharpen, .reduceNoise, .colorLookup:
                var settings = original.filterLayer.applied(to: FilterSettings())
                settings.curves = original.curves
                settings.exposure = original.exposure
                settings.gradientMap = original.gradientMap
                settings.grain = original.grain
                settings.blackWhite = original.blackWhite
                settings.colorBalance = original.colorBalance
                settings.colorLook = original.colorLook
                settings.radius = original.gaussianRadius
                settings.angle = original.resolvedMotionAngle
                settings.distance = original.resolvedMotionDistance
                settings.amount = original.resolvedNoiseAmount
                settings.gaussian = original.resolvedNoiseGaussian
                settings.monochromatic = original.resolvedNoiseMonochromatic
                let edit = try FilterEdit(kind: original.kind.filterKind ?? .curves, layer: layer, selection: nil, settings: settings)
                filterEdit = edit
                measureCurvesHistogram(edit)
            }
            adjustmentOriginal = original
            beginEdit("Edit \(original.kind.rawValue) Adjustment")
            // The canvas shows this preview while the panel is open (see `cameraRawPreview`).
            if original.kind == .cameraRaw, let filterEdit { updateFilter(filterEdit.settings, preview: true) }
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
        case .cameraRaw:
            guard let filterEdit else { return nil }
            value.cameraRaw = CameraRawLayerSettings(settings: filterEdit.renderSettings().cameraRaw, seed: value.cameraRaw.seed)
        // Nothing to carry back: Invert has no settings.
        case .invert: break
        case .levels:
            guard let levels else { return nil }
            value.levels = levels.settings
        case .hsv:
            guard let hueSaturation else { return nil }
            value.hsvSettings = hueSaturation.settings
        case .curves, .exposure, .gradientMap, .grain, .blackWhite, .colorBalance, .gaussianBlur, .motionBlur, .addNoise,
             .progressiveBlur, .bloomGlow, .rgbSplit, .vignette, .lensEffects, .tonalContrast, .sharpen, .reduceNoise, .colorLookup:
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
            default: value.curves = filterEdit.settings.curves
            }
        }
        return value
    }

    /// What the open Camera Raw panel makes of the picture under the layer it is setting, to show in that layer's place.
    func cameraRawPreview(for id: UUID) -> CGImage? {
        guard adjustmentEditingID == id, let edit = filterEdit, edit.kind == .cameraRaw else { return nil }
        return edit.previewImage(for: edit.layerID)
    }

    @discardableResult
    func previewAdjustmentEditing(preview: Bool) -> Bool {
        guard let id = adjustmentEditingID, let original = adjustmentOriginal,
              let value = editedAdjustment else { return false }
        updateAdjustment(id, value: preview ? value : original)
        return true
    }

    /// OK keeps editable settings; Cancel (including the window close button) restores them.
    @discardableResult
    func finishAdjustmentEditing(commit: Bool) -> Bool {
        guard let id = adjustmentEditingID, let original = adjustmentOriginal else { return false }
        updateAdjustment(id, value: commit ? (editedAdjustment ?? original) : original)
        levels?.previewTask?.cancel()
        levels?.histogramTask?.cancel()
        filterEdit?.previewTask?.cancel()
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
