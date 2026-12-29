import Accelerate
import CoreGraphics

/// A selection whose outline runs along pixel edges — the Magic Wand's, Color Range's, a subject's — worked on as the pixels
/// it covers and traced again. Path arithmetic takes seconds on the hundreds of thousands of corners such an outline has on
/// a detailed photo, and gives the same pixels. Each function returns nil for an outline this doesn't do, which path
/// arithmetic is left to: one with a slanted or curved edge, whose smoothness pixels would lose (see `SelectionTiles`), or
/// a short one.
nonisolated enum SelectionGrid {
    /// Outlines with at most this many elements are quick as paths.
    private static let simpleLimit = 5_000

    /// `path` grown by `delta` pixels within `canvas`, or shrunk by them, square corners kept.
    static func resized(_ path: CGPath, by delta: Int, canvas: CGRect) -> CGPath? {
        guard isDetailed(path) else { return nil }
        // A band with mitered corners along pixel edges covers a square around each pixel. What's grown is cut to the canvas;
        // past the outline's own box there is nothing to shrink.
        let radius = abs(delta), reach = CGFloat(radius), box = path.boundingBoxOfPath.integral
        let region = delta > 0 ? box.insetBy(dx: -reach, dy: -reach).intersection(canvas) : box
        guard !region.isEmpty else { return CGMutablePath() }
        guard var around = Pixels(path, in: region.insetBy(dx: -reach, dy: -reach)) else { return nil }
        var result = Pixels(empty: region)
        let (width, height, row, wide, tall) = (result.width, result.height, result.stride, around.stride, around.height)
        let side = vImagePixelCount(radius * 2 + 1), offset = vImagePixelCount(radius), flags = vImage_Flags(kvImageEdgeExtend)
        let failed = around.bytes.withUnsafeMutableBytes { from in
            result.bytes.withUnsafeMutableBytes { into in
                var source = vImage_Buffer(data: from.baseAddress!, height: vImagePixelCount(tall), width: vImagePixelCount(wide), rowBytes: wide)
                var target = vImage_Buffer(data: into.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: row)
                return delta > 0 ? vImageMax_Planar8(&source, &target, nil, offset, offset, side, side, flags)
                    : vImageMin_Planar8(&source, &target, nil, offset, offset, side, side, flags)
            }
        } != kvImageNoError
        return failed ? nil : result.outline
    }

    /// Everything on `canvas` that `path` leaves out.
    static func inverted(_ path: CGPath, canvas: CGRect) -> CGPath? {
        guard isDetailed(path), var pixels = Pixels(path, in: canvas) else { return nil }
        pixels.eachRow { row, width in for x in 0..<width { row[x] = ~row[x] } }
        return pixels.outline
    }

    /// `path` with the part of `shape` on `canvas` added or taken away.
    static func combined(_ path: CGPath, _ shape: CGPath, adding: Bool, canvas: CGRect) -> CGPath? {
        guard isDetailed(path) || isDetailed(shape) else { return nil }
        let box = path.isEmpty ? .null : path.boundingBoxOfPath.integral
        let cut = shape.isEmpty ? .null : shape.boundingBoxOfPath.integral.intersection(canvas)
        let region = adding ? box.union(cut) : box
        guard !region.isEmpty else { return CGMutablePath() }
        let both = cut.intersection(region)
        // Even where the two don't meet: a slanted edge isn't this function's. First, as it's the shape that tends to have one.
        guard let other = Pixels(shape, in: both.isEmpty ? CGRect(origin: region.origin, size: CGSize(width: 1, height: 1)) : both),
              var pixels = Pixels(path, in: region) else { return nil }
        if !both.isEmpty {
            let left = Int(both.minX - region.minX), top = Int(both.minY - region.minY)
            other.bytes.withUnsafeBufferPointer { from in
                nonisolated(unsafe) let from = from.baseAddress!
                pixels.eachRow(in: top..<(top + other.height)) { row, _, y in
                    let into = row + left, source = from + (y - top) * other.stride
                    if adding { for x in 0..<other.width { into[x] |= source[x] } } else { for x in 0..<other.width { into[x] &= ~source[x] } }
                }
            }
        }
        return pixels.outline
    }

    static func isDetailed(_ path: CGPath) -> Bool {
        var elements = 0
        path.applyWithBlock { _ in elements += 1 }
        return elements > simpleLimit
    }

    /// Which pixels of `region` are selected, 255 or 0. Each row has one byte more, always 0.
    private struct Pixels {
        let region: CGRect
        let width: Int, height: Int
        var stride: Int { width + 1 }
        var bytes: [UInt8]

        init(empty region: CGRect) {
            self.region = region
            width = Int(region.width)
            height = Int(region.height)
            bytes = [UInt8](repeating: 0, count: (width + 1) * height)
        }

        /// The pixels of `region` that `path` covers. Nil unless all its edges run along pixel edges.
        init?(_ path: CGPath, in region: CGRect) {
            self.init(empty: region)
            guard bytes.withUnsafeMutableBufferPointer({ Self.windings(of: path, in: region, into: $0) }) else { return nil }
            eachRow { row, width in
                var winding: UInt8 = 0
                for x in 0..<width {
                    winding &+= row[x]
                    row[x] = winding == 0 ? 0 : 255
                }
                row[width] = 0
            }
        }

        /// Each upright edge of `path` as the change in winding it makes in the pixels from it rightward, one up and
        /// another down, wrapping round zero.
        private static func windings(of path: CGPath, in region: CGRect, into turns: UnsafeMutableBufferPointer<UInt8>) -> Bool {
            let width = Int(region.width), height = Int(region.height), left = region.minX, top = region.minY
            var onGrid = true, start = CGPoint.zero, last = CGPoint.zero
            /// Path arithmetic misses whole pixels by a hair (see `withoutSlivers`).
            func whole(_ point: CGPoint) -> CGPoint {
                let x = point.x.rounded(), y = point.y.rounded()
                if !(abs(point.x - x) <= 1 / 4096 && abs(point.y - y) <= 1 / 4096) { onGrid = false }
                return CGPoint(x: x, y: y)
            }
            func edge(to next: CGPoint) {
                defer { last = next }
                guard last.y != next.y else { return }
                guard last.x == next.x else { onGrid = false; return }
                // Left of the region an edge turns whole rows of it; past its right side, none.
                let x = max(0, last.x - left)
                guard x < CGFloat(width) else { return }
                let from = max(0, min(last.y, next.y) - top), to = min(CGFloat(height), max(last.y, next.y) - top)
                guard from < to else { return }
                let turn: UInt8 = next.y < last.y ? 1 : 255
                var at = Int(from) * (width + 1) + Int(x)
                for _ in Int(from)..<Int(to) { turns[at] &+= turn; at += width + 1 }
            }
            path.applyWithBlock { pointer in
                guard onGrid else { return }
                let element = pointer.pointee
                switch element.type {
                // Closed, as a fill treats every piece.
                case .moveToPoint: edge(to: start); start = whole(element.points[0]); last = start
                case .addLineToPoint: edge(to: whole(element.points[0]))
                case .closeSubpath: edge(to: start)
                default: onGrid = false
                }
            }
            if onGrid { edge(to: start) }
            return onGrid
        }

        /// The outline, on the document; empty with nothing selected, nil when it can't be traced.
        var outline: CGPath? {
            do { return try MagicWand.outline(of: bytes, width: stride, height: height, at: region.origin) ?? CGMutablePath() } catch { return nil }
        }

        mutating func eachRow(_ work: @Sendable (_ row: UnsafeMutablePointer<UInt8>, _ width: Int) -> Void) {
            eachRow(in: 0..<height) { row, width, _ in work(row, width) }
        }
        /// Runs `work` on each of `rows`, split across the cores.
        mutating func eachRow(in rows: Range<Int>, _ work: @Sendable (_ row: UnsafeMutablePointer<UInt8>, _ width: Int, _ y: Int) -> Void) {
            let width = width, stride = stride, band = 64
            bytes.withUnsafeMutableBufferPointer { bytes in
                nonisolated(unsafe) let base = bytes.baseAddress!
                DispatchQueue.concurrentPerform(iterations: (rows.count + band - 1) / band) { index in
                    let first = rows.lowerBound + index * band
                    for y in first..<min(rows.upperBound, first + band) { work(base + y * stride, width, y) }
                }
            }
        }
    }
}
