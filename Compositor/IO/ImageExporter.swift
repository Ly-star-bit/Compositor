import Accelerate
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ExportError: LocalizedError {
    case tooLarge, render, encode, webPTooLarge
    var errorDescription: String? {
        switch self {
        case .webPTooLarge: String(localized: "WebP images can be up to 16,383 pixels on a side. Export a smaller size.")
        case .tooLarge: String(localized: "Image export supports canvases up to \(DocumentLimits.maxSurfaceMegapixels) megapixels and \(DocumentLimits.maxSide.formatted()) pixels per side.")
        case .render: String(localized: "The canvas could not be rendered. Try a smaller canvas.")
        case .encode: String(localized: "The image could not be encoded.")
        }
    }
}

actor ImageExporter {
    static let shared = ImageExporter()

    /// `sixteenBit`: flattened at 16 bits a channel, drawing 16-bit layers from their 16-bit pixels (`DeepLayer`),
    /// for a 16-bit PNG. Layers, clipping stacks and adjustment layers come through at full precision; effects and
    /// blend modes that need their own surface pass through 8 bits on the way.
    /// `hdr` (with `sixteenBit`): flattened in half floats instead, keeping HDR layers' light brighter than white, for an
    /// EXR. Without it that light is cut off at white once the adjustments over it have worked on it, as on the canvas.
    func render(_ snapshot: ProjectSnapshot, sixteenBit: Bool = false, hdr: Bool = false) throws -> ExportRaster {
        let width = snapshot.manifest.width, height = snapshot.manifest.height
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height),
              width * height <= DocumentLimits.maxSurfacePixels else { throw ExportError.tooLarge }
        return ExportRaster(image: hdr ? try SnapshotCompositor.composite(snapshot, sixteenBit: sixteenBit, hdr: true)
                                : try SnapshotCompositor.shown(snapshot, sixteenBit: sixteenBit),
                            resolution: snapshot.manifest.resolution ?? 72, photo: snapshot.manifest.photo)
    }

    /// The Space-bar preview, saved in the project's QuickLook folder: the flattened image on white, a JPEG up to
    /// 1,024 px on the long side, about 100–200 KB. A canvas too large to flatten on every save is shrunk first.
    /// Editing goes on while a project is saved, so half the cores are left to it: with all of them taken, a stroke stuttered.
    func quickLookImages(_ snapshot: ProjectSnapshot) async -> QuickLookImages? {
        guard snapshot.manifest.width * snapshot.manifest.height <= 50_000_000 else { return await smallQuickLookImages(snapshot) }
        guard let image = try? SnapshotCompositor.shown(snapshot, cores: ProcessInfo.processInfo.activeProcessorCount / 2),
              let preview = try? scaledJPEG(image, longSide: 1024) else { return nil }
        return QuickLookImages(preview: preview)
    }

    func scaledJPEG(_ image: CGImage, longSide: CGFloat) throws -> Data {
        let scale = min(1, longSide / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded())), height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        return try autoreleasepool {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw ExportError.render }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.interpolationQuality = .high
            context.draw(image, in: bounds)
            guard let flattened = context.makeImage() else { throw ExportError.render }
            return try encode(flattened, type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        }
    }

    func pngData(_ snapshot: ProjectSnapshot) throws -> Data {
        try pngData(render(snapshot))
    }

    func automationPreview(_ snapshot: ProjectSnapshot) throws -> Data {
        let image = try render(snapshot).image
        let scale = min(1, 960 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int(CGFloat(image.width) * scale))
        let height = max(1, Int(CGFloat(image.height) * scale))
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let preview = context.makeImage() else { throw ExportError.render }
        return try encode(preview, type: .png)
    }

    /// The document as a layered Photoshop file (see `PSDWriter`), and its flattened picture for the preview. 16 bits a
    /// channel when a layer is.
    func psdData(_ snapshot: ProjectSnapshot, keepsAdjustments: Bool = true) throws -> (data: Data, preview: CGImage) {
        let sixteenBit = snapshot.images.values.contains { $0.deep != nil }
        let composite = try render(snapshot, sixteenBit: sixteenBit)
        // The preview first, while the file isn't there yet: making it takes a few copies of the picture for a moment.
        let preview = sixteenBit ? try DeepLayer.dithered(composite.image) : composite.image
        let data = try PSDWriter.write(snapshot, composite: composite.image, sixteenBit: sixteenBit, keepsAdjustments: keepsAdjustments)
        return (data, preview)
    }

    /// Export Layers as PNGs: the layer `id` on its own, as it looks in the document, trimmed to its pixels. Nil when it
    /// has none, as an adjustment layer or an empty one.
    func layerPNGData(_ snapshot: ProjectSnapshot, layer id: UUID) throws -> Data? {
        let raster = try render(Self.isolating(id, in: snapshot))
        guard let trimmed = ImageTrim.trimImage(raster.image, options: TrimOptions()) else { return nil }
        return try pngData(ExportRaster(image: trimmed, resolution: raster.resolution))
    }

    /// `snapshot` with only the layer `id` showing: it, shown even if it's hidden; what's inside it, if it's a folder, and
    /// the layers clipped to it, each as shown or hidden as it is; and the folders it's in, so their opacity and masks
    /// still apply. Everything else is hidden.
    static func isolating(_ id: UUID, in snapshot: ProjectSnapshot) -> ProjectSnapshot {
        var manifest = snapshot.manifest
        let parents = Dictionary(uniqueKeysWithValues: manifest.layers.map { ($0.id, $0.parentID) })
        var folders: Set<UUID> = []
        var parent = parents[id] ?? nil
        while let folder = parent, folders.insert(folder).inserted { parent = parents[folder] ?? nil }
        func isInside(_ layer: UUID) -> Bool {
            var seen: Set<UUID> = []
            var parent = parents[layer] ?? nil
            while let folder = parent, seen.insert(folder).inserted {
                if folder == id { return true }
                parent = parents[folder] ?? nil
            }
            return false
        }
        let kept = Set(manifest.layers.map(\.id).filter { $0 == id || isInside($0) })
        for index in manifest.layers.indices {
            let layer = manifest.layers[index]
            if layer.id == id || folders.contains(layer.id) { manifest.layers[index].isVisible = true }
            else if !kept.contains(layer.id) && !(layer.maskSourceID.map(kept.contains) ?? false) {
                manifest.layers[index].isVisible = false
            }
        }
        return ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: snapshot.masks, animations: snapshot.animations)
    }

    /// The flattened canvas as a TIFF, compressed losslessly: transparency kept in RGB, or with `cmyk`, in that profile's
    /// inks over `matte`, the profile embedded, as print shops take it.
    func tiffData(_ raster: ExportRaster, cmyk: CMYKProfile? = nil, matte: CGColor = CGColor(gray: 1, alpha: 1)) throws -> (data: Data, preview: CGImage) {
        try Task.checkCancellation()
        let image = try cmyk.map { try CMYK.convert(raster.image, to: $0, over: matte) } ?? raster.image
        var properties = raster.properties
        var tiff = properties[kCGImagePropertyTIFFDictionary] as? [String: Any] ?? [:]
        tiff[kCGImagePropertyTIFFCompression as String] = 5 // LZW
        properties[kCGImagePropertyTIFFDictionary] = tiff
        let data = try encode(image, type: .tiff, properties: properties as CFDictionary)
        return (data, image)
    }

    /// An HDR flattening (`render(_:sixteenBit:hdr:)`) as OpenEXR, highlights kept.
    func exrData(_ raster: ExportRaster) throws -> Data {
        try encode(raster.image, type: .openEXR, properties: [
            kCGImagePropertyDPIWidth: raster.resolution, kCGImagePropertyDPIHeight: raster.resolution
        ] as CFDictionary)
    }

    func pngData(_ raster: ExportRaster) throws -> Data {
        try encode(raster.image, type: .png, properties: raster.properties as CFDictionary)
    }

    /// As HEIC, by macOS's own encoder, transparency kept. The preview is the file read back, so the dialog shows its artifacts.
    func heic(_ raster: ExportRaster, quality: Double) throws -> (data: Data, preview: CGImage) {
        try Task.checkCancellation()
        var properties = raster.properties
        properties[kCGImageDestinationLossyCompressionQuality] = min(1, max(0, quality))
        let data = try encode(raster.image, type: .heic, properties: properties as CFDictionary)
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let preview = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw ExportError.encode }
        return (data, preview)
    }
    /// Not every Mac can write HEIC.
    static let writesHEIC = (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(UTType.heic.identifier) == true

    /// The flattened canvas at another size, for Export As: resampled at high quality, keeping its resolution, so a
    /// smaller copy is a smaller print too.
    func resized(_ raster: ExportRaster, width: Int, height: Int) throws -> ExportRaster {
        guard width != raster.image.width || height != raster.image.height else { return raster }
        guard (1...DocumentLimits.maxSide).contains(width), (1...DocumentLimits.maxSide).contains(height),
              width * height <= DocumentLimits.maxSurfacePixels else { throw ExportError.tooLarge }
        try Task.checkCancellation()
        return try autoreleasepool {
            let context = try Self.context(like: raster.image, width: width, height: height)
            context.interpolationQuality = .high
            context.draw(raster.image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let image = context.makeImage() else { throw ExportError.render }
            var resized = raster
            resized.image = image
            return resized
        }
    }

    /// An empty picture to draw a flattening into again: a 16-bit one stays 16-bit, an HDR one HDR.
    nonisolated static func context(like image: CGImage, width: Int, height: Int) throws -> CGContext {
        let deep = image.bitsPerComponent > 8, hdr = DeepLayer.isHDR(image)
        guard let space = hdr ? DeepLayer.hdrSpace : CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: deep ? 16 : 8,
                                      bytesPerRow: width * (deep ? 8 : 4), space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                          | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
                                          | (hdr ? CGBitmapInfo.floatComponents.rawValue : 0)) else { throw ExportError.render }
        return context
    }

    private func encode(_ image: CGImage, type: UTType, properties: CFDictionary? = nil) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw ExportError.encode
        }
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw ExportError.encode }
        return data as Data
    }

    /// `cmyk`: in that profile's inks, for print, the profile embedded.
    func jpeg(_ raster: ExportRaster, options: JPEGOptions, cmyk: CMYKProfile? = nil) throws -> JPEGResult {
        try Task.checkCancellation()
        return try autoreleasepool {
            let picture = try jpegPicture(raster, options: options, cmyk: cmyk)
            try Task.checkCancellation()
            let data = try jpegData(picture, quality: options.quality)
            try Task.checkCancellation()
            return JPEGResult(data: data, preview: try Self.readBack(data, longSide: max(raster.image.width, raster.image.height)))
        }
    }
    /// What a JPEG is made from at any quality: the picture over the background, in the printer's inks if it's for one.
    func jpegPicture(_ raster: ExportRaster, options: JPEGOptions, cmyk: CMYKProfile?) throws -> ExportRaster {
        let image = raster.image
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportError.render }
        let matte = CGColor(colorSpace: context.colorSpace!, components: [options.red, options.green, options.blue, 1])!
        context.setFillColor(matte)
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard var flattened = context.makeImage() else { throw ExportError.render }
        if let cmyk { flattened = try CMYK.convert(flattened, to: cmyk, over: matte) }
        var picture = raster
        picture.image = flattened
        return picture
    }
    func jpegData(_ picture: ExportRaster, quality: Double) throws -> Data {
        var properties = picture.properties
        properties[kCGImageDestinationLossyCompressionQuality] = min(1, max(0, quality))
        return try encode(picture.image, type: .jpeg, properties: properties as CFDictionary)
    }
    /// A JPEG or WebP file as it decodes, for the dialog. `longSide`: the picture's own.
    static func readBack(_ data: Data, longSide: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ExportError.encode }
        let isWebP = CGImageSourceGetType(source) as String? == UTType.webP.identifier
        guard let preview = isWebP ? CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                : CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    // Full size, so the dialog's 100% view shows the real artifacts; capped to keep memory in bounds.
                    kCGImageSourceThumbnailMaxPixelSize: min(longSide, 8192),
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { throw ExportError.encode }
        return preview
    }

    /// As WebP (libwebp's encoder), transparency kept: lossy at `quality` below 1, lossless at 1. WebP holds no
    /// resolution, so none is written. The preview is the file read back, so the dialog shows its artifacts.
    func webp(_ raster: ExportRaster, quality: Double) throws -> (data: Data, preview: CGImage) {
        try Task.checkCancellation()
        let data = try autoreleasepool { try webpData(webpPixels(raster), quality: quality) }
        try Task.checkCancellation()
        return (data, try Self.readBack(data, longSide: max(raster.image.width, raster.image.height)))
    }
    /// What a WebP is made from at any quality: straight color, as WebP takes it.
    nonisolated struct WebPPixels {
        let bytes: [UInt8]
        let width: Int
        let height: Int
        let photo: [CFString: Any]
    }
    func webpPixels(_ raster: ExportRaster) throws -> WebPPixels {
        let image = raster.image, width = image.width, height = image.height
        guard width <= Int(WEBP_MAX_DIMENSION), height <= Int(WEBP_MAX_DIMENSION) else { throw ExportError.webPTooLarge }
        let rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: rowBytes, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ExportError.render }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            // WebP takes straight color, Core Graphics draws premultiplied.
            var buffer = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: rowBytes)
            guard vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags)) == kvImageNoError else {
                throw ExportError.render
            }
        }
        return WebPPixels(bytes: pixels, width: width, height: height, photo: raster.photoProperties)
    }
    func webpData(_ pixels: WebPPixels, quality: Double) throws -> Data {
        try Task.checkCancellation()
        let width = pixels.width, height = pixels.height, rowBytes = width * 4
        var output: UnsafeMutablePointer<UInt8>?
        let size = pixels.bytes.withUnsafeBufferPointer { bytes in
            quality >= 1
                ? WebPEncodeLosslessRGBA(bytes.baseAddress, Int32(width), Int32(height), Int32(rowBytes), &output)
                : WebPEncodeRGBA(bytes.baseAddress, Int32(width), Int32(height), Int32(rowBytes),
                                 Float(min(1, max(0, quality)) * 100), &output)
        }
        defer { WebPFree(output) }
        guard size > 0, let output else { throw ExportError.encode }
        return WebPMetadata.adding(pixels.photo, to: Data(bytes: output, count: size), width: width, height: height)
    }

    /// The picture over a solid color, as a page with that background shows it.
    func flattened(_ raster: ExportRaster, over background: CGColor) throws -> CGImage {
        let image = raster.image
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ExportError.render }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(background)
        context.fill(bounds)
        context.draw(image, in: bounds)
        guard let flattened = context.makeImage() else { throw ExportError.render }
        return flattened
    }

    func exportPNG(_ snapshot: ProjectSnapshot, to url: URL) throws {
        let data = try pngData(snapshot)
        try write(data, to: url)
    }

    /// One page the document's printed size (its pixels at its resolution), holding the flattened canvas at full
    /// resolution. Core Graphics keeps the pixels lossless, and transparency stays transparent, as in a PNG.
    func pdfData(_ snapshot: ProjectSnapshot) throws -> Data {
        try pdfData(render(snapshot))
    }

    /// `background` fills the page under the picture; nil leaves it clear, as a viewer then shows its own paper.
    /// `cmyk`: the picture in that profile's inks, over `background` (or white paper), for print.
    func pdfData(_ raster: ExportRaster, background: CGColor? = nil, cmyk: CMYKProfile? = nil) throws -> Data {
        let pointsPerPixel = 72 / (raster.resolution > 0 ? raster.resolution : 72)
        var page = CGRect(x: 0, y: 0, width: CGFloat(raster.image.width) * pointsPerPixel,
                          height: CGFloat(raster.image.height) * pointsPerPixel)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw ExportError.encode }
        context.beginPDFPage(nil)
        if let background {
            context.setFillColor(background)
            context.fill(page)
        }
        if let cmyk {
            context.draw(try CMYK.convert(raster.image, to: cmyk, over: background ?? CGColor(gray: 1, alpha: 1)), in: page)
        } else {
            context.draw(raster.image, in: page)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    func exportPDF(_ snapshot: ProjectSnapshot, to url: URL) throws {
        let data = try pdfData(snapshot)
        try write(data, to: url)
    }

    func write(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { target in
            do { try data.write(to: target, options: .atomic) }
            catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }
}

nonisolated struct QuickLookImages: Sendable {
    let preview: Data
}
nonisolated struct ExportRaster: @unchecked Sendable {
    var image: CGImage
    var resolution: Double = 72
    /// What the camera and the photographer recorded for the document's photo, for the formats with a place for it.
    var photo: PhotoMetadata? = nil
    /// Where it was taken goes along too: only when an export asks for it.
    var includesLocation = false

    var photoProperties: [CFString: Any] { photo?.properties(location: includesLocation) ?? [:] }
    /// What ImageIO writes with the picture.
    var properties: [CFString: Any] {
        photoProperties.merging([kCGImagePropertyDPIWidth: resolution, kCGImagePropertyDPIHeight: resolution]) { $1 }
    }
}
nonisolated struct JPEGOptions: Equatable, Sendable {
    var quality: Double = 0.85
    var red: CGFloat = 1
    var green: CGFloat = 1
    var blue: CGFloat = 1
}
nonisolated struct JPEGResult: @unchecked Sendable {
    let data: Data
    let preview: CGImage
}
