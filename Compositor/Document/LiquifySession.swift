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
    /// The working copy, with the offsets and freeze mask; nil without a GPU, which leaves Restore All only.
    let warp: MetalWarp?
    /// The layer's pixels as the session's last stroke left them. If the layer holds any others, something else changed it.
    var layerImage: CGImage?
    /// Everywhere the session's strokes have reached, in document points.
    var touched: CGRect?
    /// The freeze mask in red, to draw over the canvas, at most 1600 pixels across; nil with nothing frozen.
    private(set) var frozenOverlay: CGImage?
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
        layer.id == layerID && layer.asset?.image === layerImage && transform == self.transform && canvas == self.canvas
    }

    /// Reads the freeze mask and, with `mesh`, the offsets back from the GPU, for drawing over the canvas.
    func refreshOverlays(mesh showsMesh: Bool) {
        frozenOverlay = nil
        if let warp, warp.hasFrozen {
            let scale = min(1, 1600 / max(canvas.width, canvas.height))
            let columns = max(1, Int((canvas.width * scale).rounded())), rows = max(1, Int((canvas.height * scale).rounded()))
            if let mask = warp.frozenPreview(columns: columns, rows: rows), mask.contains(where: { $0 > 0 }) {
                frozenOverlay = Self.red(mask, columns: columns, rows: rows)
            }
        }
        mesh = showsMesh ? meshPoints() : nil
    }

    /// A grid about 48 cells across the canvas's longer side, each point moved as the pixels there were: a pixel at p
    /// draws from p + its offset, so what was at a point now lies about that far back from it.
    private func meshPoints() -> (columns: Int, rows: Int, points: [CGPoint]) {
        let width = Int(canvas.width), height = Int(canvas.height)
        let step = max(4, Int((Double(max(width, height)) / 48).rounded()))
        let columns = (width - 1) / step + 1, rows = (height - 1) / step + 1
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

    /// Liquify › Restore All: everything the session has moved, back as it was, as one step to undo.
    var canRestoreLiquify: Bool {
        canPaint && brushStroke == nil && warpStroke == nil && currentLiquifySession?.touched != nil
    }
    func restoreLiquify() {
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
    var canThawLiquify: Bool { warpStroke == nil && currentLiquifySession?.warp?.hasFrozen == true }
    func thawLiquify() {
        guard canThawLiquify, let session = currentLiquifySession else { return }
        session.warp?.thawAll()
        session.refreshOverlays(mesh: showsLiquifyMesh)
        brushRevision += 1
    }

    /// Liquify › Show Mesh: a grid over the canvas, bent as the session has moved the pixels.
    func setLiquifyMesh(_ shows: Bool) {
        showsLiquifyMesh = shows
        liquifySession?.refreshOverlays(mesh: shows)
        brushRevision += 1
    }
}
