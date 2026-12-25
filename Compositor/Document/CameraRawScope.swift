import CoreGraphics
import Foundation

/// What the scopes show of a picture's colors: the histogram, or one of the three in its place.
nonisolated enum CameraRawScopeMode: String, CaseIterable, Sendable {
    case histogram = "Histogram"
    case waveform = "Waveform"
    case parade = "RGB Parade"
    case vectorscope = "Vectorscope"
}

/// Which of the picture the scopes count. What there is none of, no selection or no mask, leaves them with all of it.
nonisolated enum ScopeRegion: String, CaseIterable, Sendable {
    case whole = "Whole Picture"
    case skin = "Skin"
    case selection = "Selection"
    case mask = "Layer Mask"
}

/// How much each place in a picture counts, on a grid of its own stretched over it.
nonisolated final class ScopeCoverage: @unchecked Sendable {
    /// The longest side of one: the scopes read no more of the picture than that either.
    static let side = 1024
    let plane: MaskPlane
    /// How much of the picture it covers, 0 to 1.
    let share: Double
    /// Found in the photo as it came: it goes where Geometry and the lens's correction take that.
    let follows: Bool
    private let lock = NSLock()
    private var moved: (by: CameraRawSettings, made: ScopeCoverage)?

    init(_ plane: MaskPlane, follows: Bool = false) {
        self.plane = plane
        self.follows = follows
        share = Double(plane.data.reduce(0) { $0 + Int($1) }) / Double(max(1, plane.data.count) * 255)
    }
    /// `mask`, of the whole picture: white counts.
    convenience init(_ mask: CGImage, follows: Bool = false) throws {
        let (width, height) = Self.size(mask.width, mask.height)
        self.init(try FaceMasks.plane(of: mask, width: width, height: height), follows: follows)
    }
    /// What `draw` paints white of the document, on a picture of `width` × `height` pixels that `mapping` takes there.
    convenience init(width: Int, height: Int, mapping: CGAffineTransform, _ draw: (CGContext) -> Void) throws {
        let (across, down) = Self.size(width, height), context = try BrushRaster.context(width: across, height: down, mask: true)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: across, height: down))
        context.setFillColor(gray: 1, alpha: 1)
        context.concatenate(CGAffineTransform(scaleX: CGFloat(width) / CGFloat(across), y: CGFloat(height) / CGFloat(down)).concatenating(mapping).inverted())
        draw(context)
        guard let image = context.makeImage() else { throw ExportError.render }
        self.init(try FaceMasks.plane(of: image, width: across, height: down))
    }
    var isEmpty: Bool { plane.isEmpty }

    private static func size(_ width: Int, _ height: Int) -> (Int, Int) {
        let factor = min(1, CGFloat(side) / CGFloat(max(1, width, height)))
        return (max(1, Int(CGFloat(width) * factor)), max(1, Int(CGFloat(height) * factor)))
    }

    /// Where what it covers has come to lie in the picture `job` makes of its photo. Kept for the next one, which mostly has it in the same place.
    func placed(by job: FilterJob) -> ScopeCoverage {
        let settings = job.settings.cameraRaw
        guard follows, !settings.keepsPixelsInPlace else { return self }
        let moving = settings.movesOnly
        if let moved = lock.withLock({ moved }), moved.by == moving { return moved.made }
        guard let made = try? carried(by: moving, of: job) else { return self }
        lock.withLock { moved = (moving, made) }
        return made
    }
    private func carried(by moving: CameraRawSettings, of job: FilterJob) throws -> ScopeCoverage {
        // Within the photo's own outline, which Constrain Crop goes by.
        let context = try BrushRaster.context(width: plane.width, height: plane.height, mask: false)
        BrushRaster.draw(job.image, in: CGRect(x: 0, y: 0, width: plane.width, height: plane.height), mask: false, context: context)
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        for y in 0..<plane.height { for x in 0..<plane.width {
            let pixel = pixels + y * context.bytesPerRow + x * 4, covered = UInt8((Int(plane.data[y * plane.width + x]) * Int(pixel[3]) + 127) / 255)
            pixel[0] = covered; pixel[1] = covered; pixel[2] = covered
        } }
        guard let image = context.makeImage() else { throw ExportError.render }
        var run = FilterJob(kind: .cameraRaw, image: job.image, settings: job.settings, scale: job.scale, selection: job.selection, mapping: job.mapping)
        run.settings.cameraRaw = moving
        run.read(image)
        let bytes = try FaceMasks.workingPixels(PixelFilter.run(run), width: plane.width, height: plane.height)
        var result = MaskPlane(width: plane.width, height: plane.height)
        for index in result.data.indices {
            let alpha = Int(bytes[index * 4 + 3])
            if alpha > 0 { result.data[index] = UInt8(min(255, (Int(bytes[index * 4]) * 255 + alpha / 2) / alpha)) }
        }
        return ScopeCoverage(result)
    }
}

/// What a coverage was made from, to tell when there has to be another.
nonisolated struct ScopeCoverageSource: Equatable, @unchecked Sendable {
    let region: ScopeRegion
    var mask: CGImage?
    var place: LayerTransform?
    var selection: DocumentSelection?
    static func == (a: Self, b: Self) -> Bool { a.region == b.region && a.mask === b.mask && a.place == b.place && a.selection == b.selection }
}

/// What to count of a picture beside its histogram.
nonisolated struct ScopeRequest: Equatable, Sendable {
    var modes: Set<CameraRawScopeMode> = [.histogram]
    /// How many times larger the vectorscope is.
    var zoom = 1
    var coverage: ScopeCoverage?
    static func == (a: Self, b: Self) -> Bool { a.modes == b.modes && a.zoom == b.zoom && a.coverage === b.coverage }

    /// This, for the picture `job` makes.
    func placed(by job: FilterJob) -> Self {
        var result = self
        result.coverage = coverage?.placed(by: job)
        return result
    }
}

/// How much of a picture is at each level, column by column across it: the waveform and the RGB parade.
nonisolated struct ScopeWaves: Equatable, Sendable {
    static let columns = 384
    static let levels = 256
    let columns: Int
    /// `columns` × 256 cells, white first, of red, green, blue and brightness.
    let cells: [UInt32]
    /// What each column would come to with all of it counted.
    let full: [UInt32]
    /// How many times fainter it would be drawn than a whole picture, only part of it being counted.
    var gain: Double {
        let counted = stride(from: 3, to: cells.count, by: 4).reduce(0.0) { $0 + Double(cells[$1]) }
        return counted > 0 ? min(8, max(1, full.reduce(0.0) { $0 + Double($1) } / counted)) : 1
    }
}

/// How much of a picture has each hue, the farther out the stronger: the vectorscope. Cb runs across and Cr up, worked out from
/// the sRGB values as Rec. 709 has it, so red is near the top and skin of any depth up to the left of it.
nonisolated struct ScopeColors: Equatable, Sendable {
    static let side = 256
    /// How far from the middle the edge is, at 1: every color there is lies within.
    static let reach = 0.6
    let cells: [UInt32]
    /// All that was counted.
    let total: Double
    let zoom: Int
    var reach: Double { Self.reach / Double(zoom) }

    /// Where a color lies, across and up from the middle; `color` from 0 to 1.
    static func place(_ red: Double, _ green: Double, _ blue: Double) -> (across: Double, up: Double) {
        let light = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return ((blue - light) / 1.8556, (red - light) / 1.5748)
    }
    /// Where skin lies, by its angle from the right around to the left: of all depths within about ten degrees of the line video
    /// has for it. No more than a guide.
    static let skin = (middle: 123.0, spread: 10.0)
}

/// One RGB histogram, and what else was asked for, of the same graded pixels.
nonisolated struct CameraRawScope: Equatable, Sendable {
    static let binCount = 256
    var red: [Double]
    var green: [Double]
    var blue: [Double]
    var waves: ScopeWaves?
    var colors: ScopeColors?

    /// Shared vertical scale so the three ribbons stay comparable.
    var peak: Double {
        max(LevelsHistogramDisplay.scale(for: red),
            LevelsHistogramDisplay.scale(for: green),
            LevelsHistogramDisplay.scale(for: blue))
    }

    /// The share of counted pixels at each end of the range, 0…1: the highest of the three channels'. Fully
    /// transparent pixels are not counted, so a picture with nothing in it has none.
    var shadowClipping: Double { clipping(at: 0) }
    var highlightClipping: Double { clipping(at: Self.binCount - 1) }
    private func clipping(at index: Int) -> Double {
        guard red.indices.contains(index), green.indices.contains(index), blue.indices.contains(index) else { return 0 }
        return [red, green, blue].map { bins -> Double in
            let counted = bins.reduce(0, +)
            return counted > 0 ? bins[index] / counted : 0
        }.max() ?? 0
    }

    /// Whether this has all that `modes` show.
    func has(_ modes: Set<CameraRawScopeMode>) -> Bool {
        (waves != nil || modes.isDisjoint(with: [.waveform, .parade])) && (colors != nil || !modes.contains(.vectorscope))
    }

    /// Counts the graded image, and of it what `request` says. Fully transparent pixels are skipped.
    /// Sample every fourth pixel each way up to 4 megapixels, every eighth above that, or every pixel where `step`
    /// says so: a small copy has few enough pixels to count them all, and a quarter of them makes a ragged histogram. So
    /// has a small layer, whose rows and columns are few, and a small part of a picture (`count`).
    /// Read straight from the image's bytes when they're already premultiplied RGBA; this does not affect the grade
    /// or clipping paint.
    static func make(_ image: CGImage, step: Int? = nil, for request: ScopeRequest = ScopeRequest()) -> Self? {
        guard image.width > 0, image.height > 0 else { return nil }
        let pixels = image.width * image.height, step = step ?? Self.step(for: pixels)
        // A step of nought samples nothing and never leaves its row.
        guard step > 0 else { return nil }
        let info = CGBitmapInfo(rawValue: image.bitmapInfo.rawValue)
        if image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.alphaInfo == .premultipliedLast,
           info.intersection(.byteOrderMask).rawValue == 0 || info.contains(.byteOrder32Big),
           let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            // Held to the end: a painted layer's bytes stay only while its data does.
            return withExtendedLifetime(data) { count(bytes, image.width, image.height, image.bytesPerRow, step: step, for: request) }
        }
        guard let context = try? BrushRaster.context(width: image.width, height: image.height, mask: false),
              let data = context.data else { return nil }
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        return count(data.assumingMemoryBound(to: UInt8.self), image.width, image.height, context.bytesPerRow, step: step, for: request)
    }

    private static func step(for pixels: Int) -> Int { pixels <= 250_000 ? 1 : pixels <= 4_000_000 ? 4 : 8 }

    /// The waveforms and the vectorscope read about this many pixels: with as few as the histogram makes do with they were
    /// grainy, the more so while a slider was held.
    private static let read = 600_000.0

    private static func count(_ bytes: UnsafePointer<UInt8>, _ width: Int, _ height: Int, _ stride: Int, step: Int, for request: ScopeRequest) -> Self {
        // Kept to a part, it goes by how many pixels that has.
        let plane = request.coverage?.plane, counted = Int(Double(width * height) * (request.coverage?.share ?? 1))
        let step = plane == nil ? step : min(step, Self.step(for: counted))
        return (plane?.data ?? []).withUnsafeBufferPointer { covered in
            var source = ScopeSource(rgba: bytes, width: width, height: height, stride: stride, step: Int32(step),
                                     mask: plane == nil ? nil : covered.baseAddress, maskWidth: plane?.width ?? 0, maskHeight: plane?.height ?? 0)
            var bins = Array(repeating: 0.0, count: binCount * 3)
            scope_histogram(&source, &bins)
            var result = Self(red: Array(bins[0..<256]), green: Array(bins[256..<512]), blue: Array(bins[512..<768]))
            let finer = max(1, Int((Double(counted) / read).squareRoot()))
            source.step = Int32(finer)
            if !request.modes.isDisjoint(with: [.waveform, .parade]) {
                // No more columns than are read, or some would be empty.
                let columns = max(1, min(ScopeWaves.columns, width / finer))
                var cells = [UInt32](repeating: 0, count: columns * ScopeWaves.levels * 4), full = [UInt32](repeating: 0, count: columns)
                scope_waves(&source, Int32(columns), &cells, &full)
                result.waves = ScopeWaves(columns: columns, cells: cells, full: full)
            }
            if request.modes.contains(.vectorscope) {
                let zoom = max(1, request.zoom)
                var cells = [UInt32](repeating: 0, count: ScopeColors.side * ScopeColors.side)
                let total = scope_colors(&source, ScopeColors.reach / Double(zoom), Int32(ScopeColors.side), &cells)
                result.colors = ScopeColors(cells: cells, total: total, zoom: zoom)
            }
            return result
        }
    }

    /// Paints clipped shadows blue and clipped highlights red: where they are in `graded`, when that isn't the picture itself.
    /// The histogram is counted before this.
    static func overlay(_ image: CGImage, clippedIn graded: CGImage? = nil, shadows: Bool, highlights: Bool) throws -> CGImage {
        guard shadows || highlights else { return image }
        let graded = try graded.map(BrushRaster.copy)
        return try ImageAdjustmentPixels.run(image) { pixels, width, height, stride in
            let bytes = graded.flatMap { $0.width == width && $0.height == height ? $0.data?.assumingMemoryBound(to: UInt8.self) : nil }
            adjust_camera_raw_clip_overlay(pixels, width, height, stride, bytes ?? pixels, bytes == nil ? stride : width * 4, shadows ? 1 : 0, highlights ? 1 : 0)
        }
    }

    /// Preview image plus the scope of the grade itself, without Option-drag or indicator paint, and that grade: the same
    /// picture where nothing is painted. `run` makes a job's picture.
    static func preview(_ job: FilterJob, by run: (FilterJob) throws -> CGImage = PixelFilter.run) throws -> (image: CGImage, scope: Self, graded: CGImage) {
        var grade = job
        grade.cameraRawClipping = nil
        grade.showsShadowClipping = false
        grade.showsHighlightClipping = false
        grade.visualizesPointColor = -1
        grade.showsSharpenMask = false
        let graded = try run(grade)
        let scope = make(graded, for: job.scopes.placed(by: job)) ?? Self(red: Array(repeating: 0, count: binCount), green: Array(repeating: 0, count: binCount),
                                                          blue: Array(repeating: 0, count: binCount))
        if job.cameraRawClipping != nil || job.showsSharpenMask { return (try run(job), scope, graded) }
        // Visualize Range dims the rest of the picture, which hides what is clipped in it.
        let shown = job.visualizesPointColor >= 0 ? try run(job) : graded
        return (try overlay(shown, clippedIn: shown === graded ? nil : graded, shadows: job.showsShadowClipping, highlights: job.showsHighlightClipping), scope, graded)
    }
}
