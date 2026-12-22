import AppKit

/// The document flattened for export: as it is, at 16 bits a channel when a layer has them, and in half floats when one
/// holds light brighter than white. Made once, whatever number of files comes of it.
nonisolated struct ExportRasters: Sendable {
    let raster: ExportRaster
    var deepRaster: ExportRaster?
    var hdrRaster: ExportRaster?
}

extension ImageExporter {
    /// The flattenings `settings` are made from.
    func rasters(_ snapshot: ProjectSnapshot, for settings: [ExportSettings]) throws -> ExportRasters {
        let deep = settings.contains { $0.format == .png && $0.sixteenBit } && snapshot.images.values.contains { $0.deep != nil }
        let hdr = settings.contains { $0.format == .exr } && snapshot.images.values.contains { $0.isHDR }
        return ExportRasters(raster: try render(snapshot), deepRaster: deep ? try render(snapshot, sixteenBit: true) : nil,
                             hdrRaster: hdr ? try render(snapshot, sixteenBit: true, hdr: true) : nil)
    }

    /// One export of the flattened document in the formats that hold a single picture, and how it looks read back.
    /// `cmyk`: the profile whose inks it's written in, for print.
    func file(_ settings: ExportSettings, from rasters: ExportRasters, cmyk: CMYKProfile? = nil) throws -> (data: Data, preview: CGImage) {
        try Task.checkCancellation()
        let source = settings.format == .exr ? rasters.hdrRaster ?? rasters.raster
            : settings.format == .png && settings.sixteenBit ? rasters.deepRaster ?? rasters.raster : rasters.raster
        let size = settings.size.pixels(width: source.image.width, height: source.image.height)
        var sized = try resized(source, width: size.width, height: size.height)
        sized.includesLocation = settings.includesLocation
        let matte = CGColor(srgbRed: settings.red, green: settings.green, blue: settings.blue, alpha: 1)
        switch settings.format {
        case .jpeg:
            let encoded = try jpeg(sized, options: settings.options, cmyk: cmyk)
            return (encoded.data, encoded.preview)
        case .webp: return try webp(sized, quality: settings.quality)
        case .heic: return try heic(sized, quality: settings.quality)
        case .tiff: return try tiffData(sized, cmyk: cmyk, matte: matte)
        case .png: return (try pngData(sized), sized.image)
        // Shown as everything is, brighter than white as white.
        case .exr: return (try exrData(sized), try DeepLayer.dithered(sized.image))
        case .pdf:
            let data = try pdfData(sized, background: matte, cmyk: cmyk)
            return (data, try cmyk.map { try CMYK.convert(sized.image, to: $0, over: matte) } ?? flattened(sized, over: matte))
        case .gif, .channelPack, .psd: throw ExportError.encode
        }
    }
}

/// What Export As was closed with: the files to write, and the folder they go to when there are several.
struct ExportRequest {
    struct Output {
        let settings: ExportSettings
        /// The file itself, when the dialog has made it already for its preview.
        var data: Data?
    }
    let outputs: [Output]
    var folder: ExportFolder?
}
