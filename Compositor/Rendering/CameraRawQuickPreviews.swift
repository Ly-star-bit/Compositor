import CoreGraphics
import Foundation

/// The quick pictures Camera Raw's panel shows while a slider moves: its whole chain on the GPU (`MetalCameraRawChain`),
/// within a few levels of what the filter makes and many times sooner. They are for the canvas alone. The filter's own
/// picture takes a quick one's place once the slider is let go, and only that one is read, kept or saved. One of these
/// belongs to each open panel, and holds the photo on the GPU for it.
nonisolated final class CameraRawQuickPreviews: @unchecked Sendable {
    /// What a quick picture is made from: the photo, or a copy of it made small as the canvas would.
    enum Size: Equatable, Sendable {
        case whole
        /// The whole photo, but only these of its pixels worked: the ones on screen.
        case part(MetalCameraRawChain.Region)
        /// So many of the canvas's own halvings. What the canvas draws of the photo at rest is reduced the same way.
        case halved(Int)
        case reduced(CGFloat)
        fileprivate var isReduced: Bool {
            switch self {
            case .whole, .part: false
            case .halved, .reduced: true
            }
        }
    }
    struct Made: @unchecked Sendable {
        let image: CGImage
        /// Where `image` is only some of the photo: which, and all of the photo, small, with the same settings and with those of
        /// the picture it goes into.
        var part: (region: MetalCameraRawChain.Region, around: CGImage, before: CGImage?)?
        /// The whole picture without the clipping warnings, where `image` has them painted over it.
        var unpainted: CGImage?
        /// Of the whole picture, also where `image` is a part.
        let scope: CameraRawScope?
        let brightness: CameraRawTables.Brightness
        /// The picture for the canvas to draw from, on the GPU already.
        let ready: GPUCanvasRenderer.Ready?
    }
    private struct Kept {
        let photo: CGImage
        let size: Size
        let image: CGImage
        /// `image` on the GPU, a picked lens's correction and Geometry done already.
        let source: MetalCameraRawChain.Source
        /// What the panel is kept to, on the same pixels.
        let selection: MetalCameraRawChain.Selection?
    }

    /// Photos with fewer pixels than this have no quick pictures. The chain is the quicker one at any size, 2 to 3 ms against
    /// 3 to 14 at a quarter of a million pixels, but down there the filter's own picture is ready within a frame as well.
    static let minimumPixels = 500_000
    /// Photos with more pixels than this are worked only where they're on screen. A smaller one is done whole in about the same
    /// time, and moving the view then uncovers nothing. Set by tests.
    var worksInPartsAbove = 6_000_000

    private let lock = NSLock()
    private var chain: MetalCameraRawChain?
    /// The panel has closed, or a picture failed.
    private var isOver = false
    private var whole: Kept?, small: Kept?
    /// How much of the photo's pixels is selected: worked out once, by whoever asks first.
    private var coverage: (photo: CGImage, made: CameraRawCoverage)?
    private let covering = NSLock()
    /// The small copy with the settings of the last whole picture there is: a drag's parts all go into the same one.
    private var before: (photo: CGImage, settings: CameraRawSettings, image: CGImage)?
    /// The small copy's own, so moving Geometry's sliders doesn't have the lens worked over it each time.
    private let smallLens = CameraRawLensCache()

    /// Gets the chain ready, and `job`'s photo onto the GPU at the size it's seen, so the first touch of a slider waits for
    /// neither. Off the main thread, as the panel opens.
    func prepare(_ job: FilterJob, _ size: Size, smoothing canvas: GPUCanvasRenderer?) {
        guard let shared = MetalCameraRawChain.shared else { return }
        shared.warmUp()
        lock.withLock { if !isOver { chain = shared } }
        autoreleasepool {
            _ = try? kept(job, size, shared, canvas)
            if !size.isReduced, worksInParts(job.image) { _ = try? kept(job, Self.counted(job.image), shared, canvas) }
        }
    }

    /// Whether these settings can have a quick picture of `width` × `height` pixels, or of `part` of them. Never once one has
    /// failed: the panel goes on without them, and the next one opened tries again.
    func handles(_ settings: CameraRawSettings, width: Int, height: Int, part: MetalCameraRawChain.Region? = nil) -> Bool {
        lock.withLock { chain }?.handles(settings, width: width, height: height, deep: false, part: part) ?? false
    }
    func worksInParts(_ photo: CGImage) -> Bool { photo.width * photo.height > worksInPartsAbove }

    /// `job`'s picture, off the main thread. `shown`: how many of the screen's pixels one of the photo's takes, or nil for the
    /// canvas to draw it from its full size. `isHeld`: a slider is still being held. `last`: the settings of the whole picture
    /// a part goes into, with each of the photo's pixels in the same place. Nil when it can't be made.
    func make(_ job: FilterJob, _ size: Size, shown: CGFloat?, isHeld: Bool, over last: CameraRawSettings? = nil, canvas: GPUCanvasRenderer) -> Made? {
        guard let chain = lock.withLock({ chain }) else { return nil }
        do {
            return try autoreleasepool {
                var job = job
                let brightness = job.cameraRawBrightness ?? CameraRawTables.brightness(of: job.image)
                job.cameraRawBrightness = brightness
                func picture(_ size: Size, _ settings: CameraRawSettings? = nil, _ paint: CameraRawClipPaint = CameraRawClipPaint()) throws -> MetalCameraRawChain.Picture {
                    let kept = try kept(job, size, chain, canvas)
                    var run = job, part: MetalCameraRawChain.Region?
                    if let settings { run.settings.cameraRaw = settings }
                    if kept.image !== job.image { run.read(kept.image) }
                    if case .part(let region) = size { part = region }
                    return try chain.picture(run.settings.cameraRaw, of: kept.source, brightness: brightness, scale: Double(run.scale), seed: run.seed,
                                             part: part, place: run.mapping, keepsNoiseLevel: isHeld, selection: kept.selection, paint: paint,
                                             keepsUnpainted: part == nil)
                }
                let made = try picture(size, nil, job.paint)
                guard case .part(let region) = size else {
                    let level = shown.map { DownsampleCache.level(for: $0 * CGFloat(job.image.width) / CGFloat(made.image.width)) } ?? 0
                    return Made(image: made.image, unpainted: made.unpainted, scope: CameraRawScope.make(made.unpainted ?? made.image, for: job.scopes.placed(by: job)), brightness: brightness,
                                ready: canvas.ready(made.texture, for: made.image, level: level))
                }
                // The histogram is the whole picture's, counted from a small one. The canvas has that for what's around the part.
                let counted = Self.counted(job.image)
                var before: CGImage?
                // Only where the photo on the GPU is one both go on from: another lens makes it another one, though it moves no pixel.
                if let last, try kept(job, counted, chain, canvas).source.fits(last) {
                    let known = lock.withLock { self.before }
                    if let known, known.photo === job.image, known.settings == last { before = known.image } else {
                        let graded = try picture(counted, last).image
                        lock.withLock { if !isOver { self.before = (job.image, last, graded) } }
                        before = graded
                    }
                }
                let around = try picture(counted).image
                return Made(image: made.image, part: (region, around, before), scope: CameraRawScope.make(around, step: 2, for: job.scopes.placed(by: job)),
                            brightness: brightness, ready: canvas.ready(made.texture, for: made.image, level: 0))
            }
        } catch {
            close()
            return nil
        }
    }
    /// The copy a part's histogram is counted from: a million pixels, a quarter of which are.
    private static func counted(_ photo: CGImage) -> Size { .reduced(min(1, (1_000_000 / CGFloat(photo.width * photo.height)).squareRoot())) }

    /// The panel closes, or a picture failed: there are no more of them, and the photo goes from the GPU, with what the chain
    /// keeps between pictures.
    func close() {
        let chain = lock.withLock {
            isOver = true
            (whole, small, before) = (nil, nil, nil)
            defer { self.chain = nil }
            return self.chain
        }
        // Closing doesn't wait for one being worked out: that goes with the panel.
        if covering.try() { coverage = nil; covering.unlock() }
        if let chain { Task.detached(priority: .utility) { chain.empty() } }
    }

    private func kept(_ job: FilterJob, _ size: Size, _ chain: MetalCameraRawChain, _ canvas: GPUCanvasRenderer?) throws -> Kept {
        let photo = job.image, settings = job.settings.cameraRaw, size = size.isReduced ? size : .whole
        var known = lock.withLock { size.isReduced ? small : whole }
        if known?.photo !== photo || known?.size != size { known = nil }
        if let known, known.source.fits(settings) { return known }
        let image = try known?.image ?? Self.reduced(photo, size, canvas), lens = size.isReduced ? smallLens : job.cameraRawLensCache
        let selection = try known?.selection ?? job.selection.map { try chain.selection(covered(job, $0).reduced(to: image.width, image.height), of: image) }
        let made = Kept(photo: photo, size: size, image: image, source: try chain.source(image, deep: false, for: settings, lensCache: lens), selection: selection)
        lock.withLock { if !isOver { if size.isReduced { small = made } else { whole = made } } }
        return made
    }
    /// `selection` on the whole photo's pixels.
    private func covered(_ job: FilterJob, _ selection: SelectionClip) throws -> CameraRawCoverage {
        try covering.withLock {
            if let coverage, coverage.photo === job.image { return coverage.made }
            let made = try CameraRawCoverage(selection, width: job.image.width, height: job.image.height, mapping: job.mapping)
            coverage = (job.image, made)
            return made
        }
    }
    private static func reduced(_ photo: CGImage, _ size: Size, _ canvas: GPUCanvasRenderer?) throws -> CGImage {
        let made: CGImage?
        switch size {
        case .whole, .part: made = photo
        case .halved(let level):
            let half = GPUCanvasRenderer.size(photo.width, photo.height, level: level)
            made = canvas?.smaller(photo, width: Int(half.width), height: Int(half.height), level: level)
        case .reduced(let factor):
            made = canvas?.smaller(photo, width: max(1, Int(CGFloat(photo.width) * factor)), height: max(1, Int(CGFloat(photo.height) * factor)))
        }
        guard let made else { throw ExportError.render }
        return made
    }
}

/// A quick picture of the part of a photo that was on screen, shown in its place in the last whole picture there is.
nonisolated struct CameraRawLivePart: @unchecked Sendable {
    let image: CGImage
    /// All of the photo with the same settings, about a million pixels of it.
    let around: CGImage
    /// The same small copy with the settings of the whole picture it was made to go into, and that picture.
    var before: (small: CGImage, of: CGImage)?
    /// Whether the last whole picture has each of the photo's pixels where these settings put it.
    let keepsPlaces: Bool
    /// Where it lies in the photo, whose size `photo` is, in pixels.
    let region: MetalCameraRawChain.Region
    let photo: CGSize
    let settings: FilterSettings
    /// What of its clipping is painted over `image`, and over none of the small copies.
    var paint = CameraRawClipPaint()
    var shown: CameraRawShown { CameraRawShown(settings: settings, paint: paint) }
}
