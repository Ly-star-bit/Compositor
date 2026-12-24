import CoreGraphics
import Foundation

/// Takes the spots found on the skin out of a copy of the photo: the tone of the skin round each goes over into its middle,
/// and the texture on it is that of clean skin close by. So the skin keeps its pores and its grain, where a smoothed copy
/// leaves a pale smear with a ring round it.
nonisolated enum BlemishHealing {
    /// `copy` with the places in `spots` healed; beyond them it stays as it is. The skin put there is `photo`'s with `smoothed`
    /// over it at `amount`, as the skin round it is shown. The masks are over the whole picture, at a size of their own.
    /// What is no larger than `pore` pixels is the skin's texture, and anything larger its tone.
    static func healed(_ copy: CGImage, photo: CGImage, smoothed: CGImage?, amount: Double, spots: MaskPlane, skin: MaskPlane, pore: Double) throws -> CGImage {
        let found = holes(in: spots)
        guard !found.isEmpty else { return copy }
        let isDeep = copy.bitsPerComponent > 8, scale = CGSize(width: Double(copy.width) / Double(spots.width), height: Double(copy.height) / Double(spots.height))
        // Only the part of the picture the spots lie in, and as far round them as skin is looked for.
        let reach = (found.map { max($0.columns.count, $0.rows.count) }.max() ?? 0) * 6 + 4
        let x0 = max(0, (found.map(\.columns.lowerBound).min() ?? 0) - reach), x1 = min(spots.width, (found.map(\.columns.upperBound).max() ?? 0) + reach)
        let y0 = max(0, (found.map(\.rows.lowerBound).min() ?? 0) - reach), y1 = min(spots.height, (found.map(\.rows.upperBound).max() ?? 0) + reach)
        let left = Int(CGFloat(x0) * scale.width), top = Int(CGFloat(y0) * scale.height)
        let part = CGRect(x: left, y: top, width: min(copy.width, Int((CGFloat(x1) * scale.width).rounded(.up))) - left,
                          height: min(copy.height, Int((CGFloat(y1) * scale.height).rounded(.up))) - top)
        let result = isDeep ? try DeepLayer.canonical(copy) : try BrushRaster.copy(copy)
        let under = try context(photo, part, isDeep: isDeep), over = try smoothed.map { try context($0, part, isDeep: isDeep) }
        guard let output = result.data, let base = under.data else { throw ExportError.render }
        let field = Field(spots: spots, skin: skin, x0: x0, y0: y0, x1: x1, y1: y1, scale: scale, left: left, top: top)
        try withExtendedLifetime((under, over)) {
            if isDeep {
                try heal(found, field: field, result: output.assumingMemoryBound(to: UInt16.self), resultRow: result.bytesPerRow / 2,
                         base: base.assumingMemoryBound(to: UInt16.self), smooth: over?.data?.assumingMemoryBound(to: UInt16.self), amount: Float(amount), pore: max(2, Int(pore)),
                         row: under.bytesPerRow / 2, width: Int(part.width), height: Int(part.height))
            } else {
                try heal(found, field: field, result: output.assumingMemoryBound(to: UInt8.self), resultRow: result.bytesPerRow,
                         base: base.assumingMemoryBound(to: UInt8.self), smooth: over?.data?.assumingMemoryBound(to: UInt8.self), amount: Float(amount), pore: max(2, Int(pore)),
                         row: under.bytesPerRow, width: Int(part.width), height: Int(part.height))
            }
        }
        guard let image = result.makeImage() else { throw ExportError.render }
        return image
    }

    /// `copy` with the places in `spots` as they are in `photo`, a picture of the same size.
    static func keeping(_ spots: MaskPlane, of photo: CGImage, in copy: CGImage) throws -> CGImage {
        let context = copy.bitsPerComponent > 8 ? try DeepLayer.canonical(copy) : try BrushRaster.copy(copy)
        let bounds = CGRect(x: 0, y: 0, width: copy.width, height: copy.height)
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.clip(to: bounds, mask: try spots.image(width: copy.width, height: copy.height))
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(photo, in: bounds)
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    private static func context(_ image: CGImage, _ part: CGRect, isDeep: Bool) throws -> CGContext {
        let width = Int(part.width), height = Int(part.height)
        let context = isDeep ? try DeepLayer.context(width: width, height: height) : try BrushRaster.context(width: width, height: height, mask: false)
        guard let piece = image.cropping(to: part) else { throw ExportError.render }
        BrushRaster.draw(piece, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        return context
    }

    /// One spot in the masks' pixels: the box round it, a pixel wider than it all round, and which of the box's pixels are its.
    struct Hole: Sendable {
        var columns: Range<Int>, rows: Range<Int>, isIn: [Bool]
    }

    /// The separate spots of a mask, from the top down.
    static func holes(in spots: MaskPlane) -> [Hole] {
        let width = spots.width, height = spots.height
        var seen = [Bool](repeating: false, count: width * height), result: [Hole] = [], queue: [Int] = []
        for start in spots.data.indices where spots.data[start] > 0 && !seen[start] {
            seen[start] = true
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            var head = 0, minX = width, maxX = 0, minY = height, maxY = 0
            while head < queue.count {
                let i = queue[head], x = i % width, y = i / width
                head += 1
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) where spots.data[ny * width + nx] > 0 && !seen[ny * width + nx] {
                        seen[ny * width + nx] = true
                        queue.append(ny * width + nx)
                    }
                }
            }
            var hole = Hole(columns: max(0, minX - 1)..<min(width, maxX + 2), rows: max(0, minY - 1)..<min(height, maxY + 2), isIn: [])
            hole.isIn = [Bool](repeating: false, count: hole.columns.count * hole.rows.count)
            for i in queue {
                for y in (i / width - 1)...(i / width + 1) where hole.rows.contains(y) {
                    for x in (i % width - 1)...(i % width + 1) where hole.columns.contains(x) {
                        hole.isIn[(y - hole.rows.lowerBound) * hole.columns.count + x - hole.columns.lowerBound] = true
                    }
                }
            }
            result.append(hole)
        }
        return result
    }

    /// Where skin may be taken from, in the masks' pixels, and how those lie over the part of the picture worked on.
    private struct Field {
        var x0: Int, y0: Int, width: Int, height: Int
        var skin: [UInt8]
        /// How many pixels that are no clean skin lie above and left of each; strictly, and with the skin's soft edge let in.
        var strict: [Int32], loose: [Int32]
        var scale: CGSize, left: Int, top: Int

        init(spots: MaskPlane, skin plane: MaskPlane, x0: Int, y0: Int, x1: Int, y1: Int, scale: CGSize, left: Int, top: Int) {
            self.x0 = x0; self.y0 = y0; width = x1 - x0; height = y1 - y0
            self.scale = scale; self.left = left; self.top = top
            skin = [UInt8](repeating: 0, count: width * height)
            strict = [Int32](repeating: 0, count: (width + 1) * (height + 1)); loose = strict
            for y in 0..<height {
                var strictRow: Int32 = 0, looseRow: Int32 = 0
                for x in 0..<width {
                    let i = (y + y0) * spots.width + x + x0, value = spots.data[i] > 0 ? 0 : plane.data[i], at = (y + 1) * (width + 1) + x + 1
                    skin[y * width + x] = plane.data[i]
                    if value < 200 { strictRow += 1 }
                    if value < 90 { looseRow += 1 }
                    strict[at] = strict[at - width - 1] + strictRow
                    loose[at] = loose[at - width - 1] + looseRow
                }
            }
        }

        /// The masks' column and row a pixel of the part worked on is in.
        func column(_ x: Int) -> Int { min(width - 1, max(0, Int((CGFloat(x + left) + 0.5) / scale.width) - x0)) }
        func row(_ y: Int) -> Int { min(height - 1, max(0, Int((CGFloat(y + top) + 0.5) / scale.height) - y0)) }

        /// Whether a box of the part worked on is all clean skin, or all but a `share` of it.
        func isClean(_ x: Int, _ y: Int, _ w: Int, _ h: Int, loosely: Bool, but share: Double = 0) -> Bool {
            let x0 = column(x), x1 = column(x + w - 1) + 1, y0 = row(y), y1 = row(y + h - 1) + 1, sums = loosely ? loose : strict, line = width + 1
            return Double(sums[y1 * line + x1] - sums[y0 * line + x1] - sums[y1 * line + x0] + sums[y0 * line + x0]) <= share * Double((x1 - x0) * (y1 - y0))
        }
    }

    private static func heal<T: FixedWidthInteger & UnsignedInteger>(_ holes: [Hole], field: Field, result: UnsafeMutablePointer<T>, resultRow: Int,
                                                                     base: UnsafeMutablePointer<T>, smooth: UnsafeMutablePointer<T>?, amount: Float, pore: Int,
                                                                     row: Int, width: Int, height: Int) throws {
        // In levels of 0…255, whatever the depth.
        let unit = Float(T.max) / 255
        /// The skin as it is shown at a pixel.
        func shown(_ x: Int, _ y: Int) -> SIMD4<Float> {
            let p = base + y * row + x * 4, under = SIMD4(Float(p[0]), Float(p[1]), Float(p[2]), Float(p[3])) / unit
            guard let smooth, amount > 0 else { return under }
            let q = smooth + y * row + x * 4, over = SIMD4(Float(q[0]), Float(q[1]), Float(q[2]), Float(q[3])) / unit
            return under + (over - under) * (amount * Float(field.skin[field.row(y) * field.width + field.column(x)]) / 255)
        }
        func light(_ v: SIMD4<Float>) -> Float { 0.299 * v.x + 0.587 * v.y + 0.114 * v.z }
        for hole in holes {
            try Task.checkCancellation()
            // The spot and a ring of skin round it.
            let hx0 = Int(CGFloat(hole.columns.lowerBound) * field.scale.width) - field.left, hx1 = Int((CGFloat(hole.columns.upperBound) * field.scale.width).rounded(.up)) - field.left
            let hy0 = Int(CGFloat(hole.rows.lowerBound) * field.scale.height) - field.top, hy1 = Int((CGFloat(hole.rows.upperBound) * field.scale.height).rounded(.up)) - field.top
            let size = max(hx1 - hx0, hy1 - hy0), ring = max(3, size / 4)
            let x0 = max(0, hx0 - ring), y0 = max(0, hy0 - ring), w = min(width, hx1 + ring) - x0, h = min(height, hy1 + ring) - y0
            guard w > 2, h > 2 else { continue }
            // 1 the ring, 2 the spot, 0 what is neither: another spot, or no skin. The skin's soft edge, with some of what is beside
            // it in its tone, is in the ring only if there is little else. But where it is more surely skin farther out, it is the spot
            // that makes it soft: skin reddened round one is part of the ring, or the healed place is paler than what is round it.
            var role = [UInt8](repeating: 0, count: w * h), inside: [Int] = [], round: [Int] = [], edge: [Int] = []
            let middleX = Double(hx0 + hx1) / 2, middleY = Double(hy0 + hy1) / 2
            func opensOut(_ x: Int, _ y: Int) -> Bool {
                let dx = Double(x) + 0.5 - middleX, dy = Double(y) + 0.5 - middleY, on = Double(ring) / max(1, hypot(dx, dy))
                let farther = field.row(y + Int((dy * on).rounded())) * field.width + field.column(x + Int((dx * on).rounded()))
                return field.skin[farther] > field.skin[field.row(y) * field.width + field.column(x)]
            }
            for y in 0..<h {
                let my = field.row(y + y0)
                for x in 0..<w {
                    let mx = field.column(x + x0), cx = mx + field.x0 - hole.columns.lowerBound, cy = my + field.y0 - hole.rows.lowerBound
                    if cx >= 0, cy >= 0, cx < hole.columns.count, cy < hole.rows.count, hole.isIn[cy * hole.columns.count + cx] {
                        role[y * w + x] = 2
                        inside.append(y * w + x)
                    } else if field.isClean(x + x0, y + y0, 1, 1, loosely: false) {
                        round.append(y * w + x)
                    } else if field.isClean(x + x0, y + y0, 1, 1, loosely: true) {
                        if opensOut(x + x0, y + y0) { round.append(y * w + x) } else { edge.append(y * w + x) }
                    }
                }
            }
            if round.count < max(8, edge.count) { round += edge }
            guard round.count >= 8 else { continue }
            var here = [SIMD4<Float>](repeating: .zero, count: w * h)
            for y in 0..<h { for x in 0..<w { here[y * w + x] = shown(x + x0, y + y0) } }
            for i in round { role[i] = 1 }
            // Nor is a hair or a freckle beside the spot the skin's tone: what is much darker than all that is near it. A shade
            // that goes on across the spot is.
            let near = evened(here, where: role.map { $0 == 1 }, width: w, height: h, radius: ring), offs = round.map { light(here[$0] - near[$0]) }
            let most = max(20, 3 * offs.map(abs).sorted()[offs.count / 2])
            for (i, off) in zip(round, offs) where off < -most { role[i] = 0 }
            round.removeAll { role[$0] == 0 }
            let ringSample = stride(from: 0, to: round.count, by: max(1, round.count / 400)).map { round[$0] }
            let holeSample = stride(from: 0, to: inside.count, by: max(1, inside.count / 200)).map { inside[$0] }
            /// The fine detail about a pixel: what sets it off from those beside it.
            func detail(_ x: Int, _ y: Int) -> Float {
                guard x > 0, y > 0, x < width - 1, y < height - 1 else { return 0 }
                return abs(light(shown(x, y)) - (light(shown(x - 1, y)) + light(shown(x + 1, y)) + light(shown(x, y - 1)) + light(shown(x, y + 1))) / 4)
            }
            let ringDetail = ringSample.reduce(Float(0)) { $0 + detail(x0 + $1 % w, y0 + $1 / w) } / Float(ringSample.count)
            let ringTone = ringSample.reduce(SIMD4<Float>.zero) { $0 + here[$1] } / Float(ringSample.count)
            let ringSpread = ringSample.reduce(Float(0)) { $0 + ((here[$1] - ringTone) * (here[$1] - ringTone)).sum() } / Float(ringSample.count)

            // The clean skin near by that is as fine in its grain, no less even and the nearest in its tone. Where the skin shines or has
            // hairs all over, some of that is let in: even so it is nearer to that skin than none.
            var best: (cost: Float, dx: Int, dy: Int)?
            for (loosely, share) in [(false, 0), (true, 0), (true, 0.1), (true, 0.25)] where best == nil {
                for away in [1.02, 1.25, 1.55, 1.95, 2.5, 3.2, 4.1, 5.2] {
                    for turn in 0..<20 {
                        let angle = (Double(turn) + away) / 20 * 2 * .pi
                        let dx = Int((cos(angle) * away * Double(max(w, h))).rounded()), dy = Int((sin(angle) * away * Double(max(w, h))).rounded())
                        guard abs(dx) >= hx1 - hx0 || abs(dy) >= hy1 - hy0, x0 + dx >= 0, y0 + dy >= 0, x0 + dx + w <= width, y0 + dy + h <= height,
                              field.isClean(hx0 + dx, hy0 + dy, hx1 - hx0, hy1 - hy0, loosely: loosely, but: share) else { continue }
                        var sum = SIMD4<Float>.zero, squares = SIMD4<Float>.zero, grain: Float = 0
                        for i in holeSample {
                            let x = x0 + dx + i % w, y = y0 + dy + i / w, v = shown(x, y)
                            sum += v; squares += v * v; grain += detail(x, y)
                        }
                        let n = Float(holeSample.count), mean = sum / n, off = mean - ringTone, spread = (squares / n - mean * mean).sum()
                        grain = grain / n - ringDetail
                        let cost = (max(0, spread - ringSpread) + (off * off).sum() * 0.15 + grain * grain * (6 + 200 / (ringDetail * ringDetail + 1)) + 1) * Float(1 + 0.12 * away)
                        if cost < best?.cost ?? .infinity { best = (cost, dx, dy) }
                    }
                }
            }
            // That skin's texture alone: what it is lighter and darker by than itself evened out. With none to take, there is only the tone.
            var texture = [SIMD4<Float>](repeating: .zero, count: w * h)
            if let best {
                for i in texture.indices { texture[i] = shown(x0 + best.dx + i % w, y0 + best.dy + i / w) }
                // No more of it than grain is: a hair or a gleam in that skin isn't.
                let limit = SIMD4<Float>(repeating: 3 + ringDetail * 3)
                texture = zip(texture, evened(texture, where: nil, width: w, height: h, radius: min(pore, ring))).map { ($0 - $1).clamped(lowerBound: -limit, upperBound: limit) }
            }
            // The ring's tone, evened out as its grain is no tone, and from there across the spot.
            var tone = evened(here, where: role.map { $0 == 1 }, width: w, height: h, radius: max(1, ring / 4))
            let middle = round.reduce(SIMD4<Float>.zero) { $0 + tone[$1] } / Float(round.count)
            for i in inside { tone[i] = middle }
            tone.withUnsafeMutableBytes { heal_membrane($0.baseAddress!.assumingMemoryBound(to: Float.self), role, w, h, 0) }
            shade(&tone, from: here, role: role, inside: inside, round: round, width: w, height: h, radius: max(1, min(pore, ring) / 2))
            for i in inside {
                let color = texture[i] + tone[i], alpha = min(255, max(0, here[i].w))
                let p = result + (i / w + y0 + field.top) * resultRow + (i % w + x0 + field.left) * 4
                for k in 0..<3 { p[k] = T(min(alpha, max(0, color[k])) * unit + 0.5) }
                p[3] = T(alpha * unit)
            }
        }
    }

    /// Across a fold or the edge of a beard the tone from all sides makes a flat disc: there `tone` gets back the light and shade the
    /// place itself has. Blood takes hardly any red out of the light, so what the red is darker by than the tone round it is shade, but
    /// for a part that goes with how red the place is. Where the skin round the spot is even its tone stays as it is, as the light and
    /// shade there are the spot's own.
    private static func shade(_ tone: inout [SIMD4<Float>], from here: [SIMD4<Float>], role: [UInt8], inside: [Int], round: [Int],
                              width: Int, height: Int, radius: Int) {
        // How uneven the skin round it is, but for the light that falls away evenly.
        let n = Float(round.count), lights = round.map { 0.299 * tone[$0].x + 0.587 * tone[$0].y + 0.114 * tone[$0].z }
        let mean = lights.reduce(0, +) / n, mx = round.reduce(Float(0)) { $0 + Float($1 % width) } / n, my = round.reduce(Float(0)) { $0 + Float($1 / width) } / n
        var slope = SIMD2<Float>.zero, across = SIMD2<Float>(repeating: 1e-3), off: Float = 0, darkest: Float = 0, lightest: Float = 0
        for (i, light) in zip(round, lights) {
            let at = SIMD2(Float(i % width) - mx, Float(i / width) - my)
            slope += at * (light - mean); across += at * at
        }
        slope /= across
        for (i, light) in zip(round, lights) {
            let left = light - mean - (slope * SIMD2(Float(i % width) - mx, Float(i / width) - my)).sum()
            off += left * left; darkest = min(darkest, left); lightest = max(lightest, left)
        }
        // Pores and grain are averaged out of it: an even cheek stays under 3 parts in 100.
        let share = min(1, ((off / n).squareRoot() / max(1, mean) - 0.03) / 0.03)
        guard share > 0 else { return }
        let own = evened(here, where: role.map { $0 > 0 }, width: width, height: height, radius: radius)
        func flush(_ v: SIMD4<Float>) -> Float { log((v.x + 3) / (v.y + 3)) }
        var both: Float = 0, squares: Float = 1e-6
        let dark = inside.map { log((own[$0].x + 3) / (tone[$0].x + 3)) }, red = inside.map { flush(own[$0]) - flush(tone[$0]) }
        for (a, b) in zip(dark, red) { both += a * b; squares += b * b }
        let withRed = min(0, max(-0.4, both / squares))
        // No more of either than there is round it.
        let least = log(max(0.4, 1 + 1.2 * darkest / max(1, mean))), most = log(1 + 1.2 * lightest / max(1, mean))
        for (k, i) in inside.enumerated() { tone[i] *= exp(share * min(most, max(least, dark[k] - withRed * red[k]))) }
    }

    /// `values` averaged over the pixels within `radius` that are `isKnown`, at those that are; nil when all are.
    private static func evened(_ values: [SIMD4<Float>], where isKnown: [Bool]?, width: Int, height: Int, radius: Int) -> [SIMD4<Float>] {
        var sums = [SIMD4<Double>](repeating: .zero, count: (width + 1) * (height + 1)), counts = [Double](repeating: 0, count: sums.count)
        for y in 0..<height {
            var row = SIMD4<Double>.zero, count = 0.0
            for x in 0..<width {
                if isKnown?[y * width + x] ?? true { row += SIMD4<Double>(values[y * width + x]); count += 1 }
                let at = (y + 1) * (width + 1) + x + 1
                sums[at] = sums[at - width - 1] + row
                counts[at] = counts[at - width - 1] + count
            }
        }
        var result = [SIMD4<Float>](repeating: .zero, count: values.count)
        for y in 0..<height {
            for x in 0..<width where isKnown?[y * width + x] ?? true {
                let x0 = max(0, x - radius), x1 = min(width, x + radius + 1), top = max(0, y - radius) * (width + 1), bottom = min(height, y + radius + 1) * (width + 1)
                let count = counts[bottom + x1] - counts[top + x1] - counts[bottom + x0] + counts[top + x0]
                result[y * width + x] = SIMD4<Float>((sums[bottom + x1] - sums[top + x1] - sums[bottom + x0] + sums[top + x0]) / max(1, count))
            }
        }
        return result
    }
}
