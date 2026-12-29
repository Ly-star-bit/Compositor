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

    /// The everyday flow: the skin brushed smooth where it needs it, and neutral gray for light and shade.
    static let daily = PortraitRetouchOptions()
    /// A studio retouch: frequency separation to work on by hand, light and shade both ways, nothing smoothed.
    static let studio = PortraitRetouchOptions(frequencySeparation: true, skinSmoothing: false, neutralGray: true,
                                               dualCurves: true, inspection: true)
    var isEmpty: Bool { !(frequencySeparation || skinSmoothing || neutralGray || dualCurves || inspection) }
}

nonisolated struct SkinSmoothingSettings: Equatable, Sendable {
    /// How far what is uneven goes, 0–100: spots, red marks and blotches, light and dark. All of it makes a small, clean face
    /// look made up.
    var amount: Double = 70
    /// The size of what's smoothed away (blemishes, blotches, uneven patches), in the photo's pixels; nil sizes it from
    /// the largest face (a 60th of its width), or without one from the picture.
    var radius: Double?
    /// How much of the skin's finest texture, its pores, stays: 0–100.
    var texture: Double = 100
    /// A change in lightness as strong as this (levels) counts as an edge, an eye or a strand of hair, and is left
    /// alone; fainter ones are evened out. The evening of the skin (`PortraitPixels.evened`) takes it as a share of 24.
    var threshold: Double = 24

    /// The same as the panel's Edges slider has it, 0–100, more of it keeping more edges: 50 is 24 levels, and every 50 more
    /// a third as many.
    var edges: Double {
        get { 50 - 50 * log(threshold / 24) / log(3) }
        set { threshold = 24 * pow(3, (50 - newValue) / 50) }
    }
}

/// The Set Up page's parts to paint on, each with a brush on the Tools page.
nonisolated enum RetouchBrush: CaseIterable, Sendable {
    case gray, smoothing, lighten, darken

    var mark: String {
        switch self {
        case .gray: PortraitRetouchNames.grayMark
        case .smoothing: PortraitRetouchNames.smoothingMark
        case .lighten: PortraitRetouchNames.lightenMark
        case .darken: PortraitRetouchNames.darkenMark
        }
    }
    /// Its layer's mask is what's painted; the neutral gray is painted itself.
    var isOnMask: Bool { self != .gray }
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

    /// The photo with its skin evened out (see `skin_even8`), once for each of `settings`: spots, red marks and blotches up to
    /// several times `radius`, itself a 60th of the face's width, go as far as Amount says; the pores, hair, the edges of the
    /// features, freckles and the shine's own color stay.
    static func evened(_ image: CGImage, deep: CGImage?, radius: Double, settings: [SkinSmoothingSettings], sixteenBit: Bool = false) throws -> [CGImage] {
        let source = deep ?? image, sixteenBit = sixteenBit || deep != nil
        let wanted = settings.map {
            SkinEvening(amount: Float(min(100, max(0, $0.amount)) / 100), texture: Float(min(100, max(0, $0.texture)) / 100),
                        edges: Float(min(3, max(1.0 / 3, $0.threshold / 24))))
        }
        let parts = eveningParts(width: source.width, height: source.height, faceWidth: radius * 60)
        var room = SkinEveningRoom()
        defer { skin_evening_end(&room) }
        guard parts.count > 1 else {
            return try evened(pixels(source, sixteenBit: sixteenBit), faceWidth: radius * 60, settings: wanted, sixteenBit: sixteenBit, room: &room).map(picture)
        }
        let results = try settings.map { _ in try blank(width: source.width, height: source.height, sixteenBit: sixteenBit) }
        for (part, around) in parts {
            try autoreleasepool {
                let from = try pixels(Self.part(source, around), sixteenBit: sixteenBit), pixelBytes = sixteenBit ? 8 : 4
                for (whole, piece) in zip(results, try evened(from, faceWidth: radius * 60, settings: wanted, sixteenBit: sixteenBit, room: &room)) {
                    guard let target = whole.data, let made = piece.data else { throw ExportError.render }
                    for y in Int(part.minY)..<Int(part.maxY) {
                        memcpy(target + y * whole.bytesPerRow + Int(part.minX) * pixelBytes,
                               made + (y - Int(around.minY)) * piece.bytesPerRow + Int(part.minX - around.minX) * pixelBytes, Int(part.width) * pixelBytes)
                    }
                }
            }
        }
        return try results.map(picture)
    }

    private static func evened(_ from: CGContext, faceWidth: Double, settings: [SkinEvening], sixteenBit: Bool, room: inout SkinEveningRoom) throws -> [CGContext] {
        let results = try settings.map { _ in try blank(width: from.width, height: from.height, sixteenBit: sixteenBit) }
        guard let data = from.data, results.allSatisfy({ $0.data != nil && $0.bytesPerRow == from.bytesPerRow }) else { throw ExportError.render }
        let width = Int32(from.width), height = Int32(from.height), face = Float(faceWidth), rowBytes = from.bytesPerRow
        let done = withExtendedLifetime((from, results)) {
            sixteenBit
                ? skin_even16(data.assumingMemoryBound(to: UInt16.self), rowBytes, width, height, face, settings, Int32(settings.count),
                              results.map { $0.data?.assumingMemoryBound(to: UInt16.self) }, &room)
                : skin_even8(data.assumingMemoryBound(to: UInt8.self), rowBytes, width, height, face, settings, Int32(settings.count),
                             results.map { $0.data?.assumingMemoryBound(to: UInt8.self) }, &room)
        }
        guard done else { throw ExportError.render }
        return results
    }

    private static func blank(width: Int, height: Int, sixteenBit: Bool) throws -> CGContext {
        sixteenBit ? try DeepLayer.context(width: width, height: height) : try BrushRaster.context(width: width, height: height, mask: false)
    }

    private static func picture(_ context: CGContext) throws -> CGImage {
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// The parts a picture is evened out in, each with as much round it as reaches it: the whole at once, unless its face would
    /// be too small for its spots to be told on the one copy of 6.5 megapixels the whole is read on, as one far off in a large
    /// photo is. The parts begin on the pixels that copy is made of, so they meet without a seam.
    static func eveningParts(width: Int, height: Int, faceWidth: Double) -> [(part: CGRect, around: CGRect)] {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height), most = 6_500_000.0
        let own = max(1, Int(faceWidth / 600))
        var step = own
        while Double(width) / Double(step) * (Double(height) / Double(step)) > most { step += 1 }
        guard faceWidth.isFinite, step > own, faceWidth / Double(step) < 300 else { return [(bounds, bounds)] }
        let margin = Int((faceWidth * evenedReach / 60 / Double(own)).rounded(.up)) * own
        let side = Int(most.squareRoot()) * own - 2 * margin
        return stride(from: 0, to: height, by: side).flatMap { y in
            stride(from: 0, to: width, by: side).map { x in
                let part = CGRect(x: x, y: y, width: side, height: side).intersection(bounds)
                return (part, part.insetBy(dx: CGFloat(-margin), dy: CGFloat(-margin)).intersection(bounds))
            }
        }
    }

    /// `evened` at each face's own size: the largest one's over the whole photo, each smaller one's round it. `sizes` is asked
    /// for once the whole photo is done.
    static func evened(_ image: CGImage, deep: CGImage?, largest: CGFloat, sizes: () throws -> FaceSizes, radius: (CGFloat) -> Double,
                       settings: [SkinSmoothingSettings]) throws -> [CGImage] {
        let whole = try evened(image, deep: deep, radius: radius(largest), settings: settings)
        return try sizes().blended(whole, width: image.width, height: image.height, reach: { CGFloat(radius($0) * evenedReach) }) { face, part in
            try evened(Self.part(deep ?? image, part), deep: nil, radius: radius(face.width), settings: settings, sixteenBit: deep != nil)
        }
    }

    /// How far round a pixel `evened` looks, in radii, 0.3 of the face's width: what is beyond changes it by a level at most.
    static let evenedReach = 18.0

    /// `image` as a whole, `lookSide` pixels a side whatever its shape: four bytes to a pixel, colors times alpha.
    private static func look(of image: CGImage) -> [UInt8]? {
        guard let context = try? BrushRaster.context(width: lookSide, height: lookSide, mask: false) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: lookSide, height: lookSide))
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return withExtendedLifetime(context) {
            (0..<lookSide).flatMap { y in UnsafeBufferPointer(start: bytes + y * context.bytesPerRow, count: lookSide * 4) }
        }
    }
    private static let lookSide = 48

    /// How far two pictures are apart as a whole, clear parts included: the mean difference of their bytes at a small size.
    static func difference(_ a: CGImage, _ b: CGImage) -> Double? {
        guard let first = look(of: a), let second = look(of: b) else { return nil }
        return Double(zip(first, second).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(first.count)
    }

    /// Whether a picture is one color all over, as a backdrop filled in under a photo is, or clear all over.
    static func isPlain(_ image: CGImage) -> Bool {
        guard let look = look(of: image) else { return false }
        return (0..<4).allSatisfy { channel in
            let levels = stride(from: channel, to: look.count, by: 4).lazy.map { look[$0] }
            return Int(levels.max() ?? 0) - Int(levels.min() ?? 0) <= 6
        }
    }

    /// How much of a picture there is, 0–1: 1 where none of it is clear.
    static func coverage(_ image: CGImage) -> Double {
        guard let look = look(of: image) else { return 1 }
        return Double(stride(from: 3, to: look.count, by: 4).reduce(0) { $0 + Int(look[$1]) }) / Double(lookSide * lookSide * 255)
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

    /// The faces in the photo, the largest first, as places in its pixels: found on a copy no larger than 1024 pixels, as
    /// reliable, and far quicker.
    static func facePlaces(in image: CGImage) -> [FacePlace] {
        let factor = min(1, 1024 / CGFloat(max(image.width, image.height)))
        let small = factor < 1 ? try? scaled(image, by: factor) : image
        let found = (small.map(faces) ?? []).map {
            FacePlace(box: CGRect(x: $0.minX / factor, y: $0.minY / factor, width: $0.width / factor, height: $0.height / factor))
        }
        guard found.isEmpty else { return found }
        // That quick look passes over a close-up's face, and one in the dark: they are looked for as Auto looks for them. The whole
        // picture goes by the size of what is found, so a squirrel's face doesn't count.
        return ((try? FaceDetection.faces(in: image, peopleOnly: true)) ?? []).sorted { $0.bounds.width > $1.bounds.width }.map { FacePlace(box: $0.bounds, frame: FaceFrame($0)) }
    }

    /// The Set Up page's smoothed copy of the photo: at a radius asked for all over, or else at each face's own.
    static func evened(_ image: CGImage, deep: CGImage?, faces: [FacePlace], settings: SkinSmoothingSettings) throws -> CGImage {
        let largest = faces.first?.width, usual = smoothingRadius(faceWidth: largest, width: image.width, height: image.height)
        guard settings.radius == nil, faces.count > 1, let largest else {
            return try evened(image, deep: deep, radius: settings.radius ?? usual, settings: [settings])[0]
        }
        return try evened(image, deep: deep, largest: largest, sizes: { FaceSizes(faces, width: image.width, height: image.height) },
                          radius: { $0 == largest ? usual : ownSmoothingRadius(faceWidth: $0) }, settings: [settings])[0]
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

    /// The backslash as a panel hears it: held down it compares, as over the canvas, and let go it's back. Whether it was that.
    func holdsCompare(_ event: NSEvent, typing: Bool = false) -> Bool {
        guard event.keyCode == CameraRawCompare.keyCode else { return false }
        if event.type == .keyUp {
            guard isComparing else { return false }
            endCompare()
            return true
        }
        guard event.type == .keyDown, !typing, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, canCompare || isComparing else { return false }
        if !event.isARepeat { beginCompare() }
        return true
    }

    /// The layer a portrait retouch works from: the active layer when it holds pixels, or the photo under it when that layer
    /// is healing on it; with one of a retouch's own layers
    /// active, the photo that retouch lies on; otherwise the lowest layer that holds a picture, not the plain color put under it.
    var retouchPhotoLayer: ImageLayer? {
        let layers = document?.layers ?? []
        if let active = activeLayer {
            if Self.isPhoto(active, in: layers) { return Self.photo(underHealing: active, in: layers) ?? active }
            if Self.isRetouch(active, in: layers), let photo = Self.photo(underRetouch: active, in: layers) { return photo }
        }
        let photos = layers.filter { Self.isPhoto($0, in: layers) }
        return photos.count > 1 ? photos.first { !Self.isPlain($0) } ?? photos.first : photos.first
    }

    /// The photo `layer` is healing on; nil where it is a picture of its own, or lies on none.
    static func photo(underHealing layer: ImageLayer, in layers: [ImageLayer]) -> ImageLayer? {
        guard !isStamp(layer), let at = layers.firstIndex(where: { $0.id == layer.id }) else { return nil }
        for photo in layers[..<at].reversed() where photo.isVisible && photo.parentID == layer.parentID && isPhoto(photo, in: layers) {
            guard PhotoCover.of(layer, on: photo).isPartlyOver else { continue }
            // Over another layer healed on, it is the photo under both that tells.
            if let base = Self.photo(underHealing: photo, in: layers) { return HealedPhoto.isHealing(layer, on: base) ? base : nil }
            return HealedPhoto.isHealing(layer, on: photo) && !isPlain(photo) ? photo : nil
        }
        return nil
    }

    /// The photo `layer`, one of a retouch's own, lies on. Under its outermost marked folder and beside it there may be more
    /// than the photo: a stamp (Stamp Visible) is a photo of its own, with the retouch made for it above it, so the nearest is
    /// the one. Otherwise it is of those the retouch lies exactly on, not a backdrop in one color, and of several the one the
    /// retouch's copies of the photo look like; without a copy, the nearest that isn't mostly clear, as a layer healed on is.
    static func photo(underRetouch layer: ImageLayer, in layers: [ImageLayer]) -> ImageLayer? {
        let marks = PortraitRetouchNames.allMarks
        var outer = layer, current: ImageLayer? = layer, depth = 0
        while let next = current, depth < 64 {
            if marks.contains(where: { next.name.hasPrefix($0) }) { outer = next }
            current = next.parentID.flatMap { id in layers.first { $0.id == id } }
            depth += 1
        }
        guard let at = layers.firstIndex(where: { $0.id == outer.id }) else { return nil }
        var under = layers[..<at].filter { $0.parentID == outer.parentID && isPhoto($0, in: layers) }
        if let stamp = under.last(where: isStamp) { return stamp }
        /// Leaves only the layers that `fit`, unless none does.
        func keep(_ fit: (ImageLayer) -> Bool) {
            guard under.count > 1 else { return }
            let kept = under.filter(fit)
            if !kept.isEmpty { under = kept }
        }
        keep { $0.transform.samePlacement(as: outer.transform) }
        keep { !isPlain($0) }
        guard under.count > 1 else { return under.first }
        let own = withContents([outer.id], in: layers)
        let copies = layers.filter { own.contains($0.id) && !$0.isGroup && $0.asset != nil && !isPlain($0) }.compactMap(\.asset?.thumbnail)
        let apart = under.map { photo in copies.compactMap { copy in photo.asset.flatMap { PortraitPixels.difference($0.thumbnail, copy) } }.min() ?? 255 }
        // A copy has had something done to it, so of two photos about as near to it the upper one is the one.
        if let least = apart.min(), least < 24 { return under.indices.last { apart[$0] <= least + 2 }.map { under[$0] } }
        return under.last { ($0.asset.map { PortraitPixels.coverage($0.thumbnail) } ?? 0) >= 0.1 } ?? under.first
    }

    /// Whether a layer's pixels are one color all over, or clear.
    private static func isPlain(_ layer: ImageLayer) -> Bool { layer.asset.map { PortraitPixels.isPlain($0.thumbnail) } ?? true }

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

    /// Builds the parts `options` asks for, as one undo step, then sets the brush up for the one to paint on first: the skin
    /// smoothing's mask, or without one the neutral gray or the lightening curve. A part already in the project (by its
    /// emoji) isn't added twice.
    func buildPortraitRetouch(_ options: PortraitRetouchOptions) async {
        guard canBuildPortraitRetouch, !options.isEmpty, let document else { return }
        brushError = nil
        commitTransform()
        let names = PortraitRetouchNames.self
        var options = options
        if retouchLayer(marked: names.frequencyMark) != nil { options.frequencySeparation = false }
        if skinSmoothingLayer != nil { options.skinSmoothing = false }
        if retouchLayer(marked: names.grayMark) != nil { options.neutralGray = false }
        if retouchLayer(marked: names.lightenMark) != nil || retouchLayer(marked: names.darkenMark) != nil { options.dualCurves = false }
        if retouchLayer(marked: names.inspectionMark) != nil { options.inspection = false }
        guard !options.isEmpty else {
            notice = EditorNotice(text: String(localized: "What’s chosen here is in the project already."))
            return
        }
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
        // A 16-bit photo gets 16-bit layers; an HDR one is worked on as its 8-bit copy.
        let source = photo.flatMap(healedPhoto)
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
        let wanted = options, small = composite
        do {
            built = try await Task.detached(priority: .userInitiated) {
                let options = wanted, composite = small
                var built = Built()
                if let (image, deep) = try source?.pixels() {
                    let faces = PortraitPixels.facePlaces(in: image)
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
                        built.smooth = try PortraitPixels.evened(image, deep: deep, faces: faces, settings: options.smoothing)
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
        if let photo, source.map({ isStill($0, photo) }) != true {
            brushError = String(localized: "The photo changed while its retouch was being made. Try again.")
            return
        }
        do { try insertPortraitRetouch(options, built: built, photo: photo, above: source?.top) }
        catch { brushError = error.localizedDescription }
    }

    private func insertPortraitRetouch(_ options: PortraitRetouchOptions, built: Built, photo: ImageLayer?, above top: UUID?) throws {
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
        var anchor: UUID? = top ?? activeLayerID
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
            RetouchSmoothingMemory.shared.remember(layer, options.smoothing, of: photo.id)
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
            if built.smooth == nil { paintOn = (lighten.id, true) }
        }
        if options.neutralGray {
            // Over the photo, in its own pixels, to go where it goes; without one, over the canvas.
            let gray = try PortraitPixels.neutralGray(width: photo?.asset?.image.width ?? document.width, height: photo?.asset?.image.height ?? document.height)
            let layer = pixels(ImportedImage(image: gray, thumbnail: try PixelAdjust.thumbnail(of: gray), name: names.neutralGray),
                               name: names.neutralGray, transform: photo?.transform ?? LayerTransform(origin: .zero, size: canvas), parent: nil,
                               blend: .softLight)
            light.append(layer)
            if built.smooth == nil { paintOn = (layer.id, false) }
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

    /// The Set Up page's skin smoothing, on its own terms: not the layer Auto Portrait made, which has the same mark and
    /// goes by the Auto and Pro pages.
    var skinSmoothingLayer: ImageLayer? {
        let auto = autoPortraitFolder?.id
        return retouchLayer(marked: PortraitRetouchNames.smoothingMark) { $0.asset != nil && ($0.parentID == nil || $0.parentID != auto) }
    }

    /// What that layer was smoothed with; nil without one, or where its pixels aren't as they were made any more: painted
    /// on since, or in a project opened again.
    var skinSmoothingSettings: SkinSmoothingSettings? { skinSmoothingLayer.flatMap(RetouchSmoothingMemory.shared.settings) }

    /// The photo `layer`, the skin smoothing, is of, whatever is active: the one it was made from, as far as that is known; in
    /// a project opened again, the one its retouch lies on. Failing that, the active layer.
    private func smoothedPhoto(of layer: ImageLayer) -> ImageLayer? {
        let layers = document?.layers ?? []
        if let id = RetouchSmoothingMemory.shared.photo(of: layer), let photo = layers.first(where: { $0.id == id }), Self.isPhoto(photo, in: layers) {
            return photo
        }
        if let smooth = layer.asset?.image, let photo = Self.photo(underRetouch: layer, in: layers),
           photo.asset?.image.width == smooth.width, photo.asset?.image.height == smooth.height { return photo }
        return activeLayer.flatMap { Self.isPhoto($0, in: layers) ? $0 : nil }
    }

    /// Smooths the photo again, as it is now and with `settings`, into the layer already there, as one undo step: its mask,
    /// opacity and place in the layers stay, and so does what the brush is on.
    @discardableResult
    func redoSkinSmoothing(_ settings: SkinSmoothingSettings) async -> Bool {
        guard canBuildPortraitRetouch else { return false }
        commitTransform()
        guard let document, let layer = skinSmoothingLayer else { return false }
        guard let photo = smoothedPhoto(of: layer).map(pixelEditingLayer(for:)), let source = healedPhoto(photo) else {
            brushError = String(localized: "Frequency separation and skin smoothing work from a layer with pixels. Select the photo’s layer and try again.")
            return false
        }
        isProjectBusy = true
        brushError = nil
        let made: Result<CGImage, Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let (image, deep) = try source.pixels()
                return try PortraitPixels.evened(image, deep: deep, faces: settings.radius == nil ? PortraitPixels.facePlaces(in: image) : [], settings: settings)
            }
        }.value
        isProjectBusy = false
        // The project may have moved on while the pixels were worked out.
        guard canEditLayers, let current = self.document, current.id == document.id,
              isStill(source, photo), let index = current.layers.firstIndex(where: { $0.id == layer.id }), current.layers[index].asset?.image === layer.asset?.image else {
            brushError = String(localized: "The photo changed while its retouch was being made. Try again.")
            return false
        }
        do {
            let pixels = try made.get(), name = current.layers[index].name
            var smoothed = Self.settled(current.layers[index], on: photo, madeUnlinked: false)
            smoothed.asset = pixels.bitsPerComponent > 8 ? try DeepLayer.asset(pixels, name: name)
                : ImportedImage(image: pixels, thumbnail: try PixelAdjust.thumbnail(of: pixels), name: name)
            finishOpacityEdit()
            beginEdit(String(localized: "Skin Smoothing"))
            self.document?.layers[index] = smoothed
            endEdit()
            RetouchSmoothingMemory.shared.remember(smoothed, settings, of: photo.id)
            return true
        } catch { brushError = error.localizedDescription; return false }
    }

    /// The layer `brush` paints on. For the smoothing the Set Up page's own, and without one the one Auto Portrait made.
    func retouchLayer(for brush: RetouchBrush) -> ImageLayer? {
        brush == .smoothing ? skinSmoothingLayer ?? retouchLayer(marked: brush.mark) : retouchLayer(marked: brush.mark)
    }

    /// The part of the retouch whose layer is the active one, with the Brush in hand, and whether it is on what is meant to
    /// be painted there rather than, say, the smoothed copy itself.
    var retouchBrush: (brush: RetouchBrush, isReady: Bool)? {
        guard tool == .brush, selectedLayerIDs.count <= 1, let id = activeLayerID,
              let brush = RetouchBrush.allCases.first(where: { retouchLayer(for: $0)?.id == id }) else { return nil }
        return (brush, isMaskSelected == brush.isOnMask)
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
