import AppKit
import CoreGraphics

/// A color for makeup, sRGB, each 0…1.
nonisolated struct MakeupColor: Equatable, Sendable {
    var red: Double, green: Double, blue: Double
    init(_ red: Double, _ green: Double, _ blue: Double) { self.red = red; self.green = green; self.blue = blue }
    var clamped: MakeupColor { MakeupColor(min(1, max(0, red)), min(1, max(0, green)), min(1, max(0, blue))) }
}

nonisolated enum LipFinish: String, CaseIterable, Sendable {
    case matte = "Matte", satin = "Satin", gloss = "Gloss"
    var title: String { rawValue.localized }
    /// How much of the lower lip's gloss shows, 0…1.
    var gloss: Double { self == .matte ? 0 : self == .satin ? 0.35 : 0.75 }
}

/// One makeup item: on or off, its color and how strong it is, 0–100.
nonisolated struct MakeupItem: Equatable, Sendable {
    var isOn: Bool
    var color: MakeupColor
    var amount: Double
}

/// What the Makeup page puts on a face: each item a solid-color layer behind its own mask, so its color and strength can
/// change later and a stray edge can be painted away.
nonisolated struct MakeupOptions: Equatable, Sendable {
    var lipstick = MakeupItem(isOn: true, color: MakeupColor(0.86, 0.32, 0.45), amount: 65)
    var finish = LipFinish.satin
    var blush = MakeupItem(isOn: true, color: MakeupColor(0.95, 0.5, 0.58), amount: 45)
    var shadow = MakeupItem(isOn: true, color: MakeupColor(0.8, 0.55, 0.6), amount: 35)
    var liner = MakeupItem(isOn: false, color: MakeupColor(0.1, 0.07, 0.07), amount: 60)
    var brows = MakeupItem(isOn: false, color: MakeupColor(0.3, 0.2, 0.15), amount: 40)
    var lenses = MakeupItem(isOn: false, color: MakeupColor(0.25, 0.45, 0.6), amount: 55)
    var hair = MakeupItem(isOn: false, color: MakeupColor(0.45, 0.27, 0.17), amount: 70)
    /// How much lighter the hair goes under its new color, in levels: dye over dark hair shows little without it.
    var hairLift = 20.0
    /// The fullness under the eyes a smile brings (aegyo-sal): a lighter band under each lower lid and a faint shade
    /// beneath it. It has no color of its own.
    var aegyo = MakeupItem(isOn: false, color: MakeupColor(1, 1, 1), amount: 50)

    func item(_ part: MakeupPart) -> MakeupItem {
        switch part {
        case .lipstick, .gloss, .lipstickTone: lipstick
        case .blush: blush
        case .shadow, .shadowTone: shadow
        case .liner: liner
        case .brows, .browsTone: brows
        case .lenses: lenses
        case .hair, .hairLift: hair
        case .aegyo, .aegyoShade: aegyo
        }
    }
}

nonisolated enum MakeupPart: CaseIterable, Sendable {
    case lipstick, gloss, blush, shadow, liner, brows, lenses, hair, hairLift
    /// The lightness a color pulls its skin toward, a capped share of the way (the layer under it sets hue and saturation
    /// only): without it a deep red on pale lips stays pale, and with all of it the skin's own texture is flattened.
    case lipstickTone, shadowTone, browsTone
    /// The band under the eye made lighter, and the line under it made darker.
    case aegyo, aegyoShade

    var mark: String {
        switch self {
        case .lipstick: "🌹"
        case .gloss: "💧"
        case .blush: "🍑"
        case .shadow: "🪄"
        case .liner: "✒️"
        case .brows: "🟤"
        case .lenses: "🔮"
        case .hair: "💇"
        case .hairLift: "🔦"
        case .lipstickTone: "◐🌹"
        case .shadowTone: "◐🪄"
        case .browsTone: "◐🟤"
        case .aegyo: "🌙"
        case .aegyoShade: "◐🌙"
        }
    }

    var blend: LayerBlendMode {
        switch self {
        case .liner: .multiply
        case .gloss, .hairLift, .lipstickTone, .shadowTone, .browsTone, .aegyo, .aegyoShade: .luminosity
        default: .color
        }
    }

    /// How much of the way to the shade's own lightness the skin is pulled at most, by the item at full amount.
    func lightnessShare(_ options: MakeupOptions) -> Double {
        switch self {
        case .lipstickTone: options.finish == .matte ? 0.30 : 0.35
        case .shadowTone: 0.30
        case .browsTone: 0.20
        default: 1
        }
    }

    /// The layer's opacity, 0…1: the item's amount (its lightness share for the companions), and for the gloss the finish;
    /// 0 while the item is switched off, so unticking it hides what it made.
    func opacity(_ options: MakeupOptions) -> Double {
        switch self {
        case .gloss: return options.lipstick.isOn ? options.finish.gloss : 0
        case .hairLift: return options.hair.isOn ? min(1, max(0, options.hair.amount / 100)) : 0
        default:
            guard options.item(self).isOn else { return 0 }
            return min(1, max(0, options.item(self).amount / 100 * lightnessShare(options)))
        }
    }

    /// The curves of a part that is a Curves layer (the gloss, the hair's lightness); nil for the color layers.
    func channels(_ options: MakeupOptions) -> [Int: [CurvePoint]]? {
        switch self {
        case .gloss: [0: AutoPortraitCurves.lift(46)]
        case .hairLift: [0: AutoPortraitCurves.lift(options.hairLift)]
        case .aegyo: [0: AutoPortraitCurves.lift(34)]
        case .aegyoShade: [0: AutoPortraitCurves.lift(-16)]
        default: nil
        }
    }

    var name: String {
        switch self {
        case .lipstick: "🌹 " + String(localized: "Lipstick")
        case .gloss: "💧 " + String(localized: "Lip Gloss")
        case .blush: "🍑 " + String(localized: "Blush")
        case .shadow: "🪄 " + String(localized: "Eye Shadow")
        case .liner: "✒️ " + String(localized: "Eyeliner")
        case .brows: "🟤 " + String(localized: "Brow Tint")
        case .lenses: "🔮 " + String(localized: "Colored Lenses")
        case .hair: "💇 " + String(localized: "Hair Color")
        case .hairLift: "🔦 " + String(localized: "Hair Lightness")
        case .lipstickTone: "◐🌹 " + String(localized: "Lipstick · lightness")
        case .shadowTone: "◐🪄 " + String(localized: "Eye Shadow · lightness")
        case .browsTone: "◐🟤 " + String(localized: "Brow Tint · lightness")
        case .aegyo: "🌙 " + String(localized: "Aegyo-sal")
        case .aegyoShade: "◐🌙 " + String(localized: "Aegyo-sal · shade")
        }
    }
}

/// Complete looks: every item's color and strength, set in one tap.
nonisolated enum MakeupLook: String, CaseIterable, Sendable {
    case nude = "Nude", peach = "Peach", rose = "Rose", retroRed = "Retro Red", warmBrown = "Warm Brown", smoky = "Smoky"
    var title: String { rawValue.localized }

    var options: MakeupOptions {
        var o = MakeupOptions()
        func set(_ item: inout MakeupItem, _ on: Bool, _ c: (Double, Double, Double), _ amount: Double) {
            item = MakeupItem(isOn: on, color: MakeupColor(c.0, c.1, c.2), amount: amount)
        }
        switch self {
        case .nude:
            set(&o.lipstick, true, (0.80, 0.52, 0.48), 55); o.finish = .satin
            set(&o.blush, true, (0.95, 0.62, 0.55), 35); set(&o.shadow, true, (0.75, 0.55, 0.48), 30)
            set(&o.liner, false, (0.1, 0.07, 0.07), 40)
        case .peach:
            set(&o.lipstick, true, (0.95, 0.45, 0.38), 65); o.finish = .gloss
            set(&o.blush, true, (1.0, 0.6, 0.45), 50); set(&o.shadow, true, (0.95, 0.65, 0.5), 35)
            set(&o.liner, false, (0.1, 0.07, 0.07), 40)
        case .rose:
            set(&o.lipstick, true, (0.86, 0.32, 0.45), 65); o.finish = .satin
            set(&o.blush, true, (0.95, 0.5, 0.58), 45); set(&o.shadow, true, (0.8, 0.55, 0.6), 35)
            set(&o.liner, false, (0.1, 0.07, 0.07), 40)
        case .retroRed:
            set(&o.lipstick, true, (0.72, 0.08, 0.12), 80); o.finish = .matte
            set(&o.blush, true, (0.85, 0.45, 0.42), 30); set(&o.shadow, true, (0.5, 0.3, 0.25), 30)
            set(&o.liner, true, (0.1, 0.07, 0.07), 60)
        case .warmBrown:
            set(&o.lipstick, true, (0.65, 0.35, 0.28), 60); o.finish = .satin
            set(&o.blush, true, (0.8, 0.5, 0.35), 35); set(&o.shadow, true, (0.55, 0.38, 0.28), 45)
            set(&o.liner, true, (0.15, 0.1, 0.08), 45)
        case .smoky:
            set(&o.lipstick, true, (0.55, 0.25, 0.28), 55); o.finish = .matte
            set(&o.blush, true, (0.7, 0.4, 0.38), 25); set(&o.shadow, true, (0.22, 0.18, 0.2), 60)
            set(&o.liner, true, (0.05, 0.04, 0.05), 75)
        }
        return o
    }
}

extension EditorSession {
    var makeupFolder: ImageLayer? { retouchLayer(marked: PortraitRetouchNames.makeupMark) { $0.isGroup } }
    var hasMakeup: Bool { makeupFolder != nil }
    var isMakeupShown: Bool { makeupFolder?.isVisible ?? false }

    /// Puts `options` on the faces in the photo: a folder of color layers above the photo and any Auto Portrait, one undo
    /// step. Run again, it replaces the last makeup — or, with `rebuild` false, adds the items newly switched on and leaves
    /// the layers already there, with the masks painted on them (one still as it was made is made afresh, as the face may
    /// have been reshaped since); `setMakeup` sets their colors and strengths. `versions` has some of the people wear less of
    /// it, or none; without it they keep the shares the project's makeup gave them.
    @discardableResult
    func buildMakeup(_ options: MakeupOptions, rebuild: Bool = true, versions: PortraitVersions? = nil) async -> Bool {
        guard canBuildPortraitRetouch, let document else {
            brushError = String(localized: "Finish what’s in progress, and open a photo, then try again.")
            return false
        }
        commitTransform()
        guard let photo = retouchPhotoLayer.map(pixelEditingLayer(for:)), let image = photo.asset?.image, let source = healedPhoto(photo) else {
            brushError = String(localized: "Makeup works from the photo’s layer. Select it and try again.")
            return false
        }
        isProjectBusy = true
        brushError = nil
        let wanted = options
        let found: Result<FaceMaskSet?, Error> = await Task.detached(priority: .userInitiated) {
            Result { try MakeupMasks.find(in: source.pixels().image, wanted) }
        }.value
        isProjectBusy = false
        let masks: FaceMaskSet
        switch found {
        case .failure(let error): brushError = error.localizedDescription; return false
        case .success(nil): brushError = String(localized: "No face found in the photo. Makeup needs a face to work on."); return false
        case .success(let value?): masks = value
        }
        guard canEditLayers, let current = self.document, current.id == document.id, isStill(source, photo) else {
            brushError = String(localized: "The photo changed while the faces were being found. Try again.")
            return false
        }
        let factor = CGFloat(image.width) / CGFloat(max(1, masks.width)), scale = CGAffineTransform(scaleX: factor, y: factor)
        let boxes = masks.boxes.map { $0.applying(scale) }, shares: PersonShares?
        var options = options
        if let versions {
            let split = PersonShares.split(options, versions: versions, faces: boxes)
            shares = split.shares
            // Nobody wears any: what an earlier run put on goes, and that is all.
            guard let worn = split.options else { removeMakeup(); return true }
            options = worn
        } else { shares = makeupFolder.flatMap { RetouchSettingsMemory.shared.makeupShares[$0.id] }?.matched(to: boxes) }
        AutoPortraitReport.shared.remember(faces: boxes, in: image, layer: photo.id)
        do {
            var layers = current.layers
            let names = PortraitRetouchNames.self
            if !rebuild, let existing = makeupFolder, existing.parentID == photo.parentID {
                // Every item the folder has stays, switched off or not (off, its layer is only hidden); the new ones join them.
                let parts = try Self.makeupLayers(options, masks: masks, photo: photo, shares: shares), before = makeupSettings
                layers = Self.settlingRetouch(layers, folder: existing.id, marks: MakeupPart.allCases.map(\.mark), on: photo)
                layers = Self.refreshedRetouch(layers, folder: existing.id, parts: parts, marks: MakeupPart.allCases.map(\.mark),
                                               freshPixels: false, asMade: RetouchMaskMemory.shared.isAsMade)
                guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else { throw ProjectError.invalid }
                finishOpacityEdit()
                beginEdit(String(localized: "Makeup"))
                self.document?.layers = layers
                // Only what differs from how it was: what was changed by hand another way stays.
                setMakeup(options, from: before, standalone: false)
                endEdit()
                RetouchMaskMemory.shared.remember(layers.filter { layer in parts.contains { $0.mask?.asset.image === layer.mask?.asset.image } })
                RetouchSourceMemory.shared.remember(existing.id, in: self.document?.layers ?? layers, madeFrom: source)
                return true
            }
            // The photo's last makeup goes; one on the other side of a stamp is another photo's, and stays.
            let old = layers.filter { $0.isGroup && $0.name.hasPrefix(names.makeupMark) && Self.retouch($0, isOf: photo, in: layers) }.map(\.id)
            layers = Self.taking(Self.withContents(old, in: layers), outOf: layers)
            var folder = ImageLayer(name: names.makeupFolder, over: photo, canvas: current.size)
            folder.isGroup = true
            folder.parentID = photo.parentID
            let children = try Self.makeupLayers(options, masks: masks, photo: photo, shares: shares).map { layer -> ImageLayer in
                var layer = layer; layer.parentID = folder.id; return layer
            }
            // Over the photo, over a Frequency Separation folder on it and over an Auto Portrait, so the color goes on the retouched skin.
            let index = Self.retouchInsertionIndex(in: layers, photo: photo, above: [names.frequencyMark, names.autoMark], on: source)
            layers.insert(contentsOf: [folder] + children, at: index)
            guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else { throw ProjectError.invalid }
            finishOpacityEdit()
            beginEdit(String(localized: "Makeup"))
            installRetouch(layers, selecting: photo.id)
            collapsedGroupIDs.remove(folder.id)
            endEdit()
            RetouchMaskMemory.shared.remember(children)
            RetouchSourceMemory.shared.remember(folder.id, in: self.document?.layers ?? layers, madeFrom: source)
            RetouchSettingsMemory.shared.remember(options, for: folder.id, shares: shares)
            return true
        } catch { brushError = error.localizedDescription; return false }
    }

    @MainActor static func makeupLayers(_ options: MakeupOptions, masks: FaceMaskSet, photo: ImageLayer, shares: PersonShares? = nil) throws -> [ImageLayer] {
        // The amounts are the one who wears the most's already; the gloss, which has none, takes each one's whole share.
        let photoSize = photo.asset.map { CGSize(width: $0.image.width, height: $0.image.height) } ?? .zero
        let worn = shares?.makeup ?? [], most = worn.max() ?? 1
        let map = try most > 0 ? shares?.map(worn.map { $0 / most }, over: photoSize, width: masks.width, height: masks.height) : nil
        func mask(_ plane: MaskPlane, _ part: MakeupPart) throws -> LayerMask {
            var plane = plane
            if let map { plane = plane.multiplied(by: map) }
            if part == .gloss, most < 1 { plane = plane.scaled(by: most) }
            return LayerMask(asset: try LayerMask.asset(from: try plane.image(width: plane.width, height: plane.height)))
        }
        var result: [ImageLayer] = []
        func add(_ part: MakeupPart, _ plane: MaskPlane) throws {
            guard options.item(part).isOn || part == .gloss else { return }
            var layer: ImageLayer
            if let channels = part.channels(options) {
                // A lift of lightness only: the lower lip's middle, or the hair under its color.
                layer = ImageLayer(name: part.name, over: photo, canvas: photo.transform.size)
                var adjustment = LayerAdjustment(kind: .curves)
                for (channel, points) in channels { adjustment.curves.channels[channel] = points }
                layer.adjustment = adjustment
            } else {
                let image = try MakeupPixels.solid(options.item(part).color)
                layer = ImageLayer(id: UUID(), asset: ImportedImage(image: image, thumbnail: image, name: part.name), name: part.name,
                                   isVisible: true, transform: photo.transform)
            }
            layer.blendMode = part.blend
            layer.opacity = part.opacity(options)
            layer.mask = try mask(plane, part)
            result.append(layer)
        }
        try add(.hair, masks.hair)
        try add(.hairLift, masks.hair)
        try add(.blush, masks.cheeks)
        try add(.shadow, masks.lids)
        try add(.shadowTone, masks.lids)
        try add(.liner, masks.liner)
        try add(.aegyoShade, masks.aegyoShade)
        try add(.aegyo, masks.aegyo)
        try add(.brows, masks.brows)
        try add(.browsTone, masks.brows)
        try add(.lenses, masks.irises)
        try add(.lipstick, masks.lips)
        try add(.lipstickTone, masks.lips)
        try add(.gloss, masks.lipGloss)
        return result
    }

    /// Changes the makeup's colors and strengths on the layers it made, without finding the faces again. One undo step, or
    /// part of the one a drag has open when `standalone` is false.
    /// `old`, the options as they were a moment ago, limits the writing to what changed between the two: an opacity, a color
    /// or a curve set by hand stays until its own control is moved.
    func setMakeup(_ options: MakeupOptions, from old: MakeupOptions? = nil, standalone: Bool = true) {
        guard canEditLayers, let folder = makeupFolder, let document else { return }
        var changes: [(id: UUID, opacity: Double, asset: ImportedImage?, adjustment: LayerAdjustment?, isVisible: Bool)] = []
        for layer in document.layers where layer.parentID == folder.id {
            guard let part = MakeupPart.allCases.first(where: { layer.name.hasPrefix($0.mark) }) else { continue }
            let opacity = old.map { part.opacity($0) == part.opacity(options) } == true ? layer.opacity : part.opacity(options)
            var asset: ImportedImage?
            if layer.adjustment == nil, old?.item(part).color != options.item(part).color, let image = try? MakeupPixels.solid(options.item(part).color),
               !MakeupPixels.holds(layer.asset?.image, options.item(part).color) {
                asset = ImportedImage(image: image, thumbnail: image, name: part.name)
            }
            var adjustment = layer.adjustment
            if let channels = part.channels(options), var current = adjustment {
                let before = old.flatMap(part.channels)
                for (channel, points) in channels where before?[channel] != points { current.curves.channels[channel] = points }
                adjustment = current
            }
            // Hidden in the Layers panel, it counts as switched off, and switching it on shows it.
            let shows = layer.isVisible || (options.item(part).isOn && old?.item(part).isOn == false)
            if abs(layer.opacity - opacity) > 0.001 || asset != nil || adjustment != layer.adjustment || shows != layer.isVisible {
                changes.append((layer.id, opacity, asset, adjustment, shows))
            }
        }
        RetouchSettingsMemory.shared.remember(options, for: folder.id)
        guard !changes.isEmpty else { return }
        if standalone { beginEdit(String(localized: "Makeup")) }
        for change in changes {
            guard let index = self.document?.layers.firstIndex(where: { $0.id == change.id }) else { continue }
            self.document?.layers[index].opacity = change.opacity
            self.document?.layers[index].isVisible = change.isVisible
            if let asset = change.asset { self.document?.layers[index].asset = asset }
            if let adjustment = change.adjustment { self.document?.layers[index].adjustment = adjustment }
        }
        if standalone { endEdit() }
    }

    /// The faces the makeup is on, and each one's share of it, 0…1: as Auto Portrait's (`setAutoPortraitFaceShares`), in the
    /// mask of the makeup's own folder. What a recipe gave each person is in the items' masks, and this comes on top of it.
    var makeupFaces: [CGRect] { hasMakeup ? (portraitPeople ?? []).map(\.box) : [] }
    var makeupFaceShares: [Double] { faceShares(on: makeupFolder) }
    func setMakeupFaceShares(_ shares: [Double], standalone: Bool = true) {
        setFaceShares(shares, on: makeupFolder, named: String(localized: "Makeup Faces"), standalone: standalone)
    }

    /// The Brush on a makeup item's mask, to paint it by hand.
    func paintMakeup(_ part: MakeupPart) {
        guard canEditLayers, let layer = makeupLayer(part) else { return }
        setUpRetouchBrush(on: layer.id, mask: true)
        if tool == .brush { brushSettings.opacity = 0.35 }
    }

    func hasMakeupPart(_ part: MakeupPart) -> Bool { makeupLayer(part) != nil }

    /// The layer the makeup made for `part`, in its own folder.
    func makeupLayer(_ part: MakeupPart) -> ImageLayer? {
        guard let folder = makeupFolder else { return nil }
        return document?.layers.last { $0.parentID == folder.id && $0.name.hasPrefix(part.mark) }
    }

    func toggleMakeup() {
        guard canEditLayers, let folder = makeupFolder, let index = document?.layers.firstIndex(where: { $0.id == folder.id }) else { return }
        beginEdit(folder.isVisible ? "Hide Layer" : "Show Layer")
        document?.layers[index].isVisible.toggle()
        endEdit()
    }

    func removeMakeup() {
        guard canEditLayers, let folder = makeupFolder, let document else { return }
        let photo = retouchPhotoLayer?.id
        beginEdit(String(localized: "Remove Makeup"))
        installRetouch(Self.taking(Self.withContents([folder.id], in: document.layers), outOf: document.layers), selecting: photo)
        endEdit()
    }
}

nonisolated enum MakeupPixels {
    /// A small solid-color image, stretched over a layer's place.
    static func solid(_ color: MakeupColor) throws -> CGImage {
        let c = color.clamped
        let context = try BrushRaster.context(width: 4, height: 4, mask: false)
        context.setFillColor(CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// Whether `image` is a `solid` one of `color`, to a byte's rounding: a change of color needs a new image, nothing else does.
    static func holds(_ image: CGImage?, _ color: MakeupColor) -> Bool {
        guard let image, image.width == 4, image.height == 4,
              let context = try? BrushRaster.copy(image), let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        let c = color.clamped
        return abs(Double(data[0]) / 255 - c.red) < 0.004 && abs(Double(data[1]) / 255 - c.green) < 0.004
            && abs(Double(data[2]) / 255 - c.blue) < 0.004
    }
}

extension PortraitRetouchNames {
    static let makeupMark = "💄"
    static var makeupFolder: String { "💄 " + String(localized: "Makeup") }
}
