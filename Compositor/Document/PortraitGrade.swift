import CoreGraphics
import Foundation

/// The Camera Raw grade of a recipe: what a Camera Raw layer holds, so everything but Geometry, and how the layer lies over
/// the picture. Its mask isn't part of it: that is for one photo.
nonisolated struct GradeRecipe: Codable, Equatable, Sendable {
    /// As a project keeps them: what isn't named is at its default.
    var settings: CameraRawSettings
    /// The layer's own opacity, 0–100, and its blend mode, by the name a project uses.
    var opacity: Double?
    var blend: String?
    /// Whether the color looks lie over it, rather than under it.
    var underLooks: Bool?

    init(settings: CameraRawSettings, opacity: Double? = nil, blend: String? = nil, underLooks: Bool? = nil) {
        // As a preset keeps it: a white balance worked out from the picture as the numbers it came to, no Skin Tone.
        var settings = settings.asLayer
        settings.skinTone = nil
        settings.whiteBalance = .custom
        self.settings = settings; self.opacity = opacity; self.blend = blend; self.underLooks = underLooks
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self), settings = try values.decode(CameraRawSettings.self, forKey: .settings), mixer = settings.mixer
        // The mixer has a slider for each of its colors, and is read by their places.
        guard [mixer.hue, mixer.saturation, mixer.luminance].allSatisfy({ $0.count == CameraRawMixerSettings.names.count }) else {
            throw DecodingError.dataCorruptedError(forKey: .settings, in: values, debugDescription: "Not Camera Raw settings")
        }
        self.init(settings: settings, opacity: try values.decodeIfPresent(Double.self, forKey: .opacity),
                  blend: try values.decodeIfPresent(String.self, forKey: .blend), underLooks: try values.decodeIfPresent(Bool.self, forKey: .underLooks))
    }

    /// Nil for a layer that changes nothing.
    init?(_ layer: ImageLayer, underLooks: Bool) {
        guard let settings = layer.adjustment?.cameraRawSettings else { return nil }
        self.init(settings: settings, opacity: layer.opacity * 100, blend: layer.blendMode == .normal ? nil : layer.blendMode.rawValue, underLooks: underLooks ? true : nil)
        if isEmpty { return nil }
    }

    var isEmpty: Bool { settings.isIdentity || share <= 0 }

    /// The layer's opacity, 0…1.
    var share: Double { opacity.flatMap { $0.isFinite ? min(100, max(0, $0)) / 100 : nil } ?? 1 }
    var blendMode: LayerBlendMode { blend.flatMap(LayerBlendMode.init) ?? .normal }
}

private extension CameraRawSettings {
    /// There is more to them than Skin Tone, which no recipe takes.
    var isGrade: Bool {
        var others = self
        others.skinTone = nil
        return !others.isIdentity
    }
}

private extension LayerMask {
    /// Hides nothing of what it lies over: one plain white, not a picture of what to show.
    var isPlain: Bool {
        guard isEnabled else { return true }
        guard asset.image.width <= 2, asset.image.height <= 2, let plane = try? FaceMasks.plane(of: asset.image, width: 1, height: 1) else { return false }
        return plane.data[0] == 255
    }
}

extension EditorSession {
    /// The photo's Camera Raw grade: the topmost layer of it that shows, does something and is for all of the photo. One behind
    /// a mask is for a part of this photo alone, and no recipe's.
    var portraitGradeLayer: ImageLayer? {
        guard let layers = document?.layers, let photo = retouchPhotoLayer, let at = layers.firstIndex(where: { $0.id == photo.id }) else { return nil }
        return layers[(at + 1)...].last { layer in
            layer.adjustment?.kind == .cameraRaw && layer.adjustment?.cameraRawSettings?.isGrade == true && layer.isVisible && layer.parentID == photo.parentID && layer.mask?.isPlain != false
                && (layer.maskSourceID == nil || layer.maskSourceID == photo.id) && Self.retouch(layer, isOf: photo, in: layers)
        }
    }

    /// The same as a recipe keeps it; nil without one, or where it changes nothing.
    var portraitGrade: GradeRecipe? {
        guard let layer = portraitGradeLayer, let layers = document?.layers, let at = layers.firstIndex(where: { $0.id == layer.id }) else { return nil }
        return GradeRecipe(layer, underLooks: retouchLayer(marked: PortraitRetouchNames.looksMark, where: \.isGroup)
            .flatMap { looks in layers.firstIndex { $0.id == looks.id } }.map { $0 > at } ?? false)
    }

    /// Puts a recipe's Camera Raw grade on the photo, as one undo step: a Camera Raw layer above the retouch, whose layers
    /// are made from the ungraded photo and would cover a grade beneath them. The grade the photo has takes the new settings
    /// where it lies, or goes for one in the right place. A lens profile in it becomes this photo's own.
    /// False, with `brushError` set, when there's no photo.
    @discardableResult
    func applyPortraitGrade(_ grade: GradeRecipe) async -> Bool {
        let lens = grade.settings.optics.lens == nil ? nil : await LensProfiles.load()
        guard canBuildPortraitRetouch, let document else {
            brushError = String(localized: "Finish what’s in progress, and open a photo, then try again.")
            return false
        }
        commitTransform()
        guard let photo = retouchPhotoLayer else {
            brushError = String(localized: "Camera Raw works from the photo’s layer. Select it and try again.")
            return false
        }
        var settings = lens == nil ? grade.settings : grade.settings.withLens(of: lensPhoto)
        // A RAW developed with its lens's faults taken out isn't corrected a second time.
        if document.photo?.rawLensCorrected == true { settings.optics.enableLensProfile = false }
        let names = PortraitRetouchNames.self, underLooks = grade.underLooks == true
        var layers = document.layers
        /// Where a new one goes: above the retouch, and never between a layer and what is clipped to it.
        func place(in layers: [ImageLayer]) -> Int {
            let marks = [names.frequencyMark, names.skinMark, names.lightMark, names.autoMark, names.makeupMark, names.backgroundBlurMark]
            var index = Self.retouchInsertionIndex(in: layers, photo: photo, above: underLooks ? marks : marks + [names.looksMark])
            while index < layers.count, let base = layers[index].maskSourceID, layers[..<index].contains(where: { $0.id == base }) { index += 1 }
            return index
        }
        func set(_ layer: inout ImageLayer) {
            var adjustment = layer.adjustment ?? LayerAdjustment(kind: .cameraRaw)
            adjustment.cameraRaw = settings
            layer.adjustment = adjustment
            layer.opacity = grade.share
            layer.blendMode = grade.blendMode
        }
        let looks = layers.lastIndex { $0.isGroup && $0.name.hasPrefix(names.looksMark) && Self.retouch($0, isOf: photo, in: layers) }
        let old = portraitGradeLayer.flatMap { grade in layers.firstIndex { $0.id == grade.id } }
        if let old, old >= place(in: Self.taking([layers[old].id], outOf: layers)), !underLooks || looks.map({ old < $0 }) != false {
            set(&layers[old])
        } else {
            if let old { layers = Self.taking([layers[old].id], outOf: layers) }
            var layer = ImageLayer(name: AdjustmentKind.cameraRaw.title, blankSize: document.size)
            layer.parentID = photo.parentID
            // Kept to a photo that leaves some of the canvas to others.
            let covered = photo.transform.rotation == 0 && CGRect(origin: photo.transform.origin, size: photo.transform.size).insetBy(dx: -0.5, dy: -0.5)
                .contains(CGRect(origin: .zero, size: document.size))
            if !covered { layer.transform = photo.transform; layer.mask = LayerMask.solid(revealing: true) }
            set(&layer)
            layers.insert(layer, at: place(in: layers))
        }
        guard layers.count <= 10_000, (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil else {
            brushError = ProjectError.invalid.localizedDescription
            return false
        }
        finishOpacityEdit()
        beginEdit(String(localized: "Camera Raw"))
        installRetouch(layers, selecting: photo.id)
        endEdit()
        brushRevision += 1
        return true
    }
}
