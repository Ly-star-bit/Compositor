import AppKit
import CoreImage
import Vision

/// What the Portrait Retouch panel builds, each part optional, stacked bottom to top as a retoucher lays them out:
/// frequency separation right above the photo, skin smoothing over it, neutral gray and dual curves for light and
/// shade, and the inspection folders over everything. Every part is ordinary layers (pixels, Curves and Black & White
/// adjustments, folders and masks), named as compositor-retouch names its own, by the emoji they begin with, so each
/// finds what the other made.
nonisolated struct PortraitRetouchOptions: Equatable, Sendable {
    var frequencySeparation = false
    var skinSmoothing = true
    var neutralGray = true
    var dualCurves = false
    var inspection = true
    /// Frequency separation's blur, in the photo's pixels; nil sizes it from the largest face (a 200th of its width),
    /// or without one from the picture.
    var frequencyRadius: Double?
    var smoothing = SkinSmoothingSettings()

    /// The everyday flow: neutral gray for light and shade, then the skin brushed smooth where it needs it.
    static let daily = PortraitRetouchOptions()
    /// A studio retouch: frequency separation to work on by hand, light and shade both ways, nothing smoothed.
    static let studio = PortraitRetouchOptions(frequencySeparation: true, skinSmoothing: false, neutralGray: true,
                                               dualCurves: true, inspection: true)
    var isEmpty: Bool { !(frequencySeparation || skinSmoothing || neutralGray || dualCurves || inspection) }
}

nonisolated struct SkinSmoothingSettings: Equatable, Sendable {
    /// The size of what's smoothed away (blemishes, blotches, uneven patches), in the photo's pixels; nil sizes it from
    /// the largest face (a 60th of its width), or without one from the picture.
    var radius: Double?
    /// How much of the skin's finest texture, its pores, stays: 0–100.
    var texture: Double = 100
    /// A change in lightness as strong as this (levels) counts as an edge, an eye or a strand of hair, and is left
    /// alone; fainter ones are evened out.
    var threshold: Double = 24
}

/// The names the parts are given and known by. Each begins with compositor-retouch's emoji, which is what either app
/// goes by; the rest is in the app's language.
nonisolated enum PortraitRetouchNames {
    static let frequencyMark = "🎚️", skinMark = "🧴", lightMark = "🌓", inspectionMark = "🔍"
    static let smoothingMark = "🔥✋", grayMark = "🩶", lightenMark = "☀️", darkenMark = "🌑"
    static var frequencyFolder: String { "🎚️ " + String(localized: "Frequency Separation") }
    static func low(radius: Double, least: Double? = nil) -> String {
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }
        // From the smallest face's to the largest's, where they were taken apart at sizes of their own.
        let radii = least.map { $0 < radius ? number($0) + "–" + number(radius) : number(radius) } ?? number(radius)
        return String(localized: "Low Frequency · color and tone (σ \(radii) px)")
    }
    static var high: String { String(localized: "High Frequency · texture (Linear Light)") }
    static var skinFolder: String { "🧴 " + String(localized: "Skin") }
    static var smoothing: String { "🔥✋ " + String(localized: "Skin Smoothing · paint white where to smooth") }
    static var lightFolder: String { "🌓 " + String(localized: "Light & Shadow") }
    static var neutralGray: String { "🩶 " + String(localized: "Neutral Gray · paint white to lighten, black to darken") }
    static var lighten: String { "☀️ " + String(localized: "Dual Curves · Lighten") }
    static var darken: String { "🌑 " + String(localized: "Dual Curves · Darken") }
    static var blackWhiteFolder: String { "🔍 " + String(localized: "Inspection · Black & White + Contrast") }
    static var colorFolder: String { "🔍 " + String(localized: "Inspection · Color") }
    static var blackWhite: String { String(localized: "Black & White") }
    static func contrast(middle: Int) -> String { String(localized: "Contrast ×2 around this face's gray (\(middle))") }
    static var leveled: String { String(localized: "Lightness Leveled (Luminosity)") }
    static var spread: String { String(localized: "Color Differences ×3 (skin shows gray)") }
}

/// The pixel work, off the main thread: blurs on Core Image, the rest in C (RetouchPixels.c), at 16 bits for a
/// 16-bit photo.
nonisolated enum PortraitPixels {
    /// The largest face in `image`, in its pixels with the top-left origin, or nil.
    static func largestFace(in image: CGImage) -> CGRect? {
        faces(in: image).first
    }

    /// The faces in `image`, the largest first, in its pixels with the top-left origin.
    static func faces(in image: CGImage) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return [] }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        return (request.results ?? []).map(\.boundingBox).sorted { $0.width * $0.height > $1.width * $1.height }.map { box in
            CGRect(x: box.minX * width, y: (1 - box.maxY) * height, width: box.width * width, height: box.height * height)
        }
    }

    /// Frequency separation's blur: a 200th of the face's width, as compositor-retouch sizes it, so a head shot and a
    /// group come apart alike (pores and fine lines high, tone and blotches low); without a face, from the resolution.
    static func frequencyRadius(faceWidth: CGFloat?, width: Int, height: Int) -> Double {
        if let faceWidth { return max(1.5, (Double(faceWidth) / 200 * 10).rounded() / 10) }
        return max(2.5, (Double(min(width, height)) / 700 * 1.5 * 10).rounded() / 10)
    }

    /// Skin smoothing's blemish size: a 60th of the face's width, about a blemish's; without a face, from the resolution.
    static func smoothingRadius(faceWidth: CGFloat?, width: Int, height: Int) -> Double {
        if let faceWidth { return max(3, (Double(faceWidth) / 60).rounded()) }
        return max(3, (Double(min(width, height)) / 150).rounded())
    }

    /// Both for a face beside a larger one, which may go lower than one that sets the size for a whole photo.
    static func ownFrequencyRadius(faceWidth: CGFloat) -> Double { max(1, (Double(faceWidth) / 200 * 10).rounded() / 10) }
    static func ownSmoothingRadius(faceWidth: CGFloat) -> Double { max(1.2, Double(faceWidth) / 60) }

    static func blurred(_ image: CGImage, sigma: Double, sixteenBit: Bool) throws -> CGImage {
        let source = CIImage(cgImage: image)
        let extent = source.extent
        let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
        return sixteenBit ? try DeepLayer.render(blurred, width: image.width, height: image.height)
                          : try PixelAdjust.render(blurred, width: image.width, height: image.height, isMask: false)
    }

    /// The image's pixels in a context of its own: 8-bit (`BrushRaster`) or 16-bit (`DeepLayer`), rows packed.
    private static func pixels(_ image: CGImage, sixteenBit: Bool) throws -> CGContext {
        sixteenBit ? try DeepLayer.canonical(image) : try BrushRaster.copy(image)
    }

    /// The low and high layers' pixels: the photo blurred, and half its difference from that about middle gray, which
    /// Linear Light over the low layer turns back into the photo. `deep`: the photo at 16 bits, for a 16-bit pair.
    /// With `sizes`, the blur round each smaller face is the one for that face, `radius` standing for the largest one's.
    static func frequencySeparation(_ image: CGImage, deep: CGImage?, radius: Double, sizes: FaceSizes? = nil) throws -> (low: CGImage, high: CGImage) {
        let source = deep ?? image, sixteenBit = deep != nil
        var low = try blurred(source, sigma: radius, sixteenBit: sixteenBit)
        if let sizes {
            low = try sizes.blended([low], width: image.width, height: image.height, reach: { CGFloat(ownFrequencyRadius(faceWidth: $0) * 3.6) }) { face, part in
                [try blurred(Self.part(source, part), sigma: ownFrequencyRadius(faceWidth: face.width), sixteenBit: sixteenBit)]
            }[0]
        }
        let high = try pixels(source, sixteenBit: sixteenBit), under = try pixels(low, sixteenBit: sixteenBit)
        guard let highData = high.data, let lowData = under.data, high.bytesPerRow == under.bytesPerRow else { throw ExportError.render }
        withExtendedLifetime(under) {
            if sixteenBit {
                retouch_high16(highData.assumingMemoryBound(to: UInt16.self), lowData.assumingMemoryBound(to: UInt16.self),
                               high.bytesPerRow, Int32(source.width), Int32(source.height))
            } else {
                retouch_high8(highData.assumingMemoryBound(to: UInt8.self), lowData.assumingMemoryBound(to: UInt8.self),
                              high.bytesPerRow, Int32(source.width), Int32(source.height))
            }
        }
        guard let result = high.makeImage() else { throw ExportError.render }
        return (low, result)
    }

    /// The photo with its blemish-sized unevenness taken out and its texture and edges kept (see `retouch_smooth8`): the
    /// band between a blur at a third of `radius`, which keeps the pores, and one past the blemishes.
    static func smoothed(_ image: CGImage, deep: CGImage?, radius: Double, settings: SkinSmoothingSettings) throws -> CGImage {
        try smoothed(image, deep: deep, radius: radius, settings: [settings])[0]
    }

    /// The same once for each of `settings`, from one pair of blurs, which take most of the time.
    static func smoothed(_ image: CGImage, deep: CGImage?, radius: Double, settings: [SkinSmoothingSettings], sixteenBit: Bool = false) throws -> [CGImage] {
        let source = deep ?? image, sixteenBit = sixteenBit || deep != nil
        let fineRadius = max(1, radius / 3)
        let fine = try pixels(try blurred(source, sigma: fineRadius, sixteenBit: sixteenBit), sixteenBit: sixteenBit)
        // The fine blur and then `radius` more, in one: Gaussian radii add as their squares do.
        let broad = try pixels(try blurred(source, sigma: (radius * radius + fineRadius * fineRadius).squareRoot(),
                                           sixteenBit: sixteenBit), sixteenBit: sixteenBit)
        return try settings.map { settings in
            let result = try pixels(source, sixteenBit: sixteenBit)
            guard let data = result.data, let fineData = fine.data, let broadData = broad.data,
                  fine.bytesPerRow == result.bytesPerRow, broad.bytesPerRow == result.bytesPerRow else { throw ExportError.render }
            let texture = Float(min(100, max(0, settings.texture)) / 100), threshold = Float(max(1, settings.threshold) / 255)
            withExtendedLifetime((fine, broad)) {
                if sixteenBit {
                    retouch_smooth16(data.assumingMemoryBound(to: UInt16.self), fineData.assumingMemoryBound(to: UInt16.self),
                                     broadData.assumingMemoryBound(to: UInt16.self), result.bytesPerRow,
                                     Int32(source.width), Int32(source.height), texture, threshold)
                } else {
                    retouch_smooth8(data.assumingMemoryBound(to: UInt8.self), fineData.assumingMemoryBound(to: UInt8.self),
                                    broadData.assumingMemoryBound(to: UInt8.self), result.bytesPerRow,
                                    Int32(source.width), Int32(source.height), texture, threshold)
                }
            }
            guard let image = result.makeImage() else { throw ExportError.render }
            return image
        }
    }

    /// A part of `image` as an image of its own, 8 bits a channel or 16 as `image` is.
    static func part(_ image: CGImage, _ rect: CGRect) throws -> CGImage {
        let width = Int(rect.width), height = Int(rect.height)
        let context = image.bitsPerComponent > 8 ? try DeepLayer.context(width: width, height: height)
                                                 : try BrushRaster.context(width: width, height: height, mask: false)
        guard let piece = image.cropping(to: rect) else { throw ExportError.render }
        BrushRaster.draw(piece, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }

    /// `smoothed` at `radius` of each face's width: the largest one's over the whole photo, each smaller one's round it.
    /// `sizes` is asked for once the whole photo is done.
    static func smoothed(_ image: CGImage, deep: CGImage?, largest: CGFloat, sizes: () throws -> FaceSizes, radius: (CGFloat) -> Double,
                         settings: [SkinSmoothingSettings]) throws -> [CGImage] {
        let whole = try smoothed(image, deep: deep, radius: radius(largest), settings: settings)
        // Three times the broad blur's radius and a little: what is beyond doesn't reach the part's own pixels.
        return try sizes().blended(whole, width: image.width, height: image.height, reach: { CGFloat(max(3, radius($0)) * 3.6) }) { face, part in
            try smoothed(Self.part(deep ?? image, part), deep: nil, radius: radius(face.width), settings: settings, sixteenBit: deep != nil)
        }
    }

    /// `image` at `factor` of its size.
    static func scaled(_ image: CGImage, by factor: CGFloat) throws -> CGImage {
        let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.interpolationQuality = .high
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }

    /// A layer of 50% gray: in Soft Light it changes nothing until painted lighter or darker.
    static func neutralGray(width: Int, height: Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// What the inspection folders are tuned to, from the picture as it shows (`composite`, small) and the skin in it
    /// (`skin`, in its pixels): the skin's middle gray in black and white, and its usual color once its lightness is
    /// leveled to `InspectionCurves.level`, as compositor-retouch measures them. Without a face, the whole picture's.
    static func inspectionCurves(_ composite: CGImage, skin: CGRect?) throws -> InspectionCurves {
        let context = try BrushRaster.copy(composite)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        let width = composite.width, height = composite.height
        let area = (skin ?? CGRect(x: 0, y: 0, width: width, height: height)).integral
            .intersection(CGRect(x: 0, y: 0, width: width, height: height))
        var grays: [Double] = [], reds: [Double] = [], greens: [Double] = [], blues: [Double] = []
        let mix = BlackWhiteSettings()
        let level = Double(InspectionCurves.level) / 255
        withExtendedLifetime(context) {
            for y in Int(area.minY)..<Int(area.maxY) {
                for x in Int(area.minX)..<Int(area.maxX) {
                    let p = y * context.bytesPerRow + x * 4
                    let alpha = Double(data[p + 3])
                    guard alpha > 0 else { continue }
                    let r = Double(data[p]) / alpha, g = Double(data[p + 1]) / alpha, b = Double(data[p + 2]) / alpha
                    grays.append(mix.gray(red: r, green: g, blue: b) * 255)
                    // Luminosity blend of the leveled gray: the color with its lightness set to the level's.
                    let leveled = InspectionCurves.settingLightness(of: (r, g, b), to: level)
                    reds.append(leveled.0 * 255); greens.append(leveled.1 * 255); blues.append(leveled.2 * 255)
                }
            }
        }
        func median(_ values: [Double]) -> Double {
            guard !values.isEmpty else { return 128 }
            let sorted = values.sorted()
            return sorted[sorted.count / 2]
        }
        return InspectionCurves(middle: median(grays), color: [median(reds), median(greens), median(blues)])
    }
}

/// The inspection folders' curves (compositor-retouch's): black and white with this skin's gray at middle gray and
/// the contrast around it doubled, for light and dark patches; and the lightness leveled, then each channel's skin
/// value made gray with the differences from it tripled, so redness shows red and a cast under the eyes blue.
nonisolated struct InspectionCurves: Sendable {
    static let level = 160, gain = 3.0, reach = 24.0, contrast = 2.0
    var middle: Double
    var color: [Double]

    var contrastCurve: [CurvePoint] {
        let reach = 50.0
        var points = [CurvePoint(x: 0, y: 0)]
        if middle - reach > 5 { points.append(CurvePoint(x: (middle - reach).rounded(), y: (128 - Self.contrast * reach).rounded())) }
        points.append(CurvePoint(x: min(254, max(1, middle.rounded())), y: 128))
        if middle + reach < 250 { points.append(CurvePoint(x: (middle + reach).rounded(), y: (128 + Self.contrast * reach).rounded())) }
        points.append(CurvePoint(x: 255, y: 255))
        return points
    }
    var levelCurve: [CurvePoint] { [CurvePoint(x: 0, y: Double(Self.level)), CurvePoint(x: 255, y: Double(Self.level))] }
    func spreadCurve(channel: Int) -> [CurvePoint] {
        let center = color[channel], level = Double(Self.level)
        let low = max(1, center - Self.reach), high = min(254, center + Self.reach)
        return [CurvePoint(x: 0, y: 0),
                CurvePoint(x: low.rounded(), y: min(254, max(1, level - Self.gain * (center - low))).rounded()),
                CurvePoint(x: high.rounded(), y: min(254, max(1, level + Self.gain * (high - center))).rounded()),
                CurvePoint(x: 255, y: 255)]
    }

    /// The color with its lightness set to `lightness`, colors kept in range, as the Luminosity blend mode does it.
    static func settingLightness(of color: (Double, Double, Double), to lightness: Double) -> (Double, Double, Double) {
        func lum(_ c: (Double, Double, Double)) -> Double { 0.3 * c.0 + 0.59 * c.1 + 0.11 * c.2 }
        let d = lightness - lum(color)
        var c = (color.0 + d, color.1 + d, color.2 + d)
        let l = lum(c), n = min(c.0, c.1, c.2), x = max(c.0, c.1, c.2)
        if n < 0 { c = (l + (c.0 - l) * l / (l - n), l + (c.1 - l) * l / (l - n), l + (c.2 - l) * l / (l - n)) }
        if x > 1 { c = (l + (c.0 - l) * (1 - l) / (x - l), l + (c.1 - l) * (1 - l) / (x - l), l + (c.2 - l) * (1 - l) / (x - l)) }
        return c
    }
}

nonisolated extension BlackWhiteSettings {
    /// A color's gray through this mix (0–1 in, 0–1 out), as Photoshop's Black & White works it out: the smallest
    /// channel's value, plus what lies above it weighted by the hues it's made of.
    func gray(red: Double, green: Double, blue: Double) -> Double {
        let low = min(red, green, blue), mid = red + green + blue - low - max(red, green, blue), high = max(red, green, blue)
        let primary: Double, secondary: Double
        switch (red == high, green == high) {
        case (true, _): primary = reds; secondary = green >= blue ? yellows : magentas
        case (_, true): primary = greens; secondary = red >= blue ? yellows : cyans
        default: primary = blues; secondary = red >= green ? magentas : cyans
        }
        return min(1, max(0, low + (high - mid) * primary / 100 + (mid - low) * secondary / 100))
    }
}

/// Holds a result across `Task.detached`.
private nonisolated struct Built: @unchecked Sendable {
    var low: CGImage?, high: CGImage?, smooth: CGImage?, frequencyRadius = 0.0, leastFrequencyRadius: Double?, faceWidth: CGFloat?
    var inspection: InspectionCurves?
}

extension EditorSession {
    /// A layer that grades or retouches what's under it: every adjustment layer (Curves, Camera Raw, Color Lookup, the
    /// filters, Liquify…), and what a retouch made, by its mark, folders and layers that stand by themselves. Pictures,
    /// painting, text and shapes are the picture itself.
    private static func isGrade(_ layer: ImageLayer) -> Bool {
        layer.adjustment != nil || PortraitRetouchNames.allMarks.contains { layer.name.hasPrefix($0) }
    }

    /// What the compare view leaves out: those, and the stamps (Stamp Visible) that hold them baked in, which would cover
    /// the comparison. A stamp with no picture left under it is the photo, and stays.
    var comparedLayerIDs: Set<UUID> {
        guard let document else { return [] }
        var hidden = Set(document.layers.filter(Self.isGrade).map(\.id)), hasPhoto = false
        for layer in document.renderLayers where Self.isPhoto(layer, in: document.layers) {
            if hasPhoto, Self.isStamp(layer) { hidden.insert(layer.id) }
            hasPhoto = true
        }
        return hidden
    }

    /// Whether there is a grade or a retouch to compare the photo with.
    var canCompare: Bool { document?.layers.contains { $0.isVisible && Self.isGrade($0) } ?? false }

    /// Whether the canvas is showing the photo without its grades and retouch.
    var isComparing: Bool { document?.compareHidden.isEmpty == false }

    /// Shows the picture without the grading and retouch layers for as long as a key or a button is held: the canvas alone leaves
    /// them out. No layer's own visibility changes, so there is no undo step and nothing to save.
    func beginCompare() {
        guard let document, document.compareHidden.isEmpty else { return }
        let hidden = comparedLayerIDs
        guard !hidden.isEmpty else { return }
        self.document?.compareHidden = hidden
    }

    /// Back to the picture as it is.
    func endCompare() {
        guard document?.compareHidden.isEmpty == false else { return }
        document?.compareHidden = []
    }

    /// The layer a portrait retouch works from: the active layer when it holds pixels; with one of a retouch's own layers
    /// active, the photo that retouch lies on; otherwise the lowest layer that holds pixels.
    var retouchPhotoLayer: ImageLayer? {
        let marks = PortraitRetouchNames.allMarks
        let layers = document?.layers ?? []
        if let active = activeLayer, Self.isPhoto(active, in: layers) { return active }
        // A retouch's layer: the stamp (Stamp Visible) that retouch lies on, if one lies under it beside its outermost
        // marked folder. A stamp is a photo of its own, with the retouch made for it above it.
        if let active = activeLayer, Self.isRetouch(active, in: layers) {
            var outer = active, current: ImageLayer? = active, depth = 0
            while let next = current, depth < 64 {
                if marks.contains(where: { next.name.hasPrefix($0) }) { outer = next }
                current = next.parentID.flatMap { id in layers.first { $0.id == id } }
                depth += 1
            }
            if let at = layers.firstIndex(where: { $0.id == outer.id }),
               let stamp = layers[..<at].last(where: { $0.parentID == outer.parentID && Self.isStamp($0) && Self.isPhoto($0, in: layers) }) {
                return stamp
            }
        }
        return layers.first { Self.isPhoto($0, in: layers) }
    }

    /// Made by a retouch: marked, or in a marked folder (the frequency pair's layers aren't marked themselves).
    static func isRetouch(_ layer: ImageLayer, in layers: [ImageLayer]) -> Bool {
        let marks = PortraitRetouchNames.allMarks
        var current: ImageLayer? = layer, depth = 0
        while let next = current, depth < 64 {
            if marks.contains(where: { next.name.hasPrefix($0) }) { return true }
            current = next.parentID.flatMap { id in layers.first { $0.id == id } }
            depth += 1
        }
        return false
    }

    /// A layer of a photo's pixels, which a retouch can work from: an image layer that no retouch made.
    static func isPhoto(_ layer: ImageLayer, in layers: [ImageLayer]) -> Bool {
        layer.asset != nil && !layer.isGroup && layer.adjustment == nil && layer.text == nil && layer.shape == nil
            && layer.gifAnimation == nil && !isRetouch(layer, in: layers)
    }

    /// A layer Stamp Visible made, while its name still says so: the picture as it was, with the retouches under it baked in.
    static func isStamp(_ layer: ImageLayer) -> Bool {
        layer.asset != nil && !layer.isGroup && layer.name.hasPrefix(PortraitRetouchNames.stampMark)
    }

    /// Whether `layer`, a retouch's, is `photo`'s own. Stamps divide the retouches beside them: what lies under a stamp
    /// was made for the layer it was stamped from, and what lies over it, up to the next stamp, for the stamp. So the
    /// photo's own are those between the stamp under it (itself, when it is one) and the next stamp above it. Without a
    /// stamp every retouch is the photo's.
    static func retouch(_ layer: ImageLayer, isOf photo: ImageLayer, in layers: [ImageLayer]) -> Bool {
        // The layer or folder beside the photo that `layer` is, or lies in.
        var beside = layer, depth = 0
        while beside.parentID != photo.parentID {
            guard depth < 64, let parent = beside.parentID.flatMap({ id in layers.first { $0.id == id } }) else { return true }
            beside = parent
            depth += 1
        }
        guard let at = layers.firstIndex(where: { $0.id == beside.id }), let own = layers.firstIndex(where: { $0.id == photo.id }) else { return true }
        func divides(_ index: Int) -> Bool { layers[index].parentID == photo.parentID && isStamp(layers[index]) }
        if let under = (0...own).last(where: divides), at < under { return false }
        if let over = ((own + 1)..<layers.count).first(where: divides), at > over { return false }
        return true
    }

    var canBuildPortraitRetouch: Bool { canEditLayers && !isProjectBusy && document != nil }

    /// The topmost layer or folder whose name begins with `mark` (and that `fits`) among the photo's own
    /// (`retouch(_:isOf:in:)`).
    func retouchLayer(marked mark: String, where fits: (ImageLayer) -> Bool = { _ in true }) -> ImageLayer? {
        guard let layers = document?.layers else { return nil }
        let photo = retouchPhotoLayer
        return layers.last { layer in
            layer.name.hasPrefix(mark) && fits(layer) && (photo.map { Self.retouch(layer, isOf: $0, in: layers) } ?? true)
        }
    }

    /// Builds the parts `options` asks for, as one undo step, then sets the brush up for the first one to paint on.
    /// A part already in the project (by its emoji) isn't added twice.
    func buildPortraitRetouch(_ options: PortraitRetouchOptions) async {
        guard canBuildPortraitRetouch, !options.isEmpty, let document else { return }
        commitTransform()
        let names = PortraitRetouchNames.self
        var options = options
        if retouchLayer(marked: names.frequencyMark) != nil { options.frequencySeparation = false }
        if retouchLayer(marked: names.smoothingMark) != nil { options.skinSmoothing = false }
        if retouchLayer(marked: names.grayMark) != nil { options.neutralGray = false }
        if retouchLayer(marked: names.lightenMark) != nil || retouchLayer(marked: names.darkenMark) != nil { options.dualCurves = false }
        if retouchLayer(marked: names.inspectionMark) != nil { options.inspection = false }
        guard !options.isEmpty else { NSSound.beep(); return }
        let needsPhoto = options.frequencySeparation || options.skinSmoothing
        let photo = retouchPhotoLayer.map(pixelEditingLayer(for:))
        if needsPhoto, photo == nil {
            brushError = String(localized: "Frequency separation and skin smoothing work from a layer with pixels. Select the photo’s layer and try again.")
            return
        }
        // The pair rebuilds the photo's own pixels at full strength; over a photo shown fainter, masked or blended, it
        // would change the picture rather than take it apart.
        if options.frequencySeparation, let photo,
           photo.opacity < 1 || photo.blendMode != .normal || photo.mask?.isEnabled == true {
            brushError = String(localized: "Frequency separation needs the photo’s layer at 100% opacity in Normal, with no mask turned on. Turn its mask off or merge it first.")
            return
        }
        let image = photo?.asset?.image
        // A 16-bit photo gets 16-bit layers; an HDR one is worked on as its 8-bit copy.
        var deep: CGImage?
        do {
            if let asset = photo?.asset, let wide = try DeepLayer.flattened(asset), !DeepLayer.isHDR(wide) { deep = wide }
        } catch { brushError = error.localizedDescription; return }
        // What's on the canvas now, small, for the inspection folders to measure the skin on.
        var composite: CGImage?
        if options.inspection {
            let scale = min(1, 768 / CGFloat(max(document.width, document.height)))
            let width = max(1, Int(CGFloat(document.width) * scale)), height = max(1, Int(CGFloat(document.height) * scale))
            if let context = try? BrushRaster.context(width: width, height: height, mask: false) {
                context.scaleBy(x: scale, y: scale)
                drawLiveComposite(document, in: context)
                composite = context.makeImage()
            }
        }
        isProjectBusy = true
        let built: Built
        let wanted = options, wide = deep, small = composite
        do {
            built = try await Task.detached(priority: .userInitiated) {
                let options = wanted, deep = wide, composite = small
                var built = Built()
                if let image, needsPhoto {
                    // Faces found on a copy no larger than 1024 pixels: as reliable, and far quicker.
                    let factor = min(1, 1024 / CGFloat(max(image.width, image.height)))
                    let small = factor < 1 ? try? PortraitPixels.scaled(image, by: factor) : image
                    let faces = (small.map(PortraitPixels.faces) ?? []).map {
                        FacePlace(box: CGRect(x: $0.minX / factor, y: $0.minY / factor, width: $0.width / factor, height: $0.height / factor))
                    }
                    // The largest by its area comes first, as the one the brush is sized by.
                    built.faceWidth = faces.first?.width
                    let sizes = faces.count > 1 ? FaceSizes(faces, width: image.width, height: image.height) : nil
                    if options.frequencySeparation {
                        let radius = options.frequencyRadius
                            ?? PortraitPixels.frequencyRadius(faceWidth: built.faceWidth, width: image.width, height: image.height)
                        built.frequencyRadius = radius
                        // A radius asked for is the photo's, whoever is in it.
                        let own = options.frequencyRadius == nil ? sizes : nil
                        built.leastFrequencyRadius = own?.own.map { PortraitPixels.ownFrequencyRadius(faceWidth: $0.width) }.min()
                        (built.low, built.high) = try PortraitPixels.frequencySeparation(image, deep: deep, radius: radius, sizes: own)
                    }
                    if options.skinSmoothing {
                        let radius = options.smoothing.radius
                            ?? PortraitPixels.smoothingRadius(faceWidth: built.faceWidth, width: image.width, height: image.height)
                        let whole = try PortraitPixels.smoothed(image, deep: deep, radius: radius, settings: options.smoothing)
                        built.smooth = try options.smoothing.radius != nil ? whole : sizes?.blended(
                            [whole], width: image.width, height: image.height, reach: { CGFloat(max(3, PortraitPixels.ownSmoothingRadius(faceWidth: $0)) * 3.6) }
                        ) { face, part in
                            try PortraitPixels.smoothed(PortraitPixels.part(deep ?? image, part), deep: nil, radius: PortraitPixels.ownSmoothingRadius(faceWidth: face.width),
                                                        settings: [options.smoothing], sixteenBit: deep != nil)
                        }[0] ?? whole
                    }
                }
                if let composite {
                    // The skin: the middle of the face, below the eyes and inside the cheeks.
                    let skin = PortraitPixels.largestFace(in: composite).map {
                        CGRect(x: $0.minX + $0.width * 0.2, y: $0.minY + $0.height * 0.45, width: $0.width * 0.6, height: $0.height * 0.35)
                    }
                    built.inspection = try PortraitPixels.inspectionCurves(composite, skin: skin)
                }
                return built
            }.value
        } catch {
            isProjectBusy = false
            brushError = error.localizedDescription
            return
        }
        isProjectBusy = false
        // The project may have moved on while the pixels were worked out.
        guard canEditLayers, let current = self.document, current.id == document.id else { return }
        if let photo, current.layers.first(where: { $0.id == photo.id }).map({ pixelEditTargetMatches($0, original: photo) }) != true {
            brushError = String(localized: "The photo changed while its retouch was being made. Try again.")
            return
        }
        do { try insertPortraitRetouch(options, built: built, photo: photo) }
        catch { brushError = error.localizedDescription }
    }

    private func insertPortraitRetouch(_ options: PortraitRetouchOptions, built: Built, photo: ImageLayer?) throws {
        guard let document else { return }
        let names = PortraitRetouchNames.self
        var layers = document.layers
        let canvas = document.size
        func asset(_ image: CGImage, name: String) throws -> ImportedImage {
            image.bitsPerComponent > 8 ? try DeepLayer.asset(image, name: name)
                : ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: name)
        }
        func folder(_ name: String, parent: UUID?, visible: Bool = true) -> ImageLayer {
            // The inspection folders are over everything, not the photo's.
            var folder = ImageLayer(name: name, over: visible ? photo : nil, canvas: canvas)
            folder.isGroup = true
            folder.parentID = parent
            folder.isVisible = visible
            return folder
        }
        func pixels(_ asset: ImportedImage, name: String, transform: LayerTransform, parent: UUID?,
                    blend: LayerBlendMode = .normal, mask: LayerMask? = nil) -> ImageLayer {
            ImageLayer(id: UUID(), asset: asset, name: name, isVisible: true, transform: transform, parentID: parent,
                       blendMode: blend, mask: mask)
        }
        func curves(_ name: String, parent: UUID?, blend: LayerBlendMode = .normal, mask: LayerMask? = nil,
                    channels: [Int: [CurvePoint]]) -> ImageLayer {
            var layer = ImageLayer(name: name, over: mask == nil ? nil : photo, canvas: canvas)
            var adjustment = LayerAdjustment(kind: .curves)
            for (channel, points) in channels { adjustment.curves.channels[channel] = points }
            layer.adjustment = adjustment
            layer.parentID = parent
            layer.blendMode = blend
            layer.mask = mask
            return layer
        }
        /// Puts `new` (a folder and what's in it, or a layer) just above the layer `anchor`, among its siblings, and
        /// returns the id to put the next part above.
        func insert(_ new: [ImageLayer], above anchor: UUID?) -> UUID? {
            let index = anchor.flatMap { id in layers.lastIndex { $0.id == id || isInside($0, id) } }.map { $0 + 1 } ?? layers.count
            layers.insert(contentsOf: new, at: index)
            return new.first?.id
        }
        func isInside(_ layer: ImageLayer, _ folder: UUID) -> Bool {
            var parent = layer.parentID, depth = 0
            while let id = parent, depth < 64 {
                if id == folder { return true }
                parent = layers.first { $0.id == id }?.parentID
                depth += 1
            }
            return false
        }
        /// Into the photo's topmost folder already marked `mark`, at its top; otherwise a new folder `name` above `anchor`.
        func place(_ new: [ImageLayer], mark: String, name: String, above anchor: inout UUID?, parent: UUID?) {
            if let existing = layers.last(where: { layer in
                layer.isGroup && layer.name.hasPrefix(mark) && (photo.map { Self.retouch(layer, isOf: $0, in: layers) } ?? true)
            }) {
                let children = new.map { layer -> ImageLayer in var layer = layer; layer.parentID = existing.id; return layer }
                let index = (layers.lastIndex { isInside($0, existing.id) } ?? layers.firstIndex { $0.id == existing.id }!) + 1
                layers.insert(contentsOf: children, at: index)
                collapsedGroupIDs.remove(existing.id)
            } else {
                let made = folder(name, parent: parent)
                let children = new.map { layer -> ImageLayer in var layer = layer; layer.parentID = made.id; return layer }
                anchor = insert([made] + children, above: anchor)
            }
        }

        let parent = photo?.parentID ?? activeLayer.flatMap { $0.isGroup ? $0.id : $0.parentID }
        var anchor: UUID? = photo?.id ?? activeLayerID
        var paintOn: (id: UUID, mask: Bool)?
        if let photo, let low = built.low, let high = built.high {
            let made = folder(names.frequencyFolder, parent: parent)
            let lowName = names.low(radius: built.frequencyRadius, least: built.leastFrequencyRadius), highName = names.high
            anchor = insert([made, pixels(try asset(low, name: lowName), name: lowName, transform: photo.transform, parent: made.id),
                             pixels(try asset(high, name: highName), name: highName, transform: photo.transform, parent: made.id,
                                    blend: .linearLight)], above: anchor)
        }
        if let photo, let smooth = built.smooth {
            let layer = pixels(try asset(smooth, name: names.smoothing), name: names.smoothing, transform: photo.transform,
                               parent: nil, mask: LayerMask.solid(revealing: false))
            place([layer], mark: names.skinMark, name: names.skinFolder, above: &anchor, parent: parent)
            paintOn = (layer.id, true)
        }
        var light: [ImageLayer] = []
        if options.dualCurves {
            // Lightness only (Luminosity), so painting brighter or darker leaves the colors as they are. Each step is
            // ±32 levels at the middle, gentle enough to build up with a soft, faint brush.
            let darken = curves(names.darken, parent: nil, blend: .luminosity, mask: LayerMask.solid(revealing: false),
                                channels: [0: [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 96), CurvePoint(x: 255, y: 255)]])
            let lighten = curves(names.lighten, parent: nil, blend: .luminosity, mask: LayerMask.solid(revealing: false),
                                 channels: [0: [CurvePoint(x: 0, y: 0), CurvePoint(x: 128, y: 160), CurvePoint(x: 255, y: 255)]])
            light += [darken, lighten]
            paintOn = (lighten.id, true)
        }
        if options.neutralGray {
            // Over the photo, in its own pixels, to go where it goes; without one, over the canvas.
            let gray = try PortraitPixels.neutralGray(width: photo?.asset?.image.width ?? document.width, height: photo?.asset?.image.height ?? document.height)
            let layer = pixels(ImportedImage(image: gray, thumbnail: try PixelAdjust.thumbnail(of: gray), name: names.neutralGray),
                               name: names.neutralGray, transform: photo?.transform ?? LayerTransform(origin: .zero, size: canvas), parent: nil,
                               blend: .softLight)
            light.append(layer)
            paintOn = (layer.id, false)
        }
        if !light.isEmpty { place(light, mark: names.lightMark, name: names.lightFolder, above: &anchor, parent: parent) }
        if let tuned = built.inspection {
            // Hidden, at the very top: shown only to check the work, and over everything so they show all of it.
            let color = folder(names.colorFolder, parent: nil, visible: false)
            let blackWhite = folder(names.blackWhiteFolder, parent: nil, visible: false)
            var mix = ImageLayer(name: names.blackWhite, blankSize: canvas)
            mix.adjustment = LayerAdjustment(kind: .blackWhite)
            mix.parentID = blackWhite.id
            layers += [color,
                       curves(names.leveled, parent: color.id, blend: .luminosity, channels: [0: tuned.levelCurve]),
                       curves(names.spread, parent: color.id,
                              channels: [1: tuned.spreadCurve(channel: 0), 2: tuned.spreadCurve(channel: 1),
                                         3: tuned.spreadCurve(channel: 2)]),
                       blackWhite, mix,
                       curves(names.contrast(middle: Int(tuned.middle.rounded())), parent: blackWhite.id,
                              channels: [0: tuned.contrastCurve])]
        }
        guard (try? LayerHierarchy.validate(layers.map(\.hierarchyRecord))) != nil, layers.count <= 10_000 else {
            throw ProjectError.invalid
        }
        finishOpacityEdit()
        beginEdit(String(localized: "Portrait Retouch"))
        self.document?.layers = layers
        if let paintOn { activeLayerID = paintOn.id }
        endEdit()
        // The face's width on the canvas, for the brush: the photo may be placed larger or smaller than its pixels.
        let faceWidth = built.faceWidth.flatMap { width in
            photo.flatMap { photo in photo.asset.map { width * photo.transform.size.width / CGFloat(max(1, $0.image.width)) } }
        }
        if let paintOn { setUpRetouchBrush(on: paintOn.id, mask: paintOn.mask, faceWidth: faceWidth) }
    }


    /// The Brush, set up as a retoucher sets it for `id`: soft and faint, sized to the face. On the skin smoothing or a
    /// dual curve's mask, white reveals it a stroke at a time; on the neutral gray, white lightens and black (X) darkens.
    func setUpRetouchBrush(on id: UUID, mask: Bool, faceWidth: CGFloat? = nil) {
        guard let layer = document?.layers.first(where: { $0.id == id }) else { return }
        // As a tool key would: a crop, text or transform still open is settled first, and the brush tip is the Brush's.
        selectTool(.brush)
        guard tool == .brush else { return }
        if activeLayerID != id { selectLayers([id], primary: id) }
        brushMode = .paint
        brushKind = .airbrush
        brushSettings.hardness = 0
        let smoothing = layer.name.hasPrefix(PortraitRetouchNames.smoothingMark)
        // compositor-retouch's starting points: 30% building up the smoothing, 6% (gray) or 10% (curves) for light and shade.
        brushSettings.opacity = smoothing ? 0.3 : mask ? 0.1 : 0.06
        if let faceWidth { brushSettings.diameter = min(2000, max(3, (faceWidth / (smoothing ? 3 : 4) / 5).rounded() * 5)) }
        if mask, layer.mask != nil {
            isMaskSelected = true
            maskPaintWhite = true
        } else {
            isMaskSelected = false
            foregroundColor = .white
            backgroundColor = .black
        }
    }

    /// The Smear tool in Liquify, with `mode` its tool: from Filter › Liquify and the Portrait Retouch panel, as the tool's
    /// key picks it.
    func selectLiquify(_ mode: LiquifyMode) {
        selectTool(.blur)
        guard tool == .blur else { return }
        blurMode = .liquify
        brushSettings.liquify = mode
    }

    /// Shows or hides the black-and-white inspection folder (`blackWhite`) or the color one, hiding the other, as one
    /// undo step. Each is known by what's in it, a Black & White adjustment or not, so a project made in another
    /// language, or by compositor-retouch, works too.
    func toggleInspection(blackWhite: Bool) {
        guard canEditLayers, let document else { return }
        let folders = document.layers.filter { $0.isGroup && $0.name.hasPrefix(PortraitRetouchNames.inspectionMark) }
        let target = folders.last { folder in
            document.layers.contains { $0.parentID == folder.id && $0.adjustment?.kind == .blackWhite } == blackWhite
        }
        guard let target else { NSSound.beep(); return }
        let showing = !target.isVisible
        beginEdit(showing ? "Show Layer" : "Hide Layer")
        for folder in folders {
            guard let index = self.document?.layers.firstIndex(where: { $0.id == folder.id }) else { continue }
            self.document?.layers[index].isVisible = folder.id == target.id ? showing : false
        }
        endEdit()
    }
}
