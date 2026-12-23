import CoreGraphics

/// Photoshop's vertical text, taken over as text only where the file itself shows that it comes out the same. How Photoshop
/// sets a column (which letters it stands up, a font's own upright forms, where the first column falls) isn't all written
/// down in the file, but the picture it drew is there: Compositor's has to cover it.
nonisolated enum PSDVerticalText {
    /// How far apart two pictures of one text may be at a font size: how much of all the ink lies elsewhere, and of the
    /// square of one letter, where the most does. Small letters are mostly edge, which no two programs draw alike.
    static func limits(fontSize: CGFloat) -> (whole: Double, letter: Double) {
        (0.06 + 1.6 / Double(fontSize), 0.04 + 1 / Double(fontSize))
    }

    /// Where the layer goes for its letters to lie on those Photoshop drew, or nil when they don't. `bounds` is where `drawn` is
    /// on the document.
    static func placement(of image: CGImage, over drawn: CGImage, bounds: CGRect, fontSize: CGFloat) -> LayerTransform? {
        guard CGSize(width: drawn.width, height: drawn.height) == bounds.size,
              let ours = Coverage(image), let theirs = Coverage(drawn), !ours.ink.isNull, !theirs.ink.isNull else { return nil }
        let slack = max(2, fontSize * 0.06)
        guard abs(ours.ink.width - theirs.ink.width) <= slack, abs(ours.ink.height - theirs.ink.height) <= slack else { return nil }
        let shift = CGVector(dx: theirs.middle.x - ours.middle.x, dy: theirs.middle.y - ours.middle.y)
        let apart = ours.apart(from: theirs, movedBy: shift, cell: max(3, Int(fontSize / 5))), limits = limits(fontSize: fontSize)
        guard apart.whole <= limits.whole, apart.letter <= limits.letter else { return nil }
        // On whole pixels, which keep the letters as sharp as they were drawn.
        return LayerTransform(origin: CGPoint(x: (bounds.minX + shift.dx).rounded(), y: (bounds.minY + shift.dy).rounded()),
                              size: CGSize(width: image.width, height: image.height))
    }

    /// A picture's alpha, the rectangle its ink is in, and the ink's middle by weight.
    struct Coverage {
        let width: Int, height: Int
        private let alpha: [UInt8]
        private(set) var ink = CGRect.null
        private(set) var middle = CGPoint.zero

        init?(_ image: CGImage) {
            let width = image.width, height = image.height
            var alpha = [UInt8](repeating: 0, count: width * height)
            let drawn = alpha.withUnsafeMutableBytes { bytes -> Bool in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
                context.setBlendMode(.copy)
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            var left = width, right = -1, top = height, bottom = -1
            var weight = 0.0, across = 0.0, down = 0.0
            for y in 0..<height {
                for x in 0..<width where alpha[y * width + x] > 0 {
                    let part = Double(alpha[y * width + x])
                    weight += part; across += part * Double(x); down += part * Double(y)
                    if part >= 32 { left = min(left, x); right = max(right, x); top = min(top, y); bottom = y }
                }
            }
            if weight > 0 { middle = CGPoint(x: across / weight, y: down / weight) }
            if right >= left { ink = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1) }
            self.width = width; self.height = height; self.alpha = alpha
        }

        /// Which `cell`-wide squares from `start` on each pixel of a side falls in, moved by `shift`: the first, and how much
        /// of the pixel is in it, the rest being in the next.
        private static func squares(_ count: Int, from start: Double, movedBy shift: Double, cell: Int) -> [(index: Int, part: Double)] {
            (0..<count).map { pixel in
                let position = Double(pixel) + shift - start, index = (position / Double(cell)).rounded(.down)
                return (Int(index), min(1, (index + 1) * Double(cell) - position))
            }
        }

        /// The ink's total in each square of `area`, a `columns` by `rows` grid of them, this picture moved by `shift`.
        private func sums(in area: CGRect, movedBy shift: CGVector, cell: Int, columns: Int, rows: Int) -> [Double] {
            var sums = [Double](repeating: 0, count: columns * rows)
            let across = Self.squares(width, from: area.minX, movedBy: shift.dx, cell: cell)
            let down = Self.squares(height, from: area.minY, movedBy: shift.dy, cell: cell)
            var line = [Double](repeating: 0, count: columns)
            for y in 0..<height {
                var found = false
                for x in 0..<width where alpha[y * width + x] > 0 {
                    let ink = Double(alpha[y * width + x]), (index, part) = across[x]
                    if index >= 0, index < columns { line[index] += ink * part }
                    if part < 1, index + 1 >= 0, index + 1 < columns { line[index + 1] += ink * (1 - part) }
                    found = true
                }
                guard found else { continue }
                let (index, part) = down[y]
                for column in 0..<columns {
                    if index >= 0, index < rows { sums[index * columns + column] += line[column] * part }
                    if part < 1, index + 1 >= 0, index + 1 < rows { sums[(index + 1) * columns + column] += line[column] * (1 - part) }
                    line[column] = 0
                }
            }
            return sums
        }

        /// How much of the ink isn't where `other` has it, this one moved by `shift`: of all of it, and the most in any
        /// square of five cells a side, as a part of that square.
        func apart(from other: Coverage, movedBy shift: CGVector, cell: Int) -> (whole: Double, letter: Double) {
            let area = ink.offsetBy(dx: shift.dx, dy: shift.dy).union(other.ink).insetBy(dx: -2, dy: -2)
            let columns = Int(area.width) / cell + 1, rows = Int(area.height) / cell + 1
            let mine = sums(in: area, movedBy: shift, cell: cell, columns: columns, rows: rows)
            let its = other.sums(in: area, movedBy: .zero, cell: cell, columns: columns, rows: rows)
            var off = 0.0, all = 0.0, worst = 0.0
            for index in mine.indices { off += abs(mine[index] - its[index]); all += max(mine[index], its[index]) }
            for row in 0..<max(1, rows - 4) {
                for column in 0..<max(1, columns - 4) {
                    var sum = 0.0
                    for y in row..<min(rows, row + 5) {
                        for x in column..<min(columns, column + 5) { sum += abs(mine[y * columns + x] - its[y * columns + x]) }
                    }
                    worst = max(worst, sum)
                }
            }
            return (all > 0 ? off / all : 1, worst / (Double(25 * cell * cell) * 255))
        }
    }
}
