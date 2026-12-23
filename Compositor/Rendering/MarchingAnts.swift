import AppKit
import os

/// The lines of a detailed selection's outline as a picture, which the ants march through as stripes. A Magic Wand outline
/// can have a million corners, and stroking them took half a second a redraw. It's made away from the main thread, a little
/// larger than the view, and until the next one is ready a pan slides it and a zoom stretches it.
nonisolated struct AntsPicture: @unchecked Sendable {
    /// What a picture is made for.
    struct Request: @unchecked Sendable {
        /// The selection's outline, in document pixels.
        let source: CGPath
        let canvas: CGRect
        /// Where the document lies in the view.
        let transform: CGAffineTransform
        /// The part of the view to cover, in points, and how many pixels each has.
        let area: CGRect
        let scale: CGFloat
        /// Screen pixels per document pixel, rounded up to a power of two so zooming doesn't retrace on every frame.
        var step: CGFloat { min(1, pow(2, ceil(log2(max(transform.a * scale, 1 / 4096))))) }
    }
    /// The outline at screen resolution, for zoomed out, where a detailed one's edges pile into a few screen pixels: traced
    /// once per zoom step, so it never has more of them than the screen has pixels to show.
    struct Level: @unchecked Sendable { let source: CGPath, path: CGPath, step: CGFloat }

    let request: Request
    /// White where the lines are.
    let lines: CGImage
    let level: Level?

    /// How far past the view a picture reaches, and how much of that is left when the next is made, in points.
    static let margin: CGFloat = 256, spare: CGFloat = 96

    static func make(_ request: Request, level known: Level?) -> AntsPicture? {
        var level: Level?
        if request.step < 1 {
            if let known, known.source === request.source, known.step == request.step { level = known }
            else { level = trace(request.source, canvas: request.canvas, step: request.step).map { Level(source: request.source, path: $0, step: request.step) } }
            guard level != nil else { return nil }
        }
        return lines(of: level?.path ?? request.source, for: request).map { AntsPicture(request: request, lines: $0, level: level) }
    }

    /// Where it goes with the document at `transform`: on whole screen pixels unless the zoom has changed too.
    func placed(at transform: CGAffineTransform) -> CGRect {
        let rect = request.area.applying(request.transform.inverted().concatenating(transform)), scale = request.scale
        guard transform.a == request.transform.a else { return rect }
        return CGRect(origin: CGPoint(x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale), size: request.area.size)
    }

    /// Draws it into a view with its origin at the top left, `phase` points of eight along.
    func draw(at transform: CGAffineTransform, phase: CGFloat, bounds: CGRect, in context: CGContext) {
        let rect = placed(at: transform), period = max(2, Int((8 * request.scale).rounded()))
        guard let stripes = Self.stripes(period) else { return }
        context.saveGState()
        context.interpolationQuality = rect.size == request.area.size ? .none : .low
        let turn = rect.minY + rect.maxY, shown = bounds.intersection(rect), side = CGFloat(stripes.width) / request.scale
        context.translateBy(x: 0, y: turn)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: rect, mask: lines)
        context.interpolationQuality = .none
        // The stripes too are drawn the right way up, each at its place in the view: upside down they take ten times as long.
        for y in stride(from: (shown.minY / side).rounded(.down) * side, to: shown.maxY, by: side) {
            for x in stride(from: (shown.minX / side).rounded(.down) * side - 8 + phase, to: shown.maxX, by: side) {
                context.draw(stripes, in: CGRect(x: x, y: turn - y - side, width: side, height: side))
            }
        }
        context.restoreGState()
    }

    /// Black and white stripes at a slant, half of `period` pixels wide each, that repeat over a square.
    private static func stripes(_ period: Int) -> CGImage? {
        if let made = made.withLock({ $0[period] }) { return made }
        let side = period * 32
        // In color, as the screen is: one in gray, once AppKit has drawn it, comes out as nothing in a gray picture.
        guard let context = try? BrushRaster.context(width: side, height: side, mask: false), let data = context.data else { return nil }
        for y in 0..<side {
            let row = data.advanced(by: y * context.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<side {
                for channel in 0..<3 { row[x * 4 + channel] = (x + y) % period < period / 2 ? 0 : 255 }
                row[x * 4 + 3] = 255
            }
        }
        guard let image = context.makeImage() else { return nil }
        made.withLock { $0[period] = image }
        return image
    }
    private static let made = OSAllocatedUnfairLock(uncheckedState: [Int: CGImage]())

    /// A line a point wide along `path`, as pixels of the request's area. Upright and level edges, all that an outline along
    /// pixel edges has, are filled in one by one: stroked together they take Core Graphics up to a second and a half.
    private static func lines(of path: CGPath, for request: Request) -> CGImage? {
        let scale = request.scale, width = Int((request.area.width * scale).rounded()), height = Int((request.area.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self), row = context.bytesPerRow
        let toPixels = request.transform.concatenating(CGAffineTransform(translationX: -request.area.minX, y: -request.area.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let (right, bottom, half) = (CGFloat(width), CGFloat(height), scale / 2)
        /// Covers a box, its edges faded where they lie between pixels.
        func fill(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
            guard x1 > 0, y1 > 0, x0 < right, y0 < bottom else { return }
            let left = max(0, x0), top = max(0, y0), end = min(right, x1), base = min(bottom, y1)
            let firstX = Int(left), lastX = min(width, Int(end.rounded(.up))), lastY = min(height, Int(base.rounded(.up)))
            for y in Int(top)..<lastY {
                let tall = min(base, CGFloat(y + 1)) - max(top, CGFloat(y)), line = pixels + y * row
                for x in firstX..<lastX {
                    let value = UInt8(min(255, tall * (min(end, CGFloat(x + 1)) - max(left, CGFloat(x))) * 255 + 0.5))
                    line[x] = line[x] > 255 - value ? 255 : line[x] + value
                }
            }
        }
        let slanted = CGMutablePath()
        var start = CGPoint.zero, last = CGPoint.zero
        func edge(to next: CGPoint) {
            if last.x == next.x || last.y == next.y {
                // From half its width before its start, which with as much after it fills the corner there, to as far before
                // its end, where the next one begins.
                let on = max(abs(next.x - last.x) + abs(next.y - last.y) - half, half)
                let x = next.x > last.x ? (-half, on) : next.x < last.x ? (-on, half) : (-half, half)
                let y = next.y > last.y ? (-half, on) : next.y < last.y ? (-on, half) : (-half, half)
                fill(last.x + x.0, last.y + y.0, last.x + x.1, last.y + y.1)
            } else {
                if slanted.isEmpty || slanted.currentPoint != last { slanted.move(to: last) }
                slanted.addLine(to: next)
            }
            last = next
        }
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            func point(_ index: Int) -> CGPoint { element.points[index].applying(toPixels) }
            switch element.type {
            case .moveToPoint: start = point(0); last = start
            case .addLineToPoint: edge(to: point(0))
            case .closeSubpath: if last != start { edge(to: start) }
            case .addQuadCurveToPoint, .addCurveToPoint:
                if slanted.isEmpty || slanted.currentPoint != last { slanted.move(to: last) }
                if element.type == .addCurveToPoint { last = point(2); slanted.addCurve(to: last, control1: point(0), control2: point(1)) }
                else { last = point(1); slanted.addQuadCurve(to: last, control: point(0)) }
            @unknown default: break
            }
        }
        if !slanted.isEmpty {
            context.translateBy(x: 0, y: bottom)
            context.scaleBy(x: 1, y: -1)
            context.setLineWidth(scale)
            context.setLineCap(.square)
            context.setStrokeColor(gray: 1, alpha: 1)
            context.addPath(slanted)
            context.strokePath()
        }
        return context.makeImage()
    }

    /// `path` filled into a mask fine enough to fill quickly, averaged down to `step` screen pixels per document pixel,
    /// and traced along those pixels' edges. Any coverage counts, so thin parts stay outlined rather than vanishing.
    private static func trace(_ path: CGPath, canvas: CGRect, step: CGFloat) -> CGPath? {
        let region = path.boundingBoxOfPath.intersection(canvas).integral
        guard !region.isNull, region.width >= 1, region.height >= 1 else { return nil }
        // Filling costs about as much as the edges each output pixel has to sort through, so the mask is filled at no
        // less than half resolution and at most about 40 megapixels.
        let fill = min(1, max(step, (40_000_000 / (region.width * region.height)).squareRoot()))
        func mask(_ width: Int, _ height: Int) -> CGContext? {
            CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        let fillWidth = max(1, Int((region.width * fill).rounded(.up))), fillHeight = max(1, Int((region.height * fill).rounded(.up)))
        guard let filled = mask(fillWidth, fillHeight) else { return nil }
        // Top-left origin, so a mask row is a document row, as the tracer expects.
        filled.translateBy(x: 0, y: CGFloat(fillHeight))
        filled.scaleBy(x: fill, y: -fill)
        filled.translateBy(x: -region.minX, y: -region.minY)
        filled.addPath(path)
        filled.setFillColor(gray: 1, alpha: 1)
        filled.fillPath(using: .winding)
        guard let image = filled.makeImage() else { return nil }
        let width = max(1, Int((region.width * step).rounded(.up))), height = max(1, Int((region.height * step).rounded(.up)))
        guard let small = mask(width, height) else { return nil }
        small.interpolationQuality = .medium
        small.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = small.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var pixels = [UInt8](repeating: 0, count: width * height)
        for row in 0..<height {
            let line = bytes + row * small.bytesPerRow
            for column in 0..<width where line[column] > 0 { pixels[row * width + column] = 255 }
        }
        guard let traced = try? MagicWand.outline(of: pixels, width: width, height: height) else { return nil }
        var toDocument = CGAffineTransform(translationX: region.minX, y: region.minY).scaledBy(x: 1 / step, y: 1 / step)
        return traced.copy(using: &toDocument)
    }
}
