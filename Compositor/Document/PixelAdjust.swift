import AppKit
import CoreImage

/// Shared plumbing for whole-image adjustments: unmanaged Core Image rendering, selection
/// coverage on an image's own pixel grid, and blending a result back through a selection.
nonisolated enum PixelAdjust {
    /// No color management: pixel values pass through unchanged.
    static let ciContext = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    /// An 8-bit bitmap with standard (bottom-left) coordinates and top-down memory rows.
    static func bitmap(width: Int, height: Int, mask: Bool) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: mask ? width : width * 4,
            space: mask ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: mask ? CGImageAlphaInfo.none.rawValue
                             : CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw ExportError.render }
        context.interpolationQuality = .none
        return context
    }

    /// Selection coverage rasterized on the image's pixel grid (a fill, which is exact).
    static func coverage(_ selection: SelectionClip, width: Int, height: Int,
                         pixelToDocument: CGAffineTransform) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.concatenate(pixelToDocument.inverted())
        selection.apply(to: context)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(selection.rect)
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// coverage × adjusted + (1 − coverage) × original, in float without color conversion,
    /// so fully selected pixels stay exact and soft edges blend.
    /// `sixteenBit`: 16-bit images, blended at 16 bits (`DeepLayer`).
    static func blend(_ adjusted: CGImage, over original: CGImage, through selection: SelectionClip,
                      pixelToDocument: CGAffineTransform, isMask: Bool, sixteenBit: Bool = false) throws -> CGImage {
        let width = adjusted.width, height = adjusted.height
        let mask = try coverage(selection, width: width, height: height, pixelToDocument: pixelToDocument)
        let blended = CIImage(cgImage: adjusted).applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(cgImage: original),
            kCIInputMaskImageKey: CIImage(cgImage: mask)])
        if sixteenBit { return try DeepLayer.render(blended, width: width, height: height, hdr: DeepLayer.isHDR(adjusted)) }
        return try render(blended, width: width, height: height, isMask: isMask)
    }

    static func render(_ image: CIImage, width: Int, height: Int, isMask: Bool) throws -> CGImage {
        guard let result = ciContext.createCGImage(image, from: CGRect(x: 0, y: 0, width: width, height: height),
                format: isMask ? .L8 : .RGBA8,
                colorSpace: isMask ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!)
        else { throw ExportError.render }
        return result
    }

    /// A small preview for the Layers panel, matching imported thumbnails.
    static func thumbnail(of image: CGImage) throws -> CGImage {
        func shrunk(_ image: CGImage, to side: CGFloat, smooth: Bool) throws -> CGImage {
            let factor = min(1, side / CGFloat(max(image.width, image.height)))
            guard factor < 1 || !smooth else { return image }
            let width = max(1, Int(CGFloat(image.width) * factor)), height = max(1, Int(CGFloat(image.height) * factor))
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            if smooth {
                context.translateBy(x: 0, y: CGFloat(height))
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            } else {
                BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
            }
            guard let result = context.makeImage() else { throw ExportError.render }
            return result
        }
        // Pixels picked one in so many leave hair and grain speckled: some for each pixel of the preview, and those averaged.
        // Averaging the whole of a large photo would hold up every stroke.
        return try shrunk(shrunk(image, to: 96 * 4, smooth: false), to: 96, smooth: true)
    }
}
