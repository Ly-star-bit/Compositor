import AppKit
import CoreImage
import Vision

extension PortraitRetouchNames {
    static let looksMark = "🎨", personLookMark = "👤", backgroundLookMark = "🏞️"
    static var looksFolder: String { "🎨 " + String(localized: "Looks") }
    static func personLook(_ look: String) -> String { "👤 " + String(localized: "Person · \(look)") }
    static func backgroundLook(_ look: String) -> String { "🏞️ " + String(localized: "Background · \(look)") }
}

/// The masks that keep a look to the person or to what's behind them.
nonisolated enum PortraitLookMasks {
    /// The people in `photo`, white, as an 8-bit gray mask at its size, their edges pulled onto the photo's own so hair
    /// takes the person's look; nil when there's no one. Vision's person segmentation at its most accurate, or, where it
    /// finds no one, its general subject.
    static func person(in photo: CGImage) throws -> CGImage? {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try VNImageRequestHandler(cgImage: photo, orientation: .up).perform([request])
        var found: CGImage?
        if let buffer = request.results?.first?.pixelBuffer {
            let mask = CIImage(cvPixelBuffer: buffer)
            let scaled = mask.samplingLinear().transformed(by: CGAffineTransform(scaleX: CGFloat(photo.width) / mask.extent.width,
                                                                                y: CGFloat(photo.height) / mask.extent.height))
            found = try PixelAdjust.render(scaled, width: photo.width, height: photo.height, isMask: true)
        }
        if found.map({ !covers($0) }) ?? true { found = try? SubjectRemoval.subjectMask(photo) }
        guard let mask = found, covers(mask) else { return nil }
        let side = Double(max(photo.width, photo.height))
        let refined = try GuidedMatte.refine(mask: mask, guide: photo, radius: max(2, side * 0.006), limit: 2048)
        return try gray(refined, width: photo.width, height: photo.height)
    }

    /// `mask` the other way round: what it hides, it shows.
    static func inverted(_ mask: CGImage) throws -> CGImage {
        let context = try BrushRaster.context(width: mask.width, height: mask.height, mask: true)
        BrushRaster.draw(mask, in: CGRect(x: 0, y: 0, width: mask.width, height: mask.height), mask: true, context: context)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        for index in 0..<(context.bytesPerRow * mask.height) { data[index] = 255 - data[index] }
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// `image` as a layer mask's pixels: 8-bit gray, no alpha, `width` by `height`.
    private static func gray(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.interpolationQuality = .high
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }

    /// Someone is there: at least a two-hundredth of the picture clearly inside the mask.
    private static func covers(_ mask: CGImage) -> Bool {
        let side = 256
        guard let context = try? BrushRaster.context(width: side, height: side, mask: true),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return false }
        BrushRaster.draw(mask, in: CGRect(x: 0, y: 0, width: side, height: side), mask: true, context: context)
        var inside = 0
        for index in 0..<(context.bytesPerRow * side) where data[index] > 127 { inside += 1 }
        return inside * 200 >= side * side
    }
}

extension EditorSession {
    /// Portrait Retouch › Looks: a Color Lookup on the person and another on the background, each behind its own mask,
    /// in a folder above the photo, as one undo step. Again, the same layers take the new looks, keeping their masks and
    /// anything painted on them; nil takes that one away. `findPerson` finds the person's mask in the photo's pixels.
    func applyPortraitLooks(person: ColorLookSettings?, background: ColorLookSettings?,
                            findPerson: @escaping @Sendable (CGImage) throws -> CGImage? = { try PortraitLookMasks.person(in: $0) }) async {
        guard canBuildPortraitRetouch, let document else { return }
        commitTransform()
        let names = PortraitRetouchNames.self
        guard let photo = retouchPhotoLayer.map(pixelEditingLayer(for:)), let image = photo.asset?.image else {
            brushError = String(localized: "Looks work from the photo’s layer. Select it and try again.")
            return
        }
        let hasPerson = retouchLayer(marked: names.personLookMark)?.adjustment != nil
        let hasBackground = retouchLayer(marked: names.backgroundLookMark)?.adjustment != nil
        var mask: CGImage?
        if (person != nil && !hasPerson) || (background != nil && !hasBackground) {
            isProjectBusy = true
            let found = await Task.detached(priority: .userInitiated) { () -> Result<CGImage?, Error> in
                Result { try findPerson(image) }
            }.value
            isProjectBusy = false
            switch found {
            case .failure(let error): brushError = error.localizedDescription; return
            case .success(nil):
                brushError = String(localized: "No person found in the photo. For one look over the whole picture, use Layer › New Adjustment Layer › Color Lookup.")
                return
            case .success(let made): mask = made
            }
        }
        // The project may have moved on while the person was found.
        guard canEditLayers, let current = self.document, current.id == document.id,
              let now = current.layers.first(where: { $0.id == photo.id }), pixelEditTargetMatches(now, original: photo) else {
            brushError = String(localized: "The photo changed while the person was being found. Try again.")
            return
        }
        do {
            let personMask = try mask.map { LayerMask(asset: try LayerMask.asset(from: $0)) }
            let backgroundMask = try mask.map { LayerMask(asset: try LayerMask.asset(from: try PortraitLookMasks.inverted($0))) }
            var layers = current.layers
            func title(_ look: ColorLookSettings) -> String {
                look.isImported ? look.importedName ?? String(localized: "Imported") : look.look.localized
            }
            /// Sets the layer marked `mark` to `look`, adds it (behind `mask`) if there isn't one, or takes it away.
            func place(_ look: ColorLookSettings?, mark: String, name: (String) -> String, mask: LayerMask?) -> ImageLayer? {
                let existing = layers.lastIndex { $0.name.hasPrefix(mark) && $0.adjustment != nil && Self.retouch($0, isOf: photo, in: layers) }
                guard let look else {
                    if let existing { layers = Self.taking([layers[existing].id], outOf: layers) }
                    return nil
                }
                if let existing {
                    var adjustment = layers[existing].adjustment ?? LayerAdjustment(kind: .colorLookup)
                    adjustment.kind = .colorLookup
                    adjustment.colorLook = look
                    layers[existing] = Self.settled(layers[existing], on: photo, madeUnlinked: true)
                    layers[existing].adjustment = adjustment
                    layers[existing].name = name(title(look))
                    return nil
                }
                var layer = ImageLayer(name: name(title(look)), over: photo, canvas: current.size)
                var adjustment = LayerAdjustment(kind: .colorLookup)
                adjustment.colorLook = look
                layer.adjustment = adjustment
                layer.mask = mask
                return layer
            }
            // Background below, person above, as the person sits in front.
            let added = [place(background, mark: names.backgroundLookMark, name: names.backgroundLook, mask: backgroundMask),
                         place(person, mark: names.personLookMark, name: names.personLook, mask: personMask)].compactMap { $0 }
            if !added.isEmpty {
                if let folder = layers.last(where: { $0.isGroup && $0.name.hasPrefix(names.looksMark) && Self.retouch($0, isOf: photo, in: layers) }) {
                    let inside = layers.lastIndex { $0.parentID == folder.id } ?? layers.firstIndex { $0.id == folder.id }!
                    layers.insert(contentsOf: added.map { var layer = $0; layer.parentID = folder.id; return layer }, at: inside + 1)
                    collapsedGroupIDs.remove(folder.id)
                } else {
                    var folder = ImageLayer(name: names.looksFolder, over: photo, canvas: current.size)
                    folder.isGroup = true
                    folder.parentID = photo.parentID
                    // Above the photo and the retouch built on it (frequency separation, skin, light and shadow, Auto
                    // Portrait, makeup), whose layers are made from the ungraded photo and would cover a look beneath
                    // them; below the inspection views, which check the picture as it ends up.
                    func isInside(_ layer: ImageLayer, _ folder: UUID) -> Bool {
                        var parent = layer.parentID, depth = 0
                        while let id = parent, depth < 64 {
                            if id == folder { return true }
                            parent = layers.first { $0.id == id }?.parentID
                            depth += 1
                        }
                        return false
                    }
                    let retouch = [names.frequencyMark, names.skinMark, names.lightMark, names.autoMark, names.makeupMark]
                    let healed = HealedPhoto.healingLayers(on: photo, in: layers).map(\.id)
                    let under = layers.filter { layer in
                        // The photo's own retouches: one over a stamp above the photo is the stamp's.
                        layer.id == photo.id || healed.contains(layer.id) || (layer.parentID == photo.parentID && Self.retouch(layer, isOf: photo, in: layers)
                            && (layer.isGroup && retouch.contains { layer.name.hasPrefix($0) }
                                // The background's blur is a layer by itself, and the looks color it too.
                                || !layer.isGroup && layer.name.hasPrefix(names.backgroundBlurMark)))
                    }
                    let top = under.compactMap { anchor in layers.lastIndex { $0.id == anchor.id || isInside($0, anchor.id) } }.max()
                    let at = (top ?? layers.count - 1) + 1
                    layers.insert(contentsOf: [folder] + added.map { var layer = $0; layer.parentID = folder.id; return layer }, at: at)
                }
            }
            // An empty folder left behind goes too.
            let parents = Set(layers.compactMap(\.parentID))
            layers = Self.taking(Set(layers.filter { $0.isGroup && $0.name.hasPrefix(names.looksMark) && !parents.contains($0.id) }.map(\.id)), outOf: layers)
            guard layers.count <= 10_000, (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil else { throw ProjectError.invalid }
            finishOpacityEdit()
            beginEdit(String(localized: "Portrait Looks"))
            installRetouch(layers, selecting: photo.id)
            endEdit()
            brushRevision += 1
        } catch {
            brushError = error.localizedDescription
        }
    }

    /// The Looks page's look for the person or the background, changed: the layer that part is on takes it at once, as an
    /// Auto Portrait's strength does; nothing while that part has no layer, which Apply makes. `standalone`: an undo step
    /// of its own, rather than part of a slider's drag.
    func setPortraitLook(_ look: ColorLookSettings, person: Bool, standalone: Bool = true) {
        let names = PortraitRetouchNames.self
        let mark = person ? names.personLookMark : names.backgroundLookMark
        guard canEditLayers, look.isValid,
              let layer = retouchLayer(marked: mark, where: { $0.adjustment != nil }),
              let index = document?.layers.firstIndex(where: { $0.id == layer.id }),
              var adjustment = document?.layers[index].adjustment, adjustment.colorLookSettings != look else { return }
        adjustment.kind = .colorLookup
        adjustment.colorLook = look
        let title = look.isImported ? look.importedName ?? String(localized: "Imported") : look.look.localized
        if standalone {
            finishOpacityEdit()
            beginEdit(String(localized: "Portrait Looks"))
        }
        document?.layers[index].adjustment = adjustment
        document?.layers[index].name = person ? names.personLook(title) : names.backgroundLook(title)
        if standalone { endEdit() }
    }

    /// The looks the Portrait Retouch panel's Looks page has applied: the person's and the background's, nil where there's
    /// none.
    var portraitLooks: (person: ColorLookSettings?, background: ColorLookSettings?) {
        let names = PortraitRetouchNames.self
        return (retouchLayer(marked: names.personLookMark)?.adjustment?.colorLookSettings,
                retouchLayer(marked: names.backgroundLookMark)?.adjustment?.colorLookSettings)
    }
}
