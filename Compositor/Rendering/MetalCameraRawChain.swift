import CoreGraphics
import Foundation
import Metal
import Synchronization

/// Camera Raw's whole chain on the GPU, for the picture shown while a slider moves: every stage of
/// `CameraRawSettings.apply`, in the same order and with the same numbers, the picture staying in textures from the first to
/// the last. The C code is the reference (CameraRawKernels.h) and makes everything that is kept. This agrees with it to within
/// a level or so, and exactly only by chance, so what comes from here must never reach a layer or a file.
///
/// A selection and the clipping warnings go over the finished picture, as `PixelFilter.run` and `CameraRawScope.overlay` have them.
/// Not here: HDR, and the panel's views in the picture's place (Option held on a slider, a point color's range). A picked lens's
/// correction and Geometry are worked by the C code and Core Image as the photo goes to the GPU (`source`).
///
/// The GPU draws the desktop too, so no command covers more than `pixelsPerCommand` pixels of picture, and nobody waits for one
/// longer than `patience`. Any thread but the main one may call; those that meet wait for each other.
nonisolated final class MetalCameraRawChain: @unchecked Sendable {
    /// On the canvas's device, so the canvas draws what it makes as it is, with a command queue of its own. Nil without a GPU, or
    /// on one that isn't Apple's own: nobody has tried it there.
    static let shared: MetalCameraRawChain? = MTLCreateSystemDefaultDevice().flatMap { device in
        guard device.supportsFamily(.apple7), let queue = device.makeCommandQueue() else { return nil }
        return MetalCameraRawChain(device: device, queue: queue)
    }

    enum Failure: Error, Equatable {
        /// Left to the C code: see `handles`, or a source made for another lens or Geometry.
        case unsupported
        /// Called on the main thread, which would wait for the GPU.
        case mainThread
        case outOfMemory
        /// The GPU gave an error.
        case command
        /// A command took longer than `patience`, or hasn't come back at all.
        case tooSlow
    }

    /// A rectangle of the photo, in its pixels, from its top left corner.
    struct Region: Equatable, Sendable {
        var x = 0, y = 0, width = 0, height = 0
        var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
        fileprivate var right: Int { x + width }
        fileprivate var bottom: Int { y + height }
        fileprivate func widened(by margin: Int, within full: Region) -> Region {
            let left = max(0, x - margin), top = max(0, y - margin)
            return Region(x: left, y: top, width: min(full.width, right + margin) - left, height: min(full.height, bottom + margin) - top)
        }
        func isInside(_ other: Region) -> Bool {
            width > 0 && height > 0 && x >= other.x && y >= other.y && right <= other.right && bottom <= other.bottom
        }
    }

    /// A finished picture. `image` lies over memory the GPU wrote, and `texture` reads the same, so there is no copy between
    /// them: once both are let go, that memory is used for a next picture.
    struct Picture: @unchecked Sendable {
        let image: CGImage, texture: MTLTexture
        /// The part of the photo it covers.
        let region: Region
        /// The same without the clipping warnings painted over it, where that was asked for too.
        var unpainted: CGImage?
    }

    /// The photo on the GPU, with what the stages measured of all of it. For whoever holds it to keep while the photo stays
    /// the same.
    final class Source: @unchecked Sendable {
        let width: Int, height: Int, deep: Bool
        fileprivate let image: CGImage, texture: MTLTexture, opaque: Bool, ground: Ground
        fileprivate var shown: MTLTexture?
        fileprivate var shadows: (key: Key, low: MTLTexture, reference: MTLBuffer)?
        fileprivate var haze: (key: Key, sums: MTLBuffer)?
        fileprivate var noise: (key: Key, sums: MTLBuffer)?

        fileprivate init(_ image: CGImage, texture: MTLTexture, deep: Bool, opaque: Bool, ground: Ground) {
            width = image.width; height = image.height
            self.image = image; self.texture = texture; self.deep = deep; self.opaque = opaque; self.ground = ground
        }
        fileprivate var whole: Region { Region(x: 0, y: 0, width: width, height: height) }
        fileprivate func forget() { shown = nil; shadows = nil; haze = nil; noise = nil }

        /// Whether this photo is one `settings` can go on from: its lens correction and Geometry are theirs.
        func fits(_ settings: CameraRawSettings) -> Bool { ground == Ground(settings.normalized) }
    }

    /// What is selected of a photo, on the GPU, and the photo as it was, which shows in the rest. Kept as a `Source` is, but through
    /// another lens and Geometry: those move the picture, not the selection.
    final class Selection: @unchecked Sendable {
        fileprivate let image: CGImage, mask: MTLTexture
        /// Made only for a source that isn't the photo as it was.
        fileprivate var original: MTLTexture?
        fileprivate init(_ image: CGImage, mask: MTLTexture) { self.image = image; self.mask = mask }
    }

    /// What `apply` does to a photo before anything else, and is done to a source once.
    fileprivate struct Ground: Equatable {
        let lens: CameraRawLensProfile.Correction?, usesLens: Bool, geometry: CameraRawGeometrySettings?
        init(_ settings: CameraRawSettings) {
            lens = settings.optics.lensCorrection; usesLens = settings.optics.usesLens
            geometry = settings.adjustsGeometry ? settings.geometry : nil
        }
        static let none = Ground(CameraRawSettings().normalized)
    }

    /// The settings of the stages before a measure of the whole photo, and what else goes into those: it holds while this does.
    fileprivate struct Key: Equatable {
        let settings: CameraRawSettings, brightness: [Double], scale: Double, seed: UInt32
    }

    /// The most pixels of picture one command covers, over all its passes. Matching patches for the noise reduction costs
    /// far more a pixel, so there each counts as four. Tests lower it.
    var pixelsPerCommand = 8_000_000
    /// The seconds anybody waits for a command at most: it normally takes a few thousandths of one. Tests shorten it.
    var patience = 2.0

    private let device: MTLDevice, queue: MTLCommandQueue
    private let lock = NSLock()
    init(device: MTLDevice, queue: MTLCommandQueue) {
        self.device = device
        self.queue = queue
        outputs = Outputs(device: device)
    }

    // MARK: For the panel

    /// Whether `settings` can be worked here on a photo this size, or on `part` of it; if not, the C code does it. Quick, on any thread.
    func handles(_ settings: CameraRawSettings, width: Int, height: Int, deep: Bool, part: Region? = nil) -> Bool {
        let settings = settings.normalized
        // Something tiny is worked in no time by the C code.
        guard settings.isValid, min(width, height) >= 32, max(width, height) <= 16_384,
            !(deep && settings.adjustsGeometry) else { return false }
        return Self.bytes(settings, width: width, height: height, deep: deep, part: part) <= Int(device.recommendedMaxWorkingSetSize) / 4
    }

    /// The photo on the GPU, once a picked lens's correction and Geometry are done as `apply` does them. `settings`: the ones it
    /// will be used with; only those two parts of them matter.
    func source(_ image: CGImage, deep: Bool, for settings: CameraRawSettings = CameraRawSettings(),
                lensCache: CameraRawLensCache? = nil) throws -> Source {
        let settings = settings.normalized, ground = Ground(settings)
        guard !Thread.isMainThread else { throw Failure.mainThread }
        guard !DeepLayer.isHDR(image), max(image.width, image.height) <= 16_384,
            !(deep && settings.adjustsGeometry) else { throw Failure.unsupported }
        var ready = image
        if let lens = ground.lens {
            ready = try lensCache?.corrected(image, by: lens, sixteenBit: deep) ?? lens.corrected(image, sixteenBit: deep)
        }
        if let geometry = ground.geometry { ready = try geometry.apply(ready) }
        return try working { try upload(ready, deep: deep, ground: ground) }
    }

    /// `coverage`, of all of `image`, on the GPU, for the pictures of a source made from `image`.
    func selection(_ coverage: CameraRawCoverage, of image: CGImage) throws -> Selection {
        guard !Thread.isMainThread else { throw Failure.mainThread }
        guard coverage.width == image.width, coverage.height == image.height, max(image.width, image.height) <= 16_384 else { throw Failure.unsupported }
        return try working {
            let mask = try coverage.values.withUnsafeBytes {
                try sent($0.baseAddress, coverage.width, coverage.height, rowBytes: coverage.width, .r8Unorm, bytes: 1)
            }
            try finish()
            return Selection(image, mask: mask)
        }
    }

    /// `settings` on the photo, or on `part` of it alone. `brightness` is what the adaptive sliders read from the photo before
    /// any change (`CameraRawTables.brightness`), `scale` pixels here per layer pixel and `seed` the grain's, all as `apply` is
    /// given them.
    /// `place`: what takes the photo's pixels to where they lie in the document.
    /// `keepsNoiseLevel`: the noise in the photo may stay as it was last measured, for a slider being held; measured again it
    /// costs a run over the whole photo.
    /// `selection`: what the settings are kept to. `paint`: the clipping warnings, painted over what comes of that; `keepsUnpainted`: the
    /// picture without them is wanted as well.
    func picture(_ settings: CameraRawSettings, of source: Source, brightness: CameraRawTables.Brightness, scale: Double, seed: UInt32,
                 part: Region? = nil, place: CGAffineTransform = .identity, keepsNoiseLevel: Bool = false, selection: Selection? = nil,
                 paint: CameraRawClipPaint = CameraRawClipPaint(), keepsUnpainted: Bool = false) throws -> Picture {
        guard !Thread.isMainThread else { throw Failure.mainThread }
        guard source.fits(settings), handles(settings, width: source.width, height: source.height, deep: source.deep, part: part),
              part?.isInside(source.whole) != false,
              selection.map({ $0.mask.width == source.width && $0.mask.height == source.height }) != false else { throw Failure.unsupported }
        // A photo that is on the GPU has its lens and Geometry behind it.
        var rest = settings.normalized
        if rest.optics.usesLens { rest.optics = rest.optics.withoutLens.normalized }
        rest.geometry = CameraRawGeometrySettings()
        rest = rest.withSkinTone(brightness: brightness, longSide: Double(max(source.width, source.height)) / (scale > 0 ? scale : 1), place: place)
        let job = Job(rest, source: source, brightness: brightness, scale: scale > 0 ? scale : 1, seed: seed)
        return try working {
            do {
                return try picture(job, part ?? source.whole, keepsNoiseLevel: keepsNoiseLevel, over: selection, paint, keepsUnpainted: keepsUnpainted)
            } catch {
                // What was measured may never have been finished.
                source.forget()
                throw error
            }
        }
    }

    /// Compiles the shaders by running a small picture through every stage, so that the first touch of a slider doesn't wait for it.
    /// For a low priority, as the panel opens.
    func warmUp() {
        guard let context = try? BrushRaster.context(width: 64, height: 64, mask: false) else { return }
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        guard let opaque = context.makeImage() else { return }
        context.clear(CGRect(x: 0, y: 0, width: 32, height: 32))
        guard let cut = context.makeImage() else { return }
        for image in [opaque, cut] {
            guard let source = try? source(image, deep: false) else { return }
            _ = try? picture(.everyStage, of: source, brightness: CameraRawTables.Brightness(), scale: 1, seed: 1,
                             selection: try selection(CameraRawCoverage(filling: 64, 64), of: image), paint: CameraRawClipPaint(shadows: true, highlights: true))
        }
    }

    /// Lets go of the memory kept between pictures, now, or when the picture being worked is finished. Doesn't wait.
    func empty() {
        outputs.empty()
        empties.withLock { $0 = true }
        if lock.try() { emptyIfAsked(); lock.unlock() }
    }

    // MARK: One caller at a time

    /// That the textures are to go, asked for without waiting for the picture that uses them.
    private let empties = Mutex(false)
    /// Thrown by the next picture or source in place of being worked. Set by tests.
    let failsNext = Mutex<Failure?>(nil)
    /// Pictures and sources worked, and whether a look at that is due.
    private var worked = 0, isWatched = false
    private static let restsAfter = 2.0

    /// Lets go of the textures once nothing has come for `restsAfter` seconds: an open panel nobody touches shouldn't hold them.
    private func watch() {
        let number = worked
        isWatched = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.restsAfter) { [weak self] in
            guard let self else { return }
            self.lock.lock(); defer { self.lock.unlock() }
            if self.worked == number { self.textures = []; self.isWatched = false } else { self.watch() }
        }
    }

    private func working<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { emptyIfAsked(); lock.unlock() }
        if let failure = failsNext.withLock({ failure in defer { failure = nil }; return failure }) { throw failure }
        // One that never came back: nothing more is sent after it.
        if let late, late.status != .completed, late.status != .error { throw Failure.tooSlow }
        late = nil
        longest = 0
        worked += 1
        if !isWatched { watch() }
        // Metal's own objects wait for a pool to go, and hold on to textures until then.
        return try autoreleasepool {
            do { return try body() } catch { abandon(); throw error }
        }
    }
    private func emptyIfAsked() {
        guard empties.withLock({ asked in defer { asked = false }; return asked }) else { return }
        textures = []; buffers = [:]; ownersMap = nil
    }

    // MARK: The stages

    /// The passes over the picture, in the order `apply` makes them.
    private enum Stage {
        case tint, before, shadows, color, effects, grain, distortion, chromatic, fringes, luminanceNoise, colorNoise, sharpening
    }
    /// The picture as far as it has come: `texture` holds `region` of it, from its first pixel on.
    private struct Layer { let texture: MTLTexture, region: Region }

    /// One picture's settings, and which stages they need.
    private struct Job {
        let settings: CameraRawSettings, source: Source, brightness: CameraRawTables.Brightness, scale: Double, seed: UInt32
        /// The color table's stages ahead of Shadows, and the rest of them.
        let before: [CameraRawStage], after: [CameraRawStage]
        let stages: [Stage]
        /// Curve, Color Mixer and Color Grading.
        let paintsColor: Bool
        let distortion: Double, vignette: Double

        init(_ s: CameraRawSettings, source: Source, brightness: CameraRawTables.Brightness, scale: Double, seed: UInt32) {
            settings = s; self.source = source; self.brightness = brightness; self.scale = scale; self.seed = seed
            let shadows = s.shadows != 0 && CameraRawShadows.tables != nil, optics = s.optics, detail = s.detail
            before = shadows ? CameraRawTables.stages(for: s, brightness: brightness, part: .beforeShadows) : []
            after = CameraRawTables.stages(for: s, brightness: brightness, part: shadows ? .afterShadows : nil)
            paintsColor = s.adjustsCurve || s.adjustsMixer || s.adjustsGrading
            distortion = optics.adjusts ? optics.distortionK(profileStrength: PixelFilter.lensStrength) : 0
            vignette = optics.vignetteAmount + (optics.enableLensProfile ? optics.profileVignetting / 100 * 35 : 0)
            var stages: [Stage] = []
            if s.adjustsCalibration, s.calibration.shadowTint != 0 { stages.append(.tint) }
            if shadows { stages += before.isEmpty ? [.shadows] : [.before, .shadows] }
            if paintsColor || !after.isEmpty { stages.append(.color) }
            if s.texture != 0 || s.clarity != 0 || s.dehaze != 0 || s.glow != 0 || s.vignetteAmount != 0 { stages.append(.effects) }
            if s.grainAmount > 0 { stages.append(.grain) }
            if distortion != 0 { stages.append(.distortion) }
            if optics.adjusts, optics.removeChromaticAberration { stages.append(.chromatic) }
            if optics.adjusts, optics.purpleAmount != 0 || optics.greenAmount != 0 || vignette != 0 { stages.append(.fringes) }
            if detail.noiseLuminance > 0 { stages.append(.luminanceNoise) }
            if detail.noiseColor > 0 { stages.append(.colorNoise) }
            if detail.sharpenAmount > 0 { stages.append(.sharpening) }
            // Nothing to do: the photo as it is, through a pass that leaves it alone.
            self.stages = stages.isEmpty ? [.color] : stages
        }

        var format: MTLPixelFormat { source.deep ? .rgba16Unorm : .rgba8Unorm }
        /// Whether the stages after Distortion get a picture without a clear pixel: below 0 it leaves the corners clear.
        var staysOpaque: Bool { source.opaque && distortion >= 0 }

        /// What the measure `stage` needs of the whole photo depends on: the settings of the stages ahead of it.
        func key(before stage: Stage) -> Key {
            let late = stage == .luminanceNoise, early = stage == .shadows
            var ahead = settings.applying(showsLight: true, showsColor: true, showsEffects: late, showsCurve: !early, showsMixer: !early,
                                          showsGrading: !early, showsDetail: false, showsOptics: late)
            if early { ahead.shadows = 0; ahead.whites = 0; ahead.blacks = 0; ahead.vibrance = 0; ahead.saturation = 0 }
            return Key(settings: ahead, brightness: [brightness.brightest, brightness.luminance, brightness.logBrightest],
                       scale: scale, seed: seed)
        }
    }

    /// Texture's and Clarity's radius, a share of the picture (`adjust_camera_raw_effects`).
    private static func radius(ofShare share: Double, least: Int, _ full: Region) -> Int {
        max(least, Int((Double(max(full.width, full.height)) * share / 1456).rounded(.toNearestOrAwayFromZero)))
    }
    private static func fineRadius(_ full: Region) -> Int { radius(ofShare: 8, least: 1, full) }
    private static func coarseRadius(_ full: Region) -> Int { radius(ofShare: 32, least: 2, full) }
    /// `effects_radius`.
    private static func radius(_ base: Double, _ scale: Double) -> Int {
        Int(min(64, max(1, base * scale)).rounded(.toNearestOrAwayFromZero))
    }
    private static func glowRadius(_ s: CameraRawSettings, _ scale: Double) -> Int {
        radius(max(1, (s.glowStyle == .bloom ? 2 : 5) * (1 + s.glowSpread / 100)), scale)
    }
    private static func colorNoiseRadius(_ detail: CameraRawDetailSettings, _ scale: Double) -> Int {
        radius(1.5 + detail.noiseColor / 100 * 4 * (0.5 + detail.noiseColorSmoothness / 100), scale)
    }
    /// `detail_radius`.
    private static func sharpenRadius(_ detail: CameraRawDetailSettings, _ scale: Double) -> Int {
        radius(min(64, max(0.5, (0.5 + detail.sharpenRadius / 100 * 2.5) * scale)), 1)
    }

    /// What `stage` reads of the picture before it to make `region` as it comes out in the whole.
    private static func read(by stage: Stage, for region: Region, _ settings: CameraRawSettings, scale: Double, distortion: Double,
                             in full: Region) -> Region {
        let margin: Int
        switch stage {
        case .tint, .before, .shadows, .color, .grain, .fringes: return region
        case .effects:
            var most = settings.glow > 0 ? glowRadius(settings, scale) : 0
            for (value, radius) in [(settings.texture, fineRadius(full)), (settings.clarity, coarseRadius(full))] where value != 0 {
                most = max(most, 2 * radius)
                // The colors that go along are worked on squares, and those at the edge are cut.
                if value < 0 {
                    let squares = Follow(radius: radius, region: full, in: full)
                    most = max(most, (2 * squares.window + 2) * Int(squares.scale))
                }
            }
            margin = most
        case .distortion: return bent(region, by: distortion, in: full)
        case .chromatic: margin = 2
        case .luminanceNoise: margin = 9 + (settings.detail.noiseLuminanceContrast != 0 ? radius(2, scale) : 0)
        case .colorNoise: margin = 2 * colorNoiseRadius(settings.detail, scale)
        case .sharpening:
            let masks = settings.detail.sharpenMasking > 0 ? Int(Edges.near(scale).reach + Edges.wide(scale).reach) + 1 : 0
            margin = max(sharpenRadius(settings.detail, scale), masks)
        }
        return region.widened(by: margin, within: full)
    }
    /// Where Distortion takes `region`'s pixels from: its points are tried 33 each way, and what may lie between two of them allowed for.
    private static func bent(_ region: Region, by k: Double, in full: Region) -> Region {
        let middle = (x: Double(full.width) / 2, y: Double(full.height) / 2), diagonal = middle.x * middle.x + middle.y * middle.y
        var left = Double.infinity, right = -Double.infinity, top = Double.infinity, bottom = -Double.infinity
        for i in 0...32 { for j in 0...32 {
            let dx = Double(region.x) + Double(region.width * i) / 32 - middle.x,
                dy = Double(region.y) + Double(region.height * j) / 32 - middle.y
            let scale = 1 - k * (dx * dx + dy * dy) / diagonal, x = middle.x + dx * scale, y = middle.y + dy * scale
            left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
        } }
        let slack = Double(3 + max(region.width, region.height) / 1024)
        let x = min(full.width - 1, max(0, Int(left - slack))), y = min(full.height - 1, max(0, Int(top - slack)))
        return Region(x: x, y: y, width: min(full.width, max(x + 1, Int(right + slack))) - x,
                      height: min(full.height, max(y + 1, Int(bottom + slack))) - y)
    }

    private func picture(_ job: Job, _ part: Region, keepsNoiseLevel: Bool, over selection: Selection?, _ paint: CameraRawClipPaint,
                         keepsUnpainted: Bool) throws -> Picture {
        guard CameraRawTables.tables != nil else { throw Failure.unsupported }
        full = [Int32(job.source.width), Int32(job.source.height)]
        // A part needs what was measured of the whole photo: whatever isn't known, or was measured under other settings, first.
        if part != job.source.whole,
           let last = job.stages.lastIndex(where: { isMissing(for: $0, job, keepsNoiseLevel: keepsNoiseLevel) }), last > 0 {
            try work(job, job.source.whole, measuringFor: last)
        }
        // The picture without the warnings: finished as it is, unless only the painted one is wanted.
        let plain = !paint.isOn || keepsUnpainted ? try outputs.take(part.width, part.height, deep: job.source.deep) : nil
        let made = Layer(texture: try plain?.texture ?? take(job.format, part), region: part), most: Float = job.source.deep ? 65535 : 255
        if let selection {
            let graded = Layer(texture: try take(job.format, part), region: part), original = try original(selection, job.source)
            try work(job, part, into: graded.texture)
            try pass("cr_chosen", graded, to: made, beside: job.source.whole, most: most) { encoder in
                encoder.setTexture(selection.mask, index: 2); encoder.setTexture(original, index: 3)
            }
            give(graded.texture)
        } else {
            try work(job, part, into: made.texture)
        }
        var painted: Outputs.Output?
        if paint.isOn {
            let output = try outputs.take(part.width, part.height, deep: job.source.deep)
            try pass("cr_clipped", made, to: Layer(texture: output.texture, region: part), most: most) {
                $0.set(SIMD2<Int32>(paint.shadows ? 1 : 0, paint.highlights ? 1 : 0), 1)
            }
            if plain == nil { give(made.texture) }
            painted = output
        }
        try finish()
        forgetTextures()
        guard let output = painted ?? plain else { throw Failure.unsupported }
        var picture = try output.picture(of: part)
        if painted != nil { picture.unpainted = try plain?.picture(of: part).image }
        return picture
    }
    /// The photo `selection` is of before a lens and Geometry: `source` itself, if it has neither.
    private func original(_ selection: Selection, _ source: Source) throws -> MTLTexture {
        if source.ground == .none { return source.texture }
        if let known = selection.original { return known }
        let made = try upload(selection.image, deep: source.deep, ground: .none).texture
        selection.original = made
        return made
    }
    private func isMissing(for stage: Stage, _ job: Job, keepsNoiseLevel: Bool) -> Bool {
        switch stage {
        case .shadows: job.source.shadows?.key != job.key(before: .shadows)
        case .effects: job.settings.dehaze != 0 && job.source.haze?.key != job.key(before: .effects)
        case .luminanceNoise: job.source.noise.map { !keepsNoiseLevel && $0.key != job.key(before: .luminanceNoise) } ?? true
        default: false
        }
    }

    /// Runs the stages for `region` of the picture, the last into `output`; or over the whole picture up to what the stage at
    /// `last` needs measured.
    private func work(_ job: Job, _ region: Region, into output: MTLTexture? = nil, measuringFor last: Int? = nil) throws {
        let whole = job.source.whole, stages = job.stages[...(last ?? job.stages.count - 1)]
        // From the end to the start, how much of the picture each stage has to make for the one after it.
        var made = [region]
        for stage in stages.dropFirst().reversed() {
            // What is measured is measured of all of the photo, also where Distortion above 0 has no use for its edges.
            let measures = region == whole && isMissing(for: stage, job, keepsNoiseLevel: false)
            made.append(measures ? whole : Self.read(by: stage, for: made[made.count - 1], job.settings, scale: job.scale,
                                                     distortion: job.distortion, in: whole))
        }
        made.reverse()
        var layer = Layer(texture: job.source.texture, region: whole)
        for (index, stage) in stages.enumerated() {
            if layer.region == whole { try measure(for: stage, at: index, layer, job) }
            if index == last { break }
            let next = Layer(texture: try (index == stages.count - 1 ? output : nil) ?? take(job.format, made[index]),
                             region: made[index])
            try run(stage, layer, to: next, job, most: job.source.deep ? 65535 : 255)
            if index > 0 { give(layer.texture) }
            layer = next
        }
        if last != nil, layer.texture !== job.source.texture { give(layer.texture) }
    }

    private func run(_ stage: Stage, _ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        switch stage {
        case .tint: try tint(from, to: to, job, most: most)
        case .before: try color(from, to: to, job, most: most, Color(uses: Color.before), before: composed(job.before, name: "before"))
        case .shadows: try shadows(from, to: to, job, most: most)
        case .color: try color(from, to: to, job, most: most)
        case .effects: try effects(from, to: to, job, most: most)
        case .grain: try grain(from, to: to, job, most: most)
        case .distortion: try optics("cr_distort", from, to: to, job, most: most)
        case .chromatic: try optics("cr_chromatic", from, to: to, job, most: most)
        case .fringes: try optics("cr_fringes", from, to: to, job, most: most)
        case .luminanceNoise: try luminanceNoise(from, to: to, job, most: most)
        case .colorNoise: try colorNoise(from, to: to, job, most: most)
        case .sharpening: try sharpening(from, to: to, job, most: most)
        }
    }

    // MARK: Color

    fileprivate struct Color {
        var refine: Float = 0, tint: Float = 0, points: Int32 = 0, uses: Int32 = 0
        /// The bits of `uses`.
        static let tint: Int32 = 1, before: Int32 = 2, curve: Int32 = 4, mixer: Int32 = 8, grade: Int32 = 16
    }
    fileprivate struct Point { var at = SIMD3<Float>(), shift = SIMD3<Float>(), reach = SIMD3<Float>(), color = SIMD3<Float>(), uniformity: Float = 0, current: Float = 0 }
    fileprivate struct People { var turn = SIMD4<Float>(), from = SIMD2<Float>(), size = SIMD2<Int32>(), count: Int32 = 0, pad: Int32 = 0 }
    fileprivate struct ComposedStage {
        var table = (Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1), Int32(-1))
        var weight = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
    }
    fileprivate struct Compose { var before: Int32 = 0, after: Int32 = 0, curves: Int32 = 0, pad: Int32 = 0 }

    private func tint(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        // As `adjust_camera_raw_calibration` weakens it for the older process versions.
        let shares: [Int32: Double] = [2: 0.65, 3: 0.75, 4: 0.85, 5: 0.92], version = job.settings.calibration.process.kernelValue
        let share = version <= 1 ? 0.55 : shares[version] ?? 1
        try color(from, to: to, job, most: most, Color(tint: Float(job.settings.calibration.shadowTint / 100 * share), uses: Color.tint))
    }
    /// The color stages not yet run: one table where `apply` folds them into one, else the curve pass with its own.
    private func color(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        let s = job.settings, curve = s.curve.normalized
        let tone = curve.toneTable(), red = curve.channelTable(curve.red), green = curve.channelTable(curve.green),
            blue = curve.channelTable(curve.blue)
        let curves = (0..<256).map { SIMD4<Float>(tone[$0], red[$0], green[$0], blue[$0]) }
        let mixing = CameraRawTables.mixerStages(for: s.mixer), grading = CameraRawTables.gradingStages(for: s.grading)
        let folds = !s.mixer.drawsPoints && s.curve.refineSaturation == 0 && !s.curveOutgrowsTable(after: job.after)
        guard job.paintsColor, !folds else {
            let folded = job.paintsColor && s.curve.adjusts
            let table = try composed(job.after, curves: folded ? curves : nil, later: job.paintsColor ? mixing + grading : [],
                                     name: "after")
            return try color(from, to: to, job, most: most, Color(uses: table == nil ? 0 : Color.before), before: table)
        }
        let before = try composed(job.after, name: "after"), mixer = try composed(mixing, name: "mixer"),
            grade = try composed(grading, name: "grade")
        let points = Self.points(s.mixer.drawnPoints)
        let uses = Color.curve | (before == nil ? 0 : Color.before) | (mixer == nil ? 0 : Color.mixer) | (grade == nil ? 0 : Color.grade)
        try color(from, to: to, job, most: most,
                  Color(refine: Float(curve.refineSaturation / 100), points: Int32(points.count), uses: uses),
                  before: before, curves: curves, mixer: mixer, points: points, grade: grade, skins: s.mixer.skins)
    }
    private static func points(_ colors: [CameraRawPointColor]) -> [Point] {
        let given = CameraRawMixerSettings.floats(of: colors)
        return stride(from: 0, to: given.count, by: CameraRawPointColor.numbers).map { i -> Point in
            func three(_ at: Int) -> SIMD3<Float> { SIMD3(given[i + at], given[i + at + 1], given[i + at + 2]) }
            return Point(at: three(0), shift: three(3), reach: three(6), color: three(10), uniformity: given[i + 9], current: given[i + 13])
        }
    }
    private func color(_ from: Layer, to: Layer, _ job: Job, most: Float, _ parameters: Color, before: MTLBuffer? = nil,
                       curves: [SIMD4<Float>] = [], mixer: MTLBuffer? = nil, points: [Point] = [], grade: MTLBuffer? = nil,
                       skins: DrawnSkinTones? = nil) throws {
        let none = try scratch("none", 16), owners = try skins.map { try self.owners($0.map) }
        let group = skins.map { skins in
            let to = skins.toCells
            return People(turn: SIMD4(Float(to.a), Float(to.b), Float(to.c), Float(to.d)), from: SIMD2(Float(to.tx), Float(to.ty)),
                          size: [Int32(skins.map.width), Int32(skins.map.height)], count: Int32(skins.points.count))
        } ?? People()
        try pass("cr_color", from, to: to, most: most) { encoder in
            encoder.set(parameters, 1)
            for (index, buffer) in [(2, before), (4, mixer), (6, grade)] { encoder.setBuffer(buffer ?? none, offset: 0, index: index) }
            encoder.set(curves.isEmpty ? [SIMD4<Float>()] : curves, 3)
            encoder.set(points.isEmpty ? [Point()] : points, 5)
            encoder.setBuffer(owners ?? none, offset: 0, index: 7)
            encoder.set(group, 8)
            encoder.set(skins.map { Self.points($0.points) } ?? [Point()], 9)
        }
    }
    /// Whose each place is, on the GPU once for as long as the same map is drawn.
    private func owners(_ map: PeopleMap) throws -> MTLBuffer {
        if let known = buffers["owners"], ownersMap === map { return known }
        let owners = map.owners
        guard let made = device.makeBuffer(bytes: owners, length: owners.count, options: .storageModeShared) else { throw Failure.outOfMemory }
        buffers["owners"] = made
        ownersMap = map
        return made
    }
    private var ownersMap: PeopleMap?

    /// `stages`, then `curves` and `later`, as one table: `CameraRawTables.compose`, and `foldingColor` with the latter two.
    private func composed(_ stages: [CameraRawStage], curves: [SIMD4<Float>]? = nil, later: [CameraRawStage] = [],
                          name: String) throws -> MTLBuffer? {
        guard !stages.isEmpty || !later.isEmpty || curves != nil, let tables = CameraRawTables.tables else { return nil }
        let given = (stages + later).map { stage -> ComposedStage in
            var stage = stage, composed = ComposedStage()
            withUnsafeBytes(of: &stage.table) { from in withUnsafeMutableBytes(of: &composed.table) { to in
                let from = from.bindMemory(to: UnsafePointer<UInt8>?.self), to = to.bindMemory(to: Int32.self)
                for i in 0..<8 { to[i] = from[i].map { Int32(UnsafePointer(tables).distance(to: $0) / CameraRawTables.entries) } ?? -1 }
            } }
            composed.weight = stage.weight
            return composed
        }
        // The kernel stops there; all the sliders there are come to fewer.
        guard given.count < 64 else { throw Failure.unsupported }
        let side = CameraRawTables.grid, count = side * side * side
        let out = try scratch(name, count * 16), measured = try measuredTables()
        try dispatch(Kind("cr_compose"), across: count, down: 1, pixels: count, group: (64, 1)) { encoder in
            encoder.setBuffer(out, offset: 0, index: 0)
            encoder.set(Compose(before: Int32(stages.count), after: Int32(later.count), curves: curves == nil ? 0 : 1), 1)
            encoder.set(given + [ComposedStage()], 2)
            encoder.setBuffer(measured, offset: 0, index: 3)
            encoder.set(curves ?? [SIMD4<Float>()], 4)
        }
        return out
    }
    /// Every measured table, on the GPU once.
    private func measuredTables() throws -> MTLBuffer {
        if let known = buffers["tables"] { return known }
        guard let tables = CameraRawTables.everyTable, let start = tables.baseAddress,
              let made = device.makeBuffer(bytes: start, length: tables.count,
                                           options: .storageModeShared) else { throw Failure.outOfMemory }
        buffers["tables"] = made
        return made
    }

    // MARK: Measures of the whole photo

    /// Measures what `stage` needs of all of `layer`, the whole photo as it comes to that stage, unless that is known.
    private func measure(for stage: Stage, at index: Int, _ layer: Layer, _ job: Job) throws {
        let source = job.source
        guard isMissing(for: stage, job, keepsNoiseLevel: false) else { return }
        switch stage {
        case .shadows: try measureShadows(at: index, layer, job)
        case .effects:
            let sums = try source.haze?.sums ?? buffer(16)
            try measureHaze(layer, into: sums)
            source.haze = (job.key(before: stage), sums)
        case .luminanceNoise:
            let sums = try source.noise?.sums ?? buffer(16), luma = try take(.rg16Unorm, layer.region)
            try brightness(of: layer, into: Layer(texture: luma, region: layer.region))
            let across = (source.width + 15) / 16, down = (source.height + 15) / 16, blocks = try scratch("blocks", across * down * 16)
            try dispatch(Kind("cr_noise_sums"), across: across, down: down, pixels: source.width * 16,
                         frame: frame(Layer(texture: luma, region: layer.region))) { encoder in
                encoder.setTexture(luma, index: 0); encoder.setBuffer(blocks, offset: 0, index: 1); encoder.set(Int32(across), 2)
            }
            try reduce(blocks, across * down, into: sums)
            give(luma)
            source.noise = (job.key(before: stage), sums)
        default: break
        }
    }
    /// `dehaze_haze`.
    private func measureHaze(_ layer: Layer, into haze: MTLBuffer) throws {
        let region = layer.region, frame = frame(layer), threshold = try scratch("threshold", 16)
        // Zero as it is made, and used once.
        guard let levels = device.makeBuffer(length: 256 * 4, options: .storageModeShared) else { throw Failure.outOfMemory }
        try dispatch(Kind("cr_haze_levels"), across: (region.width + 127) / 128 * 32, down: (region.height + 127) / 128 * 32,
                     pixels: region.width * 4, least: 32,
                     group: (32, 32), frame: frame) { encoder in
            encoder.setTexture(layer.texture, index: 0); encoder.setBuffer(levels, offset: 0, index: 1)
            encoder.setThreadgroupMemoryLength(1024, index: 0)
        }
        try dispatch(Kind("cr_haze_threshold"), across: 1, down: 1, pixels: 256) { encoder in
            encoder.setBuffer(levels, offset: 0, index: 0); encoder.setBuffer(threshold, offset: 0, index: 1)
        }
        let across = (region.width + 15) / 16, down = (region.height + 15) / 16, blocks = try scratch("blocks", across * down * 16)
        try dispatch(Kind("cr_haze_sums"), across: across, down: down, pixels: region.width * 16, frame: frame) { encoder in
            encoder.setTexture(layer.texture, index: 0); encoder.setBuffer(threshold, offset: 0, index: 1)
            encoder.setBuffer(blocks, offset: 0, index: 2); encoder.set(Int32(across), 3)
        }
        try reduce(blocks, across * down, into: haze)
    }
    /// `count` groups of four sums added up into the first of `into`.
    private func reduce(_ sums: MTLBuffer, _ count: Int, into: MTLBuffer) throws {
        var count = count, input = sums, turn = 0
        repeat {
            let next = (count + 255) / 256, output = try next == 1 ? into : scratch("reduced \(turn)", next * 16), from = input,
                entries = UInt32(count)
            try dispatch(Kind("cr_reduce"), across: next, down: 1, pixels: count, group: (32, 1)) { encoder in
                encoder.setBuffer(from, offset: 0, index: 0); encoder.setBuffer(output, offset: 0, index: 1); encoder.set(entries, 2)
            }
            input = output; count = next; turn += 1
        } while count > 1
    }

    // MARK: Shadows

    fileprivate struct Shadows {
        var low = SIMD2<Int32>(), scale: Int32 = 1, xCount: Int32 = 0, kCount: Int32 = 0
        var xLow: Float = 0, xStep: Float = 0, kLow: Float = 0, kStep: Float = 0, hasShown: Int32 = 0, pad: Int32 = 0
        init(_ tables: CameraRawShadows.Tables, _ full: Region) {
            let cell = max(1, min(full.width, full.height) / 384)
            low = [Int32((full.width + cell - 1) / cell), Int32((full.height + cell - 1) / cell)]; scale = Int32(cell)
            xCount = Int32(tables.xCount); kCount = Int32(tables.kCount)
            xLow = tables.xLow; xStep = tables.xStep; kLow = tables.kLow; kStep = tables.kStep
        }
    }

    /// The reference and the small copy's smoothed terms, from the photo as Shadows gets it.
    private func measureShadows(at index: Int, _ layer: Layer, _ job: Job) throws {
        guard let tables = CameraRawShadows.tables else { return }
        let source = job.source, whole = source.whole
        var p = Shadows(tables, whole), shown = layer
        if source.deep {
            // Which pixels are textured is told from the 8-bit copy, through the same stages.
            shown = Layer(texture: try source.shown ?? shownCopy(of: source), region: whole)
            for stage in job.stages[..<index] {
                let next = Layer(texture: try take(.rgba8Unorm, whole), region: whole)
                try run(stage, shown, to: next, job, most: 255)
                if shown.texture !== source.shown { give(shown.texture) }
                shown = next
            }
            p.hasShown = 1
        }
        let width = Int(p.low.x), height = Int(p.low.y), small = Region(x: 0, y: 0, width: width, height: height)
        let sums = try scratch("cells", width * height * 16), total = try scratch("cell total", 16),
            reference = try source.shadows?.reference ?? buffer(16)
        let cells = try take(.rg32Float, small), other = try take(.rg32Float, small),
            low = try source.shadows?.low ?? texture(.rg32Float, width, height)
        let parameters = p, compared = shown.texture
        try dispatch(Kind("cr_shadow_cells"), across: width, down: height, pixels: whole.width * Int(p.scale),
                     frame: frame(layer)) { encoder in
            for (index, texture) in [layer.texture, cells, compared].enumerated() { encoder.setTexture(texture, index: index) }
            encoder.set(parameters, 1); encoder.setBuffer(sums, offset: 0, index: 2)
        }
        try reduce(sums, width * height, into: total)
        try dispatch(Kind("cr_shadow_reference"), across: 1, down: 1, pixels: 1) { encoder in
            encoder.setBuffer(total, offset: 0, index: 0); encoder.setBuffer(reference, offset: 0, index: 1)
        }
        let window = Box(radius: Int32(max(1, (0.25 * Double(min(width, height))).rounded(.toNearestOrAwayFromZero))), epsilon: 1.5)
        try box(cells, other, small, vertical: false, source: 3, shrinks: true, window, reference: reference)
        try box(other, low, small, vertical: true, result: 1, shrinks: true, window)
        try box(low, other, small, vertical: false, shrinks: true, window)
        try box(other, low, small, vertical: true, shrinks: true, window)
        for texture in [cells, other] { give(texture) }
        if source.deep, shown.texture !== source.shown { give(shown.texture) }
        source.shadows = (job.key(before: .shadows), low, reference)
    }
    private func shownCopy(of source: Source) throws -> MTLTexture {
        let context = try BrushRaster.copy(try DeepLayer.dithered(source.image))
        let made = try withExtendedLifetime(context) {
            try sent(context.data, source.width, source.height, rowBytes: context.bytesPerRow, .rgba8Unorm, bytes: 4)
        }
        source.shown = made
        return made
    }

    private func shadows(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        guard let tables = CameraRawShadows.tables, let measured = job.source.shadows else { throw Failure.unsupported }
        let whole = job.source.whole, p = Shadows(tables, whole), terms = try scratch("terms", tables.xCount * 16)
        let normal = Double(max(whole.width, whole.height)) / job.scale >= tables.normalFrom
        let coefficients = CameraRawShadows.coefficients(for: job.settings.shadows, set: normal ? 1 : 0, in: tables)
        guard let given = device.makeBuffer(bytes: coefficients, length: coefficients.count * 4,
                                            options: .storageModeShared) else { throw Failure.outOfMemory }
        try dispatch(Kind("cr_shadow_terms"), across: tables.xCount, down: 1, pixels: tables.xCount, group: (32, 1)) { encoder in
            encoder.setBuffer(measured.reference, offset: 0, index: 0); encoder.set(p, 1)
            encoder.setBuffer(given, offset: 0, index: 2); encoder.setBuffer(terms, offset: 0, index: 3)
        }
        try pass("cr_shadow_apply", from, to: to, most: most) { encoder in
            encoder.setTexture(measured.low, index: 2); encoder.set(p, 1)
            encoder.setBuffer(measured.reference, offset: 0, index: 2); encoder.setBuffer(terms, offset: 0, index: 3)
        }
    }

    // MARK: Planes and their means

    fileprivate struct Box { var radius: Int32 = 1, epsilon: Float = 0, threshold: Float = 0, denominator: Float = 1 }

    private func brightness(of layer: Layer, into plane: Layer) throws { try pass("cr_luma", layer, to: plane, most: 255) { _ in } }

    /// One pass of a box mean along rows or columns: see `cr_box` for `source` and `result`.
    private func box(_ input: MTLTexture, _ output: MTLTexture, _ region: Region, vertical: Bool, source: Int32 = 0,
                     result: Int32 = 0, shrinks: Bool = false,
                     _ window: Box, plane: MTLTexture? = nil, reference: MTLBuffer? = nil) throws {
        let run = 128, none = try reference ?? scratch("none", 16)
        try dispatch(Kind("cr_box", vertical: vertical, shrinks: shrinks, source: source, result: result),
                     across: vertical ? region.width : (region.width + run - 1) / run,
                     down: vertical ? (region.height + run - 1) / run : region.height,
                     pixels: vertical ? region.width * run : region.width, group: vertical ? (32, 2) : (2, 32),
                     frame: frame(Layer(texture: input, region: region))) { encoder in
            for (index, texture) in [input, output, plane ?? input].enumerated() { encoder.setTexture(texture, index: index) }
            encoder.set(window, 1); encoder.setBuffer(none, offset: 0, index: 2)
        }
    }
    /// Both passes, for planes whose temporary is `through`.
    private func mean(_ input: MTLTexture, _ output: MTLTexture, through: MTLTexture, _ region: Region, source: Int32 = 0,
                      result: Int32 = 0, _ window: Box) throws {
        try box(input, through, region, vertical: false, source: source, window)
        try box(through, output, region, vertical: true, result: result, window)
    }

    // MARK: Effects

    fileprivate struct Effects {
        var texture: Float = 0, clarity: Float = 0, dehaze: Float = 0, uses: Int32 = 0
        var glow = SIMD4<Float>()
        var amount: Float = 0, darkening: Float = 0, midpoint: Float = 0, roundness: Float = 0, feather: Float = 0, highlights: Float = 0
        var style: Int32 = 0, pad: Int32 = 0
        /// The bits of `uses`, the last two for the colors that go along with Texture and Clarity below zero.
        static let texture: Int32 = 1, clarity: Int32 = 2, dehaze: Int32 = 4, glow: Int32 = 8, vignette: Int32 = 16,
            fineFollows: Int32 = 32, coarseFollows: Int32 = 64
    }
    fileprivate struct Follow {
        var first = SIMD2<Int32>(), here = SIMD2<Int32>(), all = SIMD2<Int32>(), scale: Int32 = 1, pad: Int32 = 0
        /// The means' radius, in squares (`color_follow_start`). Not the shader's.
        var window: Int { Int(pad) }
        init(radius: Int, region: Region, in full: Region) {
            let side = max(1, radius / 4)
            scale = Int32(side)
            first = [Int32(region.x / side), Int32(region.y / side)]
            here = [Int32((region.right - 1) / side), Int32((region.bottom - 1) / side)] &- first &+ 1
            all = [Int32((full.width + side - 1) / side), Int32((full.height + side - 1) / side)]
            pad = Int32(max(1, ((Double(2 * radius + 1) / Double(side) - 1) / 2).rounded(.toNearestOrAwayFromZero)))
        }
    }

    private func effects(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        let s = job.settings, whole = job.source.whole
        let wide = Self.read(by: .effects, for: to.region, s, scale: job.scale, distortion: 0, in: whole)
        let warmth = s.glowWarmth / 100, halation = s.glowStyle == .halation, gain = s.glow / 100 * (s.glowStyle == .bloom ? 1.4 : 1)
        var p = Effects(texture: Float(s.texture / 100 * (s.texture > 0 ? 0.6 : 0.5)),
                        clarity: Float(s.clarity / 100 * (s.clarity > 0 ? 0.85 : 0.5)),
                        dehaze: Float(s.dehaze / 100), amount: Float(s.vignetteAmount), midpoint: Float(s.vignetteMidpoint + 5.9),
                        roundness: Float(min(100, 100 + s.vignetteRoundness)), feather: Float(s.vignetteFeather),
                        highlights: Float(s.vignetteHighlights), style: s.vignetteStyle.kernelValue)
        p.glow = halation ? SIMD4(1, Float(0.35 - 0.3 * warmth), Float(0.2 - 0.2 * warmth), Float(gain))
            : SIMD4(Float(0.75 + 0.25 * warmth), Float(0.6 + 0.2 * warmth), Float(0.75 - 0.6 * warmth), Float(gain))
        // `vignette_darkening`.
        if s.vignetteAmount < 0 { p.darkening = Float(-5.8 * pow(-s.vignetteAmount / 100, 1.43)) }
        for (on, bit) in [(s.texture != 0, Effects.texture), (s.clarity != 0, Effects.clarity), (s.dehaze != 0, Effects.dehaze),
                          (s.glow > 0, Effects.glow), (s.vignetteAmount != 0, Effects.vignette),
                          (s.texture < 0, Effects.fineFollows), (s.clarity < 0, Effects.coarseFollows)] where on { p.uses |= bit }

        let luma = p.uses & (Effects.texture | Effects.clarity | Effects.glow) == 0 ? nil : try take(.r16Unorm, wide)
        if let luma { try brightness(of: from, into: Layer(texture: luma, region: wide)) }
        var fine: MTLTexture?, coarse: MTLTexture?, glow: MTLTexture?
        if let luma, s.texture != 0 { fine = try guided(luma, wide, radius: Self.fineRadius(whole)) }
        if let luma, s.clarity != 0 { coarse = try guided(luma, wide, radius: Self.coarseRadius(whole)) }
        if let luma, s.glow > 0 {
            let threshold = Float(0.55 + 0.4 * (s.glowRange / 100)), through = try take(.r16Unorm, wide), made = try take(.r16Unorm, wide)
            try mean(luma, made, through: through, wide, source: 2,
                     Box(radius: Int32(Self.glowRadius(s, job.scale)), threshold: threshold, denominator: max(0.05, 1 - threshold)))
            give(through); glow = made
        }
        give(luma)
        let fineFollow = Follow(radius: Self.fineRadius(whole), region: wide, in: whole),
            coarseFollow = Follow(radius: Self.coarseRadius(whole), region: wide, in: whole)
        let fineTerms = try s.texture < 0 ? follow(from, fineFollow) : nil,
            coarseTerms = try s.clarity < 0 ? follow(from, coarseFollow) : nil
        let none = try scratch("none", 16), haze = job.source.haze?.sums ?? none, parameters = p
        try pass("cr_effects", from, to: to, beside: wide, most: most) { encoder in
            for (index, texture) in [fine, coarse, glow, fineTerms?.0, fineTerms?.1, coarseTerms?.0, coarseTerms?.1].enumerated() {
                encoder.setTexture(texture ?? from.texture, index: index + 2)
            }
            encoder.set(parameters, 1); encoder.setBuffer(haze, offset: 0, index: 2)
            encoder.set(fineFollow, 3); encoder.set(coarseFollow, 4)
        }
        for texture in [fine, coarse, glow, fineTerms?.0, fineTerms?.1, coarseTerms?.0, coarseTerms?.1] { give(texture) }
    }
    /// `guided_filter_plane`: four passes, its squares, a and b and the last sum worked out within them.
    private func guided(_ luma: MTLTexture, _ region: Region, radius: Int) throws -> MTLTexture {
        let window = Box(radius: Int32(radius), epsilon: 0.01), a = try take(.rg16Unorm, region), b = try take(.rg16Unorm, region),
            out = try take(.r16Unorm, region)
        try box(luma, a, region, vertical: false, source: 1, window)
        try box(a, b, region, vertical: true, result: 1, window)
        try box(b, a, region, vertical: false, window)
        try box(a, out, region, vertical: true, result: 2, window, plane: luma)
        give(a); give(b)
        return out
    }
    /// The colors' small copy, summed up, fitted and averaged (`color_follow_sums`, `color_follow_fit`).
    private func follow(_ from: Layer, _ p: Follow) throws -> (MTLTexture, MTLTexture) {
        let width = Int(p.here.x), height = Int(p.here.y), small = Region(x: 0, y: 0, width: width, height: height),
            window = Box(radius: Int32(p.window))
        let four = try (0..<4).map { _ in try take(.rgba32Float, small) }, (a, b, c, d) = (four[0], four[1], four[2], four[3])
        try dispatch(Kind("cr_follow_sums"), across: width, down: height, pixels: width * Int(p.scale * p.scale),
                     frame: frame(from)) { encoder in
            for (index, texture) in [from.texture, a, b].enumerated() { encoder.setTexture(texture, index: index) }
            encoder.set(p, 1)
        }
        try mean(a, a, through: c, small, window); try mean(b, b, through: d, small, window)
        try dispatch(Kind("cr_follow_fit"), across: width, down: height, pixels: width) { encoder in
            for (index, texture) in four.enumerated() { encoder.setTexture(texture, index: index) }
        }
        try mean(c, c, through: a, small, window); try mean(d, d, through: b, small, window)
        give(a); give(b)
        return (c, d)
    }

    fileprivate struct Grain {
        var strength: Float = 0, rough: Float = 0, size: Float = 1, detail: Float = 1, step: Float = 1, seed: UInt32 = 0,
            fineSeed: UInt32 = 0, pad: UInt32 = 0
    }
    private func grain(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        let s = job.settings, size = s.grainKernelSize
        // `mix32`.
        var fine = job.seed ^ 0xA511E9B3
        fine ^= fine >> 16; fine = fine &* 0x7feb352d; fine ^= fine >> 15; fine = fine &* 0x846ca68b; fine ^= fine >> 16
        let p = Grain(strength: Float(min(1, s.grainAmount / 100)) * 0.35, rough: Float(s.grainRoughness / 100), size: Float(size),
                      detail: Float(max(0.5, size * 0.35)), step: Float(1 / job.scale), seed: job.seed, fineSeed: fine)
        try pass("cr_grain", from, to: to, most: most) { $0.set(p, 1) }
    }

    // MARK: Optics

    fileprivate struct Optics {
        var distortion: Float = 0, purple: Float = 0, purpleLow: Float = 0, purpleHigh: Float = 0
        var green: Float = 0, greenLow: Float = 0, greenHigh: Float = 0, vignette: Float = 0, midpoint: Float = 50, pad: Float = 0
    }
    private func optics(_ kernel: String, _ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        let s = job.settings.optics
        let p = Optics(distortion: Float(job.distortion), purple: Float(s.purpleAmount), purpleLow: Float(s.purpleHueLow),
                       purpleHigh: Float(s.purpleHueHigh),
                       green: Float(s.greenAmount), greenLow: Float(s.greenHueLow), greenHigh: Float(s.greenHueHigh),
                       vignette: Float(job.vignette), midpoint: Float(s.vignetteMidpoint))
        guard let tables = CameraRawTables.tables, let exposure = CameraRawTables.exposureTables else { throw Failure.unsupported }
        let measured = try measuredTables(), offset = UnsafePointer(tables).distance(to: exposure)
        try pass(kernel, from, to: to, most: most) { encoder in
            encoder.set(p, 1)
            if kernel == "cr_fringes" { encoder.setBuffer(measured, offset: offset, index: 2) }
        }
    }

    // MARK: Detail

    fileprivate struct Noise {
        var search: Int32 = 7, patch: Int32 = 2, smoothing: Float = 1, allowance: Float = 1, contrast: Float = 0, area: Float = 25
    }
    private func luminanceNoise(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        guard let measured = job.source.noise?.sums else { throw Failure.unsupported }
        let detail = job.settings.detail, wide = Self.read(by: .luminanceNoise, for: to.region, job.settings, scale: job.scale,
                                                           distortion: 0, in: job.source.whole)
        let strength = detail.noiseLuminance / 100, preserve = detail.noiseLuminanceDetail / 100, patch = job.scale < 0.5 ? 1 : 2
        let p = Noise(search: Int32(min(7, max(3, 7 * job.scale)).rounded(.toNearestOrAwayFromZero)), patch: Int32(patch),
                      smoothing: Float((0.2 + 1.1 * strength) * (1.3 - 0.6 * preserve)), allowance: Float(0.4 + 0.6 * (1 - preserve)),
                      contrast: Float(detail.noiseLuminanceContrast / 100), area: Float((2 * patch + 1) * (2 * patch + 1)))
        let luma = try take(.rg16Unorm, wide), smooth = try take(.r16Unorm, wide)
        try brightness(of: from, into: Layer(texture: luma, region: wide))
        // Whole groups, as every thread of one works for all of it; those past the picture write nothing.
        try dispatch(Kind("cr_nonlocal"), across: (wide.width + 15) / 16 * 16, down: (wide.height + 15) / 16 * 16,
                     pixels: wide.width * 4, least: 16, group: (16, 16),
                     frame: frame(Layer(texture: luma, region: wide))) { encoder in
            encoder.setTexture(luma, index: 0); encoder.setTexture(smooth, index: 1); encoder.set(p, 1)
            encoder.setBuffer(measured, offset: 0, index: 2)
        }
        give(luma)
        var local: MTLTexture?
        if p.contrast != 0 {
            let through = try take(.r16Unorm, wide), made = try take(.r16Unorm, wide)
            try mean(smooth, made, through: through, wide, Box(radius: Int32(Self.radius(2, job.scale))))
            give(through); local = made
        }
        try pass("cr_noise_apply", from, to: to, beside: wide, most: most) { encoder in
            encoder.setTexture(smooth, index: 2); encoder.setTexture(local ?? smooth, index: 3); encoder.set(p, 1)
        }
        give(smooth); give(local)
    }

    fileprivate struct ColorNoise {
        var strength: Float = 0, preserve: Float = 0, reach: Int32 = 1, pad: Int32 = 0, size = SIMD2<Int32>()
    }
    private func colorNoise(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        let detail = job.settings.detail, radius = Int32(Self.colorNoiseRadius(detail, job.scale)), opaque = job.staysOpaque
        let wide = Self.read(by: .colorNoise, for: to.region, job.settings, scale: job.scale, distortion: 0, in: job.source.whole)
        // Without a clear pixel there is no coverage to carry along.
        let format: MTLPixelFormat = opaque ? .rg16Snorm : .rgba16Snorm, planes = try take(format, wide), through = try take(format, wide)
        try pass("cr_color_planes", from, to: Layer(texture: planes, region: wide), most: most) { _ in }
        try mean(planes, planes, through: through, wide, result: opaque ? 0 : 3, Box(radius: radius))
        let p = ColorNoise(strength: Float(detail.noiseColor / 100), preserve: Float(detail.noiseColorDetail / 100), reach: radius,
                           size: [Int32(wide.width), Int32(wide.height)])
        try pass("cr_color_noise", from, to: to, beside: wide, most: most) { $0.setTexture(planes, index: 2); $0.set(p, 1) }
        give(planes); give(through)
    }

    fileprivate struct Edges {
        var size = SIMD2<Int32>(), whole = SIMD2<Int32>(), reach: Int32 = 0, pad: Int32 = 0, perPixel: Float = 0, limit: Float = 0
        var weights = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0),
                       Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
        /// `gaussian_weights`.
        init(sigma: Double) {
            let reach = sigma < 0.2 ? 0 : Int(min(16, (3 * sigma).rounded(.up)))
            let raw = (0...reach).map { reach > 0 ? exp(-0.5 * Double($0 * $0) / (sigma * sigma)) : 1 },
                total = raw.reduce(0, +) * 2 - raw[0]
            self.reach = Int32(reach)
            withUnsafeMutableBytes(of: &weights) { for k in 0...reach { $0.bindMemory(to: Float.self)[k] = Float(raw[k] / total) } }
        }
        /// The gentle blur ahead of the slopes, and the one their products get.
        static let slopeWidth = 1.6
        static func near(_ scale: Double) -> Self { Self(sigma: max(0, slopeWidth * slopeWidth * scale * scale - 0.42).squareRoot()) }
        static func wide(_ scale: Double) -> Self { Self(sigma: max(0.5, 5 * scale)) }
    }
    fileprivate struct Sharpen { var strength: Float = 0, masked: Int32 = 0 }
    private func sharpening(_ from: Layer, to: Layer, _ job: Job, most: Float) throws {
        let detail = job.settings.detail, wide = Self.read(by: .sharpening, for: to.region, job.settings, scale: job.scale,
                                                           distortion: 0, in: job.source.whole)
        let luma = try take(.r16Unorm, wide), blur = try take(.r16Unorm, wide), through = try take(.r16Unorm, wide)
        try brightness(of: from, into: Layer(texture: luma, region: wide))
        try mean(luma, blur, through: through, wide, Box(radius: Int32(Self.sharpenRadius(detail, job.scale))))
        give(through)
        let mask = try detail.sharpenMasking > 0 ? edges(luma, wide, state: from, opaque: job.staysOpaque,
                                                         masking: detail.sharpenMasking, scale: job.scale) : nil
        let p = Sharpen(strength: Float(detail.sharpenAmount / 100 * 1.9 * (0.5 + detail.sharpenDetail / 100)),
                        masked: mask == nil ? 0 : 1)
        try pass("cr_sharpen", from, to: to, beside: wide, most: most) { encoder in
            encoder.setTexture(luma, index: 2); encoder.setTexture(blur, index: 3); encoder.setTexture(mask ?? luma, index: 4)
            encoder.set(p, 1)
        }
        for texture in [luma, blur, mask] { give(texture) }
    }
    /// `sharpen_mask`: how much of the sharpening each pixel of `region` gets.
    private func edges(_ luma: MTLTexture, _ region: Region, state: Layer, opaque: Bool, masking: Double,
                       scale: Double) throws -> MTLTexture {
        let clear = !opaque, size = SIMD2(Int32(region.width), Int32(region.height)), threshold = 0.0018 * (exp(2.8 * masking / 100) - 1)
        var near = Edges.near(scale), wide = Edges.wide(scale)
        let past = Int(wide.reach), tall = Region(x: 0, y: 0, width: region.width, height: region.height + 2 * past)
        let taller = Region(x: 0, y: 0, width: region.width, height: tall.height + 2)
        near.size = size; near.whole = size; near.perPixel = Float(Edges.slopeWidth * scale / 2)
        // Zero tells `cr_gauss` that these sums aren't of brightness and coverage.
        wide.size = size; wide.whole = size; wide.perPixel = 0; wide.limit = Float(threshold * threshold * threshold + 1e-30)
        let light: MTLPixelFormat = clear ? .rg32Float : .r32Float
        func turn(_ kind: Kind, _ input: MTLTexture, _ output: MTLTexture, _ rows: Region, _ p: Edges) throws {
            var frame = frame(state)
            frame.beside = [Int32(region.x - state.region.x), Int32(region.y - state.region.y)]
            try dispatch(kind, across: rows.width, down: rows.height, pixels: rows.width, frame: frame) { encoder in
                for (index, texture) in [input, output, state.texture].enumerated() { encoder.setTexture(texture, index: index) }
                encoder.set(p, 1)
            }
        }
        let a = try take(light, taller), b = try take(light, taller)
        near.pad = Int32(past + 1)
        try turn(Kind("cr_gauss", vertical: true, clear: clear), luma, a, taller, near)
        near.pad = 0
        try turn(Kind("cr_gauss", clear: clear), a, b, taller, near)
        give(a)
        let c = try take(.rgba16Float, tall), d = try take(.rgba16Float, tall), out = try take(.r16Unorm, region)
        near.pad = Int32(past)
        try turn(Kind("cr_slopes", clear: clear), b, c, tall, near)
        give(b)
        try turn(Kind("cr_gauss", clear: clear), c, d, tall, wide)
        give(c)
        wide.pad = -Int32(past); wide.size.y = Int32(tall.height)
        try turn(Kind("cr_gauss", vertical: true, clear: clear, toMask: true), d, out, region, wide)
        give(d)
        return out
    }

    // MARK: Passes and commands

    /// The shaders' `Frame`.
    private struct Frame {
        var full = SIMD2<Int32>(), origin = SIMD2<Int32>(), size = SIMD2<Int32>(), from = SIMD2<Int32>(), beside = SIMD2<Int32>(),
            row: Int32 = 0, most: Float = 255
    }
    /// The size of the photo being worked.
    private var full = SIMD2<Int32>()
    private func frame(_ layer: Layer) -> Frame {
        Frame(full: full, origin: [Int32(layer.region.x), Int32(layer.region.y)],
              size: [Int32(layer.region.width), Int32(layer.region.height)])
    }

    /// A kernel, and what its shader is compiled for: see the function constants there.
    private struct Kind: Hashable {
        let name: String, vertical: Bool, shrinks: Bool, clear: Bool, toMask: Bool, source: Int32, result: Int32
        init(_ name: String, vertical: Bool = false, shrinks: Bool = false, clear: Bool = false, toMask: Bool = false,
             source: Int32 = 0, result: Int32 = 0) {
            self.name = name; self.vertical = vertical; self.shrinks = shrinks; self.clear = clear; self.toMask = toMask
            self.source = source; self.result = result
        }
    }
    private var library: MTLLibrary?, pipelines: [Kind: MTLComputePipelineState] = [:]
    private func pipeline(_ kind: Kind) throws -> MTLComputePipelineState {
        if let known = pipelines[kind] { return known }
        let library = try self.library ?? device.makeLibrary(source: Self.shaders, options: nil), values = MTLFunctionConstantValues()
        self.library = library
        for (index, given) in [kind.vertical, kind.shrinks, kind.clear, kind.toMask].enumerated() {
            var value = given
            values.setConstantValue(&value, type: .bool, index: index)
        }
        for (index, given) in [kind.source, kind.result].enumerated() {
            var value = given
            values.setConstantValue(&value, type: .int, index: index + 4)
        }
        let made = try device.makeComputePipelineState(function: library.makeFunction(name: kind.name, constantValues: values))
        pipelines[kind] = made
        return made
    }

    /// The command being filled, with how many pixels of picture it covers so far, and those sent off for this picture.
    private var command: MTLCommandBuffer?, encoder: MTLComputeCommandEncoder?, covered = 0
    private var underway: [(command: MTLCommandBuffer, done: DispatchSemaphore)] = []
    /// The last one of a picture that was given up while the GPU was at it.
    private var late: MTLCommandBuffer?
    /// Seconds the longest command of the last picture took.
    private(set) var longest = 0.0

    /// `kernel` over every pixel of `to`, from the same places of `from`; the planes `bind` gives along with them cover `beside`.
    private func pass(_ kernel: String, _ from: Layer, to: Layer, beside: Region? = nil, most: Float,
                      _ bind: (MTLComputeCommandEncoder) throws -> Void) throws {
        var frame = frame(from)
        frame.from = [Int32(to.region.x - from.region.x), Int32(to.region.y - from.region.y)]
        if let beside { frame.beside = [Int32(to.region.x - beside.x), Int32(to.region.y - beside.y)] }
        frame.most = most
        try dispatch(Kind(kernel), across: to.region.width, down: to.region.height, pixels: to.region.width, frame: frame) { encoder in
            encoder.setTexture(from.texture, index: 0); encoder.setTexture(to.texture, index: 1)
            try bind(encoder)
        }
    }
    /// Starts a grid of threads, in bands of as many rows as the command at hand has room for. `pixels`: how many of the picture a row of
    /// them covers. `least`: how many rows have to stay together, for groups that must be whole. Without a frame it is small, and
    /// one band.
    private func dispatch(_ kind: Kind, across: Int, down: Int, pixels: Int, least: Int = 1, group: (Int, Int) = (32, 8),
                          frame: Frame? = nil, _ bind: (MTLComputeCommandEncoder) throws -> Void) throws {
        let state = try pipeline(kind)
        // A kernel that counts its threads in one direction wants groups of one row.
        var group = (group.0, down == 1 ? 1 : group.1), row = 0
        while group.0 * group.1 > state.maxTotalThreadsPerThreadgroup, group.1 > 1 { group.1 /= 2 }
        // What a whole group keeps between it takes this many threads.
        guard least == 1 || group.0 * group.1 >= 256 else { throw Failure.unsupported }
        while row < down {
            if covered + pixels * least > pixelsPerCommand { commit() }
            let rows = frame == nil ? down : min(down - row, max(least, (pixelsPerCommand - covered) / pixels / least * least))
            if command == nil { command = try newCommand(); encoder = command?.makeComputeCommandEncoder() }
            guard let encoder else { throw Failure.command }
            encoder.setComputePipelineState(state)
            try bind(encoder)
            if var frame { frame.row = Int32(row); encoder.set(frame, 0) }
            encoder.dispatchThreads(MTLSize(width: across, height: rows, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: group.0, height: group.1, depth: 1))
            covered += rows * pixels
            row += rows
        }
    }
    /// The most commands sent off that nobody has waited for yet. A queue has room for 64: asked for one more it keeps its caller
    /// waiting, however long the GPU takes.
    private static let mostUnderway = 48
    private func newCommand() throws -> MTLCommandBuffer {
        while underway.count >= Self.mostUnderway { try waitForOldest() }
        guard let made = queue.makeCommandBuffer() else { throw Failure.command }
        return made
    }
    private func commit() {
        guard let command else { return }
        encoder?.endEncoding()
        let done = DispatchSemaphore(value: 0)
        command.addCompletedHandler { _ in done.signal() }
        command.commit()
        underway.append((command, done))
        self.command = nil; encoder = nil; covered = 0
    }
    /// Waits for the command that was sent off first, no longer than `patience`.
    private func waitForOldest() throws {
        guard let (command, done) = underway.first else { return }
        guard done.wait(timeout: .now() + patience) == .success else { throw Failure.tooSlow }
        guard command.status == .completed else { throw Failure.command }
        let took = command.gpuEndTime - command.gpuStartTime
        longest = max(longest, took)
        if took > patience { throw Failure.tooSlow }
        underway.removeFirst()
    }
    /// Sends the rest and waits for all of it.
    private func finish() throws {
        commit()
        while !underway.isEmpty { try waitForOldest() }
    }
    /// After an error. The GPU may still be at work, so nothing it could be writing to is used again.
    private func abandon() {
        encoder?.endEncoding()
        command = nil; encoder = nil; covered = 0
        late = underway.last?.command
        underway = []; textures = []; buffers = [:]
        outputs.empty()
    }

    // MARK: Memory

    /// Textures nobody is using, each with how many pictures it has been so for.
    private var textures: [(texture: MTLTexture, idle: Int)] = []
    private var buffers: [String: MTLBuffer] = [:]
    private let outputs: Outputs
    /// Bytes of texture kept for the next picture, how many finished pictures' memory there is, in use or kept, and how many shaders are
    /// compiled. For tests.
    var kept: (textures: Int, pictures: Int, shaders: Int) {
        lock.lock(); defer { lock.unlock() }
        return (textures.reduce(0) { $0 + $1.texture.allocatedSize }, outputs.count, pipelines.count)
    }

    private func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]; descriptor.storageMode = .private
        guard let made = device.makeTexture(descriptor: descriptor) else { throw Failure.outOfMemory }
        return made
    }
    private func buffer(_ length: Int) throws -> MTLBuffer {
        guard let made = device.makeBuffer(length: length, options: .storageModePrivate) else { throw Failure.outOfMemory }
        return made
    }
    /// A free texture with room for `region`, the smallest there is; what it holds past that is anything.
    private func take(_ format: MTLPixelFormat, _ region: Region) throws -> MTLTexture {
        var best: (index: Int, pixels: Int)?
        for (index, (free, _)) in textures.enumerated()
        where free.pixelFormat == format && free.width >= region.width && free.height >= region.height {
            let pixels = free.width * free.height
            if pixels < best?.pixels ?? .max { best = (index, pixels) }
        }
        guard let best else { return try texture(format, region.width, region.height) }
        return textures.remove(at: best.index).texture
    }
    private func give(_ texture: MTLTexture?) { if let texture { textures.append((texture, 0)) } }
    /// Lets go of what the last pictures had no use for.
    private func forgetTextures() {
        textures = textures.filter { $0.idle < 3 }.map { ($0.texture, $0.idle + 1) }
    }
    /// A buffer only the GPU touches, used from picture to picture under its name.
    private func scratch(_ name: String, _ length: Int) throws -> MTLBuffer {
        if let known = buffers[name], known.length >= length { return known }
        let made = try buffer(length)
        buffers[name] = made
        return made
    }

    /// About how much memory `settings` take on a photo this size, or on `part` of it: the photo, two stages' pictures, the finished
    /// one, and the most planes of each kind any stage holds at a time.
    static func bytes(_ settings: CameraRawSettings, width: Int, height: Int, deep: Bool, part: Region?) -> Int {
        let s = settings, detail = s.detail, whole = Region(x: 0, y: 0, width: width, height: height), pixel = deep ? 8 : 4
        var worked = part ?? whole
        for stage in [Stage.sharpening, .colorNoise, .luminanceNoise, .effects] {
            worked = read(by: stage, for: worked, s, scale: 1, distortion: 0, in: whole)
        }
        let all = width * height, shadows = s.shadows != 0, noise = detail.noiseLuminance > 0
        // What is measured of the whole photo is measured after the stages ahead of it.
        let pictures = shadows || s.dehaze != 0 || noise ? all : worked.width * worked.height,
            planes = noise ? all : worked.width * worked.height
        let guided = (s.texture != 0 ? 1 : 0) + (s.clarity != 0 ? 1 : 0)
        let effects = guided > 0 || s.glow > 0 ? 1 + guided + (s.glow > 0 ? 2 : 0) : 0
        let single = max(effects, noise ? detail.noiseLuminanceContrast != 0 ? 3 : 1 : 0, detail.sharpenAmount > 0 ? 3 : 0),
            double = guided > 0 ? 2 : noise ? 1 : 0
        let masks = detail.sharpenAmount > 0 && detail.sharpenMasking > 0
        // The small copies Shadows and the colors that go along are worked on: little of a large photo, much of a small one.
        func cells(_ radius: Int) -> Int {
            let squares = Follow(radius: radius, region: worked, in: whole).here
            return Int(squares.x) * Int(squares.y) * 64
        }
        let cell = max(1, min(width, height) / 384),
            small = (shadows ? all / (cell * cell) * 24 : 0) + (s.texture < 0 ? cells(fineRadius(whole)) : 0)
            + (s.clarity < 0 ? cells(coarseRadius(whole)) : 0)
        // Shadows compares a 16-bit photo's 8-bit copy as well.
        let layer = pixel + (deep && shadows ? 4 : 0), finished = part.map { $0.width * $0.height } ?? all
        return small + (all + 2 * pictures) * layer + finished * pixel
            + planes * (single * 2 + double * 4 + (detail.noiseColor > 0 ? 16 : 0) + (masks ? 32 : 0))
    }

    // MARK: The photo in, the picture out

    private func upload(_ image: CGImage, deep: Bool, ground: Ground) throws -> Source {
        let width = image.width, height = image.height
        func made(_ pixels: UnsafeRawPointer?, _ rowBytes: Int) throws -> Source {
            guard let pixels else { throw Failure.outOfMemory }
            let texture = try sent(pixels, width, height, rowBytes: rowBytes, deep ? .rgba16Unorm : .rgba8Unorm, bytes: deep ? 8 : 4)
            try finish()
            return Source(image, texture: texture, deep: deep,
                          opaque: Self.isOpaque(pixels, width, height, rowBytes: rowBytes, deep: deep), ground: ground)
        }
        if !deep, let plain = GPUCanvasRenderer.plainPixels(of: image) {
            return try withExtendedLifetime(plain) { try made(CFDataGetBytePtr(plain), image.bytesPerRow) }
        }
        let context = try deep ? DeepLayer.canonical(image) : BrushRaster.copy(image)
        return try withExtendedLifetime(context) { try made(context.data, context.bytesPerRow) }
    }
    /// Pixels of so many `bytes`, premultiplied RGBA or a selection's coverage, in a texture only the GPU touches.
    private func sent(_ pixels: UnsafeRawPointer?, _ width: Int, _ height: Int, rowBytes: Int, _ format: MTLPixelFormat, bytes: Int) throws -> MTLTexture {
        let made = try texture(format, width, height), rows = max(1, pixelsPerCommand / width)
        guard let pixels, let staging = device.makeBuffer(length: rowBytes * height,
                                                          options: .storageModeShared) else { throw Failure.outOfMemory }
        memcpy(staging.contents(), pixels, rowBytes * (height - 1) + width * bytes)
        for row in stride(from: 0, to: height, by: rows) {
            commit()
            command = try newCommand()
            guard let blit = command?.makeBlitCommandEncoder() else { throw Failure.command }
            let size = MTLSize(width: width, height: min(rows, height - row), depth: 1)
            blit.copy(from: staging, sourceOffset: row * rowBytes, sourceBytesPerRow: rowBytes,
                      sourceBytesPerImage: rowBytes * size.height, sourceSize: size,
                      to: made, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: row, z: 0))
            blit.endEncoding()
        }
        commit()
        return made
    }
    private static func isOpaque(_ pixels: UnsafeRawPointer, _ width: Int, _ height: Int, rowBytes: Int, deep: Bool) -> Bool {
        for y in 0..<height {
            let row = pixels + y * rowBytes
            if deep {
                let values = row.assumingMemoryBound(to: UInt16.self)
                for x in 0..<width where values[x * 4 + 3] != 65535 { return false }
            } else {
                let values = row.assumingMemoryBound(to: UInt8.self)
                for x in 0..<width where values[x * 4 + 3] != 255 { return false }
            }
        }
        return true
    }
}

/// The memory finished pictures lie in, which the CPU and the GPU both reach. A picture's is free again once nobody holds its image
/// or its texture any more, and two free ones are kept for the pictures to come.
private nonisolated final class Outputs: @unchecked Sendable {
    /// One picture's hold on its memory.
    final class Lease {
        let buffer: MTLBuffer
        private let outputs: Outputs, turn: Int
        init(_ buffer: MTLBuffer, _ outputs: Outputs, turn: Int) { self.buffer = buffer; self.outputs = outputs; self.turn = turn }
        deinit { outputs.back(buffer, turn: turn) }
    }
    /// A picture to be written, by way of its texture.
    struct Output {
        let texture: MTLTexture, lease: Lease, rowBytes: Int

        func picture(of region: MetalCameraRawChain.Region) throws -> MetalCameraRawChain.Picture {
            let deep = texture.pixelFormat == .rgba16Unorm, bits = deep ? 16 : 8
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | (deep ? CGBitmapInfo.byteOrder16Little : .byteOrder32Big).rawValue
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let provider = CGDataProvider(dataInfo: Unmanaged.passRetained(lease).toOpaque(), data: lease.buffer.contents(),
                                                size: rowBytes * region.height,
                                                releaseData: { lease, _, _ in lease.map { Unmanaged<Lease>.fromOpaque($0).release() } }),
                  let image = CGImage(width: region.width, height: region.height, bitsPerComponent: bits, bitsPerPixel: bits * 4,
                                      bytesPerRow: rowBytes, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                                      shouldInterpolate: false, intent: .defaultIntent)
            else { throw MetalCameraRawChain.Failure.outOfMemory }
            return MetalCameraRawChain.Picture(image: image, texture: texture, region: region)
        }
    }

    private let device: MTLDevice, lock = NSLock()
    private var free: [MTLBuffer] = [], turn = 0, made = 0
    nonisolated(unsafe) private static var key: UInt8 = 0
    init(device: MTLDevice) { self.device = device }

    /// How many there are, in use or free.
    var count: Int { lock.lock(); defer { lock.unlock() }; return made }

    func take(_ width: Int, _ height: Int, deep: Bool) throws -> Output {
        // Rows as far apart as any of these GPUs wants them for a texture over a buffer.
        let rowBytes = (width * (deep ? 8 : 4) + 255) / 256 * 256, length = rowBytes * height
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: deep ? .rgba16Unorm : .rgba8Unorm, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]; descriptor.storageMode = .shared
        let lease = try lease(length)
        guard let texture = lease.buffer.makeTexture(descriptor: descriptor, offset: 0,
                                                     bytesPerRow: rowBytes) else { throw MetalCameraRawChain.Failure.outOfMemory }
        // Whoever holds the texture alone, as the canvas does, holds its memory too.
        objc_setAssociatedObject(texture, &Self.key, lease, .OBJC_ASSOCIATION_RETAIN)
        return Output(texture: texture, lease: lease, rowBytes: rowBytes)
    }
    private func lease(_ length: Int) throws -> Lease {
        lock.lock(); defer { lock.unlock() }
        if let index = free.firstIndex(where: { $0.length >= length && $0.length <= 2 * length }) {
            return Lease(free.remove(at: index), self, turn: turn)
        }
        guard let buffer = device.makeBuffer(length: length,
                                             options: .storageModeShared) else { throw MetalCameraRawChain.Failure.outOfMemory }
        made += 1
        return Lease(buffer, self, turn: turn)
    }
    private func back(_ buffer: MTLBuffer, turn: Int) {
        lock.lock(); defer { lock.unlock() }
        if turn == self.turn { free.append(buffer) } else { made -= 1 }
        if free.count > 2 { free.removeFirst(); made -= 1 }
    }
    /// Lets go of the free ones; those in use follow as they come back.
    func empty() {
        lock.lock(); defer { lock.unlock() }
        made -= free.count
        free = []; turn += 1
    }
}

private nonisolated extension MTLComputeCommandEncoder {
    func set<T>(_ values: [T], _ index: Int) {
        values.withUnsafeBytes { bytes in if let start = bytes.baseAddress { setBytes(start, length: bytes.count, index: index) } }
    }
    func set<T>(_ value: T, _ index: Int) { set([value], index) }
}

private nonisolated extension CameraRawSettings {
    /// Something for every stage, so that all the shaders are compiled.
    static let everyStage: CameraRawSettings = {
        var s = CameraRawSettings()
        s.exposure = 0.2; s.shadows = 20; s.texture = -20; s.clarity = 20; s.dehaze = 10; s.glow = 10; s.vignetteAmount = -10
        s.grainAmount = 10
        s.optics.distortion = 5; s.optics.removeChromaticAberration = true; s.optics.purpleAmount = 10
        s.detail.noiseLuminance = 10; s.detail.noiseLuminanceContrast = 10; s.detail.noiseColor = 10
        s.detail.sharpenAmount = 20; s.detail.sharpenMasking = 20
        return s
    }()
}
