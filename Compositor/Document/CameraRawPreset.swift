import Foundation

/// A Camera Raw look kept by name: the panel's settings and which of its sections they are for. Putting it on changes
/// those sections and no others.
nonisolated struct CameraRawPreset: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version = Self.currentVersion
    var name: String
    /// The sections it holds, in the panel's order.
    let sections: [CameraRawGroup]
    /// What they are set to; the rest are at their defaults.
    let settings: CameraRawSettings

    /// Only what `sections` name is taken of `settings`. A white balance worked out from the picture is kept as the
    /// numbers it came to, as Previous Settings keeps it, and Skin Tone, which is for the people in one photo, not at all.
    init(name: String, sections: some Sequence<CameraRawGroup>, settings: CameraRawSettings) {
        self.name = name
        let held = Set(sections)
        self.sections = CameraRawGroup.allCases.filter(held.contains)
        var kept = self.sections.reduce(CameraRawSettings()) { $0.taking($1, from: settings.normalized) }
        kept.whiteBalance = .custom
        kept.skinTone = nil
        for index in kept.mixer.points.indices { kept.mixer.points[index].visualize = false }
        self.settings = kept
    }

    /// Reads a file. A section a later version has and this one doesn't is left out; without any it knows, or a name, it
    /// isn't a preset.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        let name = try values.decode(String.self, forKey: .name).trimmingCharacters(in: .whitespacesAndNewlines)
        let sections = try values.decode([String].self, forKey: .sections).compactMap(CameraRawGroup.init)
        let settings = try values.decode(CameraRawSettings.self, forKey: .settings)
        let mixer = settings.mixer
        // The mixer has a slider for each of its colors, and is read by their places.
        guard version <= Self.currentVersion, !name.isEmpty, !sections.isEmpty,
              [mixer.hue, mixer.saturation, mixer.luminance].allSatisfy({ $0.count == CameraRawMixerSettings.names.count }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a Camera Raw preset"))
        }
        self.init(name: name, sections: sections, settings: settings)
    }

    /// Whether Amount can turn it up and down: not a section made of switches and guides, which are on or off.
    var scales: Bool { !sections.contains(.optics) && !sections.contains(.geometry) }

    static let amountRange: ClosedRange<Double> = 0...200

    /// `settings` with this preset on at `amount` percent. A layer has no Geometry to put on.
    func applied(to settings: CameraRawSettings, amount: Double = 100, onLayer: Bool = false) -> CameraRawSettings {
        let look = amount == 100 || !scales ? self.settings : self.settings.scaled(by: amount / 100)
        var result = sections.reduce(settings) { result, group in
            onLayer && group == .geometry ? result : result.taking(group, from: look)
        }
        result.skinTone = settings.skinTone
        return result
    }
}

/// The preset last put on in the open panel, and how strongly.
nonisolated struct CameraRawPresetUse: Equatable, Sendable {
    var preset: CameraRawPreset
    var amount: Double = 100
}

nonisolated extension CameraRawSettings {
    /// These settings with every amount `share` of what it is, within its range: 0 changes nothing, 1 is as set, 2 is
    /// twice as strong. What an amount works with, its color, its width, its style, stays. Optics and Geometry, which
    /// are partly switches, are left as they are.
    func scaled(by share: Double) -> Self {
        var result = self
        for amount in [\Self.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks,
                       \.temperature, \.tint, \.vibrance, \.saturation,
                       \.texture, \.clarity, \.dehaze, \.glow, \.vignetteAmount, \.grainAmount,
                       \.curve.shadows, \.curve.darks, \.curve.lights, \.curve.highlights, \.curve.refineSaturation,
                       \.grading.shadows.saturation, \.grading.shadows.luminance, \.grading.midtones.saturation, \.grading.midtones.luminance,
                       \.grading.highlights.saturation, \.grading.highlights.luminance, \.grading.global.saturation, \.grading.global.luminance,
                       \.detail.sharpenAmount, \.detail.noiseLuminance, \.detail.noiseColor,
                       \.calibration.shadowTint, \.calibration.redHue, \.calibration.redSaturation, \.calibration.greenHue,
                       \.calibration.greenSaturation, \.calibration.blueHue, \.calibration.blueSaturation] as [WritableKeyPath<Self, Double>] {
            result[keyPath: amount] *= share
        }
        for shifts in [\Self.mixer.hue, \.mixer.saturation, \.mixer.luminance] as [WritableKeyPath<Self, [Double]>] {
            result[keyPath: shifts] = result[keyPath: shifts].map { $0 * share }
        }
        for index in result.mixer.points.indices {
            result.mixer.points[index].hueShift *= share
            result.mixer.points[index].saturationShift *= share
            result.mixer.points[index].luminanceShift *= share
            result.mixer.points[index].uniformity *= share
        }
        for channel in [\Self.curve.rgb, \.curve.red, \.curve.green, \.curve.blue] as [WritableKeyPath<Self, [CurvePoint]>] {
            result[keyPath: channel] = Self.scaled(result[keyPath: channel], by: share)
        }
        return result.normalized
    }

    /// A point curve `share` of the way from the diagonal to where it is, or past it: each point moves up or down, and an
    /// end moved in from its corner moves along with it. One that rises all the way still does.
    private static func scaled(_ points: [CurvePoint], by share: Double) -> [CurvePoint] {
        guard points.count >= 2 else { return points }
        let rises = zip(points, points.dropFirst()).allSatisfy { $0.y <= $1.y }
        var result = points.enumerated().map { index, point -> CurvePoint in
            let corner: Double? = index == 0 ? 0 : index == points.count - 1 ? 1 : nil
            let x = corner.map { $0 + (point.x - $0) * share } ?? point.x, from = corner ?? point.x
            return CurvePoint(x: x, y: min(1, max(0, from + (point.y - from) * share)))
        }
        // Ends stay clear of their neighbors. With nothing between them they are each other's, and meet where their ways do.
        let last = result.count - 1
        if last == 1 {
            let clear = min(0.02, points[1].x - points[0].x), moved = result[0].x + 1 - result[1].x
            if moved > 1 - clear {
                result[0].x *= (1 - clear) / moved
                result[1].x = result[0].x + clear
            }
        } else {
            result[0].x = min(result[0].x, max(points[0].x, points[1].x - 0.02))
            result[last].x = max(result[last].x, min(points[last].x, points[last - 1].x + 0.02))
        }
        if rises { for index in 1...last { result[index].y = max(result[index].y, result[index - 1].y) } }
        return result
    }
}

extension EditorSession {
    /// The preset the open panel has on: the last one put on, while its sections are still as it set them.
    var cameraRawPresetInUse: CameraRawPresetUse? {
        guard let edit = filterEdit, edit.kind == .cameraRaw, let use = edit.settings.cameraRawPreset else { return nil }
        let raw = edit.settings.cameraRaw
        return applied(use.preset, to: raw, amount: use.amount).normalized == raw ? use : nil
    }

    /// `raw` with `preset` on, with this photo's own lens where the preset picks one.
    private func applied(_ preset: CameraRawPreset, to raw: CameraRawSettings, amount: Double) -> CameraRawSettings {
        let result = preset.applied(to: raw, amount: amount, onLayer: editsCameraRawLayer)
        return preset.sections.contains(.optics) ? result.withLens(of: lensPhoto) : result
    }

    /// Whether the open panel has any section of `preset`'s: a layer has no Geometry.
    func canApply(_ preset: CameraRawPreset) -> Bool { !editsCameraRawLayer || preset.sections != [.geometry] }

    /// Puts `preset` on in the open Camera Raw panel, or changes how strongly it's on, as one step its undo takes back.
    /// Its sections show again, or part of it would be there unseen.
    func applyCameraRawPreset(_ preset: CameraRawPreset, amount: Double = 100) {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing, canApply(preset) else { return }
        var settings = edit.settings
        settings.cameraRaw = applied(preset, to: settings.cameraRaw, amount: amount)
        settings.cameraRawPreset = CameraRawPresetUse(preset: preset, amount: amount)
        for group in preset.sections where group != .geometry || !editsCameraRawLayer { edit.setShows(group, true) }
        if preset.sections.contains(.mixer) { edit.cameraRawPointIndex = 0 }
        if preset.sections.contains(.geometry) { edit.cameraRawGuideDraft = nil }
        updateFilter(settings, preview: edit.preview)
    }

    /// What Save Preset keeps: the panel's settings as they show, a section with its eye closed being left out.
    var cameraRawForPreset: CameraRawSettings? {
        guard let edit = filterEdit, edit.kind == .cameraRaw else { return nil }
        var raw = edit.renderSettings().cameraRaw
        raw.skinTone = nil
        return raw
    }

    /// The sections Save Preset starts with: those something is set in, but Geometry, which is for one photo.
    var cameraRawSectionsToSave: Set<CameraRawGroup> {
        guard let raw = cameraRawForPreset else { return [] }
        return Set(CameraRawGroup.allCases.filter { $0 != .geometry && !raw.isDefault($0) })
    }

    /// Keeps the open panel's settings as a preset, in place of the saved one of that name if there is one.
    func saveCameraRawPreset(name: String, sections: Set<CameraRawGroup>, in store: CameraRawPresetStore) throws {
        guard let raw = cameraRawForPreset else { return }
        try store.save(CameraRawPreset(name: name, sections: sections, settings: raw))
        // It's what the panel shows, so it's the one in use, with nothing to change in the picture.
        if let saved = store.preset(named: name) { filterEdit?.settings.cameraRawPreset = CameraRawPresetUse(preset: saved) }
    }

    /// Overwrites a saved preset with what the open panel has in its sections. A layer's panel has no Geometry, so that
    /// stays as saved.
    func updateCameraRawPreset(_ preset: CameraRawPreset, in store: CameraRawPresetStore) throws {
        guard var raw = cameraRawForPreset else { return }
        if editsCameraRawLayer { raw = raw.taking(.geometry, from: preset.settings) }
        try store.save(CameraRawPreset(name: preset.name, sections: preset.sections, settings: raw))
        if let saved = store.preset(named: preset.name) { filterEdit?.settings.cameraRawPreset = CameraRawPresetUse(preset: saved) }
    }

    func renameCameraRawPreset(_ preset: CameraRawPreset, to name: String, in store: CameraRawPresetStore) throws {
        try store.rename(preset, to: name)
        if filterEdit?.settings.cameraRawPreset?.preset == preset, let renamed = store.preset(named: name) {
            filterEdit?.settings.cameraRawPreset?.preset = renamed
        }
    }
}
