import CoreGraphics
import Foundation

/// Layer › Apply to All Open Photos: the grade in the chosen adjustment layers, put over every other open photo, as one
/// undo step in each. Only what suits any photo goes. A layer with a mask, or clipped to the one below, stays with its own,
/// as a liquify layer does; and a Camera Raw layer goes without what was set for one picture: the corrections of its lens
/// and the skin tone of the people in it (Geometry is never in a layer).
extension ProjectWorkspace {
    /// What applying did, by the photos' and layers' names.
    struct Applied: Equatable {
        var photos: [String] = []
        /// Photos left alone, with a dialog or something else in progress.
        var busy: [String] = []
        /// Chosen layers that stay with their own photo.
        var kept: [String] = []
    }

    /// The adjustment layers chosen in the project on screen, bottom to top.
    var chosenAdjustments: [ImageLayer] {
        let session = current.session
        return session.document?.layers.filter { session.selectedLayerIDs.contains($0.id) && $0.adjustment != nil } ?? []
    }

    var canApplyToOpenPhotos: Bool {
        canSwitch && !chosenAdjustments.isEmpty && tabs.contains { $0.id != selectedID && $0.session.document != nil }
    }

    /// Whether nothing is in progress in `session` that a change made from another tab would land in the middle of.
    static func isAtRest(_ session: EditorSession) -> Bool {
        session.canStartProjectOperation && session.hueSaturation == nil && session.filterEdit == nil && session.gradientEdit == nil
            && session.pixelMove == nil && session.colorPicker == nil && session.effectsEditing == nil
    }

    /// `adjustment` as a photo on a canvas of `size` takes it, made on one of `source`: its places at the same share of the
    /// way across, its sizes grown with the longer side. Nil when nothing of it suits another photo.
    static func carried(_ adjustment: LayerAdjustment, from source: CGSize, to size: CGSize) -> LayerAdjustment? {
        guard adjustment.kind != .liquify else { return nil }
        var result = adjustment
        result.cameraRawMask = nil
        // What a lighting layer read is of this photo's picture: the other's is read there.
        result.lightingSettings?.analysis = nil
        result.lightingSettings?.analysisFile = nil
        result.lightingSettings?.place = nil
        if var raw = result.cameraRawSettings {
            let had = !raw.isIdentity
            raw.skinTone = nil
            raw.optics = CameraRawOpticsSettings()
            result.cameraRawSettings = raw
            // Nothing but those was in it.
            if had, raw.isIdentity { return nil }
        }
        guard source != size, source.width > 0, source.height > 0 else { return result }
        let scale = Double(max(size.width, size.height) / max(source.width, source.height))
        var moved = result.moved(by: CanvasMove(CGAffineTransform(scaleX: scale, y: scale), scale: scale), canvas: source)
        func place(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / source.width * size.width, y: point.y / source.height * size.height) }
        if result.kind == .progressiveBlur {
            moved.filterLayer.progressiveStart = place(result.filterLayer.progressiveStart ?? CGPoint(x: source.width / 2, y: 0))
            moved.filterLayer.progressiveEnd = place(result.filterLayer.progressiveEnd ?? CGPoint(x: source.width / 2, y: source.height))
        }
        if result.kind == .rgbSplit {
            moved.filterLayer.rgbSplitCenter = place(result.filterLayer.rgbSplitCenter ?? CGPoint(x: source.width / 2, y: source.height / 2))
        }
        // Lamps stand where they did across and down the canvas.
        if result.kind == .lighting {
            var lighting = result.lighting
            for index in lighting.relight.lamps.indices { lighting.relight.lamps[index].position = lighting.relight.lamps[index].position.map(place) }
            moved.lighting = lighting
        }
        return moved
    }

    /// Puts the chosen adjustment layers on top of every other open photo. Applied again, a photo's copy takes the new
    /// settings rather than getting a second one over it.
    @discardableResult func applyToOpenPhotos() -> Applied {
        var applied = Applied()
        guard canSwitch, let source = current.session.document else { return applied }
        let chosen = chosenAdjustments
        let going = chosen.filter { $0.mask == nil && $0.maskSourceID == nil && Self.carried($0.adjustment!, from: source.size, to: source.size) != nil }
        applied.kept = chosen.filter { layer in !going.contains { $0.id == layer.id } }.map(\.name)
        guard !going.isEmpty else { return applied }
        for tab in tabs where tab.id != selectedID {
            let session = tab.session
            guard let target = session.document else { continue }
            guard Self.isAtRest(session), session.canEditLayers, target.layers.count + going.count <= 10_000 else {
                applied.busy.append(tab.title)
                continue
            }
            session.beginEdit("Apply to All Open Photos")
            for layer in going {
                guard let adjustment = Self.carried(layer.adjustment!, from: source.size, to: target.size), adjustment.isValid else { continue }
                if let id = appliedCopies[layer.id]?[tab.id],
                   let index = session.document?.layers.firstIndex(where: { $0.id == id && $0.adjustment?.kind == adjustment.kind }) {
                    var adjustment = adjustment
                    // What was read of that photo's own picture stays.
                    if let held = session.document?.layers[index].adjustment?.lightingSettings {
                        adjustment.lightingSettings?.analysis = held.analysis
                        adjustment.lightingSettings?.place = held.place
                    }
                    session.document?.layers[index].adjustment = adjustment
                    session.document?.layers[index].opacity = layer.opacity
                    session.document?.layers[index].blendMode = layer.blendMode
                    session.document?.layers[index].isVisible = layer.isVisible
                } else {
                    var copy = ImageLayer(name: layer.name, blankSize: target.size)
                    copy.adjustment = adjustment
                    copy.opacity = layer.opacity
                    copy.blendMode = layer.blendMode
                    copy.isVisible = layer.isVisible
                    session.document?.layers.append(copy)
                    appliedCopies[layer.id, default: [:]][tab.id] = copy.id
                }
            }
            session.brushRevision += 1
            session.endEdit()
            applied.photos.append(tab.title)
        }
        return applied
    }

    /// The menu item: applies, and says in the status bar what it did.
    func applyToOpenPhotosCommand() {
        guard canSwitchNow() else { return }
        current.session.commitTransform()
        let applied = applyToOpenPhotos()
        var lines: [String] = []
        if applied.photos.count == 1 { lines.append(String(localized: "Applied to “\(applied.photos[0])”.")) }
        else if applied.photos.count > 1 { lines.append(String(localized: "Applied to \(applied.photos.count) photos.")) }
        if !applied.busy.isEmpty { lines.append(String(localized: "Skipped, with something in progress: \(applied.busy.formatted(.list(type: .and))).")) }
        if !applied.kept.isEmpty { lines.append(String(localized: "Made for this photo alone, not copied: \(applied.kept.formatted(.list(type: .and))).")) }
        if !lines.isEmpty { current.session.say(lines.joined(separator: " ")) }
    }
}
