import Foundation
import CoreGraphics
import CoreImage

/// Per-render dependency cache. Coverage uses source alpha including its own masks,
/// independent of source visibility and color. Only the current clipped region is allocated.
nonisolated final class LiveMaskRenderer {
    let bounds: CGRect
    let source: (UUID) -> UUID?
    let drawOwn: (UUID, CGContext) -> Void
    private var cache: [UUID: CGImage] = [:]
    private var visiting = Set<UUID>()
    private var stacks: [UUID: [UUID]] = [:]
    private var stacked = Set<UUID>()
    private var stackModes: [UUID: LayerBlendMode] = [:]
    private var blendMode: (UUID) -> LayerBlendMode = { _ in .normal }
    var adjustment: (UUID) -> LayerAdjustment? = { _ in nil }
    /// What an adjustment makes of an image showing `region` of the document, when that's in progress elsewhere (a brush
    /// stroke on a liquify layer); nil, the adjustment is worked out from the image.
    var inProgress: (UUID, CGImage, CGRect) -> CGImage? = { _, _, _ in nil }
    var adjustmentOpacity: (UUID) -> Double = { _ in 1 }
    var adjustmentClip: (UUID, CGContext) -> Void = { _, _ in }
    /// Where `adjustmentClip` lets an adjustment through, in `bounds`' space, when that's known: a color adjustment is
    /// then worked out only there. Nil, it is worked out everywhere.
    var adjustmentArea: (UUID) -> CGRect? = { _ in nil }
    var adjustmentScale: CGFloat = 1
    /// Compositing at 16 bits a channel (a 16-bit export or merge): clipping stacks get 16-bit surfaces, and
    /// adjustment layers work on the 16-bit pixels below them through `DeepLayer.run`, so a 16-bit layer under an
    /// adjustment keeps its precision. Off, everything is 8-bit as on the canvas.
    var sixteenBit = false
    /// With `sixteenBit`, at an HDR layer's half floats instead (a merge with one), keeping light brighter than white.
    var hdr = false
    /// The part of the document `bounds` shows, when the context isn't laid out in document pixels (the canvas), so
    /// Grain's and Add Noise's patterns stay with the document.
    var adjustmentRegion: ((CGRect) -> CGRect)?
    /// The document's size, which Lens Effects measures itself by when `bounds` shows only part of it.
    var adjustmentDocument: CGSize?
    /// Pixels per unit of `bounds` for the surfaces made along the way (a clipping stack, a coverage): the screen's, on
    /// the canvas, so they're as sharp as what they're drawn into.
    var resolution: CGFloat = 1
    /// The whole document in `bounds`' space: what a Camera Raw layer over everything goes by. Nil: `bounds` is all of it.
    var page: CGRect?
    /// Where a layer lies, its effects with it, in `bounds`' space: what a Camera Raw layer clipped to it goes by, as the
    /// filter goes by the layer's own pixels. Nil: `bounds`.
    var frame: (UUID) -> CGRect? = { _ in nil }
    /// Draws a layer's picture alone, before its mask and opacity, for a Camera Raw layer clipped to it to work on: what
    /// they hide still counts, as for the filter. False when it has no such picture (its effects are part of it).
    var drawPicture: (UUID, CGContext) -> Bool = { _, _ in false }
    /// A Camera Raw layer's result worked out already, and where it lies in `bounds`' space.
    var made: (UUID) -> (image: CGImage, frame: CGRect)? = { _ in nil }
    /// Whether a Camera Raw layer without such a result is worked out from the whole of what it goes by. Off, as on screen,
    /// where that is on its way and a frame can't wait for it, only what each color becomes shows.
    var gradesWhole = true
    /// `bounds` in the surfaces' pixels, and whether a surface that size is allowed.
    private var pixelSize: (width: Int, height: Int)? { pixelSize(of: bounds) }
    private func pixelSize(of bounds: CGRect) -> (width: Int, height: Int)? {
        let w = Int((bounds.width * resolution).rounded()), h = Int((bounds.height * resolution).rounded())
        guard w > 0, h > 0, CGFloat(w * h) <= DocumentLimits.maxSurfaceExtent else { return nil }
        return (w, h)
    }
    /// `bounds`: what `context` shows, in the document's units. `coverage`: the picture's own alpha, when `context` holds a
    /// clipping stack, opaque while it's worked on.
    private func adjust(_ id: UUID, in context: CGContext, bounds: CGRect, coverage: Coverage? = nil) {
        guard let settings = adjustment(id) else { return }
        let isCameraRaw = settings.kind == .cameraRaw
        // A color adjustment behind a mask is worked out only where the mask lets it through: the pixels there come out
        // as they would from the whole, and elsewhere nothing of it shows. The context's pixels span `bounds`, the first
        // row at its top, as the whole of them is drawn back below.
        var target = bounds, part: CGImage?, origin = (x: 0, y: 0)
        if MaskExtent.isEnabled, settings.kind.isPerPixel, let area = adjustmentArea(id) {
            let across = CGFloat(context.width) / bounds.width, down = CGFloat(context.height) / bounds.height
            // Drawn smaller than the document, the mask's edge reaches `margin` of these pixels past its own: as far as
            // `adjustmentClip` lets it.
            let wanted = area.insetBy(dx: -MaskExtent.margin / max(across, 0.0001), dy: -MaskExtent.margin / max(down, 0.0001))
                .intersection(bounds)
            guard !wanted.isNull, !wanted.isEmpty else { return }
            let left = floor((wanted.minX - bounds.minX) * across), top = floor((wanted.minY - bounds.minY) * down)
            let pixels = CGRect(x: left, y: top, width: ceil((wanted.maxX - bounds.minX) * across) - left,
                                height: ceil((wanted.maxY - bounds.minY) * down) - top)
                .intersection(CGRect(x: 0, y: 0, width: CGFloat(context.width), height: CGFloat(context.height)))
            guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return }
            if pixels.width < CGFloat(context.width) || pixels.height < CGFloat(context.height),
               let copied = Self.pixels(of: context, in: pixels) {
                part = copied
                origin = (Int(pixels.minX), Int(pixels.minY))
                target = CGRect(x: bounds.minX + pixels.minX / across, y: bounds.minY + pixels.minY / down,
                                width: pixels.width / across, height: pixels.height / down)
            }
        }
        // Camera Raw works on the document and nothing past it, which its vignette would frame.
        var isWhole = true
        if isCameraRaw, coverage == nil, let page, page != bounds {
            let across = CGFloat(context.width) / bounds.width, down = CGFloat(context.height) / bounds.height
            let all = CGRect(x: 0, y: 0, width: context.width, height: context.height)
            let wanted = CGRect(x: ((page.minX - bounds.minX) * across).rounded(), y: ((page.minY - bounds.minY) * down).rounded(),
                                width: max(1, (page.width * across).rounded()), height: max(1, (page.height * down).rounded()))
            isWhole = all.insetBy(dx: -1, dy: -1).contains(wanted)
            let pixels = wanted.intersection(all)
            guard !pixels.isNull, pixels.width >= 1, pixels.height >= 1 else { return }
            if pixels != all, let copied = Self.pixels(of: context, in: pixels) {
                part = copied
                origin = (Int(pixels.minX), Int(pixels.minY))
                target = CGRect(x: bounds.minX + pixels.minX / across, y: bounds.minY + pixels.minY / down,
                                width: pixels.width / across, height: pixels.height / down)
            }
        }
        guard let original = part ?? context.makeImage() else { return }
        let region = adjustmentRegion?(bounds) ?? bounds, scale = adjustmentScale
        let deep = sixteenBit && original.bitsPerComponent == 16
        // Where the pixels worked on lie in the document, when `bounds` is only some of its rows: 16-bit pixels are rounded
        // by a pattern that stays with it.
        origin.x += Int((bounds.minX * resolution).rounded())
        origin.y += Int((bounds.minY * resolution).rounded())
        // The part of the document `original` shows, when it was cut from the whole.
        let shown = part == nil ? region : CGRect(x: region.minX + (target.minX - bounds.minX) * region.width / bounds.width,
                                                  y: region.minY + (target.minY - bounds.minY) * region.height / bounds.height,
                                                  width: target.width * region.width / bounds.width,
                                                  height: target.height * region.height / bounds.height)
        let worked: CGImage?
        if isCameraRaw {
            worked = try? graded(id, settings, original, in: target, showing: shown, coverage: coverage, isWhole: isWhole)
        } else {
            worked = try? inProgress(id, original, shown) ?? (deep ? settings.applySixteenBit(original, region: region, scale: scale, document: adjustmentDocument,
                                                            origin: origin)
                                 : settings.apply(original, region: region, scale: scale, document: adjustmentDocument))
        }
        guard var adjusted = worked else { return }
        // In a blend mode the adjustment blends at 8 bits.
        if blendMode(id) != .normal {
            // Blend colors at full coverage, then restore the original alpha.
            // Source-over of two translucent copies would thicken soft edges.
            let w = original.width, h = original.height
            guard let base = try? BrushRaster.context(width: w, height: h, mask: false),
                  let top = try? BrushRaster.context(width: w, height: h, mask: false),
                  let alpha = try? BrushRaster.context(width: w, height: h, mask: true) else { return }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            BrushRaster.draw(original, in: rect, mask: false, context: base)
            // Where a lens profile leaves next to nothing of a pixel, 8 bits would leave nothing of its color: 16-bit colors
            // come out of their coverage first, as on the canvas.
            let opaque = deep && settings.cameraRaw.optics.movesPixels ? try? Coverage.opaque(adjusted) : nil
            BrushRaster.draw(opaque ?? adjusted, in: rect, mask: false, context: top)
            let pixels = base.data!.assumingMemoryBound(to: UInt8.self)
            let coverage = alpha.data!.assumingMemoryBound(to: UInt8.self)
            layer_extract_alpha(pixels, base.bytesPerRow, coverage, alpha.bytesPerRow, w, h)
            layer_unpremultiply_opaque(pixels, base.bytesPerRow, w, h)
            layer_unpremultiply_opaque(top.data!.assumingMemoryBound(to: UInt8.self), top.bytesPerRow, w, h)
            guard let foreground = top.makeImage() else { return }
            // Core Graphics has no Linear Dodge and the like, and gets Color Burn and Dodge wrong (see SeparableBlend).
            if !SeparableBlend.blend(foreground, over: base, mode: blendMode(id)) {
                base.setBlendMode(blendMode(id).cgMode)
                base.translateBy(x: 0, y: CGFloat(h)); base.scaleBy(x: 1, y: -1)
                base.draw(foreground, in: rect)
            }
            layer_restore_alpha(pixels, base.bytesPerRow, coverage, alpha.bytesPerRow, w, h)
            guard let result = base.makeImage() else { return }
            adjusted = result
        }
        let opacity = adjustmentOpacity(id)
        let image: CGImage
        if opacity < 1 {
            let blend = CIImage(cgImage: adjusted).applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage(cgImage: original),
                kCIInputMaskImageKey: CIImage(color: CIColor(red: opacity, green: opacity, blue: opacity)).cropped(to: CIImage(cgImage: original).extent)])
            guard let result = try? deep ? DeepLayer.render(blend, width: original.width, height: original.height,
                                                            hdr: DeepLayer.isHDR(original))
                                         : PixelAdjust.render(blend, width: original.width, height: original.height, isMask: false) else { return }
            image = result
        } else { image = adjusted }
        context.saveGState()
        adjustmentClip(id, context)
        BrushRaster.draw(image, in: target, mask: false, context: context)
        context.restoreGState()
    }
    /// Camera Raw's result on `original`, which shows `target`, `region` of the document: worked out here, or drawn from the picture `made` already.
    /// In a clipping stack it works on what the base covers, as the filter works on a layer, and comes back opaque; where
    /// it took coverage away (a lens profile's edges) what was there shows.
    private func graded(_ id: UUID, _ settings: LayerAdjustment, _ original: CGImage, in target: CGRect, showing region: CGRect, coverage: Coverage?,
                        isWhole: Bool) throws -> CGImage {
        let deep = original.bitsPerComponent == 16
        var result: CGImage
        if let made = made(id) {
            let context = try surface(original.width, original.height)
            let across = CGFloat(original.width) / target.width, down = CGFloat(original.height) / target.height
            let placed = LayerTransform(origin: CGPoint(x: (made.frame.minX - target.minX) * across, y: (made.frame.minY - target.minY) * down),
                                        size: CGSize(width: made.frame.width * across, height: made.frame.height * down))
            LayerRenderer.draw(made.image, transform: placed, center: placed.center, in: context)
            guard let image = context.makeImage() else { throw ExportError.render }
            result = image
        } else {
            let input = try coverage.map { try $0.restored(to: original) } ?? original
            // Part of the picture can't say how bright the whole is, nor where its edges are: only what each color becomes.
            let settings = isWhole && gradesWhole ? settings : settings.onPartOfAPicture
            result = try deep ? settings.applySixteenBit(input, region: region, scale: adjustmentScale)
                : settings.apply(input, region: region, scale: adjustmentScale)
        }
        guard coverage != nil else { return result }
        let context = try surface(original.width, original.height)
        BrushRaster.draw(result, in: CGRect(x: 0, y: 0, width: original.width, height: original.height), mask: false, context: context)
        let left = try Coverage(takenFrom: context)
        if settings.cameraRaw.optics.movesPixels { try left.fillEmpty(of: context, from: original) }
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }
    private func surface(_ width: Int, _ height: Int) throws -> CGContext {
        sixteenBit ? try DeepLayer.context(width: width, height: height, hdr: hdr) : try BrushRaster.context(width: width, height: height, mask: false)
    }
    /// The coverage taken out of a surface while it's worked on opaque, at the surface's depth.
    private struct Coverage {
        private var eight: CGContext?
        private var sixteen: [UInt16] = []
        private var half: [Float] = []
        /// Takes `context`'s coverage, leaving its colors opaque: black where there was nothing.
        init(takenFrom context: CGContext) throws {
            let w = context.width, h = context.height
            guard let data = context.data else { throw ExportError.render }
            if context.bitsPerComponent == 8 {
                let alpha = try BrushRaster.context(width: w, height: h, mask: true), pixels = data.assumingMemoryBound(to: UInt8.self)
                layer_extract_alpha(pixels, context.bytesPerRow, alpha.data!.assumingMemoryBound(to: UInt8.self), alpha.bytesPerRow, w, h)
                layer_unpremultiply_opaque(pixels, context.bytesPerRow, w, h)
                eight = alpha
            } else if context.bitmapInfo.contains(.floatComponents) {
                half = [Float](repeating: 0, count: w * h)
                deep_extract_alpha_hdr(data.assumingMemoryBound(to: UInt16.self), context.bytesPerRow, &half, w, h)
            } else {
                sixteen = [UInt16](repeating: 0, count: w * h)
                deep_extract_alpha(data.assumingMemoryBound(to: UInt16.self), context.bytesPerRow, &sixteen, w, h)
            }
        }
        /// Puts it back on `context`, the surface it was taken from or one its size and depth.
        func restore(to context: CGContext) {
            let w = context.width, h = context.height
            guard let data = context.data else { return }
            if let eight {
                layer_restore_alpha(data.assumingMemoryBound(to: UInt8.self), context.bytesPerRow,
                                    eight.data!.assumingMemoryBound(to: UInt8.self), eight.bytesPerRow, w, h)
            } else if !half.isEmpty {
                deep_restore_alpha_hdr(data.assumingMemoryBound(to: UInt16.self), context.bytesPerRow, half, w, h)
            } else {
                deep_restore_alpha(data.assumingMemoryBound(to: UInt16.self), context.bytesPerRow, sixteen, w, h)
            }
        }
        /// `image`'s colors, copied, without theirs.
        static func opaque(_ image: CGImage) throws -> CGImage {
            let context = DeepLayer.isHDR(image) ? try DeepLayer.hdr(image) : try DeepLayer.canonical(image)
            _ = try Coverage(takenFrom: context)
            guard let result = context.makeImage() else { throw ExportError.render }
            return result
        }
        /// `image`, copied, with it back on.
        func restored(to image: CGImage) throws -> CGImage {
            let context = try copy(of: image)
            restore(to: context)
            guard let result = context.makeImage() else { throw ExportError.render }
            return result
        }
        /// Where there was no coverage at all, `image`'s pixels in `context`, the surface it was taken from.
        func fillEmpty(of context: CGContext, from image: CGImage) throws {
            let from = try copy(of: image), w = context.width, h = context.height
            guard let source = from.data, let target = context.data else { return }
            let bytes = context.bitsPerPixel / 8
            for y in 0..<h {
                let alpha = eight.map { $0.data!.assumingMemoryBound(to: UInt8.self) + y * $0.bytesPerRow }
                for x in 0..<w where alpha.map({ $0[x] == 0 }) ?? (half.isEmpty ? sixteen[y * w + x] == 0 : half[y * w + x] == 0) {
                    memcpy(target + y * context.bytesPerRow + x * bytes, source + y * from.bytesPerRow + x * bytes, bytes)
                }
            }
        }
        private func copy(of image: CGImage) throws -> CGContext {
            eight != nil ? try BrushRaster.copy(image) : half.isEmpty ? try DeepLayer.canonical(image) : try DeepLayer.hdr(image)
        }
    }
    /// The pixels `rect` covers in `context` (in its pixels, the first row at the top), copied out as an image of their
    /// own: one cut from the context's whole image would still hand its whole buffer to anything reading its bytes.
    private static func pixels(of context: CGContext, in rect: CGRect) -> CGImage? {
        guard let data = context.data, let space = context.colorSpace else { return nil }
        let x = Int(rect.minX), y = Int(rect.minY), width = Int(rect.width), height = Int(rect.height)
        let bytesPerPixel = context.bitsPerPixel / 8
        guard bytesPerPixel > 0, x >= 0, y >= 0, x + width <= context.width, y + height <= context.height,
              let copy = CGContext(data: nil, width: width, height: height, bitsPerComponent: context.bitsPerComponent,
                                   bytesPerRow: width * bytesPerPixel, space: space, bitmapInfo: context.bitmapInfo.rawValue),
              let into = copy.data else { return nil }
        for row in 0..<height {
            memcpy(into + row * copy.bytesPerRow, data + (y + row) * context.bytesPerRow + x * bytesPerPixel, width * bytesPerPixel)
        }
        return copy.makeImage()
    }
    /// Clipping stacks share the base's alpha instead of painting that
    /// alpha over itself. Other dependency links retain independent-mask behavior.
    func prepareStacks(_ ids: [UUID], parent: (UUID) -> UUID?, blend: (UUID) -> LayerBlendMode) {
        let modes = Dictionary(uniqueKeysWithValues: ids.map { ($0, blend($0)) })
        blendMode = { modes[$0] ?? .normal }
        for (index, base) in ids.enumerated() where source(base) == nil && adjustment(base) == nil {
            var children: [UUID] = []
            for child in ids.dropFirst(index + 1) {
                guard source(child) == base, parent(child) == parent(base) else { break }
                children.append(child)
            }
            guard !children.isEmpty else { continue }
            stacks[base] = children
            stackModes[base] = blend(base)
            stacked.formUnion(children)
        }
    }
    func drawComposite(_ id: UUID, in context: CGContext) {
        guard !stacked.contains(id) else { return }
        if adjustment(id) != nil {
            if source(id) == nil { adjust(id, in: context, bounds: bounds) }
            return
        }
        guard let children = stacks[id], let (group, bounds) = try? stack(id, children[...]) else {
            if let children = stacks[id] { stacked.subtract(children) }
            draw(id, in: context); return
        }
        if let image = group.makeImage() {
            func place(_ target: CGContext) {
                target.saveGState()
                target.translateBy(x: bounds.minX, y: bounds.maxY)
                target.scaleBy(x: 1, y: -1)
                target.draw(image, in: CGRect(origin: .zero, size: bounds.size))
                target.restoreGState()
            }
            // The stack blends in its base's mode — through Core Image for the ones Core Graphics can't draw (Linear
            // Dodge and the rest), which it would otherwise draw as Normal.
            let mode = stackModes[id] ?? .normal
            if !(SeparableBlend.needsSurface(mode) && SeparableBlend.draw(mode, in: context, body: place)) {
                context.saveGState()
                context.setBlendMode(mode.cgMode)
                place(context)
                context.restoreGState()
            }
        }
    }
    /// `base` with `children` clipped to it, and where it lies: `bounds`, or with a Camera Raw layer among them to be worked
    /// out all of the base, past the edges of `bounds` too. `bare`: keeping the coverage a Camera Raw layer over them works on.
    private func stack(_ base: UUID, _ children: ArraySlice<UUID>, bare: Bool = false) throws -> (CGContext, CGRect) {
        let grades = bare || children.contains { adjustment($0)?.kind == .cameraRaw }
        let isWhole = bare || gradesWhole && children.contains {
            adjustment($0).map { $0.kind == .cameraRaw && !$0.cameraRaw.isIdentity } == true && made($0) == nil
        }
        let bounds = isWhole ? frame(base) ?? bounds : bounds
        guard let (w, h) = pixelSize(of: bounds) else { throw ExportError.render }
        func empty() throws -> CGContext {
            let surface = try surface(w, h)
            surface.scaleBy(x: resolution, y: resolution)
            surface.translateBy(x: -bounds.minX, y: -bounds.minY)
            return surface
        }
        let group = try empty()
        let isPicture = grades && drawPicture(base, group)
        if !isPicture { drawOwn(base, group) }
        let coverage = try Coverage(takenFrom: group)
        for child in children {
            if adjustment(child) != nil { adjust(child, in: group, bounds: bounds, coverage: grades ? coverage : nil) }
            else { drawOwn(child, group) }
        }
        if isPicture, !bare {
            let own = try empty()
            drawOwn(base, own)
            try Coverage(takenFrom: own).restore(to: group)
        } else { coverage.restore(to: group) }
        return (group, bounds)
    }
    /// What a Camera Raw layer clipped to `base` works on: the base and the layers clipped to it under this one.
    func picture(under child: UUID, clippedTo base: UUID) throws -> (image: CGImage, frame: CGRect)? {
        guard let children = stacks[base], let index = children.firstIndex(of: child) else { return nil }
        let (group, bounds) = try stack(base, children[..<index], bare: true)
        return group.makeImage().map { ($0, bounds) }
    }
    /// Where a layer lies in a document that size, its effects with it, in whole pixels: all of it, past the canvas's edges
    /// too, unless that's more than a few canvases, which is cut back to the canvas.
    static func frame(of transform: LayerTransform, effects: LayerEffects?, image: CGImage?, document: CGSize) -> CGRect? {
        var transform = transform
        if let effects = effects?.visible, !effects.isEmpty, effects.isValid, let image {
            // The margin its effects take is in the layer's own pixels.
            let margin = LayerEffectsRenderer.margin(for: effects)
            transform = transform.scaled(width: 1 + 2 * margin / CGFloat(max(1, image.width)), height: 1 + 2 * margin / CGFloat(max(1, image.height)),
                                         about: CGPoint(x: 0.5, y: 0.5))
        }
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1), CGPoint(x: 1, y: 1)].map(transform.point)
        let xs = corners.map(\.x), ys = corners.map(\.y), slack: CGFloat = 0.01
        let left = (xs.min()! + slack).rounded(.down), top = (ys.min()! + slack).rounded(.down)
        let frame = CGRect(x: left, y: top, width: max(1, (xs.max()! - slack).rounded(.up) - left), height: max(1, (ys.max()! - slack).rounded(.up) - top))
        let page = CGRect(origin: .zero, size: document)
        if frame.width * frame.height <= max(4 * document.width * document.height, 4_000_000) { return frame }
        let part = frame.intersection(page)
        return part.isNull || part.isEmpty ? nil : part
    }
    init(bounds: CGRect, source: @escaping (UUID) -> UUID?, drawOwn: @escaping (UUID, CGContext) -> Void) {
        self.bounds = bounds.integral; self.source = source; self.drawOwn = drawOwn
    }
    func draw(_ id: UUID, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        if let sourceID = source(id) {
            guard let coverage = coverage(sourceID) else { return }
            // CGImage rows are top-down; CGContext image clipping is bottom-up.
            context.translateBy(x: 0, y: bounds.minY * 2 + bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.clip(to: bounds, mask: coverage)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -(bounds.minY * 2 + bounds.height))
        }
        drawOwn(id, context)
    }
    private func coverage(_ id: UUID) -> CGImage? {
        if let image = cache[id] { return image }
        guard !visiting.contains(id), visiting.count < 256, let (w, h) = pixelSize else { return nil }
        visiting.insert(id); defer { visiting.remove(id) }
        guard let pixels = try? BrushRaster.context(width: w, height: h, mask: false),
              let gray = try? BrushRaster.context(width: w, height: h, mask: true) else { return nil }
        pixels.scaleBy(x: resolution, y: resolution)
        pixels.translateBy(x: -bounds.minX, y: -bounds.minY)
        draw(id, in: pixels)
        let rgba = pixels.data!.assumingMemoryBound(to: UInt8.self)
        let alpha = gray.data!.assumingMemoryBound(to: UInt8.self)
        layer_extract_alpha(rgba, pixels.bytesPerRow, alpha, gray.bytesPerRow, w, h)
        let image = gray.makeImage()
        cache[id] = image
        return image
    }
}
