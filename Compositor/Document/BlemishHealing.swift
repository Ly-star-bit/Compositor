import CoreGraphics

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

        /// Whether a box of the part worked on is all clean skin.
        func isClean(_ x: Int, _ y: Int, _ w: Int, _ h: Int, loosely: Bool) -> Bool {
            let x0 = column(x), x1 = column(x + w - 1) + 1, y0 = row(y), y1 = row(y + h - 1) + 1, sums = loosely ? loose : strict, line = width + 1
            return sums[y1 * line + x1] - sums[y0 * line + x1] - sums[y1 * line + x0] + sums[y0 * line + x0] == 0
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
            // 1 the ring, 2 the spot, 0 what is neither: another spot, or no skin.
            var role = [UInt8](repeating: 0, count: w * h), inside: [Int] = [], round: [Int] = []
            for y in 0..<h {
                let my = field.row(y + y0)
                for x in 0..<w {
                    let mx = field.column(x + x0), cx = mx + field.x0 - hole.columns.lowerBound, cy = my + field.y0 - hole.rows.lowerBound
                    if cx >= 0, cy >= 0, cx < hole.columns.count, cy < hole.rows.count, hole.isIn[cy * hole.columns.count + cx] {
                        role[y * w + x] = 2
                        inside.append(y * w + x)
                    } else if field.isClean(x + x0, y + y0, 1, 1, loosely: true) {
                        role[y * w + x] = 1
                        round.append(y * w + x)
                    }
                }
            }
            guard round.count >= 8 else { continue }
            var here = [SIMD4<Float>](repeating: .zero, count: w * h)
            for y in 0..<h { for x in 0..<w { here[y * w + x] = shown(x + x0, y + y0) } }
            let ringSample = stride(from: 0, to: round.count, by: max(1, round.count / 400)).map { round[$0] }
            let holeSample = stride(from: 0, to: inside.count, by: max(1, inside.count / 200)).map { inside[$0] }
            /// The fine detail about a pixel: what sets it off from those beside it.
            func detail(_ x: Int, _ y: Int) -> Float {
                guard x > 0, y > 0, x < width - 1, y < height - 1 else { return 0 }
                return abs(light(shown(x, y)) - (light(shown(x - 1, y)) + light(shown(x + 1, y)) + light(shown(x, y - 1)) + light(shown(x, y + 1))) / 4)
            }
            let ringDetail = ringSample.reduce(Float(0)) { $0 + detail(x0 + $1 % w, y0 + $1 / w) } / Float(ringSample.count)
            let ringTone = ringSample.reduce(SIMD4<Float>.zero) { $0 + here[$1] } / Float(ringSample.count)

            // The clean skin near by that is as fine in its grain, the evenest and nearest in its tone.
            var best: (cost: Float, dx: Int, dy: Int)?
            for loosely in [false, true] where best == nil {
                for away in [1.02, 1.25, 1.55, 1.95, 2.5, 3.2, 4.1, 5.2] {
                    for turn in 0..<20 {
                        let angle = (Double(turn) + away) / 20 * 2 * .pi
                        let dx = Int((cos(angle) * away * Double(max(w, h))).rounded()), dy = Int((sin(angle) * away * Double(max(w, h))).rounded())
                        guard abs(dx) >= hx1 - hx0 || abs(dy) >= hy1 - hy0, x0 + dx >= 0, y0 + dy >= 0, x0 + dx + w <= width, y0 + dy + h <= height,
                              field.isClean(x0 + dx, y0 + dy, w, h, loosely: loosely) else { continue }
                        var sum = SIMD4<Float>.zero, squares = SIMD4<Float>.zero, grain: Float = 0
                        for i in holeSample {
                            let x = x0 + dx + i % w, y = y0 + dy + i / w, v = shown(x, y)
                            sum += v; squares += v * v; grain += detail(x, y)
                        }
                        let n = Float(holeSample.count), mean = sum / n, off = mean - ringTone, spread = (squares / n - mean * mean).sum()
                        grain = grain / n - ringDetail
                        let cost = (spread + (off * off).sum() * 0.15 + grain * grain * 6 + 1) * Float(1 + 0.12 * away)
                        if cost < best?.cost ?? .infinity { best = (cost, dx, dy) }
                    }
                }
            }
            // That skin's texture alone: what it is lighter and darker by than itself evened out. With none to take, there is only the tone.
            var texture = [SIMD4<Float>](repeating: .zero, count: w * h)
            if let best {
                for i in texture.indices { texture[i] = shown(x0 + best.dx + i % w, y0 + best.dy + i / w) }
                // No more of it than grain is: a hair or a gleam in that skin isn't.
                let most = SIMD4<Float>(repeating: 3 + ringDetail * 3)
                texture = zip(texture, evened(texture, where: nil, width: w, height: h, radius: min(pore, ring))).map { ($0 - $1).clamped(lowerBound: -most, upperBound: most) }
            }
            // The ring's tone, evened out as its grain is no tone, and from there across the spot.
            var tone = evened(here, where: role.map { $0 == 1 }, width: w, height: h, radius: max(1, ring / 2))
            let middle = round.reduce(SIMD4<Float>.zero) { $0 + tone[$1] } / Float(round.count)
            for i in inside { tone[i] = middle }
            tone.withUnsafeMutableBytes { heal_membrane($0.baseAddress!.assumingMemoryBound(to: Float.self), role, w, h, 0) }
            for i in inside {
                let color = texture[i] + tone[i], alpha = min(255, max(0, here[i].w))
                let p = result + (i / w + y0 + field.top) * resultRow + (i % w + x0 + field.left) * 4
                for k in 0..<3 { p[k] = T(min(alpha, max(0, color[k])) * unit + 0.5) }
                p[3] = T(alpha * unit)
            }
        }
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
