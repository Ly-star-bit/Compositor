import AppKit
import CoreImage
import Metal
import QuartzCore

/// The canvas composited on the GPU. Core Graphics composites every layer on the CPU, about 5 ms for each full-size
/// layer on a Retina screen, on every frame of a drag, pan or zoom; here the layers stay on the GPU as textures and a
/// frame only places them again.
///
/// Everything is laid out in pixel coordinates with y pointing down, as the pixels sit in a texture: an image's top
/// row is its row 0, and the frame's row 0 is the top of the view. Blending happens in sRGB, not linear light, as it
/// does on the canvas and in Photoshop.
@MainActor final class GPUCanvasRenderer {
    static let shared: GPUCanvasRenderer? = GPUCanvasRenderer()

    // Metal's and Core Image's own objects work from any thread.
    nonisolated let device: MTLDevice
    nonisolated let queue: MTLCommandQueue
    nonisolated let context: CIContext
    nonisolated let space = CGColorSpace(name: CGColorSpace.sRGB)!

    private struct Key: Hashable {
        let id: ObjectIdentifier
        let level: Int
    }
    private struct Entry {
        /// Held so the identifier can't be reused by another object while the texture is kept.
        let source: AnyObject
        let image: CIImage
        var used: Int
        /// Frames it's kept after its last use.
        var keep: Int
        let bytes: Int
    }
    private var textures: [Key: Entry] = [:]
    /// What a canvas last drew from before it left its window, as when another tab is shown, for when it comes back: put into
    /// textures again, 30 layers held the window for 0.3 s and 100 for 0.8. The pictures are held weakly, so none outlives
    /// its document, and another at the same address isn't taken for it.
    private struct Resting {
        private(set) weak var source: AnyObject?
        let image: CIImage
        let bytes: Int
        /// The later, the longer it stays.
        let left: Int
    }
    private var resting: [Key: Resting] = [:]
    private var canvasesLeft = 0
    /// The most those take up together, 512 MB on a Mac with 16 GB or more, and any one of them a sixteenth of it: the
    /// reductions a document seen whole is drawn from, not the full size of a photo. Set by tests.
    var restingLimit = min(512 << 20, Int(ProcessInfo.processInfo.physicalMemory / 32))
    /// Pictures put into textures by the main thread, and what rests. Read by tests.
    private(set) var uploads = 0
    var restingBytes: Int { resting.values.reduce(0) { $0 + $1.bytes } }
    private var frame = 0
    /// Textures not used for this many frames are let go.
    private let keepFrames = 90

    /// A stroke in progress as one texture: the layer's old pixels (or old mask) with the stroke's tiles written in as
    /// they change, so a frame uploads only the tiles the last few dabs touched.
    private final class StrokeTexture {
        let texture: MTLTexture
        let image: CIImage
        var written: [CGPoint: ObjectIdentifier] = [:]
        init(texture: MTLTexture, image: CIImage) {
            self.texture = texture
            self.image = image
        }
    }
    private var strokes: [ObjectIdentifier: (stroke: BrushStroke, texture: StrokeTexture, used: Int)] = [:]

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        // Extended sRGB: the same blending as sRGB, with an HDR layer's light brighter than white carried through rather
        // than clipped, so an adjustment over it (Exposure turned down) brings its highlights into view.
        context = CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: DeepLayer.hdrSpace, .cacheIntermediates: false])
        // Once the canvas stops redrawing, what its last frame didn't use goes; frames alone would never count past it.
        idle = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.frame == self.lastIdleFrame { self.release(keepingLastFrame: true) }
                self.lastIdleFrame = self.frame
                self.resting = self.resting.filter { $0.value.source != nil }
            }
        }
        // Short of memory, the system says so: what the last frame didn't use goes, and everything when it's critical —
        // the next frame uploads what it needs again.
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.releaseUnderPressure(critical: self.pressure.data.contains(.critical))
            }
        }
        pressure.resume()
    }
    private var idle: Timer?
    private var lastIdleFrame = -1
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)

    func releaseUnderPressure(critical: Bool) {
        resting = [:]
        release(keepingLastFrame: !critical)
    }

    /// The frame being drawn, for `rest(from:)`.
    var currentFrame: Int { frame }

    /// A canvas has left its window: what `last`, the last frame it drew, was drawn from rests, the smallest first while
    /// there's room, and what rested for canvases that left before it makes way. The remainder goes as it always did, once
    /// the canvas is idle: until then coming back finds that too.
    func rest(from last: Int) {
        canvasesLeft += 1
        var bytes = 0
        for (key, entry) in textures.sorted(by: { $0.value.bytes < $1.value.bytes })
        where entry.used == last && entry.keep == keepFrames && entry.bytes <= restingLimit / 16 {
            guard bytes + entry.bytes <= restingLimit else { break }
            bytes += entry.bytes
            resting[key] = Resting(source: entry.source, image: entry.image, bytes: entry.bytes, left: canvasesLeft)
            textures[key] = nil
        }
        for (key, rest) in resting.sorted(by: { $0.value.left > $1.value.left }) where rest.left != canvasesLeft {
            if rest.source == nil || bytes + rest.bytes > restingLimit { resting[key] = nil } else { bytes += rest.bytes }
        }
    }

    /// The texture held for `key`, one that was resting among them.
    private func known(_ key: Key, _ source: AnyObject, keep: Int) -> CIImage? {
        if let rest = resting.removeValue(forKey: key), textures[key] == nil, rest.source === source {
            textures[key] = Entry(source: source, image: rest.image, used: frame, keep: keep, bytes: rest.bytes)
        }
        guard var entry = textures[key] else { return nil }
        entry.used = frame
        entry.keep = max(entry.keep, keep)
        textures[key] = entry
        return entry.image
    }

    nonisolated private static func bytes(_ width: Int, _ height: Int, level: Int, format: MTLPixelFormat) -> Int {
        let size = size(width, height, level: level)
        return Int(size.width * size.height) * (format == .r8Unorm ? 1 : format == .rgba8Unorm ? 4 : 8)
    }

    /// Lets go of textures: all but the ones the last frame drew from, or all of them.
    private func release(keepingLastFrame: Bool) {
        let last = frame - 1
        textures = keepingLastFrame ? textures.filter { $0.value.used >= last } : [:]
        strokes = keepingLastFrame ? strokes.filter { $0.value.used >= last } : [:]
    }

    /// `image` as a texture, `level` halvings smaller (sharp reductions for zooming out, as `DownsampleCache` makes on
    /// the CPU). A mask comes back with its values in the red channel. A `transient` image — one that's replaced every
    /// frame, like a Smudge stroke's — is kept only for the frame it's drawn in, and reduced as it's drawn.
    /// `image` worked out now and kept in a texture, in the working space at its precision, so drawing it later costs a
    /// read rather than everything it was made from. Nil when it's unbounded or too big to keep.
    func keep(_ image: CIImage) -> CIImage? {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return nil }
        let bounds = extent.integral
        guard bounds.width <= 16384, bounds.height <= 16384, bounds.width * bounds.height <= 16_000_000 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: Int(bounds.width),
                                                                  height: Int(bounds.height), mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        // Over whole pixels: an image that starts between two would be drawn into the texture off by that fraction. In Core
        // Image's own commands, on the queue the frames go to. Given one of ours, it works a large image in tiles and writes
        // them all at the end: by then a kernel's (`FollowingKernel`) all held the last one, and that showed in every place.
        context.render(image.composited(over: CIImage.clear.cropped(to: bounds)), to: texture, commandBuffer: nil, bounds: bounds, colorSpace: DeepLayer.hdrSpace)
        guard let read = CIImage(mtlTexture: texture, options: [.colorSpace: DeepLayer.hdrSpace]) else { return nil }
        return read.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY)).cropped(to: extent)
    }

    func image(_ image: CGImage, level: Int = 0, mask: Bool = false, transient: Bool = false) -> CIImage? {
        texture(image, level: level, mask: mask, transient: transient, drawing: true)
    }

    /// The texture for one level of `image`. Each reduction is made from the one a level up (sharp halvings, as
    /// `DownsampleCache` makes them); one used only to make a smaller one — the full size, zoomed out — goes at the end of
    /// the frame, as nothing draws from it. On a large document seen whole, that full size was most of the memory.
    private func texture(_ image: CGImage, level: Int, mask: Bool, transient: Bool, drawing: Bool) -> CIImage? {
        let key = Key(id: ObjectIdentifier(image), level: transient ? 0 : level)
        let keep = transient ? 1 : drawing || level > 0 ? keepFrames : 0
        let found: CIImage?
        if let known = known(key, image, keep: keep) {
            found = known
        } else {
            let made: CIImage?
            if level == 0 || transient {
                made = upload(image, mask: mask)
                uploads += 1
            } else if let larger = texture(image, level: level - 1, mask: mask, transient: false, drawing: false) {
                made = reduce(larger, from: Self.size(image.width, image.height, level: level - 1),
                              to: Self.size(image.width, image.height, level: level), mask: mask,
                              format: Self.format(of: image, mask: mask))
            } else { made = nil }
            guard let made else { return nil }
            textures[key] = Entry(source: image, image: made, used: frame, keep: keep,
                                  bytes: Self.bytes(image.width, image.height, level: key.level, format: Self.format(of: image, mask: mask)))
            found = made
        }
        guard transient, level > 0, let found else { return found }
        return Self.reduced(found, width: image.width, height: image.height, level: level)
    }

    /// Whether `image` can be drawn at `level` without the main thread putting it into a texture first.
    func holds(_ image: CGImage, level: Int) -> Bool {
        let key = Key(id: ObjectIdentifier(image), level: level)
        return textures[key] != nil || resting[key]?.source === image
    }

    /// Puts `image` into the texture for `level` off the main thread, so the next frame can draw from it at once: 25 ms
    /// for 24 megapixels.
    func send(_ image: CGImage, level: Int) async {
        guard !holds(image, level: level) else { return }
        let made = await Task.detached(priority: .userInitiated) {
            self.upload(image, mask: false).flatMap { self.halved($0, of: image, level: level) }
        }.value
        if let made { take(made) }
    }

    /// A picture on the GPU already, with its reductions, for `take`.
    struct Ready: Sendable {
        let image: CGImage
        /// The picture itself, then each halving.
        fileprivate let levels: [CIImage]
    }

    /// `texture`, which holds `image`'s pixels in the layout an upload gives them, made ready to be drawn at `level`
    /// without an upload. Off the main thread: it waits for the GPU to make the halvings. Nil when it couldn't.
    nonisolated func ready(_ texture: MTLTexture, for image: CGImage, level: Int) -> Ready? {
        guard texture.width == image.width, texture.height == image.height, texture.pixelFormat == Self.format(of: image, mask: false) else { return nil }
        return wrap(texture, mask: false).flatMap { halved($0, of: image, level: level) }
    }

    /// Has `made` drawn wherever its image is, from now on: the canvas looks textures up by their image.
    func take(_ made: Ready) {
        let image = made.image, level = made.levels.count - 1
        // The full size, zoomed out, is done with, as in `texture(_:level:)`.
        for (step, texture) in made.levels.enumerated() where step > 0 || level == 0 {
            textures[Key(id: ObjectIdentifier(image), level: step)] = Entry(source: image, image: texture, used: frame, keep: keepFrames,
                bytes: Self.bytes(image.width, image.height, level: step, format: Self.format(of: image, mask: false)))
        }
    }

    /// `texture`, all of `image`, and its halvings down to `level`.
    nonisolated private func halved(_ texture: CIImage, of image: CGImage, level: Int) -> Ready? {
        var made = [texture]
        for step in 0..<level {
            guard let smaller = reduce(made[step], from: Self.size(image.width, image.height, level: step),
                                       to: Self.size(image.width, image.height, level: step + 1), mask: false,
                                       format: Self.format(of: image, mask: false)) else { return nil }
            made.append(smaller)
        }
        return Ready(image: image, levels: made)
    }

    /// Lets go of `image`'s textures now: another has taken its place.
    func release(_ image: CGImage) {
        textures = textures.filter { $0.key.id != ObjectIdentifier(image) }
        resting = resting.filter { $0.key.id != ObjectIdentifier(image) }
    }

    /// The levels of `image` held as textures, for checking what the cache keeps.
    func cachedLevels(of image: CGImage) -> [Int] {
        let rests = resting.filter { $0.value.source === image }.map(\.key)
        return (textures.keys.filter { $0.id == ObjectIdentifier(image) } + rests).map(\.level).sorted()
    }

    /// A grid `level` halvings smaller, each rounded up as `DownsampleCache` rounds them.
    nonisolated static func size(_ width: Int, _ height: Int, level: Int) -> CGSize {
        CGSize(width: max(1, (width + (1 << level) - 1) >> level), height: max(1, (height + (1 << level) - 1) >> level))
    }

    /// `stroke`'s grid as it stands: the layer's old pixels, or for a mask stroke its old mask (revealing past it), with
    /// every tile the stroke has changed written over them.
    func image(_ stroke: BrushStroke, base: CIImage?) -> CIImage? {
        let id = ObjectIdentifier(stroke)
        let entry: StrokeTexture
        if let known = strokes[id] {
            entry = known.texture
        } else {
            guard let texture = texture(width: stroke.width, height: stroke.height, mask: stroke.isMask),
                  let image = wrap(texture, mask: stroke.isMask), let buffer = queue.makeCommandBuffer() else { return nil }
            let grid = CGRect(x: 0, y: 0, width: stroke.width, height: stroke.height)
            // Transparent past the old pixels; a mask is its background past its old values (see LayerMask.background),
            // as the stroke's own tiles start and as it's committed. White there showed a hiding mask's edges revealing.
            let edge = stroke.maskBackground
            var start = (stroke.isMask ? CIImage(color: CIColor(red: edge, green: edge, blue: edge)) : CIImage.clear).cropped(to: grid)
            if let base {
                let placed = base.clampedToExtent().transformed(by: CGAffineTransform(
                    scaleX: stroke.sourceRect.width / base.extent.width, y: stroke.sourceRect.height / base.extent.height)
                    .concatenating(CGAffineTransform(translationX: stroke.sourceRect.minX, y: stroke.sourceRect.minY)))
                start = placed.cropped(to: stroke.sourceRect).composited(over: start)
            }
            context.render(start, to: texture, commandBuffer: buffer, bounds: grid, colorSpace: space)
            buffer.commit()
            buffer.waitUntilCompleted()
            entry = StrokeTexture(texture: texture, image: image)
        }
        strokes[id] = (stroke, entry, frame)
        let writes = TileWrites(renderer: self, into: entry.texture, mask: stroke.isMask)
        for patch in stroke.patches {
            let key = patch.rect.origin, identity = ObjectIdentifier(patch.image)
            guard entry.written[key] != identity else { continue }
            if writes.place(patch.image, at: patch.rect) { entry.written[key] = identity }
        }
        writes.commit()
        return entry.image
    }

    /// Tiles written into a texture the GPU has drawn into: each is uploaded to a small texture of its own and copied into
    /// place by the GPU, in order with everything else it does to that texture. Written straight into the texture's
    /// memory instead, a tile isn't seen on every GPU — a virtual machine's keeps its own copy, and parts of the texture
    /// came out empty.
    private final class TileWrites {
        let renderer: GPUCanvasRenderer
        let texture: MTLTexture
        let mask: Bool
        private var buffer: MTLCommandBuffer?
        private var blit: MTLBlitCommandEncoder?
        init(renderer: GPUCanvasRenderer, into texture: MTLTexture, mask: Bool) {
            self.renderer = renderer
            self.texture = texture
            self.mask = mask
        }
        /// Writes `image`, which covers `rect` of the texture, clipped to the texture. False when there was nothing to write.
        @discardableResult
        func place(_ image: CGImage, at rect: CGRect) -> Bool {
            let bounds = rect.integral.intersection(CGRect(x: 0, y: 0, width: texture.width, height: texture.height))
            guard !bounds.isEmpty, image.width == Int(rect.width.rounded()), image.height == Int(rect.height.rounded()),
                  let pixels = try? (mask ? GPUCanvasRenderer.grayCopy(image) : BrushRaster.copy(image)), let data = pixels.data
            else { return false }
            let w = Int(bounds.width), h = Int(bounds.height)
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: w, height: h, mipmapped: false)
            descriptor.storageMode = .shared
            guard let staging = renderer.device.makeTexture(descriptor: descriptor) else { return false }
            let bytes = mask ? 1 : 4
            let offset = Int(bounds.minY - rect.minY.rounded()) * pixels.bytesPerRow + Int(bounds.minX - rect.minX.rounded()) * bytes
            staging.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data + offset, bytesPerRow: pixels.bytesPerRow)
            if blit == nil {
                buffer = renderer.queue.makeCommandBuffer()
                blit = buffer?.makeBlitCommandEncoder()
            }
            blit?.copy(from: staging, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                       sourceSize: MTLSize(width: w, height: h, depth: 1), to: texture, destinationSlice: 0, destinationLevel: 0,
                       destinationOrigin: MTLOrigin(x: Int(bounds.minX), y: Int(bounds.minY), z: 0))
            return true
        }
        /// Sends the copies. Frames drawn from the texture come after them on the same queue.
        func commit() {
            blit?.endEncoding()
            buffer?.commit()
        }
    }

    /// A painted layer's tiles put together into one texture, redone only when the raster is replaced.
    func image(_ raster: RasterSnapshot, level: Int = 0) -> CIImage? { texture(raster, level: level, drawing: true) }

    private func texture(_ raster: RasterSnapshot, level: Int, drawing: Bool) -> CIImage? {
        let key = Key(id: ObjectIdentifier(raster), level: level)
        let keep = drawing || level > 0 ? keepFrames : 0
        if let known = known(key, raster, keep: keep) { return known }
        let made: CIImage?
        if level == 0 {
            made = assemble(raster)
            uploads += 1
        } else if let larger = texture(raster, level: level - 1, drawing: false) {
            made = reduce(larger, from: Self.size(raster.width, raster.height, level: level - 1),
                          to: Self.size(raster.width, raster.height, level: level), mask: raster.isMask)
        } else { made = nil }
        guard let made else { return nil }
        textures[key] = Entry(source: raster, image: made, used: frame, keep: keep,
                              bytes: Self.bytes(raster.width, raster.height, level: level, format: raster.isMask ? .r8Unorm : .rgba8Unorm))
        return made
    }

    /// Lets go of textures no frame has used for a while.
    func endFrame() {
        frame += 1
        textures = textures.filter { $0.value.used >= frame - $0.value.keep }
        strokes = strokes.filter { $0.value.used >= frame - keepFrames }
    }

    /// The texture an image goes up as: a mask's gray; a 16-bit layer's pixels at 16 bits; an HDR layer's as half floats,
    /// light brighter than white kept; anything else at 8 bits.
    nonisolated static func format(of image: CGImage, mask: Bool) -> MTLPixelFormat {
        mask ? .r8Unorm : DeepLayer.isHDR(image) ? .rgba16Float : image.bitsPerComponent == 16 ? .rgba16Unorm : .rgba8Unorm
    }

    nonisolated private func texture(width: Int, height: Int, mask: Bool, format: MTLPixelFormat? = nil) -> MTLTexture? {
        guard width > 0, height > 0, width <= 16_384, height <= 16_384 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format ?? (mask ? .r8Unorm : .rgba8Unorm),
                                                                  width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        // Compressed by the GPU, a texture with tiles copied into it now and then showed a block of solid magenta where a
        // brush had painted.
        descriptor.allowGPUOptimizedContents = false
        return device.makeTexture(descriptor: descriptor)
    }

    nonisolated private func wrap(_ texture: MTLTexture, mask: Bool) -> CIImage? {
        CIImage(mtlTexture: texture, options: [.colorSpace: mask ? NSNull() : texture.pixelFormat == .rgba16Float ? DeepLayer.hdrSpace : space])
    }

    /// The image's own bytes, copied straight in: sRGB, premultiplied, top row first — or for a mask, its gray values.
    nonisolated private func upload(_ image: CGImage, mask: Bool) -> CIImage? {
        // A 16-bit layer's pixels go up at 16 bits, an HDR layer's as half floats (light brighter than white kept), each
        // in the layout its texture reads.
        let format = Self.format(of: image, mask: mask)
        guard let texture = texture(width: image.width, height: image.height, mask: mask, format: format) else { return nil }
        if format == .rgba8Unorm, let data = Self.plainPixels(of: image) {
            withExtendedLifetime(data) {
                texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                                withBytes: CFDataGetBytePtr(data), bytesPerRow: image.bytesPerRow)
            }
            return wrap(texture, mask: mask)
        }
        guard let pixels = try? (mask ? Self.grayCopy(image) : format == .rgba16Float ? DeepLayer.hdr(image)
                                 : format == .rgba16Unorm ? DeepLayer.canonical(image) : BrushRaster.copy(image)),
              let data = pixels.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: pixels.bytesPerRow)
        return wrap(texture, mask: mask)
    }

    /// The bytes of a picture already laid out as an 8-bit texture takes it, which `BrushRaster.copy` would copy as they are:
    /// nil for any other.
    nonisolated static func plainPixels(of image: CGImage) -> CFData? {
        guard image.bitsPerPixel == 32, image.bitsPerComponent == 8, image.colorSpace == CGColorSpace(name: CGColorSpace.sRGB),
              image.bitmapInfo.rawValue == CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue,
              let data = image.dataProvider?.data, CFDataGetLength(data) >= image.bytesPerRow * (image.height - 1) + image.width * 4 else { return nil }
        return data
    }

    nonisolated static func grayCopy(_ image: CGImage) throws -> CGContext {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: true)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        return context
    }

    private func assemble(_ raster: RasterSnapshot) -> CIImage? {
        guard let texture = texture(width: raster.width, height: raster.height, mask: raster.isMask) else { return nil }
        // Transparent (or a mask's fill) everywhere first, then the base and every tile in its place: tiles replace
        // what's under them, transparent pixels included.
        let clear = raster.isMask ? CIImage(color: CIColor(red: raster.fill, green: raster.fill, blue: raster.fill)) : CIImage.clear
        guard let buffer = queue.makeCommandBuffer() else { return nil }
        context.render(clear, to: texture, commandBuffer: buffer,
                       bounds: CGRect(x: 0, y: 0, width: raster.width, height: raster.height), colorSpace: space)
        buffer.commit()
        let writes = TileWrites(renderer: self, into: texture, mask: raster.isMask)
        if let base = raster.base { writes.place(base, at: raster.baseRect) }
        for patch in raster.patches { writes.place(patch.image, at: patch.rect) }
        writes.commit()
        return wrap(texture, mask: raster.isMask)
    }

    /// `full` (`width` × `height`) `level` halvings smaller, sharply, rounded up like `DownsampleCache`'s — computed as
    /// it's drawn, for images that change from frame to frame.
    static func reduced(_ full: CIImage, width: Int, height: Int, level: Int) -> CIImage {
        let w = max(1, (width + (1 << level) - 1) >> level), h = max(1, (height + (1 << level) - 1) >> level)
        let sx = CGFloat(w) / CGFloat(width), sy = CGFloat(h) / CGFloat(height)
        return full.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    /// `larger` (`from` in size) sharply reduced to `to`, kept as a texture of its own.
    nonisolated private func reduce(_ larger: CIImage, from: CGSize, to: CGSize, mask: Bool, format: MTLPixelFormat? = nil) -> CIImage? {
        let w = Int(to.width), h = Int(to.height)
        let sx = to.width / from.width, sy = to.height / from.height
        let reduced = larger.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        guard let texture = texture(width: w, height: h, mask: mask, format: format), let buffer = queue.makeCommandBuffer() else { return nil }
        // A mask's values carry no color space; rendered in the working space, they're written as they are.
        context.render(reduced, to: texture, commandBuffer: buffer, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       colorSpace: format == .rgba16Float ? DeepLayer.hdrSpace : space)
        buffer.commit()
        buffer.waitUntilCompleted()
        return wrap(texture, mask: mask)
    }

    /// `image` (8-bit color) made `width` × `height`, as the canvas shows it at that size (`GPUPlacement.place`): from its
    /// sharp halvings, `level` of them when given, and between the pixels of the last one for the rest. Off the main
    /// thread; nil when it can't be made.
    nonisolated func smaller(_ image: CGImage, width: Int, height: Int, level: Int? = nil) -> CGImage? {
        let level = level ?? DownsampleCache.level(for: CGFloat(width) / CGFloat(image.width))
        guard let from = upload(image, mask: false).flatMap({ halved($0, of: image, level: level) })?.levels.last else { return nil }
        let size = Self.size(image.width, image.height, level: level), bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let small = from.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: CGFloat(width) / size.width, y: CGFloat(height) / size.height)).cropped(to: bounds)
        guard let texture = texture(width: width, height: height, mask: false), let command = queue.makeCommandBuffer(),
              let pixels = try? BrushRaster.context(width: width, height: height, mask: false), let data = pixels.data else { return nil }
        context.render(small, to: texture, commandBuffer: command, bounds: bounds, colorSpace: space)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        texture.getBytes(data, bytesPerRow: pixels.bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        // The halvings ring at a hard edge: no color past its pixel's coverage, as `DownsampleCache` leaves none.
        rgba_clamp_premultiplied(data.assumingMemoryBound(to: UInt8.self), width * height)
        return pixels.makeImage()
    }

    /// `part` of `image`, `width` × `height` pixels large, for `done` once the GPU has made it: nothing waits for that. `done` is
    /// called off the main thread, with nil when it can't be made.
    func read(_ image: CIImage, _ part: CGRect, width: Int, height: Int, then done: @escaping @Sendable (CGImage?) -> Void) {
        guard part.width > 0, part.height > 0, let texture = texture(width: width, height: height, mask: false) else { return done(nil) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let small = image.cropped(to: part).transformed(by: CGAffineTransform(translationX: -part.minX, y: -part.minY))
            .transformed(by: CGAffineTransform(scaleX: bounds.width / part.width, y: bounds.height / part.height)).cropped(to: bounds)
        // In Core Image's own commands, as for `keep`.
        let target = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        target.colorSpace = space
        guard let task = try? context.startTask(toRender: small.composited(over: CIImage.clear.cropped(to: bounds)), from: bounds, to: target, at: .zero) else { return done(nil) }
        DispatchQueue.global(qos: .userInitiated).async {
            guard (try? task.waitUntilCompleted()) != nil, let pixels = try? BrushRaster.context(width: width, height: height, mask: false),
                  let data = pixels.data else { return done(nil) }
            texture.getBytes(data, bytesPerRow: pixels.bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            rgba_clamp_premultiplied(data.assumingMemoryBound(to: UInt8.self), width * height)
            done(pixels.makeImage())
        }
    }

    /// `image` with up to just under half an 8-bit level of noise added to each color channel, fixed in place (so it
    /// doesn't crawl from frame to frame), and alpha untouched.
    static func dithered(_ image: CIImage) -> CIImage {
        let step = 0.999 / 255
        // Up to a level of noise, opaque (Core Image keeps colors premultiplied, so clear noise would add nothing), added
        // to the colors by Linear Dodge, which leaves the frame's coverage as it is; then the whole shifted down by half a
        // level, as the noise can't go below zero.
        // The generator's alpha is random too: set to 1 first, or scaling its colors would divide by it.
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: image.extent).settingAlphaOne(in: image.extent)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: step, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: step, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: step, w: 0),
            ])
        return noise.applyingFilter("CILinearDodgeBlendMode", parameters: [kCIInputBackgroundImageKey: image])
            .applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: -step / 2, y: -step / 2, z: -step / 2, w: 0)])
            .cropped(to: image.extent)
    }

    /// Draws `image` into `layer`'s next drawable, in step with the Core Animation transaction it's drawn in, so it
    /// lands on the same frame as the overlays above it.
    /// `dither`: the frame has tones between the drawable's 8-bit levels (a 16-bit or HDR layer's), rounded with a fine
    /// noise rather than straight, so a gentle gradient doesn't band on screen. The noise is under half a level, so
    /// tones already on a level (everything 8-bit) round to themselves exactly as before.
    func present(_ image: CIImage, in layer: CAMetalLayer, dither: Bool = false) {
        guard let drawable = layer.nextDrawable(), let buffer = queue.makeCommandBuffer() else { return }
        draw(dither ? Self.dithered(image) : image, into: drawable.texture)
        // An empty one, behind the frame's own on the same queue: once it's scheduled, so are they.
        buffer.commit()
        buffer.waitUntilScheduled()
        drawable.present()
        endFrame()
    }

    /// Draws the frame `image` over all of `texture`, top row first. In Core Image's own commands, as for `keep`: given
    /// one buffer of ours, it works a large frame in tiles that share a kernel's textures, and Lighting Effects showed
    /// one tile's picture in another's place.
    func draw(_ image: CIImage, into texture: MTLTexture) {
        let bounds = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
        // Core Image writes a texture that can be rendered to bottom row first (a plain one, top row first), so the
        // frame is turned over to land top row first.
        let upright = texture.usage.contains(.renderTarget)
            ? image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height)) : image
        context.render(upright, to: texture, commandBuffer: nil, bounds: bounds, colorSpace: space)
    }
}

/// The GPU canvas's surface: a Metal layer under the canvas's overlays, shown while the GPU draws the canvas.
final class MetalCanvasView: NSView {
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = GPUCanvasRenderer.shared?.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        // Core Image writes the frame with a compute pass.
        layer.framebufferOnly = false
        layer.presentsWithTransaction = true
        layer.isOpaque = true
        return layer
    }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    // Clicks go to the canvas behind it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Sizes the drawable to the view in screen pixels.
    func fit(scale: CGFloat) {
        let size = CGSize(width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        if metalLayer.contentsScale != scale { metalLayer.contentsScale = scale }
        if metalLayer.drawableSize != size { metalLayer.drawableSize = size }
    }
}

/// How one layer's pixels land in the frame.
@MainActor struct GPUPlacement {
    /// Document pixels to frame pixels (y down).
    let mapping: CGAffineTransform
    /// Frame pixels per document pixel.
    let scale: CGFloat
    let renderer: GPUCanvasRenderer
    /// The part of the frame that's on screen, in the frame's pixels, for what would otherwise work out the whole of a
    /// picture that's zoomed into. Nil when that isn't known.
    var shows: CGRect? = nil

    /// `source` (an image or a painted raster, `width` × `height` pixels) placed where `transform` puts it. Large
    /// reductions draw from a sharp smaller copy; pixel for pixel, or with Nearest sampling, pixels are copied.
    func place(width: Int, height: Int, transform: LayerTransform, mask: Bool = false,
               source: (Int) -> CIImage?) -> CIImage? {
        guard width > 0, height > 0, let placed = spread(width: width, height: height, transform: transform, source: source) else { return nil }
        return cut(placed, width: width, height: height, transform: transform)
    }

    /// `source` placed like that, going on past its edges.
    private func spread(width: Int, height: Int, transform: LayerTransform, source: (Int) -> CIImage?) -> CIImage? {
        let factor = transform.size.width * scale / CGFloat(width)
        let level = transform.sampling == .nearest ? 0 : DownsampleCache.level(for: factor)
        guard let image = source(level) else { return nil }
        // The grid `level` halvings down, rounded up as the reductions are — known here, since an image that's
        // transparent at its edges can have a smaller extent than its grid.
        let reduced = CGSize(width: max(1, (width + (1 << level) - 1) >> level), height: max(1, (height + (1 << level) - 1) >> level))
        let toFull = CGAffineTransform(scaleX: CGFloat(width) / reduced.width, y: CGFloat(height) / reduced.height)
        let toFrame = BrushRaster.pixelToDocument(transform, width: width, height: height).concatenating(mapping)
        let upright = transform.radians == 0 && abs(abs(factor) - 1) < 0.001 && level == 0
        let sampled = transform.sampling == .nearest || upright ? image.samplingNearest() : image
        // Sampled up to its edge with its own edge pixels, and then cut to the layer's outline, as Core Graphics draws an
        // image into a rectangle. Smoothed against the transparency past its edge instead, a small image stretched over
        // a layer — a new mask is a single pixel — would come out faded all over.
        return sampled.clampedToExtent().transformed(by: toFull.concatenating(toFrame))
    }

    /// `placed` cut to the outline of the layer `transform` puts there.
    private func cut(_ placed: CIImage, width: Int, height: Int, transform: LayerTransform) -> CIImage {
        let toFrame = BrushRaster.pixelToDocument(transform, width: width, height: height).concatenating(mapping)
        let grid = CGRect(x: 0, y: 0, width: width, height: height)
        if toFrame.b == 0, toFrame.c == 0 { return placed.cropped(to: grid.applying(toFrame)) }
        // Turned, the outline is drawn at about screen size before it's turned, so its edges soften over one screen pixel
        // whatever the image's size.
        let sx = max(1, hypot(toFrame.a, toFrame.b)), sy = max(1, hypot(toFrame.c, toFrame.d))
        let outline = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: CGFloat(width) * sx, height: CGFloat(height) * sy))
            .transformed(by: CGAffineTransform(scaleX: 1 / sx, y: 1 / sy).concatenating(toFrame))
        return GPUBlend.masked(placed, by: outline)
    }

    /// `image`, shown through `transform`, taken in perspective so its corners land on `corners` (document points, handle
    /// order) — `DistortWarp.warp` for a convex shape, done here at full size rather than on the CPU for every move.
    func warp(_ image: CGImage, transform: LayerTransform, corners: [CGPoint], mask: Bool = false) -> CIImage? {
        guard DistortWarp.isConvex(corners) else { return nil }
        let target = DistortWarp.imageCorners(corners.map { $0.applying(mapping) }, flipX: transform.flipX, flipY: transform.flipY)
        let xs = [target.topLeft.x, target.topRight.x, target.bottomRight.x, target.bottomLeft.x]
        let ys = [target.topLeft.y, target.topRight.y, target.bottomRight.y, target.bottomLeft.y]
        let span = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
        let level = transform.sampling == .nearest ? 0 : DownsampleCache.level(for: span / CGFloat(max(image.width, image.height)))
        guard let source = renderer.image(image, level: level, mask: mask) else { return nil }
        // Core Image's top edge is the image's last row here, where y counts down the rows.
        func taken(_ image: CIImage, extent: CGRect) -> CIImage {
            image.applyingFilter("CIPerspectiveTransformWithExtent", parameters: [
                "inputExtent": CIVector(cgRect: extent),
                "inputTopLeft": CIVector(cgPoint: target.bottomLeft), "inputTopRight": CIVector(cgPoint: target.bottomRight),
                "inputBottomRight": CIVector(cgPoint: target.topRight), "inputBottomLeft": CIVector(cgPoint: target.topLeft)])
        }
        let size = CGSize(width: max(1, (image.width + (1 << level) - 1) >> level), height: max(1, (image.height + (1 << level) - 1) >> level))
        let sampled = transform.sampling == .nearest ? source.samplingNearest() : source
        // Carried past its edges and cut to the shape, drawn at screen size (see `place`).
        let outlineSide = max(span, 1)
        let outline = taken(CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: outlineSide, height: outlineSide)),
                            extent: CGRect(x: 0, y: 0, width: outlineSide, height: outlineSide))
        return GPUBlend.masked(taken(sampled.clampedToExtent(), extent: CGRect(origin: .zero, size: size)), by: outline)
    }

    func place(_ image: CGImage, transform: LayerTransform, mask: Bool = false) -> CIImage? {
        place(width: image.width, height: image.height, transform: transform, mask: mask) {
            renderer.image(image, level: $0, mask: mask)
        }
    }

    /// An image that changes from frame to frame (`width` × `height`, at its extent's origin), placed like `place`, with
    /// its reductions computed as it's drawn.
    func place(live image: CIImage, width: Int, height: Int, transform: LayerTransform) -> CIImage? {
        // Transparent to the grid's edge, so the edge pixels carried past it are the grid's own.
        let grid = CGRect(x: 0, y: 0, width: width, height: height)
        let full = image.cropped(to: grid).composited(over: CIImage.clear.cropped(to: grid))
        return place(width: width, height: height, transform: transform) { level in
            level == 0 ? full : GPUCanvasRenderer.reduced(full, width: width, height: height, level: level)
        }
    }

    /// `image`, the last whole picture there is of a photo and maybe a smaller one, placed with `part`, a newer one of some of
    /// it, in its place there. Where the screen shows more than the part, what's around it is brought to the part's settings
    /// first: in those of before the slider moved, it had the part stand out as a box.
    func place(_ image: CGImage, with part: CameraRawLivePart, transform: LayerTransform) -> CIImage? {
        let width = Int(part.photo.width), height = Int(part.photo.height), photo = CGRect(origin: .zero, size: part.photo), from = part.region.frame
        let toFrame = BrushRaster.pixelToDocument(transform, width: width, height: height).concatenating(mapping)
        var level = 0
        guard let around = spread(width: image.width, height: image.height, transform: transform, source: { renderer.image(image, level: $0) }),
              let live = spread(width: width, height: height, transform: transform, source: {
                  level = $0
                  // On the photo's own grid, that many halvings down.
                  guard let part = renderer.image(part.image, level: level) else { return nil }
                  let size = GPUCanvasRenderer.size(width, height, level: level), across = size.width / photo.width, down = size.height / photo.height
                  return part.clampedToExtent().transformed(by: CGAffineTransform(scaleX: from.width * across / part.extent.width, y: from.height * down / part.extent.height)
                      .concatenating(CGAffineTransform(translationX: from.minX * across, y: from.minY * down)))
              }) else { return nil }
        // Its outermost pixels aren't drawn: what is worked out from several of them would want ones past it, and a line would
        // show there. At the photo's edge it ends as the photo does.
        let edge = CGFloat(4 << level), past = photo.insetBy(dx: -photo.width, dy: -photo.height)
        let left = from.minX == 0 ? past.minX : from.minX + edge, right = from.maxX == photo.maxX ? past.maxX : from.maxX - edge
        let top = from.minY == 0 ? past.minY : from.minY + edge, bottom = from.maxY == photo.maxY ? past.maxY : from.maxY - edge
        let hole = CGRect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
        let on = shows ?? photo.applying(toFrame).integral, seen = on.applying(toFrame.inverted()).intersection(photo)
        let rest = seen.isEmpty || hole.contains(seen) ? around : brought(around, of: image, to: part, transform: transform, on: on) ?? around
        // One or the other, never one over the other: where the photo is partly clear, that would show both. Cut to its outline
        // together, or a pixel it covers half would lose half of that again.
        let both = hole.isEmpty ? rest : live.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: rest, kCIInputMaskImageKey: CIImage(color: .white).cropped(to: hole).transformed(by: toFrame)])
        return cut(both, width: width, height: height, transform: transform)
    }

    /// `placed`, which is `image`, with the colors `part` has: changed by what separates the two small pictures of the whole photo
    /// that come with the part, one with its settings and one with `image`'s. What Shadows and Grain make of a small copy isn't
    /// quite what they make of the photo, but it's the same in both. Its fine detail stays as it was, until it's worked too.
    /// `on`: where in the frame.
    private func brought(_ placed: CIImage, of image: CGImage, to part: CameraRawLivePart, transform: LayerTransform, on: CGRect) -> CIImage? {
        let small = part.around, level = DownsampleCache.level(for: CGFloat(small.width) / CGFloat(image.width))
        func spread(_ source: (Int) -> CIImage?) -> CIImage? { self.spread(width: small.width, height: small.height, transform: transform, source: source) }
        guard let now = spread({ renderer.image(small, level: $0, transient: true) }) else { return nil }
        guard part.keepsPlaces else { return now }
        func changed(from then: CIImage) -> CIImage? {
            FollowingKernel.apply(placed.cropped(to: on), now: now.cropped(to: on), then: then.cropped(to: on), keepsCoverage: true)
        }
        if let before = part.before, before.of === image {
            return spread { renderer.image(before.small, level: $0, transient: true) }.flatMap(changed)
        }
        // Another one than it was made to go into, as a layer's own until its panel has made one: a small copy of that.
        let size = GPUCanvasRenderer.size(image.width, image.height, level: level)
        guard let halved = renderer.image(image, level: level) else { return nil }
        let copy = halved.clampedToExtent().transformed(by: CGAffineTransform(scaleX: CGFloat(small.width) / size.width, y: CGFloat(small.height) / size.height))
            .cropped(to: CGRect(x: 0, y: 0, width: small.width, height: small.height))
        // Made that small in a texture of its own: only then has it lost as much detail as the other.
        guard let kept = renderer.keep(copy), let then = spread({
            $0 == 0 ? kept : GPUCanvasRenderer.reduced(kept, width: small.width, height: small.height, level: $0)
        }) else { return nil }
        return changed(from: then)
    }

    func place(transient image: CGImage, transform: LayerTransform, mask: Bool = false) -> CIImage? {
        place(width: image.width, height: image.height, transform: transform, mask: mask) {
            renderer.image(image, level: $0, mask: mask, transient: true)
        }
    }

    func place(_ raster: RasterSnapshot, transform: LayerTransform) -> CIImage? {
        place(width: raster.width, height: raster.height, transform: transform, mask: raster.isMask) {
            renderer.image(raster, level: $0)
        }
    }
}

nonisolated enum GPUBlend {
    /// `top` composited over `bottom` in `mode`.
    static func blend(_ top: CIImage, over bottom: CIImage, mode: LayerBlendMode) -> CIImage {
        guard let name = filterName(mode) else { return top.composited(over: bottom) }
        return top.applyingFilter(name, parameters: [kCIInputBackgroundImageKey: bottom])
    }

    static func filterName(_ mode: LayerBlendMode) -> String? {
        if let name = mode.coreImageFilter { return name }
        switch mode {
        case .normal: return nil
        case .darken: return "CIDarkenBlendMode"
        case .multiply: return "CIMultiplyBlendMode"
        case .lighten: return "CILightenBlendMode"
        case .screen: return "CIScreenBlendMode"
        case .overlay: return "CIOverlayBlendMode"
        case .softLight: return "CISoftLightBlendMode"
        case .hardLight: return "CIHardLightBlendMode"
        case .difference: return "CIDifferenceBlendMode"
        case .exclusion: return "CIExclusionBlendMode"
        case .hue: return "CIHueBlendMode"
        case .saturation: return "CISaturationBlendMode"
        case .color: return "CIColorBlendMode"
        case .luminosity: return "CILuminosityBlendMode"
        default: return nil
        }
    }

    /// `image` shown only where `mask` (values in red) is on, and nothing elsewhere — past the mask's edges too, as a
    /// Core Graphics clip to a mask does.
    static func masked(_ image: CIImage, by mask: CIImage) -> CIImage {
        image.applyingFilter("CIBlendWithRedMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(),
                                                                 kCIInputMaskImageKey: mask])
    }

    /// `image` at `opacity`.
    static func faded(_ image: CIImage, _ opacity: Double) -> CIImage {
        guard opacity < 1 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: opacity)])
    }
}

nonisolated enum GPUAdjustment {
    /// `body` on `image` with each highlight divided down to within white, its result multiplied back up.
    static func dividingHighlights(of image: CIImage, _ body: (CIImage) -> CIImage?) -> CIImage? {
        // Worked on in straight colors at full coverage, so the blend filters' compositing leaves them alone; the
        // coverage goes back at the end.
        let extent = image.extent
        let straight = image.unpremultiplyingAlpha().settingAlphaOne(in: extent)
        // Each pixel's brightest channel, at least 1: dividing by it fits a highlight within white with its hue.
        let brightest = straight.applyingFilter("CIMaximumComponent").applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 1, y: 1, z: 1, w: 1), "inputMaxComponents": CIVector(x: 65504, y: 65504, z: 65504, w: 1)])
        // Cut to the image again: what limits the brightest channel leaves it without an end.
        let within = straight.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: straight,
                                                                               kCIInputImageKey: brightest]).cropped(to: extent)
        guard let changed = body(within) else { return nil }
        return changed.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: brightest])
            .applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(),
                                                                 kCIInputMaskImageKey: image])
            .cropped(to: extent)
    }

    /// `image` adjusted, laid out in frame pixels: `scale` frame pixels per document pixel, and `mapping` from document
    /// pixels to the frame (for Grain, whose pattern belongs to the document).
    /// `hdr`: the document has an HDR layer, so what's below may be brighter than white. Exposure then works on its full
    /// range, and the tonal adjustments see each highlight divided down to within white and multiply their result back,
    /// as `LayerAdjustment.applySixteenBit` does for a merge or export.
    /// `document`: the document's size, which Vignette frames and Lens Effects measures itself by; without it, `image`'s.
    static func apply(_ adjustment: LayerAdjustment, to image: CIImage, scale: CGFloat, mapping: CGAffineTransform,
                      hdr: Bool = false, document: CGSize? = nil) -> CIImage? {
        let page = document.map { CGRect(origin: .zero, size: $0).applying(mapping) }
        // What a clipped adjustment works on has no end, black past the canvas, and some of these need one: the canvas's
        // edge, as in the export.
        if let page, image.extent.isInfinite {
            guard let covered = covered(image, by: page) else { return image }
            return apply(adjustment, to: covered, scale: scale, mapping: mapping, hdr: hdr, document: document)
        }
        if hdr, adjustment.kind == .exposure { return exposure(adjustment.exposure, to: image) }
        if hdr, [.levels, .hsv, .curves, .blackWhite, .colorBalance, .gradientMap, .colorLookup, .invert, .vignette, .tonalContrast,
                   .rgbSplit].contains(adjustment.kind) {
            return dividingHighlights(of: image) { apply(adjustment, to: $0, scale: scale, mapping: mapping, document: document) }
        }
        switch adjustment.kind {
        case .levels:
            guard !adjustment.levels.isIdentity else { return image }
            // Enough entries that stepping between them stays well under one 8-bit level.
            let size = 1024, step = Double(size - 1)
            let curve = (0..<size).flatMap { index in
                [LevelsChannel.red, .green, .blue].map { Float(adjustment.levels.apply(Double(index) / step, channel: $0)) }
            }
            return image.applyingFilter("CIColorCurves", parameters: [
                "inputCurvesData": curve.withUnsafeBufferPointer { Data(buffer: $0) },
                "inputCurvesDomain": CIVector(x: 0, y: 1),
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
            ])
        case .hsv:
            return image.applyingFilter("CIColorCube", parameters: [
                "inputCubeDimension": HueSaturationFilter.dimension,
                "inputCubeData": HueSaturationFilter.cube(adjustment.resolvedHSV),
            ])
        // An end moved in bends the curve too sharply for the lookup below, whose points are 8 levels apart: the canvas
        // reads the same table, a level at a time, as export does.
        case .curves where adjustment.curves.movesEnds:
            let table = adjustment.curves.table
            let rows = (0..<256).flatMap { level in (0..<3).map { table[$0 * 256 + level] } }
            return image.applyingFilter("CIColorCurves", parameters: [
                "inputCurvesData": rows.withUnsafeBufferPointer { Data(buffer: $0) },
                "inputCurvesDomain": CIVector(x: 0, y: 1),
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
            ])
        case .curves, .blackWhite, .colorBalance, .exposure, .gradientMap, .invert:
            guard let cube = cube(for: adjustment) else { return nil }
            return image.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": dimension, "inputCubeData": cube])
        case .liquify:
            return LiquifyKernel.apply(adjustment.liquifySettings, to: image, mapping: mapping, document: document)
        case .lighting:
            // Its places are the document's, which only the canvas's caller knows the size of.
            guard let document else { return image }
            let lighting = adjustment.lighting
            return (try? lighting.lit(image, reading: lighting.analysis, toImage: mapping, canvas: document)) ?? image
        case .gaussianBlur:
            return onCanvas(image, document, mapping) { $0.applyingGaussianBlur(sigma: adjustment.gaussianRadius * scale) }
        case .motionBlur:
            // Core Image's angle turns counterclockwise with y up; the frame's y points down.
            return onCanvas(image, document, mapping) {
                $0.applyingFilter("CIMotionBlur", parameters: [
                    kCIInputRadiusKey: adjustment.resolvedMotionDistance * scale * PixelFilter.motionRadiusPerPixel,
                    kCIInputAngleKey: -adjustment.resolvedMotionAngle * .pi / 180,
                ])
            }
        case .addNoise:
            return GPUNoise.addNoise(to: image, mapping: mapping, amount: Float(min(400, max(0.1, adjustment.resolvedNoiseAmount))),
                                     gaussian: adjustment.resolvedNoiseGaussian,
                                     monochromatic: adjustment.resolvedNoiseMonochromatic, seed: adjustment.resolvedNoiseSeed)
        case .grain:
            return GPUNoise.addGrain(to: image, grain: adjustment.grain, scale: scale, mapping: mapping)
        case .bloomGlow:
            let settings = adjustment.filterLayer
            // Only what's on the canvas gives light, as in the export.
            return try? PixelFilter.bloom(page.map { image.cropped(to: $0.integral) } ?? image, radius: settings.bloomRadius * scale, amount: settings.bloomAmount,
                                          threshold: settings.bloomThreshold ?? 0, style: settings.bloomStyle ?? .soft, onCanvas: true)
        case .progressiveBlur:
            return onCanvas(image, document, mapping) {
                progressivelyBlurred($0, extent: image.extent, adjustment.filterLayer, scale: scale, mapping: mapping)
            }
        case .vignette:
            return MetalFinishing.vignette(image, canvas: page ?? image.extent, adjustment.filterLayer.resolvedVignette)
        case .sharpen:
            let sharpen = adjustment.filterLayer.resolvedSharpen
            guard sharpen.amount > 0 else { return image }
            return image.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: sharpen.radius * scale, kCIInputIntensityKey: sharpen.amount / 100,
            ]).cropped(to: image.extent)
        case .colorLookup:
            // The look's own table, in floats: the same one export and 16-bit layers run.
            guard !adjustment.colorLook.isIdentity else { return image }
            guard let cube = ColorLook.cube(adjustment.colorLook) else { return nil }
            return image.applyingFilter("CIColorCube", parameters: ["inputCubeDimension": ColorLook.dimension, "inputCubeData": cube])
        case .cameraRaw:
            // Its own pictures stand for it on the canvas (`CameraRawCanvas`).
            return image
        case .reduceNoise:
            return GPUReduceNoise.apply(to: image, adjustment.filterLayer.resolvedReduceNoise, scale: scale)
        case .tonalContrast:
            let tonal = adjustment.filterLayer.resolvedTonal
            // In whole pixels: with the canvas's corner between two, the picture and its blur were read a pixel apart.
            return MetalFinishing.tonalContrast(page.flatMap { covered(image, by: $0) } ?? image, radius: tonal.radius * scale, tonal)
        case .lensEffects:
            let side = document.map { max($0.width, $0.height) * scale } ?? max(image.extent.width, image.extent.height)
            // The frame's y points down, the filter's up: angles counterclockwise there turn the other way here.
            var lens = adjustment.filterLayer.lens ?? LensEffectSettings()
            lens.starAngle = -lens.starAngle
            lens.prismAngle = -lens.prismAngle
            // Only what's in the document, as the export sees it: a layer reaching past the canvas would otherwise add
            // lights the export never has.
            // Sampled smoothly, as the export's pixels are: the canvas copies a layer pixel for pixel with nearest
            // sampling, and the spikes' rotations would carry that on, keeping hard bright pixels the export smooths.
            let smooth = image.samplingLinear()
            return try? lens.apply(to: page.map { smooth.cropped(to: $0) } ?? smooth, side: side)
        case .rgbSplit:
            let settings = adjustment.filterLayer
            let distance = settings.rgbSplitDistance * scale, blur = settings.rgbSplitBlur * scale
            guard distance > 0 || blur > 0 else { return image }
            let whole = page ?? image.extent
            let center = settings.rgbSplitCenter.map { $0.applying(mapping) } ?? CGPoint(x: whole.midX, y: whole.midY)
            let angle = settings.rgbSplitAngle * .pi / 180
            let spread = settings.rgbSplitRadial ? distance * 2 : distance, smear = settings.rgbSplitRadial ? blur * 2 : blur
            let margin = CGFloat((distance + blur) * (settings.rgbSplitRadial ? 2 : 1) + 2)
            // The frame's y points down, as the document's does, so the direction carries over as it is.
            let parameters = MetalDispersion.Parameters(
                center: SIMD2(Float(center.x), Float(center.y)), direction: SIMD2(Float(cos(angle)), Float(-sin(angle))),
                distance: Float(distance), blur: Float(blur), reach: Float(settings.rgbSplitReach * scale),
                radial: settings.rgbSplitRadial ? 1 : 0, sides: 0,
                spectral: distance > 0 ? UInt32(min(32, max(3, Int(spread)))) : 1,
                smear: blur > 0 ? UInt32(min(24, max(2, Int(smear / 2)))) : 1)
            return onCanvas(image, document, mapping) {
                // As far past the canvas as the split reads.
                let reached = page.map { $0.integral.insetBy(dx: -margin, dy: -margin) } ?? image.extent
                return MetalDispersion.apply(to: $0.cropped(to: reached), parameters, margin: margin)
            }
        }
    }

    /// `blur` of what's on the canvas, its edge pixels carried on past it, as the filters and the export have it
    /// (`LayerAdjustment.carryEdges`): there's nothing clear out there to blur in. A layer that ends short of the canvas's
    /// edge still softens into the clear pixels around it.
    private static func onCanvas(_ image: CIImage, _ document: CGSize?, _ mapping: CGAffineTransform, _ blur: (CIImage) -> CIImage?) -> CIImage? {
        guard let document else { return blur(image) }
        let page = CGRect(origin: .zero, size: document).applying(mapping)
        guard let whole = wholePixels(of: page) else { return blur(image) }
        // Over the whole canvas even where there are no pixels, so what's carried on is the canvas's edge, not the layer's.
        let filled = image.cropped(to: whole).composited(over: CIImage(color: .clear).cropped(to: whole))
        return blur(filled.clampedToExtent())?.cropped(to: page.integral)
    }

    /// What of `image` lies on the canvas, whose edge may cross pixels: those have the colors of the last whole ones.
    private static func covered(_ image: CIImage, by page: CGRect) -> CIImage? {
        wholePixels(of: page).map { image.cropped(to: $0).clampedToExtent().cropped(to: page.integral) }
    }

    /// The pixels the canvas covers in full: a half-covered one carried on would thin the whole edge.
    private static func wholePixels(of page: CGRect) -> CGRect? {
        let left = (page.minX - 0.01).rounded(.up), top = (page.minY - 0.01).rounded(.up)
        let whole = CGRect(x: left, y: top, width: (page.maxX + 0.01).rounded(.down) - left, height: (page.maxY + 0.01).rounded(.down) - top)
        return whole.width >= 1 && whole.height >= 1 ? whole : nil
    }

    /// Progressive Blur, as `PixelFilter.progressivelyBlurred` makes it, in frame pixels: its line placed through
    /// `mapping`, the frame's y pointing down as the document's does.
    private static func progressivelyBlurred(_ image: CIImage, extent: CGRect, _ settings: FilterLayerSettings, scale: CGFloat,
                                             mapping: CGAffineTransform) -> CIImage {
        let start = settings.progressiveStart.map { $0.applying(mapping) } ?? CGPoint(x: extent.midX, y: extent.minY)
        var end = settings.progressiveEnd.map { $0.applying(mapping) } ?? CGPoint(x: extent.midX, y: extent.maxY)
        if hypot(end.x - start.x, end.y - start.y) < 1 { end = CGPoint(x: start.x, y: start.y + 1) }
        var from = settings.progressiveFrom, to = settings.progressiveTo
        if settings.progressiveInverted { swap(&from, &to) }
        let strongest = max(from, to)
        guard strongest > 0 else { return image }
        func share(_ radius: Double) -> CIColor { CIColor(red: radius / strongest, green: radius / strongest, blue: radius / strongest) }
        let mask = settings.progressiveRadial
            ? CIFilter(name: "CIRadialGradient", parameters: [
                kCIInputCenterKey: CIVector(cgPoint: start), "inputRadius0": 0,
                "inputRadius1": hypot(end.x - start.x, end.y - start.y), "inputColor0": share(from), "inputColor1": share(to)])!.outputImage!
            : CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(cgPoint: start), "inputPoint1": CIVector(cgPoint: end),
                "inputColor0": share(from), "inputColor1": share(to)])!.outputImage!
        return image.applyingFilter("CIMaskedVariableBlur", parameters: ["inputMask": mask, kCIInputRadiusKey: strongest * scale])
    }

    /// Exposure over the full range, past white: as `ExposureSettings.table` (to linear light, scaled, offset, raised to
    /// 1/gamma, and back), read from a curve reaching 16 times white, finely enough to be smooth.
    private static func exposure(_ settings: ExposureSettings, to image: CIImage) -> CIImage {
        let settings = settings.normalized
        let size = 8192, top = 16.0, scale = pow(2, settings.exposure)
        func linear(_ encoded: Double) -> Double { encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4) }
        func encoded(_ linear: Double) -> Double { linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055 }
        let curve = (0..<size).flatMap { index -> [Float] in
            let value = Float(encoded(pow(max(0, linear(Double(index) / Double(size - 1) * top) * scale + settings.offset), 1 / settings.gamma)))
            return [value, value, value]
        }
        return image.applyingFilter("CIColorCurves", parameters: [
            "inputCurvesData": curve.withUnsafeBufferPointer { Data(buffer: $0) },
            "inputCurvesDomain": CIVector(x: 0, y: top),
            "inputColorSpace": DeepLayer.hdrSpace,
        ])
    }

    // MARK: Color lookups

    /// Points per axis of the lookups for adjustments that change each color on its own, as Hue/Saturation's.
    static let dimension = 33
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cubes: [(adjustment: LayerAdjustment, data: Data)] = []

    /// A lookup for an adjustment that changes each color on its own, made by running the adjustment itself over every
    /// point of the lattice — so the GPU canvas shows what export makes, with nothing worked out twice.
    static func cube(for adjustment: LayerAdjustment) -> Data? {
        if let known = lock.withLock({ cubes.first { $0.adjustment == adjustment }?.data }) { return known }
        let n = dimension, width = n * n
        guard let lattice = try? BrushRaster.context(width: width, height: n, mask: false), let pixels = lattice.data else { return nil }
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        func level(_ i: Int) -> UInt8 { UInt8((Double(i) * 255 / Double(n - 1)).rounded()) }
        // Red along each row, green across blocks of rows' columns, blue down the rows: the order the lookup reads.
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let i = b * lattice.bytesPerRow + (g * n + r) * 4
            bytes[i] = level(r); bytes[i + 1] = level(g); bytes[i + 2] = level(b); bytes[i + 3] = 255
        } } }
        guard let source = lattice.makeImage(), let adjusted = try? adjustment.apply(source),
              let out = try? BrushRaster.copy(adjusted), let result = out.data else { return nil }
        let values = result.assumingMemoryBound(to: UInt8.self)
        var floats = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let i = b * out.bytesPerRow + (g * n + r) * 4, o = ((b * n + g) * n + r) * 4
            floats[o] = Float(values[i]) / 255; floats[o + 1] = Float(values[i + 1]) / 255; floats[o + 2] = Float(values[i + 2]) / 255
        } } }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        lock.withLock {
            cubes.removeAll { $0.adjustment == adjustment }
            cubes.insert((adjustment, data), at: 0)
            if cubes.count > 16 { cubes.removeLast() }
        }
        return data
    }
}
