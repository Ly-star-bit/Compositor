import AppKit

/// The Blur tool's modes. Smudge and Liquify push the active layer's pixels around under the brush.
/// The Brush tool's modes.
nonisolated enum BrushToolMode: String, CaseIterable, Sendable {
    case paint = "Paint"
    case erase = "Erase"
}

nonisolated enum BlurToolMode: String, CaseIterable, Sendable {
    case liquify = "Liquify"
    case blur = "Blur"
    case smudge = "Smudge"
}

/// Liquify's tools, as Photoshop's are for portraits, in its order: Push moves what's under the brush along with it;
/// Reconstruct puts it back where it was when Liquify started on the layer, and Smooth evens out the kinks strokes leave
/// against each other; Twirl turns it around the brush's center; Pucker draws it in and Bloat swells it out from the
/// center (an eye a little larger, a jaw or a nose a little slimmer); Push Left moves it sideways, to the left of the way
/// the brush goes (up as it goes right: along an arm or a waist, to slim it); Freeze Mask paints over what the others
/// should leave alone, and Thaw Mask paints it away. All but Push and Push Left work on while the button is held, faster
/// at a higher Strength.
nonisolated enum LiquifyMode: String, CaseIterable, Sendable {
    case push = "Push", reconstruct = "Reconstruct", smooth = "Smooth", twirlClockwise = "Twirl Clockwise",
         twirlCounterclockwise = "Twirl Counterclockwise", pucker = "Pucker", bloat = "Bloat", pushLeft = "Push Left",
         freezeMask = "Freeze Mask", thawMask = "Thaw Mask"
    var title: String { rawValue.localized }
    /// On a tile, where the full name doesn't fit on a line.
    var tileTitle: String {
        switch self {
        case .twirlClockwise: String(localized: "Twirl Right")
        case .twirlCounterclockwise: String(localized: "Twirl Left")
        default: title
        }
    }
    var symbol: String {
        switch self {
        case .push: "hand.point.up.left"
        case .reconstruct: "arrow.uturn.backward"
        case .smooth: "water.waves"
        case .pushLeft: "arrow.left.to.line"
        case .freezeMask: "snowflake"
        case .thawMask: "sun.max"
        case .twirlClockwise: "arrow.clockwise"
        case .twirlCounterclockwise: "arrow.counterclockwise"
        case .bloat: "arrow.up.left.and.arrow.down.right"
        case .pucker: "arrow.down.right.and.arrow.up.left"
        }
    }
    /// How far each dab moves a pixel, as a share of its distance from the brush's center, at full strength: out for
    /// Bloat, in for Pucker. Dabs come thirty times a second while the button is held.
    var rate: CGFloat {
        switch self {
        case .bloat: 0.025
        case .pucker: -0.025
        default: 0
        }
    }
    /// How far each dab turns what's under the brush, in radians where it turns most, at full strength: about two
    /// degrees, a full turn's sixth each second held. Clockwise on screen for Twirl Clockwise.
    var turn: CGFloat {
        switch self {
        case .twirlClockwise: 0.035
        case .twirlCounterclockwise: -0.035
        default: 0
        }
    }
    /// Works where the brush is while the button is held, rather than moving things along with the brush.
    var isRadial: Bool { self != .push && self != .pushLeft }
    /// Paints the freeze mask rather than moving pixels.
    var paintsFreeze: Bool { self == .freezeMask || self == .thawMask }
    /// Works on what a whole Liquify session has moved (`LiquifySession`), which only the GPU keeps.
    var needsSession: Bool { self == .reconstruct || self == .smooth || paintsFreeze }
}

/// How free Liquify leaves each pixel to move under a selection: everything outside it is frozen, as Photoshop's
/// Liquify freezes what's outside a selection, and a feathered edge partly so. The selection's coverage, a byte a pixel
/// (255 wholly free), over the rectangle at `x`, `y`, top-left rows; nothing outside that moves.
nonisolated struct LiquifyFreedom: Sendable {
    let x: Int, y: Int, width: Int, height: Int
    let bytes: [UInt8]

    init(_ clip: SelectionClip) throws {
        guard let coverage = clip.coverage, clip.rect.width >= 1, clip.rect.height >= 1 else {
            // An empty selection: nothing is free to move.
            x = 0; y = 0; width = 1; height = 1; bytes = [0]
            return
        }
        x = Int(clip.rect.minX.rounded()); y = Int(clip.rect.minY.rounded())
        width = coverage.width; height = coverage.height
        // Drawn into a gray context as it is, unflipped, the image's top row stays the first in memory: the
        // selection's top row, as `SelectionClip.apply` places it.
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { throw ExportError.render }
        context.draw(coverage, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }

    /// The selection with its soft edge made hard, for putting the result into the layer: the stroke has already held
    /// still what's frozen, and moved a soft edge only partly, so clipped to that edge again on the way in, it would
    /// land less moved than the stroke showed it. Everything it could move, and nothing else.
    func hardClip() throws -> SelectionClip {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        for (i, byte) in bytes.enumerated() { data[i] = byte > 0 ? 255 : 0 }
        guard let image = context.makeImage() else { throw ExportError.render }
        return SelectionClip(rect: CGRect(x: x, y: y, width: width, height: height), coverage: image)
    }

    /// How free the document pixel at `px`, `py` is, from 0 (frozen) to 1.
    func at(_ px: Int, _ py: Int) -> Float {
        let u = px - x, v = py - y
        guard u >= 0, v >= 0, u < width, v < height else { return 0 }
        return Float(bytes[v * width + u]) / 255
    }
}

/// A Smudge or Liquify stroke in progress. It works on the active layer as the canvas shows it, at document size,
/// changing it dab by dab; the canvas shows that working copy in place of the layer. When the stroke ends, the result
/// is painted into the layer's own pixels along the stroke's path (see `EditorSession.finishWarp`).
final class WarpStroke {
    let layer: ImageLayer
    let mode: BlurToolMode
    /// Liquify's tool; Push for Smudge.
    let liquify: LiquifyMode
    let diameter: CGFloat
    let hardness: CGFloat
    let strength: CGFloat
    let width: Int
    let height: Int
    private(set) var context: CGContext
    private let pixels: UnsafeMutablePointer<UInt8>
    /// Every dab's center, for painting the result into the layer.
    private(set) var points: [CGPoint] = []
    /// The working copy on the GPU, where the dabs run when there is one (see MetalWarp).
    let gpu: MetalWarp?
    private var cpuImage: CGImage?
    /// Where the GPU's dabs have changed the working copy since `context` last read it back, top-left rows.
    private var unread: CGRect?
    /// Everywhere the stroke's dabs have reached, in document points: nothing outside it has changed.
    private(set) var touched: CGRect?
    /// The working copy as an image, fetched from the GPU the first time it's asked for after a dab.
    var image: CGImage? {
        guard let gpu else { return cpuImage }
        if cpuImage == nil {
            // Only what the dabs reached since the last read: the rest of `context` already matches, and reading back
            // the whole layer was most of the wait on release.
            if let unread { gpu.read(into: context, region: unread) }
            unread = nil
            cpuImage = context.makeImage()
        }
        return cpuImage
    }
    private var last: CGPoint?
    /// Bloat and Pucker: dabs again where the brush is while the button is held (see `EditorSession.beginWarp`).
    var holdTimer: Timer?
    /// Twirl, Bloat and Pucker work around the brush rather than moving along with it.
    var isRadial: Bool { liquify.isRadial }
    /// A pen's pressure, 0…1, scaling Strength when the brush's pressure for it is on (`pressureOpacity`); 1 otherwise.
    var pressure: CGFloat = 1
    private let pressureStrength: Bool
    /// Liquify under a selection: how far each pixel is free to move. Nil with no selection, or for Smudge.
    let freedom: LiquifyFreedom?
    /// Smudge: the color the brush carries, a (2r+1)² RGBA square.
    private var carried: [Float] = []
    private var scratch: [Float] = []

    /// `deep`: a 16-bit layer's 16-bit pixels (`DeepLayer`). With the GPU the working copy is then 16-bit too, so the
    /// stroke keeps the layer's precision; the CPU dabs work at 8 bits. `freeze`: the selection, outside which Liquify
    /// moves nothing.
    /// `reusing`: a Liquify session's working copy (`LiquifySession`), which already holds the layer as it is now and
    /// everything the session has moved; the stroke goes on from there rather than starting a copy of its own.
    init(layer: ImageLayer, image: CGImage, deep: CGImage? = nil, transform: LayerTransform, canvas: CGSize, mode: BlurToolMode,
         settings: BrushSettings, freeze: SelectionClip? = nil, useGPU: Bool = true, reusing: MetalWarp? = nil) throws {
        self.layer = layer
        self.mode = mode
        liquify = mode == .liquify ? settings.liquify : .push
        let freedom = mode == .liquify ? try freeze.map(LiquifyFreedom.init) : nil
        self.freedom = freedom
        pressureStrength = settings.pressureOpacity
        diameter = max(2, settings.diameter)
        hardness = min(0.98, max(0, settings.hardness))
        strength = min(1, max(0.01, settings.opacity))
        width = Int(canvas.width); height = Int(canvas.height)
        var gpu: MetalWarp?
        if useGPU, let deep, MetalWarp.pipelines != nil {
            let wide = try DeepLayer.context(width: width, height: height, hdr: DeepLayer.isHDR(deep))
            LayerRenderer.draw(deep, transform: transform, center: transform.center, in: wide)
            gpu = reusing ?? MetalWarp(pixels: wide)
            context = wide
        } else {
            context = try BrushRaster.context(width: width, height: height, mask: false)
            LayerRenderer.draw(image, transform: transform, center: transform.center, in: context)
            if useGPU { gpu = reusing ?? MetalWarp(pixels: context) }
        }
        // A working copy kept from an earlier stroke may still hold that stroke's selection.
        if freedom == nil { gpu?.unfreeze() }
        // With no room on the GPU for the selection, the CPU does the dabs: left to the GPU, they'd move what's frozen.
        if let freedom, let working = gpu, !working.freeze(freedom) { gpu = nil }
        if gpu == nil, context.bitsPerComponent != 8 {
            context = try BrushRaster.context(width: width, height: height, mask: false)
            LayerRenderer.draw(image, transform: transform, center: transform.center, in: context)
        }
        self.gpu = gpu
        guard let data = context.data else { throw ExportError.render }
        // Top-left rows: a document point's row is its y. Only the CPU dabs use these, on an 8-bit copy.
        pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        cpuImage = context.makeImage()
    }

    private var radius: Int { Int((diameter / 2).rounded(.up)) }
    /// How much a dab moves pixels at a distance `u` (0 center, 1 rim) from its center.
    private func weight(_ u: Float) -> Float {
        guard u < 1 else { return 0 }
        let h = Float(hardness)
        guard u > h else { return 1 }
        let t = (1 - u) / (1 - h)
        return t * t * (3 - 2 * t)
    }

    /// Strength as this dab has it: the brush's, times the pen's pressure when that's on.
    private var dabStrength: CGFloat { pressureStrength ? max(0.01, strength * pressure) : strength }

    /// Continues the stroke to `point`, dabbing along the way, then refreshes `image`. `pressure`: the pen's, when it
    /// has one.
    func append(_ point: CGPoint, pressure: CGFloat? = nil) {
        if let pressure { self.pressure = min(1, max(0, pressure)) }
        guard let from = last else {
            last = point
            if mode == .smudge {
                if let gpu { gpu.pickUp(at: point, radius: radius); gpu.commit() } else { pickUp(at: point) }
            }
            return
        }
        let distance = hypot(point.x - from.x, point.y - from.y)
        if isRadial {
            // Every tenth of the brush along the way, so a quick sweep still covers its path; held still, `hold` dabs.
            let spacing = max(1, diameter * 0.1)
            // A small move dabs nothing yet, but held there, the brush works where the pointer now is.
            guard distance >= spacing else { last = point; return }
            let steps = Int((distance / spacing).rounded(.up))
            for step in 1...steps {
                let t = CGFloat(step) / CGFloat(steps)
                dab(at: CGPoint(x: from.x + (point.x - from.x) * t, y: from.y + (point.y - from.y) * t))
            }
            last = point
            refresh()
            return
        }
        // Smudge drags the pixels one dab's spacing at a time and mixes them with what's there: spaced widely, each step
        // left a faint copy of what it dragged, echoes along the stroke. A pixel apart (a little more for a huge brush)
        // the steps run together into one smear, as Photoshop's does. Liquify moves the layer's untouched pixels by a
        // running offset, so its steps cost no sharpness; at a fortieth of the brush apart a big brush moved in visible
        // jumps, so it steps every hundred and twenty-fifth.
        let spacing = max(1, diameter * (mode == .smudge ? 0.005 : 0.008))
        guard distance >= spacing else { return }
        let steps = Int((distance / spacing).rounded(.up))
        var previous = from
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            let next = CGPoint(x: from.x + (point.x - from.x) * t, y: from.y + (point.y - from.y) * t)
            if let gpu {
                if mode == .smudge { gpu.smudge(at: next, radius: radius, diameter: diameter, hardness: hardness, strength: dabStrength) }
                else {
                    gpu.push(from: previous, to: next, radius: radius, diameter: diameter, hardness: hardness, strength: dabStrength,
                             sideways: liquify == .pushLeft)
                }
            } else if mode == .smudge { smudge(at: next) } else { push(from: previous, to: next) }
            points.append(next)
            // A dab changes only the pixels within its radius of where it lands.
            let reach = CGFloat(radius + 2)
            let dab = CGRect(x: next.x - reach, y: next.y - reach, width: reach * 2, height: reach * 2)
            touched = touched.map { $0.union(dab) } ?? dab
            if gpu != nil { unread = unread.map { $0.union(dab) } ?? dab }
            previous = next
        }
        last = point
        refresh()
    }

    /// Twirl, Bloat or Pucker once more where the brush is: called while the button is held still.
    func hold() {
        guard isRadial, let last else { return }
        dab(at: last)
        refresh()
    }

    /// One dab at `center` of a tool that works where the brush is: Twirl, Bloat or Pucker; Reconstruct or Smooth; or
    /// the freeze mask's two brushes, which leave the pixels as they are. The session's tools need the GPU, which keeps
    /// what the session has moved; without it they do nothing.
    private func dab(at center: CGPoint) {
        switch liquify {
        case .reconstruct:
            gpu?.reconstruct(at: center, radius: radius, diameter: diameter, hardness: hardness, rate: 0.12 * dabStrength)
        case .smooth:
            gpu?.smooth(at: center, radius: radius, diameter: diameter, hardness: hardness, rate: 0.25 * dabStrength)
        case .freezeMask, .thawMask:
            gpu?.paintFreeze(at: center, radius: radius, diameter: diameter, hardness: hardness,
                             amount: (liquify == .freezeMask ? 0.35 : -0.35) * dabStrength)
            points.append(center)
            return
        default:
            let rate = liquify.rate * dabStrength, turn = liquify.turn * dabStrength
            if let gpu { gpu.radial(at: center, radius: radius, diameter: diameter, hardness: hardness, rate: rate, turn: turn) }
            else { radial(at: center, rate: rate, turn: turn) }
        }
        guard gpu != nil || !liquify.needsSession else { return }
        points.append(center)
        let reach = CGFloat(radius + 2)
        let dab = CGRect(x: center.x - reach, y: center.y - reach, width: reach * 2, height: reach * 2)
        touched = touched.map { $0.union(dab) } ?? dab
        if gpu != nil { unread = unread.map { $0.union(dab) } ?? dab }
    }

    /// A liquify layer's earlier brush moves taken into the working copy, which then shows them. `toCell` and `fromCell`
    /// as `MetalWarp.load` takes them.
    func load(_ field: LiquifyField, toCell: [Double], fromCell: [Double]) -> Bool {
        guard let gpu, gpu.load(field, toCell: toCell, fromCell: fromCell) else { return false }
        unread = CGRect(x: 0, y: 0, width: width, height: height)
        cpuImage = nil
        return true
    }

    /// Sends the dabs and has `image` made afresh.
    private func refresh() {
        if let gpu {
            gpu.commit()
            cpuImage = nil
        } else {
            cpuImage = context.makeImage()
        }
    }

    private func pickUp(at center: CGPoint) {
        let r = radius, side = 2 * r + 1
        carried = [Float](repeating: 0, count: side * side * 4)
        let cx = Int(center.x.rounded()), cy = Int(center.y.rounded())
        for dy in -r...r {
            let y = cy + dy
            guard y >= 0, y < height else { continue }
            for dx in -r...r {
                let x = cx + dx
                guard x >= 0, x < width else { continue }
                let p = (y * width + x) * 4, c = ((dy + r) * side + dx + r) * 4
                for k in 0..<4 { carried[c + k] = Float(pixels[p + k]) }
            }
        }
    }

    private func smudge(at center: CGPoint) {
        let r = radius, side = 2 * r + 1
        let cx = Int(center.x.rounded()), cy = Int(center.y.rounded())
        let keep = Float(dabStrength), invR = 1 / Float(diameter / 2)
        for dy in -r...r {
            let y = cy + dy
            guard y >= 0, y < height else { continue }
            for dx in -r...r {
                let x = cx + dx
                guard x >= 0, x < width else { continue }
                let w = weight(Float(dx * dx + dy * dy).squareRoot() * invR)
                guard w > 0 else { continue }
                let p = (y * width + x) * 4, c = ((dy + r) * side + dx + r) * 4
                for k in 0..<4 {
                    let under = Float(pixels[p + k])
                    // What was under the brush at the last dab, laid down here at the smudge's strength, as Photoshop
                    // does: all of it drags the pixels along; less mixes them with what's here, softening the trail.
                    let painted = under + (carried[c + k] - under) * w * keep
                    pixels[p + k] = UInt8(max(0, min(255, painted.rounded())))
                    // The brush then carries what it just left, and nothing older: holding on to what it picked up
                    // at the start stamped it again at every dab, a trail of ghost copies.
                    carried[c + k] = painted
                }
            }
        }
    }

    /// Forward warp: pixels under the brush move with it, most at its center, fading to none at its rim. Push Left moves
    /// them as far, to the left of the brush's way (rows run down, so that's (dy, −dx)).
    private func push(from a: CGPoint, to b: CGPoint) {
        let travel = SIMD2<Float>(Float(b.x - a.x), Float(b.y - a.y))
        let move = (liquify == .pushLeft ? SIMD2(travel.y, -travel.x) : travel) * Float(dabStrength)
        displace(around: b, margin: Int(ceil(max(abs(move.x), abs(move.y)))) + 2) { _, w in move * w }
    }

    /// Bloat (`rate` above 0) or Pucker: each pixel under the brush takes what lay nearer its center, or farther out, by
    /// `rate` of its distance from it, most halfway out, none at the center or the rim. Twirl: each turns about the
    /// center by `turn` (radians; above 0 clockwise on screen, rows running down), as far out as Bloat's reach.
    private func radial(at center: CGPoint, rate: CGFloat, turn: CGFloat) {
        let rate = Float(rate), turn = Float(turn)
        displace(around: center, margin: Int(ceil(Float(radius) * (abs(rate) + abs(turn)))) + 2) { offset, w in
            (offset * rate + SIMD2(-offset.y, offset.x) * turn) * w
        }
    }

    /// Redraws each pixel within the brush around `center` from the pixels as they were, `move` (given its offset from
    /// the center and the brush's weight there) back from it; `margin` covers the farthest a move reaches.
    private func displace(around center: CGPoint, margin: Int, move: (SIMD2<Float>, Float) -> SIMD2<Float>) {
        let r = radius
        let cx = Int(center.x.rounded()), cy = Int(center.y.rounded())
        // A copy of the area as it was before this dab, which the dab samples from.
        let x0 = max(0, cx - r - margin), x1 = min(width - 1, cx + r + margin)
        let y0 = max(0, cy - r - margin), y1 = min(height - 1, cy + r + margin)
        guard x0 <= x1, y0 <= y1 else { return }
        let cw = x1 - x0 + 1, ch = y1 - y0 + 1
        if scratch.count < cw * ch * 4 { scratch = [Float](repeating: 0, count: cw * ch * 4) }
        for y in 0..<ch {
            for x in 0..<cw {
                let p = ((y + y0) * width + x + x0) * 4, s = (y * cw + x) * 4
                for k in 0..<4 { scratch[s + k] = Float(pixels[p + k]) }
            }
        }
        let invR = 1 / Float(diameter / 2)
        for dy in -r...r {
            let y = cy + dy
            guard y >= y0, y <= y1 else { continue }
            for dx in -r...r {
                let x = cx + dx
                guard x >= x0, x <= x1 else { continue }
                // Frozen pixels stay where they are, and partly frozen ones move that much less.
                let w = weight(Float(dx * dx + dy * dy).squareRoot() * invR) * (freedom?.at(x, y) ?? 1)
                guard w > 0 else { continue }
                // Bilinear sample of the old pixels, from behind the brush's travel.
                let moved = move(SIMD2(Float(dx), Float(dy)), w)
                let sx = min(Float(cw - 1), max(0, Float(x - x0) - moved.x))
                let sy = min(Float(ch - 1), max(0, Float(y - y0) - moved.y))
                let ix = min(cw - 2, Int(sx)), iy = min(ch - 2, Int(sy))
                guard ix >= 0, iy >= 0 else { continue }
                let fx = sx - Float(ix), fy = sy - Float(iy)
                let p = (y * width + x) * 4
                let s00 = (iy * cw + ix) * 4, s10 = s00 + 4, s01 = s00 + cw * 4, s11 = s01 + 4
                for k in 0..<4 {
                    let top = scratch[s00 + k] + (scratch[s10 + k] - scratch[s00 + k]) * fx
                    let bottom = scratch[s01 + k] + (scratch[s11 + k] - scratch[s01 + k]) * fx
                    pixels[p + k] = UInt8(max(0, min(255, (top + (bottom - top) * fy).rounded())))
                }
            }
        }
    }
}

extension EditorSession {
    func beginWarp(at point: CGPoint, pressure: CGFloat? = nil) {
        // A liquify layer takes the Liquify brush itself: it moves the picture under it.
        if activeLayer?.isLiquifyLayer == true, !isMaskSelected { return beginLiquifyLayerStroke(at: point, pressure: pressure) }
        guard canPaint, !isMaskSelected, let active = activeLayer, let document else {
            if isMaskSelected { brushError = String(localized: "Smudge and Liquify work on a layer's pixels, not its mask.") } else { refusePaint() }
            return
        }
        pauseGIFForEditing(for: active.id)
        let layer = pixelEditingLayer(for: active)
        guard let image = layer.asset?.image else { return }
        finishOpacityEdit()
        let liquifying = blurMode == .liquify
        let transform = displayedTransform(for: layer)
        // Reconstruct, Smooth and the freeze mask work on what the session has moved, which only the GPU keeps.
        if liquifying, brushSettings.liquify.needsSession, MetalWarp.pipelines == nil {
            brushError = String(localized: "Reconstruct, Smooth and the freeze mask need the graphics processor, which isn’t available.")
            return
        }
        if liquifying, brushSettings.liquify.needsSession, !MetalWarp.fits(width: document.width, height: document.height) {
            brushError = String(localized: "Reconstruct, Smooth and the freeze mask work on canvases up to \(DocumentLimits.maxTextureSide) pixels a side.")
            return
        }
        // Liquify carries on the session for this layer if nothing else has changed it since; otherwise starts one.
        let continuing = liquifying ? liquifySession.flatMap { $0.continues(layer, transform: transform, canvas: document.size) ? $0 : nil } : nil
        do {
            // Liquify moves nothing outside a selection, as Photoshop's freezes it.
            let freeze = liquifying ? try selection?.clip(canvas: document.size) : nil
            let stroke = try WarpStroke(layer: layer, image: image, deep: try layer.asset.flatMap { try DeepLayer.flattened($0) },
                                        transform: transform, canvas: document.size, mode: blurMode, settings: brushSettings,
                                        freeze: freeze, reusing: continuing?.warp)
            if liquifying, continuing == nil, let original = stroke.image {
                // The freeze mask goes on from the session before, if it was this layer's, here, on this canvas.
                let earlierMask = liquifySession.flatMap { $0.placed(layer, transform: transform, canvas: document.size) ? $0.freezeMask : nil }
                if let earlierMask { stroke.gpu?.adopt(freezeMask: earlierMask) }
                liquifySession = LiquifySession(layerID: layer.id, transform: transform, canvas: document.size, original: original,
                                                warp: stroke.gpu, layerImage: layer.asset?.image)
                if earlierMask != nil { liquifySession?.refreshOverlays(mesh: showsLiquifyMesh) }
            }
            start(stroke, at: point, pressure: pressure, on: layer.id)
        } catch { brushError = error.localizedDescription }
    }

    /// The first dab of a stroke made ready, and the ones it goes on making while the button is held.
    func start(_ stroke: WarpStroke, at point: CGPoint, pressure: CGFloat?, on id: UUID) {
        stroke.append(point, pressure: pressure)
        warpStroke = stroke
        lastBrushPoint = (point, id, false)
        brushRevision += 1
        guard stroke.isRadial else { return }
        // Twirl, Bloat and Pucker go on while the button is held, as Photoshop's do, even with the pointer still.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self, weak stroke] timer in
            MainActor.assumeIsolated {
                guard let self, let stroke, self.warpStroke === stroke else { timer.invalidate(); return }
                stroke.hold()
                self.refreshLiquifyOverlaysDuringStroke()
                self.brushRevision += 1
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        stroke.holdTimer = timer
    }

    /// Puts the finished Smudge or Liquify result into the layer's pixels, as one undo step: copied in over the area
    /// the stroke reached, which is the only place it changed anything. Replaying the stroke with a solid tip to copy
    /// it, as this once did, was most of the wait on letting go of a big brush.
    func finishWarp() {
        guard let warp = warpStroke else { return }
        warp.holdTimer?.invalidate()
        warpStroke = nil
        brushRevision += 1
        // The session this stroke went on with, if it was Liquify's. Its overlays are read back from the GPU only if
        // this stroke changed them: the freeze mask painted, or the mesh showing.
        let session = warp.mode == .liquify ? liquifySession.flatMap { $0.layerID == warp.layer.id ? $0 : nil } : nil
        defer { if warp.liquify.paintsFreeze || showsLiquifyMesh { session?.refreshOverlays(mesh: showsLiquifyMesh) } }
        // The freeze mask's brushes change nothing in the layer.
        guard !warp.liquify.paintsFreeze || warp.mode != .liquify else { return }
        if warp.layer.isLiquifyLayer { return finishLiquifyLayerStroke(warp) }
        guard let touched = warp.touched, let result = warp.image,
              let current = document?.layers.first(where: { $0.id == warp.layer.id }),
              pixelEditTargetMatches(current, original: warp.layer) else {
            // Moved on the GPU but not put into the layer: the session no longer matches it.
            if warp.touched != nil, session != nil { liquifySession = nil }
            return
        }
        do {
            let stroke = try makeRasterEdit(for: current, settings: brushSettings)
            stroke.editName = warp.mode == .liquify && warp.liquify != .push ? warp.liquify.rawValue : warp.mode.rawValue
            if let freedom = warp.freedom { stroke.selectionClip = try freedom.hardClip() }
            try stroke.replace(with: result, in: touched)
            if !stroke.patches.isEmpty { try commitPaintSnapshot(stroke) }
            if let session {
                session.layerImage = document?.layers.first { $0.id == warp.layer.id }?.asset?.image
                session.touched = session.touched.map { $0.union(touched) } ?? touched
            }
        } catch {
            if session != nil { liquifySession = nil }
            brushError = error.localizedDescription
        }
    }

    /// While a Liquify stroke paints the freeze mask, or the mesh is showing, both are read back now and then (each
    /// read waits for the GPU), so they follow the brush.
    func refreshLiquifyOverlaysDuringStroke() {
        guard let warp = warpStroke, warp.mode == .liquify, warp.liquify.paintsFreeze || showsLiquifyMesh,
              brushRevision % 4 == 0, let session = liquifySession, session.layerID == warp.layer.id else { return }
        session.refreshOverlays(mesh: showsLiquifyMesh)
    }
}
