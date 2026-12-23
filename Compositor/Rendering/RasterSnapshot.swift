import AppKit

/// Immutable sparse raster. Paint commits share untouched tiles with their source.
/// A contiguous CGImage backing is materialized only when a consumer (export or an
/// image-processing operation) actually requests its bytes, never on mouse-up, and let go
/// of again once only undo steps hold the raster (`releaseGrid`).
nonisolated final class RasterSnapshot: @unchecked Sendable {
    let width: Int
    let height: Int
    let base: CGImage?
    let baseRect: CGRect
    let patches: [BrushPatch]
    let isMask: Bool
    /// A mask's value past its base and patches, set once as the snapshot is made.
    var fill: CGFloat = 1
    /// Where this raster's halving grids start (see `TiledLayerRenderer`): its base's origin, or for a raster
    /// painted from nothing, the grid of the stroke that made it — carried across commits so they never shift.
    let alignment: CGPoint
    private var bytesPerPixel: Int { isMask ? 1 : 4 }
    private let lock = NSLock()
    /// Held while the grid is drawn, so two readers at once don't each draw it. Nothing that only asks waits for it.
    private let drawing = NSLock()
    private var materialized: CGContext?
    /// The grids being read, by their memory, each with how many readers have yet to give it back. Core Graphics, Core
    /// Image and ImageIO read on threads of their own, so a grid stays until the last of them is done, let go of or not.
    private var reading: [UnsafeMutableRawPointer: (grid: CGContext, readers: Int)] = [:]

    init(width: Int, height: Int, base: CGImage?, baseRect: CGRect, patches: [BrushPatch], isMask: Bool = false, alignment: CGPoint? = nil) {
        self.width = width
        self.height = height
        self.base = base
        self.baseRect = baseRect
        self.patches = patches
        self.isMask = isMask
        self.alignment = alignment ?? baseRect.origin
    }

    /// New patches are complete replacement tiles, including transparent pixels.
    /// Split older patches at their edges to keep the display list disjoint and flat.
    static func replacing(source: ImportedImage?, sourceRect: CGRect, patches new: [BrushPatch], crop: CGRect, isMask: Bool = false,
                          fill: CGFloat = 1) -> RasterSnapshot {
        let old = source?.raster
        let dx = sourceRect.minX - crop.minX, dy = sourceRect.minY - crop.minY
        var patches = (old?.patches ?? []).map {
            BrushPatch(rect: $0.rect.offsetBy(dx: dx, dy: dy), image: $0.image)
        }
        let additions = new.map { BrushPatch(rect: $0.rect.offsetBy(dx: -crop.minX, dy: -crop.minY), image: $0.image) }
        // Spatial indexing keeps the handoff proportional to touched tiles, rather
        // than comparing every old tile with every new tile on a large document.
        func cells(_ rect: CGRect) -> [SIMD2<Int>] {
            guard !rect.isEmpty else { return [] }
            var result: [SIMD2<Int>] = []
            for y in Int(floor(rect.minY / 256))...Int(ceil(rect.maxY / 256) - 1) {
                for x in Int(floor(rect.minX / 256))...Int(ceil(rect.maxX / 256) - 1) { result.append(SIMD2(x, y)) }
            }
            return result
        }
        var buckets: [SIMD2<Int>: [Int]] = [:]
        for (index, addition) in additions.enumerated() {
            for cell in cells(addition.rect) { buckets[cell, default: []].append(index) }
        }
        patches = patches.flatMap { patch -> [BrushPatch] in
            let candidates = Set(cells(patch.rect).flatMap { buckets[$0] ?? [] })
            var pieces = [patch]
            for index in candidates {
                let addition = additions[index]
                pieces = pieces.flatMap { piece -> [BrushPatch] in
                    let overlap = piece.rect.intersection(addition.rect)
                    guard !overlap.isNull, !overlap.isEmpty else { return [piece] }
                    let r = piece.rect
                    let rects = [CGRect(x: r.minX, y: r.minY, width: r.width, height: overlap.minY - r.minY),
                        CGRect(x: r.minX, y: overlap.maxY, width: r.width, height: r.maxY - overlap.maxY),
                        CGRect(x: r.minX, y: overlap.minY, width: overlap.minX - r.minX, height: overlap.height),
                        CGRect(x: overlap.maxX, y: overlap.minY, width: r.maxX - overlap.maxX, height: overlap.height)]
                    return rects.compactMap { rect in
                        guard rect.width > 0, rect.height > 0,
                              let image = piece.image.cropping(to: rect.offsetBy(dx: -r.minX, dy: -r.minY)) else { return nil }
                        return BrushPatch(rect: rect, image: image)
                    }
                }
            }
            return pieces
        }
        patches += additions
        let bounds = CGRect(x: 0, y: 0, width: crop.width, height: crop.height)
        patches = patches.compactMap { patch in
            let rect = patch.rect.intersection(bounds)
            guard !rect.isNull, !rect.isEmpty else { return nil }
            if rect == patch.rect { return patch }
            guard let image = patch.image.cropping(to: rect.offsetBy(dx: -patch.rect.minX, dy: -patch.rect.minY)) else { return nil }
            return BrushPatch(rect: rect, image: image)
        }
        let result = RasterSnapshot(width: Int(crop.width), height: Int(crop.height), base: old?.base ?? (old == nil ? source?.image : nil),
            baseRect: old?.baseRect.offsetBy(dx: dx, dy: dy) ?? sourceRect.offsetBy(dx: -crop.minX, dy: -crop.minY), patches: patches, isMask: isMask,
            alignment: CGPoint(x: sourceRect.minX + (old?.alignment.x ?? 0) - crop.minX, y: sourceRect.minY + (old?.alignment.y ?? 0) - crop.minY))
        result.fill = fill
        return result
    }

    /// Draw only the requested source pixels, used when allocating a brush tile.
    func draw(in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.clip(to: rect)
        context.setShouldAntialias(false)
        if isMask {
            // Past its original extent a grown mask is its background: white reveals, black hides.
            context.setFillColor(gray: fill, alpha: 1)
            context.fill(rect)
        }
        let sx = rect.width / CGFloat(width), sy = rect.height / CGFloat(height)
        func mapped(_ r: CGRect) -> CGRect {
            CGRect(x: rect.minX + r.minX * sx, y: rect.minY + r.minY * sy, width: r.width * sx, height: r.height * sy)
        }
        let visible = context.boundingBoxOfClipPath
        if let base {
            let target = mapped(baseRect)
            let overlap = target.intersection(visible)
            if !overlap.isNull, !overlap.isEmpty {
                let crop = CGRect(x: (overlap.minX - target.minX) / target.width * CGFloat(base.width),
                    y: (overlap.minY - target.minY) / target.height * CGFloat(base.height),
                    width: overlap.width / target.width * CGFloat(base.width), height: overlap.height / target.height * CGFloat(base.height)).integral
                if let image = base.cropping(to: crop) {
                    let destination = CGRect(x: target.minX + crop.minX / CGFloat(base.width) * target.width,
                        y: target.minY + crop.minY / CGFloat(base.height) * target.height,
                        width: crop.width / CGFloat(base.width) * target.width, height: crop.height / CGFloat(base.height) * target.height)
                    BrushRaster.draw(image, in: destination, mask: isMask, context: context)
                }
            }
        }
        for patch in patches where mapped(patch.rect).intersects(visible) {
            BrushRaster.draw(patch.image, in: mapped(patch.rect), mask: isMask, context: context)
        }
        context.restoreGState()
    }

    func makeImage() throws -> CGImage {
        let info = Unmanaged.passRetained(self).toOpaque()
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: { info in
            guard let info else { return nil }
            return Unmanaged<RasterSnapshot>.fromOpaque(info).takeUnretainedValue().borrowBytes().map(UnsafeRawPointer.init)
        }, releaseBytePointer: { info, bytes in
            guard let info else { return }
            Unmanaged<RasterSnapshot>.fromOpaque(info).takeUnretainedValue().giveBack(UnsafeMutableRawPointer(mutating: bytes))
        }, getBytesAtPosition: { info, buffer, position, count in
            guard let info else { return 0 }
            let raster = Unmanaged<RasterSnapshot>.fromOpaque(info).takeUnretainedValue()
            let offset = Int(position), total = raster.width * raster.height * raster.bytesPerPixel
            guard offset >= 0, offset < total, let bytes = raster.borrowBytes() else { return 0 }
            defer { raster.giveBack(bytes) }
            let length = min(count, total - offset)
            memcpy(buffer, bytes.advanced(by: offset), length)
            return length
        }, releaseInfo: { info in
            if let info { Unmanaged<RasterSnapshot>.fromOpaque(info).release() }
        })
        guard let provider = CGDataProvider(directInfo: info, size: off_t(width * height * bytesPerPixel), callbacks: &callbacks) else {
            Unmanaged<RasterSnapshot>.fromOpaque(info).release()
            throw ExportError.render
        }
        guard let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8 * bytesPerPixel, bytesPerRow: width * bytesPerPixel,
            space: isMask ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: isMask ? CGImageAlphaInfo.none.rawValue : (CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw ExportError.render }
        return image
    }

    var hasMaterializedPixels: Bool { lock.withLock { materialized != nil } }

    /// How many are reading the whole grid now. Read by tests.
    var gridReaders: Int { lock.withLock { reading.values.reduce(0) { $0 + $1.readers } } }

    /// What this raster is made of, for the history to count each once: its base by its rows, each patch by the pixels it
    /// covers. A patch cut from a larger one shares that patch's rows (`cropping` keeps the row stride of what it came
    /// from), so the pixels it covers are the closest count there is.
    func eachPiece(_ body: (_ image: CGImage, _ bytes: Int) -> Void) {
        if let base { body(base, base.bytesPerRow * base.height) }
        for patch in patches where patch.rect.width > 0 && patch.rect.height > 0 {
            body(patch.image, Int(patch.rect.width) * Int(patch.rect.height) * bytesPerPixel)
        }
    }

    /// The whole grid's bytes once something has read it and left it materialized, otherwise none.
    var materializedBytes: Int { hasMaterializedPixels ? width * height * bytesPerPixel : 0 }

    /// The whole grid's memory, drawn if nothing has read it before, for a reader that gives it back when it's done.
    private func borrowBytes() -> UnsafeMutableRawPointer? {
        if let bytes = borrowDrawnBytes() { return bytes }
        return drawing.withLock {
            // Another reader may have drawn it meanwhile.
            if let bytes = borrowDrawnBytes() { return bytes }
            guard let context = try? BrushRaster.context(width: width, height: height, mask: isMask), let bytes = context.data else { return nil }
            draw(in: CGRect(x: 0, y: 0, width: width, height: height), context: context)
            lock.withLock {
                materialized = context
                reading[bytes] = (context, 1)
            }
            return bytes
        }
    }

    private func borrowDrawnBytes() -> UnsafeMutableRawPointer? {
        lock.withLock {
            // One let go of while it's still being read is taken up again rather than drawn a second time.
            guard let grid = materialized ?? reading.values.first?.grid, let bytes = grid.data else { return nil }
            materialized = grid
            reading[bytes, default: (grid, 0)].readers += 1
            return bytes
        }
    }

    private func giveBack(_ bytes: UnsafeMutableRawPointer) {
        // The grid, if this was its last use, goes once the lock is open again.
        _ = lock.withLock { () -> CGContext? in
            guard let entry = reading[bytes] else { return nil }
            reading[bytes] = entry.readers > 1 ? (entry.grid, entry.readers - 1) : nil
            return entry.grid
        }
    }

    /// Lets go of the grid a reader left behind: its base and patches never change, so the next one to read it lays out
    /// the very same pixels. Whoever is reading it now keeps it until they're done.
    func releaseGrid() {
        _ = lock.withLock { () -> CGContext? in
            defer { materialized = nil }
            return materialized
        }
    }

    func thumbnail() throws -> CGImage {
        let factor = min(1, 96 / CGFloat(max(width, height)))
        let w = max(1, Int(CGFloat(width) * factor)), h = max(1, Int(CGFloat(height) * factor))
        let context = try BrushRaster.context(width: w, height: h, mask: isMask)
        draw(in: CGRect(x: 0, y: 0, width: w, height: h), context: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }
}
