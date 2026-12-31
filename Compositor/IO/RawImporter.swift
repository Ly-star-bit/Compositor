import CoreImage
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// What a camera recorded, before anyone decided how it should look. The file holds one value per
/// photosite at 12–14 bits; every choice a JPEG has already baked in — exposure, white balance,
/// contrast — is still open. Compositor's layers are 8-bit, so that latitude has to be spent at
/// import: these are the controls for spending it deliberately rather than accepting a default.
nonisolated struct RawDevelopSettings: Equatable, Sendable {
    /// Stops of exposure, either side of what the camera recorded.
    var exposure: Float = 0
    /// White balance in Kelvin, starting from the camera's own reading.
    var temperature: Float = 5000
    /// Green–magenta balance, starting from the camera's own reading.
    var tint: Float = 0
    /// Apple's tone curve: 1 is its full interpretation, 0 leaves the image flat and neutral.
    var boost: Float = 1
    /// Luminance noise reduction, 0–1, starting where the system's RAW engine starts for this camera.
    var noiseReduction: Float = 0
    /// The lens's distortion and vignetting taken out, from the profile in the file, where it has one.
    var lensCorrection = false
    /// Detail brought back in highlights the camera only partly clipped (one or two channels blown).
    var highlightRecovery = false
    /// What the camera's own preview shows differently from the decoder's starting point: exposure in stops and a
    /// shift of tint, worked out from the file's embedded preview and added when the file is developed, so its first
    /// look matches the camera's.
    var previewExposure: Float = 0
    var previewTintOffset: Float = 0
    /// The camera's tones and colors where they differ from the decoder's, from the same preview.
    var previewLook: RawCameraLook?
    /// Whether those three are used: without them the photo is as the system's decoder has it, whatever the camera's
    /// preview shows.
    var matchesPreview = true
    /// What the camera itself chose, so Reset has somewhere to go back to.
    var asShotTemperature: Float = 5000
    var asShotTint: Float = 0
    var asShotNoiseReduction: Float = 0
    var asShotLensCorrection = false
    var asShotHighlightRecovery = false
    /// Which of those this file's camera allows; the others stay as they are.
    var supportsNoiseReduction = false
    var supportsLensCorrection = false
    var supportsHighlightRecovery = false

    var isAsShot: Bool {
        exposure == 0 && boost == 1 && temperature == asShotTemperature && tint == asShotTint
            && noiseReduction == asShotNoiseReduction && lensCorrection == asShotLensCorrection
            && highlightRecovery == asShotHighlightRecovery
    }
    mutating func reset() {
        exposure = 0
        boost = 1
        temperature = asShotTemperature
        tint = asShotTint
        noiseReduction = asShotNoiseReduction
        lensCorrection = asShotLensCorrection
        highlightRecovery = asShotHighlightRecovery
    }

    /// These settings for another photo, which came out of its camera as `asShot`. What was left as this photo's camera
    /// had it stays as the other's had it (its white balance, its noise reduction), and so does what its file doesn't
    /// offer; the lens profile is in each file, so a correction turned on here is each lens's own.
    func onAnotherPhoto(_ asShot: RawDevelopSettings) -> RawDevelopSettings {
        var result = asShot
        result.exposure = exposure
        result.boost = boost
        result.matchesPreview = matchesPreview
        if temperature != asShotTemperature || tint != asShotTint {
            result.temperature = temperature
            result.tint = tint
        }
        if noiseReduction != asShotNoiseReduction, asShot.supportsNoiseReduction { result.noiseReduction = noiseReduction }
        if lensCorrection != asShotLensCorrection, asShot.supportsLensCorrection { result.lensCorrection = lensCorrection }
        if highlightRecovery != asShotHighlightRecovery, asShot.supportsHighlightRecovery { result.highlightRecovery = highlightRecovery }
        return result
    }
}

/// The RAW files of one opening or import: how many are still to come after the one whose sheet is up, and the settings
/// to develop them with once the sheet was told to use them for the rest.
@MainActor final class RawSeries {
    private(set) var waiting: Int
    var settings: RawDevelopSettings?

    init(_ urls: [URL]) {
        waiting = urls.reduce(0) { count, url in
            count + (ImageFolder.matches(url) ? ImageFolder.images(in: url) : [url]).count(where: RawImporter.matches)
        }
    }
    /// The next of them has its turn.
    func reach() { waiting = max(0, waiting - 1) }
}

nonisolated enum RawImporter {
    /// One context for every develop: building a CIContext allocates GPU resources, and the sheet
    /// develops again on each slider move. Half-float in linear light throughout, named rather than left to
    /// Core Image's defaults, so nothing is rounded before the final 8-bit pixels.
    private static let context = CIContext(options: [
        .useSoftwareRenderer: false,
        .workingFormat: CIFormat.RGBAh,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
    ])

    /// Developing a RAW is seconds of work, so only one runs at a time and the caller waits its
    /// turn. Without this a dragged slider starts a render per pixel moved and they all pile up.
    ///
    /// The preview keeps its filter between renders, which is what makes the sliders feel live:
    /// building a new CIRAWFilter decodes the file again (about 1.5s here), while changing exposure
    /// or white balance on one that already exists costs nothing measurable.
    actor Queue {
        static let shared = Queue()
        private var cached: (url: URL, limit: CGFloat, filter: CIRAWFilter)?
        /// The layer the sheet's file makes if it's imported as it was first shown, made while the person looks at it.
        private var prepared: (url: URL, settings: RawDevelopSettings, layer: Task<ImportedImage?, Never>)?
        /// The sheet's file as shot, with what its embedded preview shows differently.
        private var measured: (url: URL, asShot: RawDevelopSettings?)?

        /// Off the main thread, as `asShot` is: each is quick, but the first after launch loads the system's RAW engine.
        func pixelSize(_ url: URL) -> (width: Int, height: Int)? { RawImporter.pixelSize(url) }
        func asShot(_ url: URL) -> RawDevelopSettings? { RawImporter.asShot(url) }
        /// The same without the match to the camera's preview, which takes renders of its own: enough for the sheet to
        /// open with. `calibrated` adds the match.
        func starting(_ url: URL) -> RawDevelopSettings? { CIRAWFilter(imageURL: url).map(RawImporter.starting) }
        func cameraPreview(_ url: URL, limit: CGFloat) -> CGImage? { RawImporter.cameraPreview(url, limit: limit) }

        /// `settings` with the match to the camera's preview, worked out once for the sheet's file, unless they do without.
        func calibrated(_ settings: RawDevelopSettings, for url: URL) -> RawDevelopSettings {
            guard settings.matchesPreview else { return settings }
            if measured?.url != url { measured = (url, RawImporter.asShot(url)) }
            guard let asShot = measured?.asShot else { return settings }
            var result = settings
            result.previewExposure = asShot.previewExposure
            result.previewTintOffset = asShot.previewTintOffset
            result.previewLook = asShot.previewLook
            return result
        }

        /// Starts on the layer for `url` before it's asked for. Only while its copies fit easily in memory.
        func prepare(_ url: URL, settings: RawDevelopSettings) {
            guard prepared?.url != url || prepared?.settings != settings,
                  let size = RawImporter.pixelSize(url), RawImporter.canPrepare(pixels: size.width * size.height) else { return }
            prepared = (url, settings, Task.detached(priority: .userInitiated) { try? RawImporter.layer(url, settings: settings) })
        }

        /// The developed RAW as a 16-bit layer: the one prepared, when it was made with these very settings.
        func layer(_ url: URL, settings: RawDevelopSettings) async throws -> ImportedImage {
            let ready = prepared
            prepared = nil
            if let ready, ready.url == url, ready.settings == settings, let layer = await ready.layer.value { return layer }
            return try RawImporter.layer(url, settings: settings)
        }

        /// The preview the sheet shows, no longer than `limit` on its long side.
        func develop(_ url: URL, settings: RawDevelopSettings, limit: CGFloat) -> CGImage? {
            let filter: CIRAWFilter
            if let cached, cached.url == url, cached.limit == limit {
                filter = cached.filter
            } else {
                guard let made = CIRAWFilter(imageURL: url) else { return nil }
                let longest = max(made.nativeSize.width, made.nativeSize.height)
                if longest > limit {
                    made.scaleFactor = Float(limit / longest)
                    made.isDraftModeEnabled = true
                }
                cached = (url, limit, made)
                filter = made
            }
            return RawImporter.render(filter, settings: settings)
        }

        /// Lets go of what's held for `url` when its sheet closes. The next file's may be here already.
        func release(_ url: URL) {
            if cached?.url == url { cached = nil }
            if prepared?.url == url { prepared = nil }
            if measured?.url == url { measured = nil }
        }
    }

    /// Every camera RAW the system can develop — 30 formats, from Canon and Nikon to DNG — rather
    /// than a list of vendors that would need extending with each new camera.
    static func matches(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .rawImage)
    }

    /// The camera's own white balance and the engine's own starting points for this camera, which is where the
    /// controls start, matched to the camera's preview.
    static func asShot(_ url: URL) -> RawDevelopSettings? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        var settings = starting(filter)
        if let preview = filter.previewImage,
           let correction = RawPreviewCalibration.fit(filter, to: preview, settings: settings, context: context) {
            settings.previewExposure = correction.exposure
            settings.previewTintOffset = correction.tintOffset
            settings.previewLook = correction.look
        }
        return settings
    }

    /// Where the controls start, as the file and the engine have it.
    fileprivate static func starting(_ filter: CIRAWFilter) -> RawDevelopSettings {
        var settings = RawDevelopSettings(temperature: filter.neutralTemperature, tint: filter.neutralTint)
        settings.noiseReduction = filter.isLuminanceNoiseReductionSupported ? filter.luminanceNoiseReductionAmount : 0
        settings.lensCorrection = filter.isLensCorrectionSupported && filter.isLensCorrectionEnabled
        settings.highlightRecovery = filter.isHighlightRecoverySupported && filter.isHighlightRecoveryEnabled
        settings.asShotTemperature = settings.temperature
        settings.asShotTint = settings.tint
        settings.asShotNoiseReduction = settings.noiseReduction
        settings.asShotLensCorrection = settings.lensCorrection
        settings.asShotHighlightRecovery = settings.highlightRecovery
        settings.supportsNoiseReduction = filter.isLuminanceNoiseReductionSupported
        settings.supportsLensCorrection = filter.isLensCorrectionSupported
        settings.supportsHighlightRecovery = filter.isHighlightRecoverySupported
        return settings
    }

    /// The camera's own picture from the file, no longer than `limit` on its long side, to look at while the RAW is
    /// developed. Nil when the file has only a thumbnail.
    static func cameraPreview(_ url: URL, limit: CGFloat) -> CGImage? {
        guard let filter = CIRAWFilter(imageURL: url), let image = filter.previewImage?.oriented(filter.orientation) else { return nil }
        let longest = max(image.extent.width, image.extent.height)
        guard longest >= 320 else { return nil }
        let scale = min(1, limit / longest)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(scaled, from: scaled.extent.integral, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    /// Whether a layer of `pixels` may be made ahead of time: at 12 bytes a pixel, within a sixteenth of the memory there
    /// is (89 megapixels on a Mac with 16 GB).
    static func canPrepare(pixels: Int, memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        pixels <= Int(memory / 16) / 12
    }

    /// The full frame at `settings` as a 16-bit layer, so a RAW's latitude stays for later Levels, Curves and Camera Raw
    /// (`DeepLayer`), named for its file.
    static func layer(_ url: URL, settings: RawDevelopSettings) throws -> ImportedImage {
        try autoreleasepool {
            try DeepLayer.asset(develop(url, settings: settings, sixteenBit: true), name: url.deletingPathExtension().lastPathComponent)
        }
    }

    /// The developed image. `limit` caps the long edge for the preview the sheet shows while the
    /// sliders move; the import itself passes nil and gets the full frame.
    static func develop(_ url: URL, settings: RawDevelopSettings, limit: CGFloat? = nil, sixteenBit: Bool = false) throws -> CGImage {
        guard let filter = CIRAWFilter(imageURL: url) else { throw ImageImportError.unreadable }
        if let limit {
            let size = filter.nativeSize
            let longest = max(size.width, size.height)
            if longest > limit {
                filter.scaleFactor = Float(limit / longest)
                filter.isDraftModeEnabled = true
            }
        }
        guard let image = render(filter, settings: settings, sixteenBit: sixteenBit) else { throw ImageImportError.unreadable }
        return image
    }

    /// Applies the settings to a filter that already holds the decoded frame, and reads the pixels out.
    fileprivate static func render(_ filter: CIRAWFilter, settings: RawDevelopSettings, sixteenBit: Bool = false) -> CGImage? {
        let matches = settings.matchesPreview
        filter.exposure = settings.exposure + (matches ? settings.previewExposure : 0)
        filter.neutralTemperature = settings.temperature
        filter.neutralTint = min(150, max(-150, settings.tint + (matches ? settings.previewTintOffset : 0)))
        filter.boostAmount = settings.boost
        if settings.supportsNoiseReduction { filter.luminanceNoiseReductionAmount = settings.noiseReduction }
        if settings.supportsLensCorrection { filter.isLensCorrectionEnabled = settings.lensCorrection }
        if settings.supportsHighlightRecovery { filter.isHighlightRecoveryEnabled = settings.highlightRecovery }
        guard var output = filter.outputImage else { return nil }
        // The look is a tone curve of the camera's, so it goes with Apple's: none of it at a Boost of 0.
        if matches, let look = settings.previewLook { output = look.applied(to: output, amount: Double(settings.boost)) }
        if sixteenBit {
            return context.createCGImage(output, from: output.extent.integral, format: .RGBA16,
                                         colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        return dithered(output, context: context)
    }

    /// The image as 8-bit sRGB pixels, rounded with a little noise rather than straight down. A RAW holds 12–14 bits;
    /// rounded plainly to 8, a smooth sky came out in visible steps, which curves and levels then pulled further apart.
    /// Noise of about one 8-bit step, too fine to see, breaks the steps up, as Lightroom does on export. The frame is
    /// rendered once at 16 bits, then rounded on every core in C: a few tens of milliseconds on a 20-megapixel photo.
    static func dithered(_ image: CIImage, context: CIContext) -> CGImage? {
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width > 0, height > 0, let target = try? BrushRaster.context(width: width, height: height, mask: false),
              let data = target.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var wide = [UInt16](repeating: 0, count: width * height * 4)
        wide.withUnsafeMutableBytes { buffer in
            context.render(image, toBitmap: buffer.baseAddress!, rowBytes: width * 8, bounds: extent, format: .RGBA16,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        }
        // In C, where the per-pixel work is quick in any build.
        wide.withUnsafeBufferPointer { dither_quantize16($0.baseAddress!, data, width, height, target.bytesPerRow) }
        return target.makeImage()
    }


    /// The frame's size without developing it, so an oversized file is refused before the work.
    static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }
}
