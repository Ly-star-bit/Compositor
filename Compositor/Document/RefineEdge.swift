import CoreGraphics
import CoreImage
import Foundation

/// Select › Select and Mask's sliders.
nonisolated struct RefineEdgeSettings: Equatable, Sendable {
    static let radiusRange: ClosedRange<Double> = 0...250
    static let percent: ClosedRange<Double> = 0...100
    static let featherRange: ClosedRange<Double> = 0...250
    static let shiftRange: ClosedRange<Double> = -100...100
    /// Edge Detection: how far from the mask's edge hair and fur are looked for, in the layer's pixels; 0 leaves the edge.
    var radius = 0.0
    var smooth = 0.0
    var feather = 0.0
    var contrast = 0.0
    /// Negative draws the edge in, positive lets it out, in percent.
    var shiftEdge = 0.0
    var decontaminates = false
    var decontaminateAmount = 100.0

    /// The radius a picture's edge starts at: hair takes up about as much of a small one as of a large one.
    static func radius(forWidth width: Int, height: Int) -> Double {
        min(100, max(3, (Double(max(width, height)) / 40).rounded()))
    }
}

/// The pixel work of Select and Mask, off the main thread: the edge found by color (`matte_refine`), then the mask
/// smoothed, feathered, sharpened and shifted, and the old backdrop's color taken out of what is half shown.
nonisolated enum RefineEdge {
    /// `mask` with its edge worked out anew within `radius` pixels of it, from the colors of `image`; both the same size.
    static func matte(image: CGImage, mask: CGImage, radius: Double) throws -> CGImage {
        let width = image.width, height = image.height
        let pixels = try BrushRaster.copy(image), old = try grays(mask, width: width, height: height)
        let new = try BrushRaster.context(width: width, height: height, mask: true)
        guard let source = pixels.data, let from = old.data, let to = new.data, old.bytesPerRow == width, new.bytesPerRow == width else {
            throw ExportError.render
        }
        let status = withExtendedLifetime((pixels, old, new)) {
            matte_refine(source.assumingMemoryBound(to: UInt8.self), pixels.bytesPerRow, from.assumingMemoryBound(to: UInt8.self),
                         width, height, Float(radius), to.assumingMemoryBound(to: UInt8.self))
        }
        guard status == 0, let result = new.makeImage() else { throw ExportError.render }
        return result
    }

    private static func grays(_ mask: CGImage, width: Int, height: Int) throws -> CGContext {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        BrushRaster.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
        return context
    }

    /// `image` with the old backdrop's color taken out where `matte` shows it only partly, and for as far beyond as the
    /// sliders may let the edge out. `scale`: the size `image` is of the layer.
    static func decontaminated(_ image: CGImage, matte: CGImage, settings: RefineEdgeSettings, scale: Double = 1) throws -> CGImage {
        let width = image.width, height = image.height
        let pixels = try BrushRaster.copy(image), mask = try grays(matte, width: width, height: height)
        let clean = try BrushRaster.context(width: width, height: height, mask: false)
        guard let source = pixels.data, let shares = mask.data, let to = clean.data, mask.bytesPerRow == width else { throw ExportError.render }
        let beyond = (4 + settings.feather * 1.5 + settings.smooth * 0.08) * scale
        let status = withExtendedLifetime((pixels, mask, clean)) {
            matte_decontaminate(source.assumingMemoryBound(to: UInt8.self), pixels.bytesPerRow, shares.assumingMemoryBound(to: UInt8.self),
                                width, height, Float(beyond), Float(settings.decontaminateAmount / 100),
                                to.assumingMemoryBound(to: UInt8.self), clean.bytesPerRow)
        }
        guard status == 0, let result = clean.makeImage() else { throw ExportError.render }
        return result
    }

    /// The sliders under Edge Detection, on a `matte` that is `scale` times the layer's size, drawn at `width` × `height`.
    static func adjusted(_ matte: CGImage, settings: RefineEdgeSettings, scale: Double = 1, width: Int, height: Int) throws -> CGImage {
        let extent = CGRect(x: 0, y: 0, width: matte.width, height: matte.height)
        var image = CIImage(cgImage: matte)
        func blurred(_ image: CIImage, _ sigma: Double) -> CIImage {
            image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
        }
        if settings.smooth > 0 {
            // A blur rounds the outline's corners off, and steepening it again keeps it as sharp as it was.
            let sigma = max(0.3, settings.smooth * 0.08 * scale)
            image = steepened(blurred(image, sigma), by: max(1, 1.5 * sigma))
        }
        // As a selection's feather.
        if settings.feather > 0 { image = blurred(image, settings.feather / 2 * scale) }
        if settings.contrast > 0 { image = steepened(image, by: 1 / max(0.02, 1 - settings.contrast / 100 * 0.98)) }
        if settings.shiftEdge != 0 {
            // Half-shown pixels go first, so strands thin out or thicken; the blur, stronger the farther the edge is to
            // move, gives a hard edge a slope to move along too.
            let amount = abs(settings.shiftEdge) / 100, cut = 0.8 * amount
            image = image.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: blurred(image, (1 + 3 * amount) * scale), kCIInputTimeKey: amount,
            ])
            image = leveled(image, slope: 1 / (1 - cut), offset: settings.shiftEdge < 0 ? -cut / (1 - cut) : 0)
        }
        if width != matte.width || height != matte.height {
            image = image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: CGFloat(width) / extent.width, y: CGFloat(height) / extent.height))
        }
        return try PixelAdjust.render(image, width: width, height: height, isMask: true)
    }

    /// The grays about the middle pulled apart.
    private static func steepened(_ image: CIImage, by slope: Double) -> CIImage { leveled(image, slope: slope, offset: (1 - slope) / 2) }

    private static func leveled(_ image: CIImage, slope: Double, offset: Double) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: slope, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: slope, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: slope, w: 0),
            "inputBiasVector": CIVector(x: offset, y: offset, z: offset, w: 0),
        ]).applyingFilter("CIColorClamp")
    }

    /// What `mask` hides, shown, and the other way about.
    static func inverted(_ mask: CGImage) throws -> CGImage {
        let hidden = try PixelAdjust.render(CIImage(cgImage: mask).applyingFilter("CIColorInvert"), width: mask.width, height: mask.height, isMask: true)
        // Drawn here, off the main thread, rather than when it is first shown.
        guard let result = try grays(hidden, width: mask.width, height: mask.height).makeImage() else { throw ExportError.render }
        return result
    }

    /// `image` no larger than `limit` on its longest side, and how much of its size that is.
    static func reduced(_ image: CGImage, limit: CGFloat, isMask: Bool) throws -> CGImage {
        let factor = min(1, limit / CGFloat(max(image.width, image.height)))
        guard factor < 1 else { return image }
        let width = max(1, Int((CGFloat(image.width) * factor).rounded())), height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        let context = try BrushRaster.context(width: width, height: height, mask: isMask)
        context.interpolationQuality = .high
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if isMask { LayerMask.drawSmooth(image, in: bounds, context: context) } else {
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: bounds)
        }
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }
}
