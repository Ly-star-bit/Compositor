import CoreGraphics
import Foundation

/// A lasso, or any other outline with slanted edges, added to or taken from a detailed selection. Path arithmetic over such
/// a selection takes a second and more, nearly all of it on edges the lasso is nowhere near. So the picture is divided into
/// tiles, and only in those the lasso's outline runs through are the two combined, each tile by itself; everywhere else the
/// selection's own edges stay as they are or, inside the lasso, go. The pieces are then linked where they cross from tile to
/// tile, and those crossings dropped again: they lie along a straight edge, which is whole again without them. The result
/// is the outline path arithmetic gives over the whole of it, to within the 1/8192 px `withoutSlivers` moves corners by. An
/// ellipse is followed with short straight edges, which leaves the selection made of straight edges as the next one needs.
nonisolated enum SelectionTiles {
    /// `path` with the part of `shape` on `canvas` added or taken away. Nil when that is left to path arithmetic: both are
    /// short, or an outline isn't in order, overlapping itself or running along the edge of a tile wherever those are put.
    static func combined(_ path: CGPath, _ shape: CGPath, adding: Bool, canvas: CGRect) -> CGPath? {
        guard SelectionGrid.isDetailed(path) || SelectionGrid.isDetailed(shape) else { return nil }
        let clipped = shape.intersection(CGPath(rect: canvas, transform: nil), using: .winding)
        guard let base = Outline(path), let other = Outline(clipped), base.turn != 0 else { return nil }
        guard other.turn != 0 else { return path }
        // Tile edges stay clear of whole pixels, where a traced outline runs. When a corner still lies on one, they move.
        for attempt in 0..<4 {
            let shift = 95.0 / 256 + Double(attempt) * 4399 / 256
            var work = Work(base, other, adding: adding, grid: Grid(over: other.box, shift: shift))
            if let result = work.result() { return result }
        }
        return nil
    }

    /// Path arithmetic misses by a hair, and `withoutSlivers` puts corners on a grid of 1/4096 px. Points this close to a
    /// tile's edge are on it: those moves are at most 1/8192 px either way.
    private static let hair = 1.5 / 8192

    /// An outline's closed pieces as corners, curves followed to within a thousandth of a pixel.
    private struct Outline {
        var points: [CGPoint] = []
        /// Each piece's corners in `points`, and the box around them.
        var loops: [(corners: Range<Int>, box: CGRect)] = []
        var box = CGRect.null
        /// 1 or -1, the way the outline runs around what's selected; 0 with nothing in it.
        var turn = 0
        /// How much is selected, in square pixels.
        var size = 0.0

        init?(_ path: CGPath) {
            var points: [CGPoint] = [], loops: [(corners: Range<Int>, box: CGRect)] = []
            var area = 0.0, first = 0, usable = true
            func finish() {
                while points.count > first + 1, points[points.count - 1] == points[first] { points.removeLast() }
                guard points.count >= first + 3 else { points.removeSubrange(first...); return }
                // From the first corner, so that a small piece far from the origin loses nothing to rounding.
                let origin = points[first]
                var low = origin, high = origin, last = CGPoint.zero, twice = 0.0
                for at in first..<points.count {
                    let point = points[at]
                    low = CGPoint(x: min(low.x, point.x), y: min(low.y, point.y))
                    high = CGPoint(x: max(high.x, point.x), y: max(high.y, point.y))
                    let next = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
                    twice += last.x * next.y - last.y * next.x
                    last = next
                }
                if !(abs(low.x) < 1e7 && abs(low.y) < 1e7 && abs(high.x) < 1e7 && abs(high.y) < 1e7) { usable = false }
                area += twice
                loops.append((first..<points.count, CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)))
                first = points.count
            }
            func add(_ point: CGPoint) { if points.count == first || points[points.count - 1] != point { points.append(point) } }
            func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) {
                guard points.count > first, let from = points.last else { usable = false; return }
                let bend = max(hypot(from.x - 2 * a.x + b.x, from.y - 2 * a.y + b.y), hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y))
                guard bend < 1e7 else { usable = false; return }
                let steps = max(1, Int((0.75 * bend * 1000).squareRoot().rounded(.up)))
                for step in stride(from: 1, to: steps, by: 1) {
                    let t = Double(step) / Double(steps), u = 1 - t
                    let (p, q, r, s) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
                    add(CGPoint(x: p * from.x + q * a.x + r * b.x + s * c.x, y: p * from.y + q * a.y + r * b.y + s * c.y))
                }
                add(c)
            }
            path.applyWithBlock { pointer in
                let element = pointer.pointee, at = element.points
                switch element.type {
                case .moveToPoint: finish(); add(at[0])
                case .addLineToPoint:
                    // A piece may go on after closing without a new start; none made by tracing or path arithmetic does.
                    if points.count == first { usable = false }
                    add(at[0])
                case .addQuadCurveToPoint:
                    guard points.count > first, let from = points.last else { usable = false; return }
                    curve(CGPoint(x: (from.x + 2 * at[0].x) / 3, y: (from.y + 2 * at[0].y) / 3),
                          CGPoint(x: (at[1].x + 2 * at[0].x) / 3, y: (at[1].y + 2 * at[0].y) / 3), at[1])
                case .addCurveToPoint: curve(at[0], at[1], at[2])
                case .closeSubpath: finish()
                @unknown default: usable = false
                }
            }
            finish()
            guard usable else { return nil }
            self.points = points
            self.loops = loops
            for loop in loops { box = box.union(loop.box) }
            turn = area > 0 ? 1 : area < 0 ? -1 : 0
            size = abs(area) / 2
        }
    }

    /// The tiles over the box of what's added or taken away, and one more all round for everything outside them.
    private struct Grid {
        static let side = 128.0
        let left: Double, top: Double
        let columns: Int, rows: Int
        var count: Int { (columns + 2) * (rows + 2) }
        var box: CGRect { CGRect(x: left, y: top, width: Double(columns) * Self.side, height: Double(rows) * Self.side) }

        init(over box: CGRect, shift: Double) {
            left = ((box.minX - shift) / Self.side).rounded(.down) * Self.side + shift
            top = ((box.minY - shift) / Self.side).rounded(.down) * Self.side + shift
            columns = Int(((box.maxX - left) / Self.side).rounded(.down)) + 1
            rows = Int(((box.maxY - top) / Self.side).rounded(.down)) + 1
        }
        /// Counted from 1; 0 and one past the last lie outside.
        func column(_ x: Double) -> Int { Int(max(0, min(Double(columns + 1), ((x - left) / Self.side).rounded(.down) + 1))) }
        func row(_ y: Double) -> Int { Int(max(0, min(Double(rows + 1), ((y - top) / Self.side).rounded(.down) + 1))) }
        func tile(_ column: Int, _ row: Int) -> Int { row * (columns + 2) + column }
        /// The left edge of a column, the top edge of a row.
        func x(_ column: Int) -> Double { left + Double(column - 1) * Self.side }
        func y(_ row: Int) -> Double { top + Double(row - 1) * Self.side }

        /// Calls `step` for each tile side the edge from `a` to `b` crosses, in order: the tiles before and after, whether the
        /// side is upright, which line of the grid it's on, and where.
        @inline(__always)
        func crossed(from a: CGPoint, to b: CGPoint, _ step: (_ before: Int, _ after: Int, _ upright: Bool, _ line: Int, _ at: CGPoint) -> Void) {
            var column = self.column(a.x), row = self.row(a.y)
            let lastColumn = self.column(b.x), lastRow = self.row(b.y)
            if column == lastColumn && row == lastRow { return }
            let dx = b.x - a.x, dy = b.y - a.y
            let right = lastColumn > column ? 1 : -1, down = lastRow > row ? 1 : -1
            while column != lastColumn || row != lastRow {
                let before = tile(column, row)
                let lineX = right > 0 ? column + 1 : column, lineY = down > 0 ? row + 1 : row
                let acrossX = column == lastColumn ? Double.infinity : (x(lineX) - a.x) / dx
                let acrossY = row == lastRow ? Double.infinity : (y(lineY) - a.y) / dy
                if acrossX <= acrossY {
                    column += right
                    step(before, tile(column, row), true, lineX, CGPoint(x: x(lineX), y: a.y + dy * acrossX))
                } else {
                    row += down
                    step(before, tile(column, row), false, lineY, CGPoint(x: a.x + dx * acrossY, y: y(lineY)))
                }
            }
        }
    }

    /// Where an edge crosses from one tile into another: which side of a tile that is, and how far along the line.
    private struct Crossing {
        let side: Int
        let point: CGPoint
        let along: Double
        /// Its place in `Work.joints`.
        var joint = 0
    }
    /// Corners of an outline that follow one another within a tile, going around its piece from `first`; `entry` and `exit`
    /// are the crossings at its ends, -1 for a whole piece.
    private struct Run {
        let loop: Int, first: Int, count: Int
        let entry: Int, exit: Int
    }
    /// Part of the result, from one joint to another; a closed piece with -1 for both.
    private struct Chain {
        let from: Int, to: Int
        let points: [CGPoint]
    }
    private enum Tile: UInt8 { case kept, gone, mixed }

    /// One go at it with one placing of the tiles.
    private struct Work: @unchecked Sendable {
        let base: Outline, other: Outline
        let adding: Bool
        let grid: Grid
        var tiles: [Tile]
        var crossings: [Crossing] = []
        /// Where the pieces of the result meet, in order along each side: the crossings, those too close to tell apart as one.
        var joints: [(side: Int, along: ClosedRange<Double>, point: CGPoint)] = []

        init(_ base: Outline, _ other: Outline, adding: Bool, grid: Grid) {
            self.base = base
            self.other = other
            self.adding = adding
            self.grid = grid
            tiles = [Tile](repeating: .kept, count: grid.count)
        }

        mutating func result() -> CGPath? {
            // Tiles the added or taken outline runs through, and of the rest those inside it.
            let grid = grid
            for loop in other.loops {
                var last = other.points[loop.corners.upperBound - 1]
                for at in loop.corners {
                    let next = other.points[at]
                    grid.crossed(from: last, to: next) { before, after, _, _, _ in tiles[before] = .mixed; tiles[after] = .mixed }
                    tiles[grid.tile(grid.column(next.x), grid.row(next.y))] = .mixed
                    last = next
                }
            }
            guard let others = runs(of: other) else { return nil }
            for tile in tiles.indices where tiles[tile] == .kept && others.winding[tile] != 0 { tiles[tile] = .gone }
            guard let bases = runs(of: base) else { return nil }
            join()

            // Each mixed tile by itself, across the cores.
            let mixed = tiles.indices.filter { tiles[$0] == .mixed }
            var made = [[Chain]?](repeating: nil, count: mixed.count)
            let work = self
            made.withUnsafeMutableBufferPointer { into in
                nonisolated(unsafe) let into = into
                DispatchQueue.concurrentPerform(iterations: mixed.count) { index in
                    let tile = mixed[index]
                    into[index] = work.combine(tile, bases.inside[tile] ?? [], bases.winding[tile], others.inside[tile] ?? [], others.winding[tile])
                }
            }
            var chains: [Chain] = []
            for part in made {
                guard let part else { return nil }
                chains += part
            }
            return link(bases.kept, chains)
        }

        /// An outline cut where it enters and leaves a mixed tile: the runs in each such tile, those in tiles that stay as
        /// they are, and how often the outline winds round each tile's top left corner. Nil when it comes too close to a
        /// tile's corner, or a corner of its own to a tile's side, to say on which side it is.
        private mutating func runs(of outline: Outline) -> (inside: [Int: [Run]], kept: [Run], winding: [Int])? {
            var inside: [Int: [Run]] = [:], kept: [Run] = [], winding = [Int](repeating: 0, count: grid.count)
            var unclear = false
            let grid = grid, area = grid.box, tiles = tiles, stride = grid.columns + 2
            func put(_ run: Run, in tile: Int) {
                switch tiles[tile] {
                case .kept: kept.append(run)
                case .gone: break
                case .mixed: inside[tile, default: []].append(run)
                }
            }
            for (index, loop) in outline.loops.enumerated() {
                let corners = loop.corners
                guard loop.box.minX < area.maxX, loop.box.maxX > area.minX, loop.box.minY < area.maxY, loop.box.maxY > area.minY else {
                    kept.append(Run(loop: index, first: corners.lowerBound, count: corners.count, entry: -1, exit: -1))
                    continue
                }
                var last = outline.points[corners.lowerBound], place = grid.tile(grid.column(last.x), grid.row(last.y))
                // The run the piece starts in ends where the piece comes round to it again.
                var start: (exit: Int, count: Int, tile: Int)?
                var entry = -1, first = corners.lowerBound
                for step in 1...corners.count {
                    let at = step == corners.count ? corners.lowerBound : corners.lowerBound + step
                    let next = outline.points[at]
                    grid.crossed(from: last, to: next) { before, after, upright, line, point in
                        if !upright {
                            // This line's corners to the right of the edge have it on their left.
                            let sign = after > before ? -1 : 1
                            let column = grid.column(point.x) + 1
                            if column < stride { winding[line * stride + column] += sign }
                        }
                        place = after
                        let a = tiles[before], b = tiles[after]
                        guard a == .mixed || b == .mixed else { if a != b { unclear = true }; return }
                        // The side is known by the tile to its right or below it.
                        let side = max(before, after) * 2 + (upright ? 1 : 0)
                        let along = upright ? point.y - grid.top : point.x - grid.left
                        let offset = along - (along / Grid.side).rounded(.down) * Grid.side
                        if offset < hair * 2 || offset > Grid.side - hair * 2 { unclear = true }
                        let crossing = crossings.count
                        crossings.append(Crossing(side: side, point: point, along: along))
                        let count = corners.lowerBound + step - first
                        if entry < 0 { start = (crossing, count, before) } else {
                            put(Run(loop: index, first: first, count: count, entry: entry, exit: crossing), in: before)
                        }
                        entry = crossing
                        first = corners.lowerBound + step
                    }
                    if tiles[place] == .mixed {
                        let x = (next.x - grid.left) / Grid.side, y = (next.y - grid.top) / Grid.side
                        if abs(x - x.rounded()) * Grid.side < hair * 2 || abs(y - y.rounded()) * Grid.side < hair * 2 { unclear = true }
                    }
                    last = next
                }
                if unclear { return nil }
                if let start {
                    // `first` is past the piece's end when its last edge, back to the first corner, is itself cut.
                    let begin = first == corners.upperBound ? corners.lowerBound : first
                    put(Run(loop: index, first: begin, count: corners.upperBound - first + start.count, entry: entry, exit: start.exit), in: start.tile)
                } else {
                    put(Run(loop: index, first: corners.lowerBound, count: corners.count, entry: -1, exit: -1), in: place)
                }
            }
            for row in 0..<(grid.rows + 2) { for column in 1..<stride { winding[row * stride + column] += winding[row * stride + column - 1] } }
            return (inside, kept, winding)
        }

        private mutating func join() {
            let order = crossings.indices.sorted { (crossings[$0].side, crossings[$0].along) < (crossings[$1].side, crossings[$1].along) }
            for at in order {
                let crossing = crossings[at]
                if let last = joints.last, last.side == crossing.side, crossing.along - last.along.upperBound <= hair * 2 {
                    joints[joints.count - 1].along = last.along.lowerBound...crossing.along
                } else {
                    joints.append((crossing.side, crossing.along...crossing.along, crossing.point))
                }
                crossings[at].joint = joints.count - 1
            }
        }

        private func corners(of run: Run, in outline: Outline) -> [CGPoint] {
            let loop = outline.loops[run.loop].corners, tail = min(run.count, loop.upperBound - run.first)
            return Array(outline.points[run.first..<(run.first + tail)]) + outline.points[loop.lowerBound..<(loop.lowerBound + run.count - tail)]
        }

        // MARK: One tile

        /// The edges the result has within a mixed tile, running the way the base's do. Nil when something doesn't add up.
        private func combine(_ tile: Int, _ bases: [Run], _ baseWinding: Int, _ others: [Run], _ otherWinding: Int) -> [Chain]? {
            guard baseWinding == 0 || baseWinding == base.turn, otherWinding == 0 || otherWinding == other.turn else { return nil }
            if others.isEmpty && otherWinding == 0 { return chains(bases, of: base, backward: false) }
            // Clear of the selection, or right inside it, the lasso's edge is the result's, or there is none.
            if bases.isEmpty {
                return adding == (baseWinding == 0) ? chains(others, of: other, backward: (base.turn == other.turn) != adding) : []
            }
            let frame = CGRect(x: grid.x(tile % (grid.columns + 2)), y: grid.y(tile / (grid.columns + 2)), width: Grid.side, height: Grid.side)
            guard let selected = closed(bases, of: base, winding: baseWinding, in: frame),
                  let shape = closed(others, of: other, winding: otherWinding, in: frame) else { return nil }
            guard let both = both(selected, shape), let outline = Outline(both.withoutSlivers) else { return nil }
            var result: [Chain] = []
            for loop in outline.loops {
                let points = outline.points[loop.corners]
                func isSide(_ a: CGPoint, _ b: CGPoint) -> Bool {
                    abs(a.x - frame.minX) < hair && abs(b.x - frame.minX) < hair || abs(a.x - frame.maxX) < hair && abs(b.x - frame.maxX) < hair
                        || abs(a.y - frame.minY) < hair && abs(b.y - frame.minY) < hair || abs(a.y - frame.maxY) < hair && abs(b.y - frame.maxY) < hair
                }
                func isEnd(_ point: CGPoint) -> Bool { isSide(point, point) }
                guard let begin = points.firstIndex(where: isEnd) else {
                    result.append(Chain(from: -1, to: -1, points: outline.turn == base.turn ? Array(points) : points.reversed()))
                    continue
                }
                // From one point on the tile's sides to the next, leaving out what runs along them.
                var from = points[begin], between: [CGPoint] = []
                for step in 1...points.count {
                    let at = begin + step, point = points[at < points.endIndex ? at : at - points.count]
                    guard isEnd(point) else { between.append(point); continue }
                    if !between.isEmpty || !isSide(from, point) {
                        guard let a = joint(at: from, of: tile, frame), let b = joint(at: point, of: tile, frame) else { return nil }
                        result.append(outline.turn == base.turn ? Chain(from: a, to: b, points: between) : Chain(from: b, to: a, points: between.reversed()))
                    }
                    from = point
                    between = []
                }
            }
            return result
        }

        /// The two put together within a tile. Now and then path arithmetic over ragged outlines drops or fills whole pixels, so
        /// how much is selected has to come out as it should, or it is worked out another way.
        private func both(_ selected: CGPath, _ shape: CGPath) -> CGPath? {
            func size(_ path: CGPath) -> Double { Outline(path)?.size ?? .nan }
            let common = selected.intersection(shape, using: .winding), whole = size(selected)
            if adding {
                let result = selected.union(shape, using: .winding), all = size(result)
                if abs(whole + size(shape) - size(common) - all) < 0.01 { return result }
                return abs(whole + size(shape.subtracting(selected, using: .winding)) - all) < 0.01 ? result : nil
            }
            let result = selected.subtracting(shape, using: .winding)
            if abs(whole - size(common) - size(result)) < 0.01 { return result }
            let left = size(selected.union(shape, using: .winding)) - size(shape)
            return [result, selected.subtracting(common, using: .winding)].first { abs(left - size($0)) < 0.01 }
        }

        private func chains(_ runs: [Run], of outline: Outline, backward: Bool) -> [Chain] {
            runs.map { run in
                let points = corners(of: run, in: outline)
                let from = run.entry < 0 ? -1 : crossings[run.entry].joint, to = run.exit < 0 ? -1 : crossings[run.exit].joint
                return backward ? Chain(from: to, to: from, points: points.reversed()) : Chain(from: from, to: to, points: points)
            }
        }

        /// The joint a point on a tile's side is at.
        private func joint(at point: CGPoint, of tile: Int, _ frame: CGRect) -> Int? {
            let below = tile + grid.columns + 2
            let side: Int, along: Double
            if abs(point.y - frame.minY) < hair { side = tile * 2; along = point.x - grid.left }
            else if abs(point.y - frame.maxY) < hair { side = below * 2; along = point.x - grid.left }
            else if abs(point.x - frame.minX) < hair { side = tile * 2 + 1; along = point.y - grid.top }
            else { side = (tile + 1) * 2 + 1; along = point.y - grid.top }
            var start = 0, end = joints.count
            while start < end {
                let middle = (start + end) / 2
                if (joints[middle].side, joints[middle].along.upperBound + hair) < (side, along) { start = middle + 1 } else { end = middle }
            }
            return start < joints.count && joints[start].side == side && joints[start].along.lowerBound - hair <= along ? start : nil
        }

        /// What an outline selects within a tile, as a path: its runs there, joined along the tile's sides.
        private func closed(_ runs: [Run], of outline: Outline, winding: Int, in frame: CGRect) -> CGPath? {
            let path = CGMutablePath(), side = Grid.side
            let square = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                          CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY)]
            /// How far round the tile from its top left corner, by the top.
            func around(_ crossing: Int) -> Double {
                let point = crossings[crossing].point
                if point.y == frame.minY { return point.x - frame.minX }
                if point.x == frame.maxX { return side + point.y - frame.minY }
                if point.y == frame.maxY { return 3 * side - (point.x - frame.minX) }
                return 4 * side - (point.y - frame.minY)
            }
            var ends: [(at: Double, run: Int, leaves: Bool)] = []
            for (index, run) in runs.enumerated() {
                if run.entry < 0 {
                    path.addLines(between: corners(of: run, in: outline))
                    path.closeSubpath()
                } else {
                    ends.append((around(run.entry), index, false))
                    ends.append((around(run.exit), index, true))
                }
            }
            guard !ends.isEmpty else {
                if winding != 0 {
                    path.addLines(between: outline.turn > 0 ? square : square.reversed())
                    path.closeSubpath()
                }
                return path
            }
            // Along the sides, on from where a run leaves the way the outline turns, the next thing met is a run entering.
            let forward = outline.turn > 0
            ends.sort { forward ? $0.at < $1.at : $0.at > $1.at }
            var following = [Int](repeating: -1, count: runs.count), leaving = [Double](repeating: 0, count: runs.count)
            var entering = leaving
            for (index, end) in ends.enumerated() {
                let next = ends[(index + 1) % ends.count]
                guard next.leaves != end.leaves else { return nil }
                if end.leaves { following[end.run] = next.run; leaving[end.run] = end.at } else { entering[end.run] = end.at }
            }
            var done = [Bool](repeating: false, count: runs.count), hasFirstCorner = false
            for start in runs.indices where runs[start].entry >= 0 && !done[start] {
                var points: [CGPoint] = [], at = start
                while !done[at] {
                    done[at] = true
                    points.append(crossings[runs[at].entry].point)
                    points += corners(of: runs[at], in: outline)
                    points.append(crossings[runs[at].exit].point)
                    let next = following[at]
                    guard next >= 0 else { return nil }
                    // The tile's corners on the way.
                    let from = leaving[at], to = entering[next]
                    if forward {
                        var corner = Int(from / side) + 1
                        let end = to > from ? to : to + 4 * side
                        while Double(corner) * side < end { points.append(square[corner % 4]); if corner % 4 == 0 { hasFirstCorner = true }; corner += 1 }
                    } else {
                        var corner = Int(from / side)
                        let end = to < from ? to : to - 4 * side
                        while Double(corner) * side > end { points.append(square[(corner + 4) % 4]); if corner % 4 == 0 { hasFirstCorner = true }; corner -= 1 }
                    }
                    at = next
                }
                guard at == start else { return nil }
                path.addLines(between: points)
                path.closeSubpath()
            }
            // Where an outline folded over itself, as a warp can leave it, runs the other way round, this is all but what it selects.
            return hasFirstCorner == (winding != 0) ? path : nil
        }

        // MARK: Putting it together

        /// The runs that stay and the chains the tiles gave, linked into closed pieces. Nil when one leads nowhere.
        private func link(_ kept: [Run], _ made: [Chain]) -> CGPath? {
            let path = CGMutablePath()
            /// Adds a closed piece, unless it is one of the hairlines path arithmetic leaves along edges that should meet.
            func add(_ points: [CGPoint]) {
                guard points.count >= 3, points.contains(where: { abs($0.x - points[0].x) > hair }),
                      points.contains(where: { abs($0.y - points[0].y) > hair }) else { return }
                path.addLines(between: points)
                path.closeSubpath()
            }
            for chain in made where chain.from < 0 { add(chain.points) }
            for run in kept where run.entry < 0 {
                path.addLines(between: Array(base.points[base.loops[run.loop].corners]))
                path.closeSubpath()
            }
            let chains = made.filter { $0.from >= 0 } + self.chains(kept.filter { $0.entry >= 0 }, of: base, backward: false)
            var leaving = [[Int]](repeating: [], count: joints.count), balance = [Int](repeating: 0, count: joints.count)
            for (index, chain) in chains.enumerated() {
                leaving[chain.from].append(index)
                balance[chain.from] += 1
                balance[chain.to] -= 1
            }
            guard balance.allSatisfy({ $0 == 0 }) else { return nil }

            /// How sharply the way into a joint along one chain turns into another, 0 for straight on.
            func turn(_ from: Chain, _ to: Chain) -> Double {
                let at = joints[from.to].point, a = from.points.last ?? joints[from.from].point, b = to.points.first ?? joints[to.to].point
                let angle = abs(atan2(b.y - at.y, b.x - at.x) - atan2(at.y - a.y, at.x - a.x))
                return min(angle, 2 * .pi - angle)
            }
            for first in chains.indices {
                guard let place = leaving[chains[first].from].firstIndex(of: first) else { continue }
                leaving[chains[first].from].remove(at: place)
                var points: [CGPoint] = [], ends: [Int] = [], at = first
                while true {
                    ends.append(points.count)
                    points.append(joints[chains[at].from].point)
                    points += chains[at].points
                    let chain = chains[at], joint = chain.to
                    var ways = leaving[joint]
                    if joint == chains[first].from { ways.append(first) }
                    guard let next = ways.count < 2 ? ways.first : ways.min(by: { turn(chain, chains[$0]) < turn(chain, chains[$1]) }) else { return nil }
                    if next == first { break }
                    leaving[joint].removeAll { $0 == next }
                    at = next
                }
                add(withoutJoints(points, ends))
            }
            return path
        }

        /// A closed piece without the joints at `ends` that only cut a straight edge in two.
        private func withoutJoints(_ points: [CGPoint], _ ends: [Int]) -> [CGPoint] {
            var isJoint = [Bool](repeating: false, count: points.count)
            for end in ends { isJoint[end] = true }
            guard let start = isJoint.firstIndex(of: false) else { return points }
            var result: [CGPoint] = []
            result.reserveCapacity(points.count)
            for step in points.indices {
                let at = (start + step) % points.count, point = points[at]
                if isJoint[at], let last = result.last {
                    let next = points[(at + 1) % points.count]
                    let dx = next.x - last.x, dy = next.y - last.y, x = point.x - last.x, y = point.y - last.y
                    let length = hypot(dx, dy)
                    if abs(dx * y - dy * x) <= length * hair * 2, dx * x + dy * y >= 0, x * dx + y * dy <= length * length { continue }
                }
                result.append(point)
            }
            return result
        }
    }
}
