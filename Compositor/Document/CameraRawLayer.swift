import CoreGraphics
import CoreImage
import Foundation

/// Camera Raw as an adjustment layer: the filter's settings kept, to change whenever its layer is opened. Everything the
/// filter does but Geometry, which moves pixels an adjustment has none of.
nonisolated extension CameraRawSettings {
    /// These settings as a layer keeps them: in range, without Geometry or what only the open panel shows.
    var asLayer: Self {
        var result = normalized.withoutRangeView
        result.geometry = CameraRawGeometrySettings()
        return result
    }
    /// These with Visualize Range off, which only the open panel shows.
    var withoutRangeView: Self {
        var result = self
        for index in result.mixer.points.indices { result.mixer.points[index].visualize = false }
        return result
    }

    /// The filter on `image`, the whole of what the layer works on: its tone sliders go by how bright all of it is, and
    /// its vignette frames it. `seed`: the layer's own grain. `place` takes its pixels to where they lie in the document.
    func applyAsLayer(_ image: CGImage, scale: CGFloat, seed: UInt32, sixteenBit: Bool, place: CGAffineTransform) throws -> CGImage {
        try asLayer.apply(image, scale: scale, seed: seed, sixteenBit: sixteenBit, place: place)
    }

    /// Only what turns each color into another wherever it lies: Light but Shadows, Color, Curve, Color Mixer, Color
    /// Grading and Calibration. The rest reads a pixel's neighbors or its place in the picture.
    var perPixel: Self {
        var result = asLayer
        result.shadows = 0
        result.texture = 0
        result.clarity = 0
        result.dehaze = 0
        result.glow = 0
        result.vignetteAmount = 0
        result.grainAmount = 0
        result.detail = CameraRawDetailSettings()
        result.optics = CameraRawOpticsSettings()
        return result
    }

    /// `perPixel` as a color lookup (red fastest, straight RGBA floats, `CameraRawLayer.dimension(of:)` to a side) for a
    /// picture this bright. Without Skin Tone for several people, which goes by where a color lies.
    func perPixelCube(brightness: CameraRawTables.Brightness) throws -> Data {
        // A curve that turns sharply would be rounded off by a coarse lookup.
        let sharp = curveOutgrowsTable(after: CameraRawTables.stages(for: perPixel, brightness: brightness))
        let side = sharp ? 64 : 33, lattice = try DeepLayer.context(width: side * side, height: side)
        guard let data = lattice.data else { throw ExportError.render }
        let top = Double(side - 1)
        for green in 0..<side {
            let row = (data + green * lattice.bytesPerRow).assumingMemoryBound(to: UInt16.self)
            for blue in 0..<side { for red in 0..<side {
                let pixel = row + (blue * side + red) * 4
                pixel[0] = UInt16((Double(red) / top * 65535).rounded())
                pixel[1] = UInt16((Double(green) / top * 65535).rounded())
                pixel[2] = UInt16((Double(blue) / top * 65535).rounded())
                pixel[3] = 65535
            } }
        }
        guard let image = lattice.makeImage() else { throw ExportError.render }
        var settings = perPixel
        if settings.skinTone?.group != nil { settings.skinTone = nil }
        let graded = try DeepLayer.canonical(try settings.apply(image, brightness: brightness, sixteenBit: true))
        guard let made = graded.data else { throw ExportError.render }
        var cube = [Float](repeating: 1, count: side * side * side * 4)
        for blue in 0..<side { for green in 0..<side {
            let row = (made + green * graded.bytesPerRow).assumingMemoryBound(to: UInt16.self) + blue * side * 4
            for red in 0..<side {
                let entry = ((blue * side + green) * side + red) * 4
                for channel in 0..<3 { cube[entry + channel] = Float(row[red * 4 + channel]) / 65535 }
            }
        } }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// The same look on a picture `factor` times the size: the sliders whose reach is in pixels (Sharpening's Radius,
    /// Color noise's Smoothness, Glow's Spread and Grain's Size) reach as much farther, as far as each goes. Sharpening's
    /// Masking, told from slopes a few pixels long, moves so that about as much of the picture is sharpened. The others
    /// reach a share of the picture already.
    func sized(by factor: Double) -> Self {
        guard factor.isFinite, factor > 0, factor != 1 else { return self }
        /// A slider that adds `span` pixels to `least` from one end to the other.
        func moved(_ value: Double, least: Double, span: Double) -> Double {
            guard span > 0 else { return value }
            return min(100, max(0, ((least + value / 100 * span) * factor - least) / span * 100))
        }
        var result = self
        if detail.sharpenAmount != 0 {
            result.detail.sharpenRadius = moved(detail.sharpenRadius, least: 0.5, span: 2.5)
            // Its threshold goes as e^(2.8 × Masking / 100) − 1 (see `sharpen_mask`). A photo's slopes don't quite double at
            // half the size, as its finest detail is lost: over 33 photos, by 1/√factor the mask let through what it had.
            let threshold = (exp(2.8 * detail.sharpenMasking / 100) - 1) / factor.squareRoot()
            result.detail.sharpenMasking = min(100, log(1 + threshold) / 2.8 * 100)
        }
        if detail.noiseColor != 0 {
            let reach = detail.noiseColor / 100 * 4
            result.detail.noiseColorSmoothness = moved(detail.noiseColorSmoothness, least: 1.5 + reach / 2, span: reach)
        }
        if glow != 0 { result.glowSpread = moved(glowSpread, least: 1, span: 1) }
        if grainAmount != 0 { result.grainSize = moved(grainSize, least: 0.5, span: 19.5) }
        return result
    }

    /// These settings for a preview's small copy of the photo, `small` of its pixels to one of the layer's where the photo has
    /// `large`: the copy then looks as the finished picture does made that small. Sharpening reaches a pixel at the least, and
    /// Grain is as strong however large a pixel is. On a copy half the size that pixel is two of the photo's: hair and lashes
    /// were drawn far harder there than in the finished picture, whose finest detail and grain even out in being made small.
    func forCopy(at small: Double, of large: Double) -> Self {
        guard small > 0, large > small else { return self }
        var result = self
        if detail.sharpenAmount != 0 {
            /// How much of a wave, `wave` of it to a pixel, a blur that reaches `reach` pixels takes away: what Sharpening adds.
            func lifted(_ reach: Double, _ wave: Double) -> Double {
                1 - sin(.pi * wave * (2 * reach + 1)) / ((2 * reach + 1) * sin(.pi * wave))
            }
            let radius = 0.5 + detail.sharpenRadius / 100 * 2.5
            let reach = max(1, radius * small).rounded(), whole = max(1, radius * large).rounded()
            // As much as comes nearest to the finished picture over all the waves the copy can hold, which in photos are the
            // weaker the finer they are. On four photos made .75 to .25 the size, that was about the best amount there is.
            var both = 0.0, own = 0.0
            for step in 1...32 {
                let wave = Double(step) / 64, weight = 1 / (wave * wave), here = lifted(reach, wave)
                both += weight * here * lifted(whole, wave * small / large)
                own += weight * here * here
            }
            result.detail.sharpenAmount *= min(1, both / own)
        }
        if grainAmount != 0 {
            /// What is left of the grain's two sizes (`adjust_grain`) evened out over a pixel at `scale`.
            func left(_ scale: Double) -> Double {
                let rough = grainRoughness / 100
                return [(grainKernelSize, 1 - rough), (max(0.5, grainKernelSize * 0.35), rough)].reduce(0) { sum, grain in
                    let across = 1 / (scale * grain.0 * 1.35)
                    return sum + grain.1 * grain.1 / (1 + across * across)
                }.squareRoot()
            }
            result.grainAmount *= left(small) / left(large)
        }
        return result
    }
}

nonisolated extension CameraRawOpticsSettings {
    /// Whether it bends the picture, its edges with it.
    var movesPixels: Bool { distortion != 0 || (enableLensProfile && profileDistortion != 0) }
}

extension EditorSession {
    /// What the Camera Raw layer `id` works on, for its panel, and where that lies in the document: at the depth of the
    /// document. Nil for a layer that doesn't show, or is clipped to one that doesn't.
    func cameraRawInput(under id: UUID) async throws -> (asset: ImportedImage, frame: CGRect)? {
        guard let document, let snapshot = shownSnapshot() else { return nil }
        let hdr = document.layers.contains { $0.asset?.isHDR == true }, deep = hdr || document.layers.contains { $0.asset?.deep != nil }
        let made = cameraRawPictures.standing(under: id, in: document, sixteenBit: deep)
        return try await Task.detached(priority: .userInitiated) {
            guard let input = try SnapshotCompositor.picture(under: id, in: snapshot, sixteenBit: deep, hdr: hdr, made: made) else { return nil }
            let name = "Adjustment input"
            let asset = deep ? try DeepLayer.asset(input.image, name: name)
                : ImportedImage(image: input.image, thumbnail: try PixelAdjust.thumbnail(of: input.image), name: name)
            return (asset, input.frame)
        }.value
    }
}

extension EditorSession {
    /// Why the open Camera Raw filter can't leave its settings in a layer; nil when it can.
    var applyAsLayerProblem: String? {
        guard let edit = filterEdit, edit.kind == .cameraRaw, !edit.committing, let document,
              let layer = document.layers.first(where: { $0.id == edit.layerID }) else { return "" }
        let raw = edit.renderSettings().cameraRaw
        if raw.adjustsGeometry {
            return String(localized: "Geometry moves the photo’s pixels, which an adjustment layer can’t. Reset Geometry, or use OK, to go on.")
        }
        if layer.maskSourceID != nil {
            return String(localized: "This layer is clipped to another one, so nothing can be clipped to it. Release it first, or use OK.")
        }
        // In these the layer would come out unlike the filter.
        if layer.effects?.visible.isEmpty == false {
            return String(localized: "This layer has effects, which a layer above it would change too. Hide them first, or use OK.")
        }
        if layer.effectiveOpacity(in: Dictionary(uniqueKeysWithValues: document.layers.map { ($0.id, $0) })) < layer.opacity {
            return String(localized: "This layer is in a folder that isn’t at 100% opacity, which would weaken the new layer as well. Set the folder to 100% first, or use OK.")
        }
        if layer.transform.rotation.truncatingRemainder(dividingBy: 90) != 0, raw.vignetteAmount != 0 || raw.optics.adjusts {
            return String(localized: "This layer is turned, and in a layer Vignetting and Optics go by the upright box around it. Reset them, or use OK, to go on.")
        }
        return document.layers.count < 10_000 ? nil : ProjectError.tooLarge.localizedDescription
    }

    /// Camera Raw's Apply as Layer: closes the filter and leaves its settings in a new Camera Raw layer right above the one
    /// it was open on, whose pixels stay as they are. It is clipped to that layer unless everything under it is that layer
    /// alone, and a selection becomes its mask, as the filter would have kept to it.
    func applyCameraRawAsLayer(named name: String? = nil) {
        guard applyAsLayerProblem == nil, let edit = filterEdit, let document,
              let index = document.layers.firstIndex(where: { $0.id == edit.layerID }) else { return }
        let photo = document.layers[index], image = edit.original.image, applied = edit.renderSettings()
        var layer = ImageLayer(name: name ?? AdjustmentKind.cameraRaw.title, blankSize: document.size)
        do {
            if let selection = edit.selection {
                layer.mask = try LayerMask.selecting(selection, over: layer.transform, width: document.width, height: document.height)
            }
        } catch { brushError = error.localizedDescription; return }
        // The filter counts the layer's own pixels; the new one the document's.
        let across = Double(photo.transform.size.width) / Double(image.width), down = Double(photo.transform.size.height) / Double(image.height)
        var adjustment = LayerAdjustment(kind: .cameraRaw)
        adjustment.cameraRaw = applied.cameraRaw.sized(by: (across * down).squareRoot()).asLayer
        adjustment.resolvedNoiseSeed = edit.seed
        layer.adjustment = adjustment
        layer.parentID = photo.parentID
        if !document.showsOnly(photo, image) { layer.maskSourceID = photo.id }
        let shown = edit.preview && edit.preparedIsGrade && edit.preparedSettings?.cameraRaw == applied.cameraRaw ? edit.wholePreview : nil

        // Taken along, with its textures.
        if shown != nil { edit.preparedPreview = nil }
        cancelFilter()
        guard canEditLayers else { return }
        if !applied.cameraRaw.isIdentity { filterMemory.remember(applied.cameraRaw, inLayerOf: document.id) }
        finishOpacityEdit()
        beginEdit("Camera Raw as Layer")
        self.document?.layers.insert(layer, at: index + 1)
        if layer.mask != nil { self.document?.selection = nil }
        activeLayerID = layer.id
        endEdit()
        // What the panel showed stays up until the layer's own picture is there.
        if let shown, photo.transform.rotation == 0, !photo.transform.flipX, !photo.transform.flipY {
            cameraRawPictures.standIn(shown, for: layer.id, frame: CGRect(origin: photo.transform.origin, size: photo.transform.size))
        }
    }
}

private extension CanvasDocument {
    /// Whether `layer`, with its pixels `image`, is all there is to see up to where it lies: it covers the canvas pixel for
    /// pixel, nothing shows through it, and nothing is clipped to it.
    func showsOnly(_ layer: ImageLayer, _ image: CGImage) -> Bool {
        guard layer.transform == LayerTransform(origin: .zero, size: size), image.width == width, image.height == height,
              layer.blendMode == .normal, layer.mask == nil, layer.effects?.visible.isEmpty != false,
              !layers.contains(where: { $0.maskSourceID == layer.id }) else { return false }
        let byID = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        guard layer.effectiveOpacity(in: byID) == 1 else { return false }
        var parent = layer.parentID
        while let folder = parent.flatMap({ byID[$0] }) {
            if folder.mask != nil { return false }
            parent = folder.parentID
        }
        guard let pixels = try? BrushRaster.copy(image), let data = pixels.data else { return false }
        return (0..<height).allSatisfy { y in
            let row = (data + y * pixels.bytesPerRow).assumingMemoryBound(to: UInt32.self)
            // Coverage is the last of each pixel's four bytes.
            var all = UInt32.max
            for x in 0..<width { all &= row[x] }
            return all >> 24 == 255
        }
    }
}

extension LayerAdjustment {
    /// Something only format version 28 and later hold.
    nonisolated var needsVersion28: Bool {
        kind == .cameraRaw || cameraRawSettings != nil || cameraRawMask != nil || curves.movesEnds
    }
    /// Something only format version 33 and later hold.
    nonisolated var needsVersion33: Bool { cameraRawSettings?.skinTone != nil }
    /// Whether it needs format version 34: Skin Tone for several people.
    nonisolated var needsVersion34: Bool { cameraRawSettings?.skinTone?.group != nil }
    /// Something only format version 32 and later hold.
    nonisolated var needsVersion32: Bool {
        cameraRawMask.map { $0.person != nil || [.beard, .glasses, .clothes].contains($0.kind) } ?? false
    }
    /// Something only format version 31 and later hold.
    nonisolated var needsVersion31: Bool {
        cameraRawMask?.kind.part != nil
            || cameraRawSettings?.mixer.points.contains { $0.uniformity > 0 || $0.reachesPick } == true
    }

    /// A Camera Raw layer's settings for part of what it works on, which can't tell how bright the whole is.
    nonisolated var onPartOfAPicture: Self {
        var result = self
        result.cameraRaw = cameraRaw.perPixel
        result.cameraRaw.contrast = 0
        result.cameraRaw.highlights = 0
        return result
    }
}

nonisolated enum CameraRawLayer {
    /// Entries to a side of the lookup that stands in for the grade while the picture is on its way (`perPixelCube`).
    static func dimension(of cube: Data) -> Int { Int(cbrt(Double(cube.count / (4 * MemoryLayout<Float>.size))).rounded()) }
}

nonisolated extension FilterJob {
    /// Whether the panel paints something over Camera Raw's grade or in its place: what's clipped, what Masking or a point
    /// color takes in.
    var showsCameraRawView: Bool {
        cameraRawClipping != nil || showsShadowClipping || showsHighlightClipping || visualizesPointColor >= 0 || showsSharpenMask
    }
}

extension FilterEdit {
    /// Whether what the panel paints is in the preview there is.
    var isPainted: Bool { livePart?.paint.isOn == true || preparedPreview != nil && !preparedIsGrade }
    func paintsOver(_ id: UUID) -> Bool { isPainted && previewImage(for: id) != nil }
    var showsCameraRawView: Bool {
        cameraRawClipping != nil || showsShadowClipping || showsHighlightClipping || pointColorVisualizeIndex >= 0 || cameraRawSharpenMask
    }
}
