import CoreImage
import Metal

/// Smudge and Liquify's working copy on the GPU: each dab is `WarpStroke`'s CPU dab ported one for one, run where the
/// canvas draws from, so the stroke never copies the whole document per pointer move — it used to make a new image of
/// it and upload that, which on a large document cost far more than the dabs. The pixels come back to the CPU once,
/// when the stroke ends (or for a frame the Core Graphics canvas draws).
@MainActor final class MetalWarp {
    let width: Int
    let height: Int
    let texture: MTLTexture
    /// The working copy's levels a channel: 255, or 65535 for a 16-bit layer's (`DeepLayer`), whose copy is 16-bit;
    /// 0 for an HDR layer's, whose copy is half floats, kept as they come (nothing rounded, nothing clipped at white).
    private let steps: Float
    private let format: MTLPixelFormat
    private let renderer: GPUCanvasRenderer
    /// Smudge: the color the brush carries, a (2r+1)² square, in 0…`steps`.
    private var carried: MTLTexture?
    /// Liquify: the layer as the stroke found it, and how far each pixel has moved from it — a source offset per
    /// pixel, in pixels. Each dab moves the offsets, never the pixels, and a pixel is drawn afresh from the untouched
    /// ones through its offset; resampled at every dab instead, as the pixels themselves were, they softened a little
    /// each time, where Photoshop's Liquify keeps them sharp.
    private var original: MTLTexture?
    private var offsets: MTLTexture?
    /// Liquify: the offsets in the dab's area as they were before the dab, which the dab reads.
    private var scratch: MTLTexture?
    /// Liquify under a selection: how free each pixel is to move (see `LiquifyFreedom`), over `freeArea` (x, y, width,
    /// height); with none, a 1×1 stand-in never read, and an area 0 wide.
    private var freedom: MTLTexture?
    private var freeArea = SIMD4<Int32>(repeating: 0)
    /// Liquify's freeze mask, painted with Freeze Mask and Thaw Mask: how far each pixel is held still (1 wholly), kept
    /// for the whole of a Liquify session (`LiquifySession`) as the offsets are. A 1×1 stand-in, never read, until it's
    /// first painted.
    private var frozen: MTLTexture?
    private var frozenStandIn: MTLTexture?
    /// Some of the freeze mask is painted.
    private(set) var hasFrozen = false
    private var buffer: MTLCommandBuffer?
    private var encoder: MTLComputeCommandEncoder?
    private var last: MTLCommandBuffer?

    /// Whether a working copy `width` × `height` fits the GPU: its textures are that large.
    static func fits(width: Int, height: Int) -> Bool { max(width, height) <= DocumentLimits.maxTextureSide }

    /// Nil when the GPU can't hold it; the CPU moves the pixels then (`WarpStroke`).
    init?(pixels: CGContext) {
        guard let renderer = GPUCanvasRenderer.shared, Self.pipelines != nil, let data = pixels.data,
              Self.fits(width: pixels.width, height: pixels.height) else { return nil }
        let deep = pixels.bitsPerComponent == 16, hdr = pixels.bitmapInfo.contains(.floatComponents)
        let format: MTLPixelFormat = hdr ? .rgba16Float : deep ? .rgba16Unorm : .rgba8Unorm
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: pixels.width,
                                                                  height: pixels.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = renderer.device.makeTexture(descriptor: descriptor) else { return nil }
        // Top-left rows, as the document's: a point's row is its y.
        texture.replace(region: MTLRegionMake2D(0, 0, pixels.width, pixels.height), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: pixels.bytesPerRow)
        self.renderer = renderer
        self.texture = texture
        self.format = format
        steps = hdr ? 0 : deep ? 65535 : 255
        width = pixels.width
        height = pixels.height
    }

    /// The working copy for the canvas to draw, as it stands once the dabs sent so far have run.
    var image: CIImage? { CIImage(mtlTexture: texture, options: [.colorSpace: renderer.space]) }

    /// The working copy's pixels, back in `pixels` (the same size), once every dab has run: only within `region`
    /// (top-left rows) when given, for pixels that already hold everything outside it.
    func read(into pixels: CGContext, region: CGRect? = nil) {
        commit()
        last?.waitUntilCompleted()
        guard let data = pixels.data else { return }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let area = (region ?? bounds).integral.intersection(bounds)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { return }
        let x = Int(area.minX), y = Int(area.minY)
        let start = data.advanced(by: y * pixels.bytesPerRow + x * pixels.bitsPerPixel / 8)
        texture.getBytes(start, bytesPerRow: pixels.bytesPerRow,
                         from: MTLRegionMake2D(x, y, Int(area.width), Int(area.height)), mipmapLevel: 0)
    }

    private struct Dab {
        var center: SIMD2<Int32>
        var radius: Int32
        var size: SIMD2<Int32>
        /// Liquify: the corner and size of the area the dab samples from.
        var origin: SIMD2<Int32>
        var area: SIMD2<Int32>
        var inverseRadius: Float
        var hardness: Float
        var keep: Float
        var move: SIMD2<Float>
        var steps: Float = 255
    }

    private func texture(_ current: MTLTexture?, side: Int, format: MTLPixelFormat) -> MTLTexture? {
        if let current, current.width >= side, current.height >= side { return current }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: side, height: side, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        return renderer.device.makeTexture(descriptor: descriptor)
    }

    /// A liquify layer's field over the canvas, for `warp_load`.
    private struct Grid {
        var toCell: SIMD4<Float>
        var toCellOffset: SIMD2<Float>
        var cells: SIMD2<Float>
        var fromCell: SIMD4<Float>
    }

    private func dispatch(_ name: String, _ dab: Dab, textures: [MTLTexture], threads: Int, area: SIMD4<Int32>? = nil,
                          grid: Grid? = nil) {
        guard let pipeline = Self.pipelines?[name] else { return }
        var dab = dab
        dab.steps = steps
        if encoder == nil {
            buffer = renderer.queue.makeCommandBuffer()
            encoder = buffer?.makeComputeCommandEncoder()
        }
        guard let encoder else { return }
        // Each dab works on what the one before it left.
        encoder.memoryBarrier(scope: .textures)
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        encoder.setBytes(&dab, length: MemoryLayout<Dab>.stride, index: 0)
        if var area { encoder.setBytes(&area, length: MemoryLayout<SIMD4<Int32>>.stride, index: 1) }
        if var grid { encoder.setBytes(&grid, length: MemoryLayout<Grid>.stride, index: 1) }
        let group = MTLSize(width: 16, height: 16, depth: 1)
        encoder.dispatchThreadgroups(MTLSize(width: (threads + 15) / 16, height: (threads + 15) / 16, depth: 1),
                                     threadsPerThreadgroup: group)
    }

    /// Sends the dabs encoded so far. The canvas draws on the same queue, after them.
    func commit() {
        encoder?.endEncoding()
        buffer?.commit()
        if let buffer { last = buffer }
        encoder = nil
        buffer = nil
    }

    func pickUp(at center: CGPoint, radius: Int) {
        let side = 2 * radius + 1
        guard let carried = texture(carried, side: side, format: .rgba32Float) else { return }
        self.carried = carried
        dispatch("warp_pick_up", Dab(center: SIMD2(Int32(center.x.rounded()), Int32(center.y.rounded())), radius: Int32(radius),
                                     size: SIMD2(Int32(width), Int32(height)), origin: .zero, area: .zero,
                                     inverseRadius: 0, hardness: 0, keep: 0, move: .zero),
                 textures: [texture, carried], threads: side)
    }

    func smudge(at center: CGPoint, radius: Int, diameter: CGFloat, hardness: CGFloat, strength: CGFloat) {
        guard let carried else { return }
        dispatch("warp_smudge", Dab(center: SIMD2(Int32(center.x.rounded()), Int32(center.y.rounded())), radius: Int32(radius),
                                    size: SIMD2(Int32(width), Int32(height)), origin: .zero, area: .zero,
                                    inverseRadius: 1 / Float(diameter / 2), hardness: Float(hardness), keep: Float(strength), move: .zero),
                 textures: [texture, carried], threads: 2 * radius + 1)
    }

    /// Forward warp, as `WarpStroke.push`: what's under the brush moves with it, most at its center, fading to none at its
    /// rim — worked on the offsets (see `offsets`), with the pixels under the dab drawn again from the untouched ones.
    /// `sideways`: Push Left, to the left of the brush's way instead.
    func push(from a: CGPoint, to b: CGPoint, radius r: Int, diameter: CGFloat, hardness: CGFloat, strength: CGFloat,
              sideways: Bool = false) {
        let travel = SIMD2<Float>(Float(b.x - a.x), Float(b.y - a.y))
        let move = (sideways ? SIMD2(travel.y, -travel.x) : travel) * Float(strength)
        let margin = Int(ceil(max(abs(move.x), abs(move.y)))) + 2
        let cx = Int(b.x.rounded()), cy = Int(b.y.rounded())
        let x0 = max(0, cx - r - margin), x1 = min(width - 1, cx + r + margin)
        let y0 = max(0, cy - r - margin), y1 = min(height - 1, cy + r + margin)
        guard x0 <= x1, y0 <= y1 else { return }
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1
        guard let (original, offsets, scratch) = offsetTextures(side: max(cw, ch)), let freedom = freedomTexture() else { return }
        let dab = Dab(center: SIMD2(Int32(cx), Int32(cy)), radius: Int32(r), size: SIMD2(Int32(width), Int32(height)),
                      origin: SIMD2(Int32(x0), Int32(y0)), area: SIMD2(Int32(cw), Int32(ch)),
                      inverseRadius: 1 / Float(diameter / 2), hardness: Float(hardness), keep: 0, move: move)
        dispatch("warp_copy", dab, textures: [offsets, scratch], threads: max(cw, ch))
        dispatch("warp_push", dab, textures: [offsets, scratch, original, texture, freedom, frozenTexture()], threads: 2 * r + 1,
                 area: freeArea)
    }

    /// Bloat (`rate` above 0) or Pucker, as `WarpStroke.radial`: each pixel under the brush takes what lay nearer its
    /// center, or farther out, by `rate` of its distance from it; Twirl turns it about the center by `turn` — worked on
    /// the offsets, as `push` is.
    func radial(at center: CGPoint, radius r: Int, diameter: CGFloat, hardness: CGFloat, rate: CGFloat, turn: CGFloat = 0) {
        let margin = Int(ceil(CGFloat(r) * (abs(rate) + abs(turn)))) + 2
        let cx = Int(center.x.rounded()), cy = Int(center.y.rounded())
        let x0 = max(0, cx - r - margin), x1 = min(width - 1, cx + r + margin)
        let y0 = max(0, cy - r - margin), y1 = min(height - 1, cy + r + margin)
        guard x0 <= x1, y0 <= y1 else { return }
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1
        guard let (original, offsets, scratch) = offsetTextures(side: max(cw, ch)), let freedom = freedomTexture() else { return }
        let dab = Dab(center: SIMD2(Int32(cx), Int32(cy)), radius: Int32(r), size: SIMD2(Int32(width), Int32(height)),
                      origin: SIMD2(Int32(x0), Int32(y0)), area: SIMD2(Int32(cw), Int32(ch)),
                      inverseRadius: 1 / Float(diameter / 2), hardness: Float(hardness), keep: Float(rate),
                      move: SIMD2(Float(turn), 0))
        dispatch("warp_copy", dab, textures: [offsets, scratch], threads: max(cw, ch))
        dispatch("warp_radial", dab, textures: [offsets, scratch, original, texture, freedom, frozenTexture()], threads: 2 * r + 1,
                 area: freeArea)
    }

    /// Reconstruct: each pixel under the brush goes `rate` of the way back to where it was when the session began, most at
    /// the brush's center.
    func reconstruct(at center: CGPoint, radius r: Int, diameter: CGFloat, hardness: CGFloat, rate: CGFloat) {
        offsetDab("warp_reconstruct", at: center, radius: r, margin: 2, diameter: diameter, hardness: hardness, keep: rate)
    }

    /// Smooth: each pixel's move under the brush goes `rate` of the way to the average of those around it, a sixteenth of
    /// the brush away, evening out the kinks one stroke leaves against another.
    func smooth(at center: CGPoint, radius r: Int, diameter: CGFloat, hardness: CGFloat, rate: CGFloat) {
        offsetDab("warp_smooth", at: center, radius: r, margin: 2 * max(1, r / 8) + 2, diameter: diameter, hardness: hardness, keep: rate)
    }

    /// The shared part of Reconstruct and Smooth: the offsets in reach copied aside, then `kernel` run over the brush.
    private func offsetDab(_ kernel: String, at center: CGPoint, radius r: Int, margin: Int, diameter: CGFloat, hardness: CGFloat,
                           keep: CGFloat) {
        let cx = Int(center.x.rounded()), cy = Int(center.y.rounded())
        let x0 = max(0, cx - r - margin), x1 = min(width - 1, cx + r + margin)
        let y0 = max(0, cy - r - margin), y1 = min(height - 1, cy + r + margin)
        guard x0 <= x1, y0 <= y1 else { return }
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1
        guard let (original, offsets, scratch) = offsetTextures(side: max(cw, ch)), let freedom = freedomTexture() else { return }
        let dab = Dab(center: SIMD2(Int32(cx), Int32(cy)), radius: Int32(r), size: SIMD2(Int32(width), Int32(height)),
                      origin: SIMD2(Int32(x0), Int32(y0)), area: SIMD2(Int32(cw), Int32(ch)),
                      inverseRadius: 1 / Float(diameter / 2), hardness: Float(hardness), keep: Float(keep), move: .zero)
        dispatch("warp_copy", dab, textures: [offsets, scratch], threads: max(cw, ch))
        dispatch(kernel, dab, textures: [offsets, scratch, original, texture, freedom, frozenTexture()], threads: 2 * r + 1, area: freeArea)
    }

    /// Freeze Mask (`amount` above 0) or Thaw Mask: paints the freeze mask by `amount` at the brush's center.
    func paintFreeze(at center: CGPoint, radius r: Int, diameter: CGFloat, hardness: CGFloat, amount: CGFloat) {
        guard amount > 0 || hasFrozen, let frozen = frozenMask() else { return }
        hasFrozen = true
        let dab = Dab(center: SIMD2(Int32(center.x.rounded()), Int32(center.y.rounded())), radius: Int32(r),
                      size: SIMD2(Int32(width), Int32(height)), origin: .zero, area: .zero,
                      inverseRadius: 1 / Float(diameter / 2), hardness: Float(hardness), keep: Float(amount), move: .zero)
        dispatch("warp_freeze", dab, textures: [frozen], threads: 2 * r + 1)
    }

    /// Thaw All: nothing held still any more.
    func thawAll() {
        guard hasFrozen, let frozen else { return }
        dispatch("warp_clear", Dab(center: .zero, radius: 0, size: SIMD2(Int32(width), Int32(height)), origin: .zero,
                                   area: SIMD2(Int32(width), Int32(height)), inverseRadius: 0, hardness: 0, keep: 0, move: .zero),
                 textures: [frozen], threads: max(width, height))
        commit()
        hasFrozen = false
    }

    /// Restore All: every pixel back where it was when the session began.
    func restoreAll() {
        guard let original, let offsets else { return }
        let whole = Dab(center: .zero, radius: 0, size: SIMD2(Int32(width), Int32(height)), origin: .zero,
                        area: SIMD2(Int32(width), Int32(height)), inverseRadius: 0, hardness: 0, keep: 0, move: .zero)
        dispatch("warp_copy", whole, textures: [original, texture], threads: max(width, height))
        dispatch("warp_clear", whole, textures: [offsets], threads: max(width, height))
        commit()
    }

    /// A liquify layer's brush moves taken up as the offsets, and the working copy drawn through them: a later stroke goes
    /// on from what the earlier ones did. `toCell` (a, b, c, d, tx, ty) takes a point of the canvas to the field's cells,
    /// `fromCell` (a, b, c, d) a move in cells to one in pixels. False when there's no room for it on the GPU.
    func load(_ field: LiquifyField, toCell: [Double], fromCell: [Double]) -> Bool {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: field.columns,
                                                                  height: field.rows, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let (original, offsets, _) = offsetTextures(side: 1), let grid = renderer.device.makeTexture(descriptor: descriptor)
        else { return false }
        field.values.withUnsafeBytes {
            grid.replace(region: MTLRegionMake2D(0, 0, field.columns, field.rows), mipmapLevel: 0,
                         withBytes: $0.baseAddress!, bytesPerRow: field.columns * MemoryLayout<SIMD2<Float>>.stride)
        }
        let to = toCell.map { Float($0) }, from = fromCell.map { Float($0) }
        dispatch("warp_load", Dab(center: .zero, radius: 0, size: SIMD2(Int32(width), Int32(height)), origin: .zero,
                                  area: SIMD2(Int32(width), Int32(height)), inverseRadius: 0, hardness: 0, keep: 0, move: .zero),
                 textures: [grid, original, offsets, texture], threads: max(width, height),
                 grid: Grid(toCell: SIMD4(to[0], to[1], to[2], to[3]), toCellOffset: SIMD2(to[4], to[5]),
                            cells: SIMD2(Float(field.columns), Float(field.rows)), fromCell: SIMD4(from[0], from[1], from[2], from[3])))
        commit()
        return true
    }

    /// The offsets in `area` (whole pixels within the canvas, rows top-down), two floats a pixel, once every dab has run.
    func offsets(in area: CGRect) -> [Float]? {
        let width = Int(area.width), height = Int(area.height)
        guard width > 0, height > 0 else { return nil }
        guard let offsets else { return [Float](repeating: 0, count: width * height * 2) }
        commit()
        let rowBytes = width * MemoryLayout<SIMD2<Float>>.stride
        guard let buffer = renderer.device.makeBuffer(length: rowBytes * height, options: .storageModeShared),
              let command = renderer.queue.makeCommandBuffer(), let blit = command.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: offsets, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: Int(area.minX), y: Int(area.minY), z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * height)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        let floats = buffer.contents().bindMemory(to: Float.self, capacity: width * height * 2)
        return Array(UnsafeBufferPointer(start: floats, count: width * height * 2))
    }

    /// How many mesh points lie along `length` pixels, one every `step`: the last pixel has one too where the steps stop
    /// short of it, so the mesh reaches the far edge.
    static func meshCount(_ length: Int, step: Int) -> Int { (length + step - 2) / step + 1 }

    /// The moves at every `step`th pixel across and down, and at the last of each, row by row (`columns` to a row):
    /// where each pixel draws from, less where it is. All zero before anything has moved.
    func meshOffsets(step: Int) -> (columns: Int, rows: Int, offsets: [SIMD2<Float>]) {
        let columns = Self.meshCount(width, step: step), rows = Self.meshCount(height, step: step)
        guard let offsets else { return (columns, rows, Array(repeating: .zero, count: columns * rows)) }
        return (columns, rows, sample(offsets, kernel: "warp_sample", step: step, columns: columns, rows: rows,
                                      format: .rg32Float, as: SIMD2<Float>.self))
    }

    /// The freeze mask at every `step`th pixel across and down, a byte each (255 wholly frozen), rows top-down, `columns`
    /// to a row, for drawing over the canvas.
    func frozenPreview(step: Int) -> (columns: Int, rows: Int, mask: [UInt8])? {
        guard hasFrozen, let frozen else { return nil }
        let columns = (width - 1) / step + 1, rows = (height - 1) / step + 1
        return (columns, rows, sample(frozen, kernel: "warp_sample", step: step, columns: columns, rows: rows, format: .r8Unorm, as: UInt8.self))
    }

    /// The freeze mask, once painted, for a working copy made later for the same layer to go on with (`adopt`).
    var freezeMask: MTLTexture? { hasFrozen ? frozen : nil }

    /// Goes on with the freeze mask of an earlier working copy of the same canvas: the mask is in the canvas's grid, not
    /// the layer's pixels, so an undo or another tool in between leaves it as it was.
    func adopt(freezeMask: MTLTexture) {
        guard freezeMask.width == width, freezeMask.height == height else { return }
        frozen = freezeMask
        hasFrozen = true
    }

    /// `source` read at every `step`th pixel into a small texture the CPU can read, once every dab sent so far has run.
    private func sample<Element>(_ source: MTLTexture, kernel: String, step: Int, columns: Int, rows: Int, format: MTLPixelFormat,
                                 as: Element.Type) -> [Element] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: columns, height: rows, mipmapped: false)
        descriptor.usage = [.shaderWrite, .shaderRead]
        descriptor.storageMode = .shared
        guard let small = renderer.device.makeTexture(descriptor: descriptor) else { return [] }
        dispatch(kernel, Dab(center: .zero, radius: Int32(step), size: SIMD2(Int32(width), Int32(height)), origin: .zero,
                             area: SIMD2(Int32(columns), Int32(rows)), inverseRadius: 0, hardness: 0, keep: 0, move: .zero),
                 textures: [source, small], threads: max(columns, rows))
        commit()
        last?.waitUntilCompleted()
        var result = [Element](unsafeUninitializedCapacity: columns * rows) { buffer, count in
            small.getBytes(buffer.baseAddress!, bytesPerRow: columns * MemoryLayout<Element>.stride,
                           from: MTLRegionMake2D(0, 0, columns, rows), mipmapLevel: 0)
            count = columns * rows
        }
        if result.count != columns * rows { result = [] }
        return result
    }

    /// The freeze mask, made the first time it's painted: all thawed.
    private func frozenMask() -> MTLTexture? {
        if let frozen { return frozen }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let made = renderer.device.makeTexture(descriptor: descriptor) else { return nil }
        dispatch("warp_clear", Dab(center: .zero, radius: 0, size: SIMD2(Int32(width), Int32(height)), origin: .zero,
                                   area: SIMD2(Int32(width), Int32(height)), inverseRadius: 0, hardness: 0, keep: 0, move: .zero),
                 textures: [made], threads: max(width, height))
        frozen = made
        return made
    }

    /// What the dabs read the freeze mask from: the mask once painted, else a stand-in they never read.
    private func frozenTexture() -> MTLTexture {
        if hasFrozen, let frozen { return frozen }
        if let frozenStandIn { return frozenStandIn }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        let made = renderer.device.makeTexture(descriptor: descriptor)!
        frozenStandIn = made
        return made
    }

    /// Holds Liquify still outside a selection, as `WarpStroke` does on the CPU: from here on, each pixel moves only as
    /// far as `freedom` frees it to. False when there's no room for it on the GPU.
    func freeze(_ freedom: LiquifyFreedom) -> Bool {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: freedom.width,
                                                                  height: freedom.height, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = renderer.device.makeTexture(descriptor: descriptor) else { return false }
        freedom.bytes.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, freedom.width, freedom.height), mipmapLevel: 0,
                            withBytes: $0.baseAddress!, bytesPerRow: freedom.width)
        }
        self.freedom = texture
        freeArea = SIMD4(Int32(freedom.x), Int32(freedom.y), Int32(freedom.width), Int32(freedom.height))
        return true
    }

    /// Drops a selection's hold, for a stroke made without one on a working copy kept from an earlier stroke.
    func unfreeze() {
        freedom = nil
        freeArea = SIMD4(repeating: 0)
    }

    /// What the Liquify dabs read their freedom from: the selection's, or with none, a stand-in they never read.
    private func freedomTexture() -> MTLTexture? {
        if let freedom { return freedom }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        freedom = renderer.device.makeTexture(descriptor: descriptor)
        return freedom
    }

    /// The untouched layer, the offsets and a scratch square at least `side` across. The first dab keeps the layer as
    /// it is, and starts every offset at nothing.
    private func offsetTextures(side: Int) -> (MTLTexture, MTLTexture, MTLTexture)? {
        if original == nil {
            let whole = Dab(center: .zero, radius: 0, size: SIMD2(Int32(width), Int32(height)), origin: .zero,
                            area: SIMD2(Int32(width), Int32(height)), inverseRadius: 0, hardness: 0, keep: 0, move: .zero)
            guard let original = sized(width: width, height: height, format: format),
                  let offsets = sized(width: width, height: height, format: .rg32Float) else { return nil }
            self.original = original
            self.offsets = offsets
            dispatch("warp_copy", whole, textures: [texture, original], threads: max(width, height))
            dispatch("warp_clear", whole, textures: [offsets], threads: max(width, height))
        }
        guard let original, let offsets, let scratch = texture(scratch, side: side, format: .rg32Float) else { return nil }
        self.scratch = scratch
        return (original, offsets, scratch)
    }

    private func sized(width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        return renderer.device.makeTexture(descriptor: descriptor)
    }

    static let pipelines: [String: MTLComputePipelineState]? = {
        guard let device = MTLCreateSystemDefaultDevice(), let library = try? device.makeLibrary(source: source, options: nil)
        else { return nil }
        var result: [String: MTLComputePipelineState] = [:]
        for name in ["warp_pick_up", "warp_smudge", "warp_copy", "warp_clear", "warp_push", "warp_radial", "warp_reconstruct",
                     "warp_smooth", "warp_freeze", "warp_sample", "warp_load"] {
            guard let function = library.makeFunction(name: name),
                  let pipeline = try? device.makeComputePipelineState(function: function) else { return nil }
            result[name] = pipeline
        }
        return result
    }()

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Dab {
        int2 center; int radius; int2 size; int2 origin; int2 area;
        float inverseRadius; float hardness; float keep; float2 move; float steps;
    };

    // How much a dab moves pixels at a distance u (0 center, 1 rim) from its center.
    static inline float weight(float u, float hardness) {
        if (u >= 1.0f) return 0.0f;
        if (u <= hardness) return 1.0f;
        float t = (1.0f - u) / (1.0f - hardness);
        return t * t * (3.0f - 2.0f * t);
    }

    kernel void warp_pick_up(texture2d<float, access::read> canvas [[texture(0)]],
                             texture2d<float, access::write> carried [[texture(1)]],
                             constant Dab &d [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int side = 2 * d.radius + 1;
        if (int(gid.x) >= side || int(gid.y) >= side) return;
        int2 p = d.center + int2(gid) - d.radius;
        bool inside = p.x >= 0 && p.y >= 0 && p.x < d.size.x && p.y < d.size.y;
        carried.write(inside ? canvas.read(uint2(p)) * max(d.steps, 1.0f) : float4(0.0f), gid);
    }

    kernel void warp_smudge(texture2d<float, access::read_write> canvas [[texture(0)]],
                            texture2d<float, access::read_write> carried [[texture(1)]],
                            constant Dab &d [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int side = 2 * d.radius + 1;
        if (int(gid.x) >= side || int(gid.y) >= side) return;
        int2 offset = int2(gid) - d.radius, p = d.center + offset;
        if (p.x < 0 || p.y < 0 || p.x >= d.size.x || p.y >= d.size.y) return;
        float w = weight(sqrt(float(offset.x * offset.x + offset.y * offset.y)) * d.inverseRadius, d.hardness);
        if (w <= 0.0f) return;
        float4 under = canvas.read(uint2(p)) * max(d.steps, 1.0f), held = carried.read(gid);
        // What was under the brush at the last dab, laid down here at the smudge's strength; the brush then carries
        // what it just left, and nothing older (see WarpStroke.smudge).
        float4 painted = under + (held - under) * w * d.keep;
        canvas.write(d.steps > 0 ? clamp(round(painted), 0.0f, d.steps) / d.steps : painted, uint2(p));
        carried.write(painted, gid);
    }

    kernel void warp_copy(texture2d<float, access::read> from [[texture(0)]],
                          texture2d<float, access::write> to [[texture(1)]],
                          constant Dab &d [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        if (int(gid.x) >= d.area.x || int(gid.y) >= d.area.y) return;
        to.write(from.read(uint2(d.origin + int2(gid))), gid);
    }

    kernel void warp_clear(texture2d<float, access::write> to [[texture(0)]],
                           constant Dab &d [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        if (int(gid.x) >= d.area.x || int(gid.y) >= d.area.y) return;
        to.write(float4(0.0f), gid);
    }

    // How free a selection leaves the pixel at p to move: its coverage over `area` (x, y, width, height), none outside
    // it; with no selection (an area 0 wide), all of it.
    static inline float freedom(int2 p, texture2d<float, access::read> mask, constant int4 &area) {
        if (area.z == 0) return 1.0f;
        int2 q = p - area.xy;
        if (q.x < 0 || q.y < 0 || q.x >= area.z || q.y >= area.w) return 0.0f;
        return mask.read(uint2(q)).r;
    }

    // How far Liquify's freeze mask holds the pixel at p still: 0 free, 1 wholly; none before it's painted (a 1×1
    // stand-in).
    static inline float held(int2 p, texture2d<float, access::read> frozen) {
        if (frozen.get_width() < 2) return 0.0f;
        return frozen.read(uint2(p)).r;
    }

    // The pixel at p, drawn from the untouched layer through its offset `moved`, which it keeps.
    static inline void redraw(int2 p, float2 moved, texture2d<float, access::write> offsets, texture2d<float, access::read> original,
                              texture2d<float, access::write> canvas, constant Dab &d) {
        offsets.write(float4(moved, 0.0f, 0.0f), uint2(p));
        // The untouched layer where that offset points, held to its edges.
        float2 source = clamp(float2(p) + moved, float2(0.0f), float2(d.size - 1));
        int2 i = min(int2(source), d.size - 2);
        float2 f = source - float2(i);
        float4 c00 = original.read(uint2(i)), c10 = original.read(uint2(i + int2(1, 0)));
        float4 c01 = original.read(uint2(i + int2(0, 1))), c11 = original.read(uint2(i + int2(1, 1)));
        float4 color = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
        canvas.write(d.steps > 0 ? clamp(round(color * d.steps), 0.0f, d.steps) / d.steps : color, uint2(p));
    }

    // Moves the pixel at p by `move`: the offset it takes is the one found `move` back from it, less `move`; its color
    // is the untouched layer's, there, sampled once.
    static inline void displace(int2 p, float2 move, texture2d<float, access::write> offsets,
                                texture2d<float, access::read> before, texture2d<float, access::read> original,
                                texture2d<float, access::write> canvas, constant Dab &d) {
        // Bilinear sample of the offsets as they were, from behind the brush's travel.
        float sx = min(float(d.area.x - 1), max(0.0f, float(p.x - d.origin.x) - move.x));
        float sy = min(float(d.area.y - 1), max(0.0f, float(p.y - d.origin.y) - move.y));
        int ix = min(d.area.x - 2, int(sx)), iy = min(d.area.y - 2, int(sy));
        if (ix < 0 || iy < 0) return;
        float fx = sx - float(ix), fy = sy - float(iy);
        float2 o00 = before.read(uint2(ix, iy)).xy, o10 = before.read(uint2(ix + 1, iy)).xy;
        float2 o01 = before.read(uint2(ix, iy + 1)).xy, o11 = before.read(uint2(ix + 1, iy + 1)).xy;
        float2 moved = mix(mix(o00, o10, fx), mix(o01, o11, fx), fy) - move;
        redraw(p, moved, offsets, original, canvas, d);
    }

    struct Grid { float4 toCell; float2 toCellOffset; float2 cells; float4 fromCell; };

    // Every pixel's offset from a liquify layer's field, and the pixel drawn through it (`LiquifyKernel`).
    kernel void warp_load(texture2d<float, access::read> field [[texture(0)]],
                          texture2d<float, access::read> original [[texture(1)]],
                          texture2d<float, access::write> offsets [[texture(2)]],
                          texture2d<float, access::write> canvas [[texture(3)]],
                          constant Dab &d [[buffer(0)]], constant Grid &g [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
        if (int(gid.x) >= d.size.x || int(gid.y) >= d.size.y) return;
        float2 at = float2(gid) + 0.5;
        float2 cell = float2(g.toCell.x * at.x + g.toCell.z * at.y, g.toCell.y * at.x + g.toCell.w * at.y) + g.toCellOffset;
        float2 moved = float2(0.0f);
        if (all(cell >= 0.0f) && all(cell <= g.cells)) {
            float2 size = float2(field.get_width(), field.get_height());
            float2 q = clamp(cell - 0.5f, float2(0.0f), size - 1.0f);
            uint2 a = uint2(min(floor(q), max(size - 2.0f, float2(0.0f))));
            uint2 b = min(a + 1, uint2(size) - 1);
            float2 f = q - float2(a);
            float2 move = mix(mix(field.read(a).xy, field.read(uint2(b.x, a.y)).xy, f.x),
                              mix(field.read(uint2(a.x, b.y)).xy, field.read(b).xy, f.x), f.y);
            moved = float2(g.fromCell.x * move.x + g.fromCell.z * move.y, g.fromCell.y * move.x + g.fromCell.w * move.y);
        }
        redraw(int2(gid), moved, offsets, original, canvas, d);
    }

    // Forward warp: what's under the brush moves with it, most at its center, fading to none at its rim.
    kernel void warp_push(texture2d<float, access::write> offsets [[texture(0)]],
                          texture2d<float, access::read> before [[texture(1)]],
                          texture2d<float, access::read> original [[texture(2)]],
                          texture2d<float, access::write> canvas [[texture(3)]],
                          texture2d<float, access::read> mask [[texture(4)]],
                          texture2d<float, access::read> frozen [[texture(5)]],
                          constant Dab &d [[buffer(0)]], constant int4 &area [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
        int side = 2 * d.radius + 1;
        if (int(gid.x) >= side || int(gid.y) >= side) return;
        int2 offset = int2(gid) - d.radius, p = d.center + offset;
        int2 last = d.origin + d.area - 1;
        if (p.x < d.origin.x || p.y < d.origin.y || p.x > last.x || p.y > last.y) return;
        // Frozen pixels stay where they are, and partly frozen ones move that much less.
        float w = weight(sqrt(float(offset.x * offset.x + offset.y * offset.y)) * d.inverseRadius, d.hardness)
            * freedom(p, mask, area) * (1.0f - held(p, frozen));
        if (w <= 0.0f) return;
        displace(p, d.move * w, offsets, before, original, canvas, d);
    }

    // Bloat (keep above 0) or Pucker: each pixel takes what lay nearer the brush's center, or farther out, by `keep`
    // of its distance from it, weighted as a push is; Twirl turns it about the center by move.x radians.
    kernel void warp_radial(texture2d<float, access::write> offsets [[texture(0)]],
                            texture2d<float, access::read> before [[texture(1)]],
                            texture2d<float, access::read> original [[texture(2)]],
                            texture2d<float, access::write> canvas [[texture(3)]],
                            texture2d<float, access::read> mask [[texture(4)]],
                            texture2d<float, access::read> frozen [[texture(5)]],
                            constant Dab &d [[buffer(0)]], constant int4 &area [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
        int side = 2 * d.radius + 1;
        if (int(gid.x) >= side || int(gid.y) >= side) return;
        int2 offset = int2(gid) - d.radius, p = d.center + offset;
        int2 last = d.origin + d.area - 1;
        if (p.x < d.origin.x || p.y < d.origin.y || p.x > last.x || p.y > last.y) return;
        float w = weight(sqrt(float(offset.x * offset.x + offset.y * offset.y)) * d.inverseRadius, d.hardness)
            * freedom(p, mask, area) * (1.0f - held(p, frozen));
        if (w <= 0.0f) return;
        float2 along = float2(offset);
        displace(p, (along * d.keep + float2(-along.y, along.x) * d.move.x) * w, offsets, before, original, canvas, d);
    }

    // Reconstruct: each offset under the brush goes `keep` of the way back to none, weighted as a push is.
    kernel void warp_reconstruct(texture2d<float, access::write> offsets [[texture(0)]],
                                 texture2d<float, access::read> before [[texture(1)]],
                                 texture2d<float, access::read> original [[texture(2)]],
                                 texture2d<float, access::write> canvas [[texture(3)]],
                                 texture2d<float, access::read> mask [[texture(4)]],
                                 texture2d<float, access::read> frozen [[texture(5)]],
                                 constant Dab &d [[buffer(0)]], constant int4 &area [[buffer(1)]],
                                 uint2 gid [[thread_position_in_grid]]) {
        int side = 2 * d.radius + 1;
        if (int(gid.x) >= side || int(gid.y) >= side) return;
        int2 offset = int2(gid) - d.radius, p = d.center + offset;
        int2 last = d.origin + d.area - 1;
        if (p.x < d.origin.x || p.y < d.origin.y || p.x > last.x || p.y > last.y) return;
        float w = weight(sqrt(float(offset.x * offset.x + offset.y * offset.y)) * d.inverseRadius, d.hardness)
            * freedom(p, mask, area) * (1.0f - held(p, frozen));
        if (w <= 0.0f) return;
        float2 moved = before.read(uint2(p - d.origin)).xy;
        if (moved.x == 0.0f && moved.y == 0.0f) return;
        redraw(p, moved * (1.0f - min(1.0f, d.keep * w)), offsets, original, canvas, d);
    }

    // Smooth: each offset under the brush goes `keep` of the way to the average of the 5 × 5 around it, a sixteenth of
    // the brush apart.
    kernel void warp_smooth(texture2d<float, access::write> offsets [[texture(0)]],
                            texture2d<float, access::read> before [[texture(1)]],
                            texture2d<float, access::read> original [[texture(2)]],
                            texture2d<float, access::write> canvas [[texture(3)]],
                            texture2d<float, access::read> mask [[texture(4)]],
                            texture2d<float, access::read> frozen [[texture(5)]],
                            constant Dab &d [[buffer(0)]], constant int4 &area [[buffer(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
        int side = 2 * d.radius + 1;
        if (int(gid.x) >= side || int(gid.y) >= side) return;
        int2 offset = int2(gid) - d.radius, p = d.center + offset;
        int2 last = d.origin + d.area - 1;
        if (p.x < d.origin.x || p.y < d.origin.y || p.x > last.x || p.y > last.y) return;
        float w = weight(sqrt(float(offset.x * offset.x + offset.y * offset.y)) * d.inverseRadius, d.hardness)
            * freedom(p, mask, area) * (1.0f - held(p, frozen));
        if (w <= 0.0f) return;
        int apart = max(1, d.radius / 8);
        int2 here = p - d.origin;
        float2 sum = float2(0.0f);
        float count = 0.0f;
        for (int y = -2; y <= 2; y++) {
            for (int x = -2; x <= 2; x++) {
                int2 q = here + int2(x, y) * apart;
                if (q.x < 0 || q.y < 0 || q.x >= d.area.x || q.y >= d.area.y) continue;
                sum += before.read(uint2(q)).xy;
                count += 1.0f;
            }
        }
        float2 moved = before.read(uint2(here)).xy;
        redraw(p, mix(moved, sum / max(count, 1.0f), min(1.0f, d.keep * w)), offsets, original, canvas, d);
    }

    // Freeze Mask (keep above 0) or Thaw Mask: the freeze mask under the brush raised or lowered by `keep`, weighted.
    kernel void warp_freeze(texture2d<float, access::read_write> frozen [[texture(0)]],
                            constant Dab &d [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        int side = 2 * d.radius + 1;
        if (int(gid.x) >= side || int(gid.y) >= side) return;
        int2 offset = int2(gid) - d.radius, p = d.center + offset;
        if (p.x < 0 || p.y < 0 || p.x >= d.size.x || p.y >= d.size.y) return;
        float w = weight(sqrt(float(offset.x * offset.x + offset.y * offset.y)) * d.inverseRadius, d.hardness);
        if (w <= 0.0f) return;
        float value = frozen.read(uint2(p)).r + d.keep * w;
        frozen.write(float4(clamp(value, 0.0f, 1.0f)), uint2(p));
    }

    // Every `radius`th pixel of `from`, into the small `to` (`area` across and down).
    kernel void warp_sample(texture2d<float, access::read> from [[texture(0)]],
                            texture2d<float, access::write> to [[texture(1)]],
                            constant Dab &d [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        if (int(gid.x) >= d.area.x || int(gid.y) >= d.area.y) return;
        int2 p = min(int2(gid) * d.radius, d.size - 1);
        to.write(from.read(uint2(p)), gid);
    }
    """
}
