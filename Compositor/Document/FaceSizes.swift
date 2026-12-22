import CoreGraphics
import Foundation

/// A face as the person under it is measured by: where it is, how wide, and which way up.
nonisolated struct FacePlace: Sendable {
    var center: CGPoint
    var width: CGFloat
    var up: CGVector, across: CGVector

    /// `box` is the face's, from the brows to the chin; without a `frame` the face is taken to be upright.
    init(box: CGRect, frame: FaceFrame? = nil) {
        center = CGPoint(x: box.midX, y: box.midY)
        width = max(1, box.width)
        up = frame?.up ?? CGVector(dx: 0, dy: -1)
        across = frame?.across ?? CGVector(dx: 1, dy: 0)
    }

    func scaled(by factor: CGFloat) -> FacePlace {
        var result = self
        result.center = CGPoint(x: center.x * factor, y: center.y * factor)
        result.width = max(1, width * factor)
        return result
    }

    /// A point in the face's own directions, in its widths from its middle: across it, and up it.
    @inline(__always) func place(_ x: Float, _ y: Float) -> (across: Float, up: Float) {
        let dx = x - Float(center.x), dy = y - Float(center.y), size = Float(width)
        return ((dx * Float(across.dx) + dy * Float(across.dy)) / size, (dx * Float(up.dx) + dy * Float(up.dy)) / size)
    }

    /// Whose a point is, of `faces`: a face's that it lies on; or the person's whose shoulders and trunk it is on, the one
    /// in front where two overlap; or, beside those, the nearest one's whose arms reach there. Far from them all it is the
    /// nearest's, each distance counted in that face's widths.
    static func owner(_ x: Float, _ y: Float, of faces: [FacePlace]) -> Int {
        guard faces.count > 1 else { return 0 }
        var on = -1, onDistance = Float.infinity, trunk = -1, trunkAcross = Float.infinity
        var reached = -1, reachedDistance = Float.infinity, nearest = 0, nearestDistance = Float.infinity
        for (index, face) in faces.enumerated() {
            let at = face.place(x, y), aside = abs(at.across), distance = (at.across * at.across + at.up * at.up).squareRoot()
            if distance < nearestDistance { nearestDistance = distance; nearest = index }
            guard aside < 2, at.up < 1.2, at.up > -8 else { continue }
            if aside < 0.75, at.up > -0.75, distance < onDistance { onDistance = distance; on = index }
            // Half a neck's width under the chin, widening to the shoulders'.
            if at.up < -0.55, aside < min(1.1, 0.4 - (at.up + 0.55)) {
                // Of two people, the one whose face is lower in the picture stands in front.
                let lower = trunk < 0 ? 1 : Float((face.center.y - faces[trunk].center.y) / max(face.width, faces[trunk].width))
                if trunk < 0 || lower > 0.5 || (lower > -0.5 && aside < trunkAcross) { trunk = index; trunkAcross = aside }
            }
            if distance * Float(face.width) < reachedDistance { reachedDistance = distance * Float(face.width); reached = index }
        }
        return on >= 0 ? on : trunk >= 0 ? trunk : reached >= 0 ? reached : nearest
    }
}

/// The sizes a photo's faces are retouched at. The faces near the largest one's size share its radii, over the whole photo;
/// each smaller one, with the body under it, is worked on again at its own, and the two go over into each other softly.
nonisolated struct FaceSizes: Sendable {
    struct Own: Sendable {
        /// The face's place among the photo's, and its width in the photo's pixels.
        var index: Int
        var width: CGFloat
        /// How far the photo goes by this face's size, on the grid's cells from `x0`, `y0`.
        var weight: MaskPlane
        var x0: Int, y0: Int
    }
    /// The largest face's width, in the photo's pixels.
    var largest: CGFloat
    /// The photo's pixels to a cell of the grid, each way.
    var cell: CGFloat = 1
    var own: [Own] = []

    /// A face this much of the largest's width or more goes by its size: the radii would hardly differ.
    static let alike: CGFloat = 0.87

    /// Sizes for `faces` in a photo of `width` × `height`; where `shown`, over the same photo at any size, hides all, no size is
    /// needed.
    init(_ faces: [FacePlace], width: Int, height: Int, shown: MaskPlane? = nil) {
        largest = faces.map(\.width).max() ?? CGFloat(width) / 4
        let small = faces.indices.filter { faces[$0].width < largest * Self.alike }
        guard let least = small.map({ faces[$0].width }).min() else { return }
        cell = max(1, CGFloat(max(width, height)) / 1280, least * 0.04)
        let columns = max(1, Int((CGFloat(width) / cell).rounded(.up))), rows = max(1, Int((CGFloat(height) / cell).rounded(.up)))
        // The sizes change over a tenth of the smallest face's width.
        let sigma = Double(max(1, least * 0.1 / cell))
        var needed = MaskPlane(width: columns, height: rows)
        if let shown {
            let step = (x: CGFloat(shown.width) / CGFloat(width) * cell, y: CGFloat(shown.height) / CGFloat(height) * cell)
            for y in 0..<rows {
                let from = min(shown.height - 1, Int(CGFloat(y) * step.y)), to = min(shown.height, max(from + 1, Int((CGFloat(y + 1) * step.y).rounded(.up))))
                for x in 0..<columns {
                    let left = min(shown.width - 1, Int(CGFloat(x) * step.x)), right = min(shown.width, max(left + 1, Int((CGFloat(x + 1) * step.x).rounded(.up))))
                    search: for row in from..<to { for column in left..<right where shown.data[row * shown.width + column] > 0 { needed.data[y * columns + x] = 255; break search } }
                }
            }
        } else { needed.data = [UInt8](repeating: 255, count: columns * rows) }
        // As far round it as the change of sizes reaches, so that is whole wherever something shows.
        let around = needed.blurred(sigma: sigma), places = faces, step = Float(cell)
        var owners = [Int16](repeating: -1, count: columns * rows)
        owners.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let target = buffer
            DispatchQueue.concurrentPerform(iterations: rows) { y in
                for x in 0..<columns where around.data[y * columns + x] > 0 || needed.data[y * columns + x] > 0 {
                    target[y * columns + x] = Int16(clamping: FacePlace.owner((Float(x) + 0.5) * step, (Float(y) + 0.5) * step, of: places))
                }
            }
        }
        for index in small {
            var plane = MaskPlane(width: columns, height: rows)
            for i in owners.indices where owners[i] == Int16(clamping: index) { plane.data[i] = 255 }
            plane = plane.blurred(sigma: sigma)
            // What shows of it.
            var left = columns, right = 0, top = rows, bottom = 0
            for y in 0..<rows { for x in 0..<columns where plane.data[y * columns + x] > 0 && needed.data[y * columns + x] > 0 {
                left = min(left, x); right = max(right, x + 1); top = min(top, y); bottom = max(bottom, y + 1)
            } }
            guard right > left else { continue }
            // One cell more each way, for the weights are read between the cells.
            left = max(0, left - 1); right = min(columns, right + 1); top = max(0, top - 1); bottom = min(rows, bottom + 1)
            own.append(Own(index: index, width: faces[index].width, weight: plane.cropped(x0: left, y0: top, x1: right, y1: bottom), x0: left, y0: top))
        }
    }

    /// `make`'s pictures at the largest face's width, and in them, round each smaller face, its pictures at that face's own
    /// width. It is asked for those on a part of the photo that takes in `reach` pixels more each way (at the width given), the
    /// part a rectangle in the photo's pixels; `scale` is a picture's pixels to one of the photo's.
    func pictures(width: Int, height: Int, scale: CGFloat = 1, reach: (CGFloat) -> CGFloat,
                  _ make: (_ faceWidth: CGFloat, _ part: CGRect?) throws -> [CGImage]) throws -> [CGImage] {
        try blended(make(largest, nil), width: width, height: height, scale: scale, reach: reach) { try make($0.width, $1) }
    }

    /// `whole`, the largest face's pictures, with `make`'s round each smaller face blended in.
    func blended(_ whole: [CGImage], width: Int, height: Int, scale: CGFloat = 1, reach: (CGFloat) -> CGFloat,
                 _ make: (_ face: Own, _ part: CGRect) throws -> [CGImage]) throws -> [CGImage] {
        guard !own.isEmpty, !whole.isEmpty else { return whole }
        let blends = try whole.map { try SizeBlend($0) }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for face in own {
            let shown = CGRect(x: CGFloat(face.x0) * cell * scale, y: CGFloat(face.y0) * cell * scale,
                               width: CGFloat(face.weight.width) * cell * scale, height: CGFloat(face.weight.height) * cell * scale).integral.intersection(bounds)
            let margin = max(2, reach(face.width).rounded(.up))
            let part = shown.insetBy(dx: -margin, dy: -margin).intersection(bounds)
            guard !shown.isEmpty else { continue }
            for (blend, picture) in zip(blends, try make(face, part)) {
                try blend.lay(picture, at: part, over: shown, weight: face.weight, x0: face.x0, y0: face.y0, cell: cell * scale)
            }
        }
        return try blends.map { try $0.image() }
    }
}

/// A picture other pictures of parts of it are blended into by weight: 8 bits a channel, or 16 as the first one is.
private nonisolated final class SizeBlend {
    /// The first picture, which the weights are of the way from.
    private let base: CGContext
    private let result: CGContext
    private let deep: Bool
    private let width: Int, height: Int

    init(_ image: CGImage) throws {
        deep = image.bitsPerComponent > 8
        width = image.width; height = image.height
        base = deep ? try DeepLayer.canonical(image) : try BrushRaster.copy(image)
        result = deep ? try DeepLayer.canonical(image) : try BrushRaster.copy(image)
    }

    func image() throws -> CGImage {
        guard let image = result.makeImage() else { throw ExportError.render }
        return image
    }

    /// `picture`, which lies at `part`, moves the result toward itself inside `shown` as far as `weight` says, read smoothly
    /// between its cells of `cell` pixels. Weights that add up to one over several pictures share a pixel out between them.
    func lay(_ picture: CGImage, at part: CGRect, over shown: CGRect, weight: MaskPlane, x0: Int, y0: Int, cell: CGFloat) throws {
        let own = deep ? try DeepLayer.canonical(picture) : try BrushRaster.copy(picture)
        guard let ownData = own.data, let baseData = base.data, let data = result.data else { throw ExportError.render }
        let left = Int(shown.minX), right = min(width, Int(shown.maxX), Int(part.minX) + picture.width)
        let top = Int(shown.minY), bottom = min(height, Int(shown.maxY), Int(part.minY) + picture.height)
        guard right > left, bottom > top else { return }
        // Where each column falls between the cells.
        let columns = (left..<right).map { x -> (at: Int, next: Int, share: Float) in
            let place = min(CGFloat(weight.width - 1), max(0, (CGFloat(x) + 0.5) / cell - CGFloat(x0) - 0.5)), at = Int(place)
            return (at, min(weight.width - 1, at + 1), Float(place) - Float(at))
        }
        nonisolated(unsafe) let sources = (own: ownData, base: baseData, target: data)
        let strides = (own: own.bytesPerRow, base: base.bytesPerRow, target: result.bytesPerRow), deep = deep
        let partX = Int(part.minX), partY = Int(part.minY)
        withExtendedLifetime((own, base, result)) {
            DispatchQueue.concurrentPerform(iterations: bottom - top) { row in
                let y = top + row
                let place = min(CGFloat(weight.height - 1), max(0, (CGFloat(y) + 0.5) / cell - CGFloat(y0) - 0.5)), at = Int(place)
                let upper = at * weight.width, lower = min(weight.height - 1, at + 1) * weight.width, down = Float(place) - Float(at)
                let o = sources.own + (y - partY) * strides.own, b = sources.base + y * strides.base, t = sources.target + y * strides.target
                weight.data.withUnsafeBufferPointer { weights in
                    func share(_ i: Int) -> Float {
                        let c = columns[i]
                        let above = Float(weights[upper + c.at]) * (1 - c.share) + Float(weights[upper + c.next]) * c.share
                        let below = Float(weights[lower + c.at]) * (1 - c.share) + Float(weights[lower + c.next]) * c.share
                        return (above * (1 - down) + below * down) / 255
                    }
                    if deep {
                        let o = o.assumingMemoryBound(to: UInt16.self), b = b.assumingMemoryBound(to: UInt16.self), t = t.assumingMemoryBound(to: UInt16.self)
                        for i in 0..<(right - left) {
                            let k = share(i)
                            guard k > 0 else { continue }
                            let x = (left + i) * 4, p = (left + i - partX) * 4
                            for c in 0..<3 { t[x + c] = UInt16(min(65535, max(0, Float(t[x + c]) + (Float(o[p + c]) - Float(b[x + c])) * k + 0.5))) }
                        }
                    } else {
                        let o = o.assumingMemoryBound(to: UInt8.self), b = b.assumingMemoryBound(to: UInt8.self), t = t.assumingMemoryBound(to: UInt8.self)
                        for i in 0..<(right - left) {
                            let k = share(i)
                            guard k > 0 else { continue }
                            let x = (left + i) * 4, p = (left + i - partX) * 4
                            for c in 0..<3 { t[x + c] = UInt8(min(255, max(0, Float(t[x + c]) + (Float(o[p + c]) - Float(b[x + c])) * k + 0.5))) }
                        }
                    }
                }
            }
        }
    }
}
