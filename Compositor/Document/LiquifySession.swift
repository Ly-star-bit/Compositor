import AppKit

/// Liquify across strokes, as Photoshop's Liquify window keeps it: the layer as it was when Liquify started on it, and
/// how far every pixel has moved since (on the GPU, `MetalWarp`'s offsets), so a later stroke can put any of it back
/// (Reconstruct, Restore All), even it out (Smooth), or leave alone what's painted frozen (Freeze Mask). Each stroke is
/// still its own step to undo. Anything else that changes the layer, an undo included, ends the session: the next
/// stroke starts a new one from the layer as it then is.
@MainActor final class LiquifySession {
    let layerID: UUID
    /// Where the layer sat, and the canvas's size, when the session began: moved or resized, it starts over.
    let transform: LayerTransform
    let canvas: CGSize
    /// The layer as the session found it, at the canvas's size: what Restore All puts back.
    let original: CGImage
    /// The working copy, with the offsets and freeze mask; nil without a GPU, which leaves Restore All only, or once let
    /// go (`releaseWorkingCopy`).
    private(set) var warp: MetalWarp?
    /// The freeze mask, kept on its own when the working copy is let go, for the next session on this layer to take up.
    private(set) var keptFreezeMask: MTLTexture?
    /// The working copy was let go: nothing more can go on with this session but its freeze mask.
    private(set) var released = false
    /// The layer's pixels as the session's last stroke left them. If the layer holds any others, something else changed it.
    var layerImage: CGImage?
    /// Everywhere the session's strokes have reached, in document points.
    var touched: CGRect?
    /// A liquify layer's session: the brush moves its offsets stand for, the face and body warps the layer held, and what
    /// lay under the layer; `original` is that picture as those warps leave it. Any of them changed, the session is over.
    var field: LiquifyField?
    var warps: (face: FaceWarp?, body: BodyWarp?) = (nil, nil)
    var under: ProjectSnapshot?
    /// The freeze mask in red, to draw over the canvas over `frozenOverlayRect` (document points), at most about 1600
    /// pixels across; nil with nothing frozen.
    private(set) var frozenOverlay: CGImage?
    private(set) var frozenOverlayRect = CGRect.zero
    /// The mesh: the points a regular grid over the canvas has moved to, `columns` to a row, in document points.
    private(set) var mesh: (columns: Int, rows: Int, points: [CGPoint])?

    init(layerID: UUID, transform: LayerTransform, canvas: CGSize, original: CGImage, warp: MetalWarp?, layerImage: CGImage?) {
        self.layerID = layerID
        self.transform = transform
        self.canvas = canvas
        self.original = original
        self.warp = warp
        self.layerImage = layerImage
    }

    /// Still the session for `layer`: the same layer, where it was, holding what the last stroke left.
    func continues(_ layer: ImageLayer, transform: LayerTransform, canvas: CGSize) -> Bool {
        !released && placed(layer, transform: transform, canvas: canvas) && layer.asset?.image === layerImage
            && layer.adjustment?.liquifySettings?.brush === field
    }

    /// The same layer, where it was, on a canvas the same size: its freeze mask still fits, whatever its pixels.
    func placed(_ layer: ImageLayer, transform: LayerTransform, canvas: CGSize) -> Bool {
        layer.id == layerID && transform == self.transform && canvas == self.canvas
    }

    /// The freeze mask, from the working copy or kept on its own, for a session going on after this one.
    var freezeMask: MTLTexture? { warp?.freezeMask ?? keptFreezeMask }

    /// Lets the working copy, original and offsets go (a full copy of the layer and more, on the GPU), keeping only the
    /// freeze mask and its overlay: for when Liquify isn't the tool.
    func releaseWorkingCopy() {
        guard !released else { return }
        keptFreezeMask = warp?.freezeMask
        warp = nil
        mesh = nil
        released = true
    }

    /// Thaw All for a session whose working copy has gone: the kept mask, and its red, dropped.
    func dropKeptFreezeMask() {
        keptFreezeMask = nil
        frozenOverlay = nil
    }

    /// Reads the freeze mask and, with `mesh`, the offsets back from the GPU, for drawing over the canvas.
    func refreshOverlays(mesh showsMesh: Bool) {
        guard let warp else { return }
        frozenOverlay = nil
        // One overlay pixel to every `step` canvas pixels, sampled at its center: the overlay covers `step` around each.
        let step = max(1, Int((max(canvas.width, canvas.height) / 1600).rounded(.up)))
        if let preview = warp.frozenPreview(step: step), preview.mask.contains(where: { $0 > 0 }) {
            frozenOverlay = Self.red(preview.mask, columns: preview.columns, rows: preview.rows)
            let half = CGFloat(step) / 2
            frozenOverlayRect = CGRect(x: -half, y: -half, width: CGFloat(preview.columns * step), height: CGFloat(preview.rows * step))
        }
        mesh = showsMesh ? meshPoints() : nil
    }

    /// The mesh's grid over a canvas: lines `step` pixels apart, about 48 cells across its longer side, the last row and
    /// column on its far edges however the cells come out.
    static func meshGrid(_ canvas: CGSize) -> (step: Int, columns: Int, rows: Int) {
        let width = Int(canvas.width), height = Int(canvas.height)
        let step = max(4, Int((Double(max(width, height)) / 48).rounded()))
        return (step, MetalWarp.meshCount(width, step: step), MetalWarp.meshCount(height, step: step))
    }

    /// The grid's points, each moved as the pixels there were: a pixel at p draws from p + its offset, so what was at a
    /// point now lies about that far back from it.
    private func meshPoints() -> (columns: Int, rows: Int, points: [CGPoint]) {
        let width = Int(canvas.width), height = Int(canvas.height)
        let (step, columns, rows) = Self.meshGrid(canvas)
        let offsets: [SIMD2<Float>] = warp?.meshOffsets(step: step).offsets ?? []
        var points: [CGPoint] = []
        points.reserveCapacity(columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = Double(min(column * step, width - 1)), y = Double(min(row * step, height - 1))
                let index = row * columns + column
                let offset = offsets.indices.contains(index) ? offsets[index] : SIMD2<Float>.zero
                points.append(CGPoint(x: x - Double(offset.x), y: y - Double(offset.y)))
            }
        }
        return (columns, rows, points)
    }

    /// The mask as a translucent red picture, as Photoshop shows its freeze mask: half covered where wholly frozen.
    private static func red(_ mask: [UInt8], columns: Int, rows: Int) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)
        for i in 0..<(columns * rows) where mask[i] > 0 {
            let alpha = UInt8(Int(mask[i]) / 2)
            pixels[i * 4] = alpha
            pixels[i * 4 + 3] = alpha
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension EditorSession {
    /// The Liquify session for the layer Liquify would work on now, if it still holds.
    var currentLiquifySession: LiquifySession? {
        guard let session = liquifySession, let active = activeLayer, let document else { return nil }
        let layer = pixelEditingLayer(for: active)
        return session.continues(layer, transform: displayedTransform(for: layer), canvas: document.size) ? session : nil
    }

    /// The session whose freeze mask belongs to the layer Liquify would work on now: the same layer and place, whatever
    /// has changed its pixels since. Its red shows, and Thaw All clears it, until the next stroke takes it up.
    var liquifyMaskSession: LiquifySession? {
        guard let session = liquifySession, let active = activeLayer, let document else { return nil }
        let layer = pixelEditingLayer(for: active)
        return session.placed(layer, transform: displayedTransform(for: layer), canvas: document.size) ? session : nil
    }

    /// Liquify › Restore All: everything the session has moved, back as it was, as one step to undo.
    var canRestoreLiquify: Bool {
        if activeLayer?.isLiquifyLayer == true, !isMaskSelected { return canRestoreLiquifyLayer }
        return canPaint && brushStroke == nil && warpStroke == nil && currentLiquifySession?.touched != nil
    }
    func restoreLiquify() {
        if activeLayer?.isLiquifyLayer == true, !isMaskSelected { return restoreLiquifyLayer() }
        guard canRestoreLiquify, let session = currentLiquifySession, let touched = session.touched,
              let current = document?.layers.first(where: { $0.id == session.layerID }) else { return }
        do {
            let stroke = try makeRasterEdit(for: current, settings: brushSettings)
            stroke.editName = "Restore All"
            // All of it, whatever is selected now.
            stroke.selectionClip = nil
            try stroke.replace(with: session.original, in: touched)
            if !stroke.patches.isEmpty { try commitPaintSnapshot(stroke) }
            session.warp?.restoreAll()
            session.touched = nil
            session.layerImage = document?.layers.first { $0.id == session.layerID }?.asset?.image
            session.refreshOverlays(mesh: showsLiquifyMesh)
            brushRevision += 1
        } catch {
            liquifySession = nil
            brushError = error.localizedDescription
        }
    }

    /// Liquify › Thaw All: the whole freeze mask cleared.
    var canThawLiquify: Bool { warpStroke == nil && liquifyMaskSession?.freezeMask != nil }
    func thawLiquify() {
        guard canThawLiquify, let session = liquifyMaskSession else { return }
        if let warp = session.warp {
            warp.thawAll()
            session.refreshOverlays(mesh: showsLiquifyMesh)
        } else {
            session.dropKeptFreezeMask()
        }
        brushRevision += 1
    }

    /// Liquify › Show Mesh: a grid over the canvas, bent as the session has moved the pixels.
    func setLiquifyMesh(_ shows: Bool) {
        showsLiquifyMesh = shows
        liquifySession?.refreshOverlays(mesh: shows)
        brushRevision += 1
    }
}
