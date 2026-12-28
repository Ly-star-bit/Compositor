import Compression
import CoreGraphics
import Foundation
import Synchronization

/// A grid of moves over a liquify layer's box: for each cell, where the pixels there come from, less where they are, in
/// cells. Never changed once made, so layers, undo steps and snapshots share one, and it is told apart from any other by
/// which one it is. Of those made one from another by strokes only one is held whole, the one read last; the others hold
/// where they differ, so an undo step costs what its stroke changed.
nonisolated final class LiquifyField: @unchecked Sendable, CustomStringConvertible {
    private enum Moves {
        case whole([Float])
        /// As `other`, but for these moves in these columns and rows.
        case part([Float], columns: Range<Int>, rows: Range<Int>, of: LiquifyField)
    }
    /// Over every field's `moves`: reading one can change which of those it hangs together with is whole.
    private static let lock = NSLock()

    let id = UUID()
    let columns: Int
    let rows: Int
    private var moves: Moves
    /// The longest move, in cells.
    let reach: Float

    /// Two floats a cell, row by row from the top.
    var values: [Float] {
        Self.lock.withLock {
            becomeWhole()
            guard case .whole(let values) = moves else { return [] }
            return values
        }
    }

    init(columns: Int, rows: Int, values: [Float]) {
        precondition(columns > 0 && rows > 0 && values.count == columns * rows * 2)
        self.columns = columns
        self.rows = rows
        moves = .whole(values)
        var longest: Float = 0
        values.withUnsafeBufferPointer { values in
            var index = 0
            while index < values.count {
                longest = max(longest, values[index] * values[index] + values[index + 1] * values[index + 1])
                index += 2
            }
        }
        reach = longest.squareRoot()
    }

    /// Adjustments are told apart by their description where the canvas keeps what it made of one.
    var description: String { "field \(id)" }
    var isStill: Bool { reach == 0 }
    /// What it holds itself.
    var bytes: Int {
        Self.lock.withLock {
            switch moves { case .whole(let values), .part(let values, _, _, _): values.count * MemoryLayout<Float>.stride }
        }
    }

    /// Once `next` has been made from this one: holds only where it differs from it, when that's a small part.
    func keepDifference(from next: LiquifyField) {
        guard next !== self, next.columns == columns, next.rows == rows else { return }
        Self.lock.withLock {
            becomeWhole()
            next.becomeWhole()
            // Hanging together already, this one isn't whole any more.
            guard case .whole(let ours) = moves, case .whole(let theirs) = next.moves else { return }
            let width = columns * 2
            var changed = (left: width, right: 0, top: rows, bottom: 0)
            ours.withUnsafeBufferPointer { ours in
                theirs.withUnsafeBufferPointer { theirs in
                    for row in 0..<rows {
                        let a = ours.baseAddress! + row * width, b = theirs.baseAddress! + row * width
                        guard memcmp(a, b, width * MemoryLayout<Float>.stride) != 0 else { continue }
                        var left = 0, right = width
                        while a[left].bitPattern == b[left].bitPattern { left += 1 }
                        while a[right - 1].bitPattern == b[right - 1].bitPattern { right -= 1 }
                        changed = (min(changed.left, left), max(changed.right, right), min(changed.top, row), row + 1)
                    }
                }
            }
            let across = changed.left / 2..<max(changed.left / 2, (changed.right + 1) / 2), down = changed.top..<max(changed.top, changed.bottom)
            guard across.count * down.count * 2 < columns * rows else { return }
            moves = .part(down.flatMap { ours[($0 * columns + across.lowerBound) * 2..<($0 * columns + across.upperBound) * 2] },
                          columns: across, rows: down, of: next)
        }
    }

    /// Makes this the whole one of those it hangs together with, each on the way to the one that was holding what differs.
    private func becomeWhole() {
        var path: [LiquifyField] = [], whole = self
        while case .part(_, _, _, let other) = whole.moves {
            path.append(whole)
            whole = other
        }
        for field in path.reversed() {
            guard case .whole(var values) = whole.moves, case .part(var part, let columns, let rows, _) = field.moves else { return }
            // Let go of, so that it's changed in place.
            whole.moves = .whole([])
            field.moves = .whole([])
            let width = columns.count * 2
            values.withUnsafeMutableBufferPointer { values in
                part.withUnsafeMutableBufferPointer { part in
                    for (index, row) in rows.enumerated() {
                        for x in 0..<width { swap(&values[(row * self.columns + columns.lowerBound) * 2 + x], &part[index * width + x]) }
                    }
                }
            }
            whole.moves = .part(part, columns: columns, rows: rows, of: field)
            field.moves = .whole(values)
            whole = field
        }
    }

    private static let magic = Data("CWF1".utf8)

    /// The field's file, kept once made: most saves follow a change to something else. It goes when the field does.
    private let packed = Mutex<Data?>(nil)
    /// What all fields' files kept take up, and the most they may, as with the layers' images (`ProjectStore`).
    private static let packedBytes = Mutex(0)
    private static let packedLimit = Int(ProcessInfo.processInfo.physicalMemory / 64)

    deinit {
        if let kept = packed.withLock({ $0 }) { Self.packedBytes.withLock { $0 -= kept.count } }
        // Those nothing else holds go one after another. Each let go of by the one before it, a long history of strokes
        // would run out of stack.
        var next = other
        moves = .whole([])
        while isKnownUniquelyReferenced(&next) {
            let after = next?.other
            next?.moves = .whole([])
            next = after
        }
    }

    /// The one it holds what differs from.
    private var other: LiquifyField? {
        guard case .part(_, _, _, let other) = moves else { return nil }
        return other
    }

    /// The field as a project keeps it: "CWF1", its columns and rows, and the floats, compressed (most are zero).
    func fileData() throws -> Data {
        try packed.withLock { kept in
            if let kept { return kept }
            var data = Self.magic
            for size in [UInt32(columns), UInt32(rows)] { withUnsafeBytes(of: size.littleEndian) { data.append(contentsOf: $0) } }
            let floats = values.withUnsafeBufferPointer { Data(buffer: $0) }
            data.append(try (floats as NSData).compressed(using: .zlib) as Data)
            let size = data.count
            let fits = Self.packedBytes.withLock { bytes in
                guard bytes + size <= Self.packedLimit else { return false }
                bytes += size
                return true
            }
            if fits { kept = data }
            return data
        }
    }

    static func read(_ data: Data) throws -> LiquifyField {
        let data = Data(data)
        guard data.count > 12, data.prefix(4) == magic else { throw ProjectError.invalid }
        func number(_ offset: Int) -> Int {
            Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) })
        }
        let columns = number(4), rows = number(8)
        guard (1...LiquifyLayerSettings.maxSide).contains(columns), (1...LiquifyLayerSettings.maxSide).contains(rows) else {
            throw ProjectError.invalid
        }
        // Unpacked into room for one float more than that takes, so however much a stream holds, it stops there.
        let count = columns * rows * 2, size = count * MemoryLayout<Float>.stride
        let values = try [Float](unsafeUninitializedCapacity: count + 1) { values, filled in
            let unpacked = data.withUnsafeBytes { bytes in
                let stream = bytes.bindMemory(to: UInt8.self)
                return compression_decode_buffer(UnsafeMutableRawPointer(values.baseAddress!).assumingMemoryBound(to: UInt8.self),
                                                 size + MemoryLayout<Float>.stride, stream.baseAddress! + 12, stream.count - 12, nil, COMPRESSION_ZLIB)
            }
            guard unpacked == size else { throw ProjectError.invalid }
            filled = count
        }
        guard values.allSatisfy({ $0.isFinite && abs($0) <= 100_000 }) else { throw ProjectError.invalid }
        return LiquifyField(columns: columns, rows: rows, values: values)
    }
}

/// Face-Aware Liquify as a liquify layer keeps it, to open its sliders again: the faces found, in the field's cells, and
/// each one's sliders.
nonisolated struct FaceWarp: Codable, Equatable, Sendable {
    var faces: [FaceLandmarks]
    var adjustments: [FaceAdjustments]

    var primitives: [warp_primitive] {
        var settings = FaceLiquifySettings()
        settings.faces = adjustments
        return FaceLiquify.primitives(settings, faces: faces)
    }

    /// The same on another grid. Turned or mirrored on it, a face can have its eyes the other way round, and each eye's own
    /// sliders stay on that eye.
    func mapped(_ map: (CGPoint) -> CGPoint) -> FaceWarp {
        var result = FaceWarp(faces: faces.map { $0.mapped(map) }, adjustments: adjustments)
        for index in adjustments.indices where index < faces.count && faces[index].isLeftEyeFirst != result.faces[index].isLeftEyeFirst {
            (result.adjustments[index].leftEye, result.adjustments[index].rightEye) = (adjustments[index].rightEye, adjustments[index].leftEye)
        }
        return result
    }

    var isValid: Bool {
        faces.count <= 100 && faces.count == adjustments.count && adjustments.allSatisfy { $0 == $0.normalized }
            && faces.allSatisfy { face in
                let lines = [face.leftEye, face.rightEye, face.leftBrow, face.rightBrow, face.nose, face.outerLips, face.contour, face.innerLips]
                let points = lines.flatMap { $0 } + [face.leftPupil, face.rightPupil].compactMap { $0 }
                    + [face.bounds.origin, CGPoint(x: face.bounds.width, y: face.bounds.height)]
                return face.yaw.isFinite && lines.allSatisfy { $0.count <= 1000 } && points.allSatisfy(LiquifyLayerSettings.isPlausible)
            }
    }
}

/// Body Liquify as a liquify layer keeps it: the bodies found, in the field's cells, and the sliders.
nonisolated struct BodyWarp: Codable, Equatable, Sendable {
    var bodies: [BodyPose]
    var adjustments: BodyAdjustments

    var primitives: [warp_primitive] { BodyLiquify.primitives(adjustments, bodies: bodies) }

    var isValid: Bool {
        bodies.count <= 100 && adjustments == adjustments.normalized && bodies.allSatisfy {
            (0...1).contains($0.share) && $0.joints.values.allSatisfy(LiquifyLayerSettings.isPlausible)
        }
    }
}

/// A liquify layer's settings: the moves its brush has made, and Face-Aware and Body Liquify over them, each kept apart to
/// be taken back or set again. The layers below are never changed: the three are made into one field (`drawn`), and what
/// lies under the layer is drawn through it.
nonisolated struct LiquifyLayerSettings: Codable, Equatable, Sendable {
    /// The longest side of a new field: a cell to every pixel up to this, coarser beyond, which a warp's smoothness hides.
    static let side = 2048
    static let maxSide = 4096

    private(set) var columns: Int
    private(set) var rows: Int
    /// `<layer UUID>.liquify` under images/, the brush's moves; absent when it has made none.
    var fieldFile: String?
    private(set) var face: FaceWarp?
    private(set) var body: BodyWarp?
    /// The brush's moves. Not in the manifest: a file of its own.
    private(set) var brush: LiquifyField?
    /// The brush's moves over the face's over the body's, as they're drawn; nil when nothing moves. Worked out from them.
    private(set) var drawn: LiquifyField?
    /// The field's cells into the document, set by the layer that is being drawn (`ImageLayer.drawnAdjustment`).
    var placement: CGAffineTransform?

    private enum CodingKeys: String, CodingKey { case columns, rows, fieldFile, face, body }

    /// A still field over a canvas.
    init(canvas: CGSize) {
        let factor = min(1, CGFloat(Self.side) / max(1, max(canvas.width, canvas.height)))
        columns = max(1, Int((canvas.width * factor).rounded()))
        rows = max(1, Int((canvas.height * factor).rounded()))
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        columns = try values.decode(Int.self, forKey: .columns)
        rows = try values.decode(Int.self, forKey: .rows)
        fieldFile = try values.decodeIfPresent(String.self, forKey: .fieldFile)
        face = try values.decodeIfPresent(FaceWarp.self, forKey: .face)
        body = try values.decodeIfPresent(BodyWarp.self, forKey: .body)
        // What is drawn isn't made here: sizes and points are checked first (`isValid`), and a project's fields counted
        // (`cells`). `setBrush` makes it, with the brush's moves or without any.
    }

    static func == (a: Self, b: Self) -> Bool {
        a.columns == b.columns && a.rows == b.rows && a.fieldFile == b.fieldFile && a.face == b.face && a.body == b.body
            && a.brush === b.brush && a.placement == b.placement
    }

    /// A point a face or body could be at: what's read from a file is made into pushes only when all of it is.
    static func isPlausible(_ point: CGPoint) -> Bool { abs(point.x) <= 1_000_000 && abs(point.y) <= 1_000_000 }

    var isValid: Bool {
        (1...Self.maxSide).contains(columns) && (1...Self.maxSide).contains(rows)
            && (face?.isValid ?? true) && (body?.isValid ?? true)
            && (brush.map { $0.columns == columns && $0.rows == rows } ?? true)
    }

    /// The cells kept in memory for it: the brush's moves, and those with a face's or body's over them.
    var cells: Int { ((brush != nil || fieldFile != nil ? 1 : 0) + (face != nil || body != nil ? 1 : 0)) * columns * rows }

    mutating func setBrush(_ field: LiquifyField?) {
        precondition(field.map { $0.columns == columns && $0.rows == rows } ?? true)
        brush = field.flatMap { $0.isStill ? nil : $0 }
        if brush == nil { fieldFile = nil }
        rebuild()
    }

    /// Undo keeps of `old`, which these settings were made from, only where its fields differ.
    func succeed(_ old: LiquifyLayerSettings?) {
        guard let old else { return }
        if let now = brush { old.brush?.keepDifference(from: now) }
        if let now = drawn, old.drawn !== old.brush { old.drawn?.keepDifference(from: now) }
    }

    mutating func setFace(_ value: FaceWarp?) {
        guard value != face else { return }
        face = value
        rebuild()
    }

    mutating func setBody(_ value: BodyWarp?) {
        guard value != body else { return }
        body = value
        rebuild()
    }

    private mutating func rebuild() {
        let facePushes = face?.primitives ?? [], bodyPushes = body?.primitives ?? []
        guard !facePushes.isEmpty || !bodyPushes.isEmpty else {
            drawn = brush
            return
        }
        var values = [Float](repeating: 0, count: columns * rows * 2)
        let columns = Int32(columns), rows = Int32(rows), brush = brush?.values
        func box(_ pushes: [warp_primitive]) -> [Float] {
            let reach = pushes.isEmpty ? .zero : FaceLiquify.reach(of: pushes)
            guard !reach.isNull else { return [0, 0, 0, 0] }
            return [reach.minX - 1, reach.minY - 1, reach.maxX + 1, reach.maxY + 1].map { Float($0) }
        }
        let faceBox = box(facePushes), bodyBox = box(bodyPushes)
        values.withUnsafeMutableBufferPointer { combined in
            bodyPushes.withUnsafeBufferPointer { body in
                facePushes.withUnsafeBufferPointer { face in
                    func compose(_ moves: UnsafePointer<Float>?) {
                        warp_grid_compose(combined.baseAddress, moves, columns, rows, body.baseAddress, Int32(body.count), bodyBox,
                                          face.baseAddress, Int32(face.count), faceBox)
                    }
                    if let brush { brush.withUnsafeBufferPointer { compose($0.baseAddress) } } else { compose(nil) }
                }
            }
        }
        let made = LiquifyField(columns: self.columns, rows: self.rows, values: values)
        drawn = made.isStill ? nil : made
    }

    // MARK: Where the field lies

    /// The field's cells into the document, for a layer placed by `transform`.
    func placement(_ transform: LayerTransform) -> CGAffineTransform {
        CGAffineTransform(scaleX: 1 / CGFloat(columns), y: 1 / CGFloat(rows)).concatenating(transform.unitToDocument)
    }

    /// `placement`, or over the whole of `canvas` when no layer has said where the field lies.
    func placed(over canvas: CGSize) -> CGAffineTransform {
        placement ?? CGAffineTransform(scaleX: canvas.width / CGFloat(columns), y: canvas.height / CGFloat(rows))
    }

    /// Whether a layer placed by `transform` lies upright over the whole canvas, so a brush anywhere on it is kept.
    static func covers(_ transform: LayerTransform, canvas: CGSize) -> Bool {
        let box = CGRect(origin: .zero, size: canvas).applying(transform.unitToDocument.inverted())
        return transform.radians == 0 && !transform.flipX && !transform.flipY
            && CGRect(x: -0.0001, y: -0.0001, width: 1.0002, height: 1.0002).contains(box)
    }

    /// The same warp on a new field over `canvas`. `old` is where the present one lies; `back` takes a point of the new
    /// canvas to the old document and `forward` the other way, both the identity when the canvas hasn't changed.
    func regridded(over canvas: CGSize, from old: CGAffineTransform,
                   back: (CGPoint) -> CGPoint = { $0 }, forward: (CGPoint) -> CGPoint = { $0 }) -> LiquifyLayerSettings {
        var result = LiquifyLayerSettings(canvas: canvas)
        let new = result.placed(over: canvas), toNew = new.inverted(), toOld = old.inverted()
        // A point of the old grid in the new one.
        func moved(_ point: CGPoint) -> CGPoint { forward(point.applying(old)).applying(toNew) }
        result.face = face?.mapped(moved)
        if var body {
            body.bodies = body.bodies.map { $0.mapped(moved) }
            result.body = body
        }
        if let brush {
            var values = [Float](repeating: 0, count: result.columns * result.rows * 2)
            brush.values.withUnsafeBufferPointer { source in
                for row in 0..<result.rows {
                    for column in 0..<result.columns {
                        let here = CGPoint(x: CGFloat(column) + 0.5, y: CGFloat(row) + 0.5)
                        let cell = back(here.applying(new)).applying(toOld)
                        guard cell.x >= 0, cell.y >= 0, cell.x <= CGFloat(columns), cell.y <= CGFloat(rows) else { continue }
                        var x: Float = 0, y: Float = 0
                        warp_grid_sample(source.baseAddress, Int32(columns), Int32(rows), Float(cell.x), Float(cell.y), &x, &y)
                        guard x != 0 || y != 0 else { continue }
                        let from = moved(CGPoint(x: cell.x + CGFloat(x), y: cell.y + CGFloat(y)))
                        values[(row * result.columns + column) * 2] = Float(from.x - here.x)
                        values[(row * result.columns + column) * 2 + 1] = Float(from.y - here.y)
                    }
                }
            }
            let field = LiquifyField(columns: result.columns, rows: result.rows, values: values)
            result.brush = field.isStill ? nil : field
        }
        result.rebuild()
        return result
    }

    /// The same warp for a layer at `place` when more than the canvas of size `old` is to show: `room`, in that one's
    /// coordinates, or all there is around it. Where the canvas ended at the field's edge, the field goes on past it, with the
    /// faces' and bodies' pushes as they are and the brush's moves fading out. The cells it has keep their moves, held to the
    /// picture they were drawn from. Nil when there's nothing to add.
    func extended(at place: LayerTransform, into room: CGRect? = nil, from old: CGSize) -> (settings: LiquifyLayerSettings, place: LayerTransform)? {
        guard drawn != nil else { return nil }
        let cells = placement(place), toCells = cells.inverted(), page = CGRect(origin: .zero, size: old)
        let was = page.applying(toCells), now = (room ?? page.insetBy(dx: -300_000, dy: -300_000)).applying(toCells)
        let pushes = (face?.primitives ?? []) + (body?.primitives ?? []), pushed = pushes.isEmpty ? .null : FaceLiquify.reach(of: pushes)
        let columns = columns, rows = rows, width = CGFloat(columns), height = CGFloat(rows)
        var moves = brush?.values ?? []
        /// How far the brush's moves along an edge take to fade: far enough that they don't fold over.
        func fade(_ edge: some Sequence<Int>) -> Int {
            guard !moves.isEmpty else { return 0 }
            return Int((3 * edge.reduce(Float(0)) { max($0, hypotf(moves[$1 * 2], moves[$1 * 2 + 1])) }).rounded(.up))
        }
        /// The cells to add at an edge the old canvas didn't go past: `need` to the end of the room, or fewer when less moves there.
        func added(_ inside: CGFloat, need: CGFloat, fade: Int, reach: CGFloat, side: Int) -> Int {
            guard inside >= -0.001, need > 0.001 else { return 0 }
            return min(Int((need - 0.001).rounded(.up)), max(fade, reach.isFinite ? Int(reach.rounded(.up)) : 0), (Self.maxSide - side) / 2)
        }
        let fades = (left: fade((0..<rows).lazy.map { $0 * columns }), top: fade(0..<columns),
                     right: fade((0..<rows).lazy.map { $0 * columns + columns - 1 }), bottom: fade((rows - 1) * columns..<rows * columns))
        let left = added(was.minX, need: -now.minX, fade: fades.left, reach: -pushed.minX, side: columns)
        let top = added(was.minY, need: -now.minY, fade: fades.top, reach: -pushed.minY, side: rows)
        let right = added(width - was.maxX, need: now.maxX - width, fade: fades.right, reach: pushed.maxX - width, side: columns)
        let bottom = added(height - was.maxY, need: now.maxY - height, fade: fades.bottom, reach: pushed.maxY - height, side: rows)
        guard left + top + right + bottom > 0 else { return nil }
        // Half a pixel in from the edge is the last there was to draw from.
        let halfX = Float(0.5 * width / place.size.width), halfY = Float(0.5 * height / place.size.height)
        moves.withUnsafeMutableBufferPointer { moves in
            guard !moves.isEmpty else { return }
            for row in 0..<rows {
                for column in 0..<columns {
                    let index = (row * columns + column) * 2, x = Float(column) + 0.5, y = Float(row) + 0.5
                    guard moves[index] != 0 || moves[index + 1] != 0 else { continue }
                    moves[index] = min(max(x + moves[index], halfX), Float(columns) - halfX) - x
                    moves[index + 1] = min(max(y + moves[index + 1], halfY), Float(rows) - halfY) - y
                }
            }
        }
        var result = self
        result.columns += left + right
        result.rows += top + bottom
        let shift: (CGPoint) -> CGPoint = { CGPoint(x: $0.x + CGFloat(left), y: $0.y + CGFloat(top)) }
        result.face = face?.mapped(shift)
        if var body {
            body.bodies = body.bodies.map { $0.mapped(shift) }
            result.body = body
        }
        if !moves.isEmpty {
            /// What is left of an edge's move `past` cells beyond it.
            func share(_ past: Int, of fade: Int) -> Float {
                guard past > 0 else { return 1 }
                let part = min(1, Float(past) / Float(fade + 1))
                return 1 - part * part * (3 - 2 * part)
            }
            var values = [Float](repeating: 0, count: result.columns * result.rows * 2)
            for row in 0..<result.rows {
                let y = row - top, from = min(max(y, 0), rows - 1) * columns
                let down = share(-y, of: fades.top) * share(y - rows + 1, of: fades.bottom)
                guard down > 0 else { continue }
                for column in 0..<result.columns {
                    let x = column - left, source = (from + min(max(x, 0), columns - 1)) * 2
                    let kept = down * share(-x, of: fades.left) * share(x - columns + 1, of: fades.right)
                    values[(row * result.columns + column) * 2] = moves[source] * kept
                    values[(row * result.columns + column) * 2 + 1] = moves[source + 1] * kept
                }
            }
            let field = LiquifyField(columns: result.columns, rows: result.rows, values: values)
            result.brush = field.isStill ? nil : field
        }
        result.rebuild()
        var spot = place
        spot.size = CGSize(width: place.size.width * CGFloat(result.columns) / width, height: place.size.height * CGFloat(result.rows) / height)
        let center = CGPoint(x: CGFloat(result.columns) / 2 - CGFloat(left), y: CGFloat(result.rows) / 2 - CGFloat(top)).applying(cells)
        spot.origin = CGPoint(x: center.x - spot.size.width / 2, y: center.y - spot.size.height / 2)
        return (result, spot)
    }

    // MARK: The brush

    /// The brush's moves over `canvas`, two floats a pixel, in pixels: what a stroke goes on from. Nil when it has none.
    func brushMoves(over canvas: CGSize) -> [Float]? {
        guard let brush else { return nil }
        let width = Int(canvas.width), height = Int(canvas.height)
        let map = placed(over: canvas)
        let toCell = Self.six(map.inverted()), fromCell = Self.four(map)
        var moves = [Float](repeating: 0, count: width * height * 2)
        brush.values.withUnsafeBufferPointer { field in
            moves.withUnsafeMutableBufferPointer { out in
                warp_grid_spread(field.baseAddress, Int32(columns), Int32(rows), toCell, fromCell, out.baseAddress,
                                 Int32(width), Int32(height))
            }
        }
        return moves
    }

    /// Takes the brush's moves in `region` of `canvas` (whole pixels, two floats each, in pixels) into the field's cells
    /// there; the cells elsewhere keep theirs.
    mutating func takeBrushMoves(_ moves: [Float], region: CGRect, canvas: CGSize) {
        let width = Int(region.width), height = Int(region.height)
        guard width > 0, height > 0, moves.count == width * height * 2 else { return }
        let map = placed(over: canvas)
        let toPixel = Self.six(map), toCellMove = Self.four(map.inverted())
        var values = brush?.values ?? [Float](repeating: 0, count: columns * rows * 2)
        values.withUnsafeMutableBufferPointer { field in
            moves.withUnsafeBufferPointer { source in
                warp_grid_gather(field.baseAddress, Int32(columns), Int32(rows), toPixel, toCellMove, source.baseAddress,
                                 Int32(region.minX), Int32(region.minY), Int32(width), Int32(height))
            }
        }
        setBrush(LiquifyField(columns: columns, rows: rows, values: values))
    }

    static func six(_ t: CGAffineTransform) -> [Double] { [t.a, t.b, t.c, t.d, t.tx, t.ty].map { Double($0) } }
    static func four(_ t: CGAffineTransform) -> [Double] { [t.a, t.b, t.c, t.d].map { Double($0) } }
}

nonisolated extension BodyPose {
    func mapped(_ map: (CGPoint) -> CGPoint) -> BodyPose {
        BodyPose(joints: joints.mapValues(map), share: share)
    }
}

nonisolated extension LayerAdjustment {
    /// This adjustment as a layer placed by `transform` draws it: a liquify layer's field lies where the layer does.
    func placed(by transform: LayerTransform) -> LayerAdjustment {
        guard kind == .liquify, var settings = liquifySettings else { return self }
        settings.placement = settings.placement(transform)
        var result = self
        result.liquifySettings = settings
        return result
    }
}

extension ImageLayer {
    var drawnAdjustment: LayerAdjustment? { adjustment?.placed(by: transform) }
    var isLiquifyLayer: Bool { adjustment?.kind == .liquify }
}

nonisolated extension ProjectLayerRecord {
    var drawnAdjustment: LayerAdjustment? { adjustment?.placed(by: transform) }
}

nonisolated extension LayerAdjustment {
    /// A liquify layer's warp of `image`, which shows `region` of the document: each pixel drawn from where the field says.
    /// A moved pixel may come from outside a part of the picture, which then needs `samplingMargin` around it.
    func liquify(_ image: CGImage, region: CGRect?, document: CGSize?) throws -> CGImage {
        guard let settings = liquifySettings, let field = settings.drawn, image.width >= 2, image.height >= 2 else { return image }
        let width = image.width, height = image.height
        let region = region ?? CGRect(x: 0, y: 0, width: width, height: height)
        guard region.width > 0, region.height > 0 else { return image }
        let toDocument = CGAffineTransform(a: region.width / CGFloat(width), b: 0, c: 0, d: region.height / CGFloat(height),
                                           tx: region.minX, ty: region.minY)
        let cells = settings.placed(over: document ?? region.size), toPixels = toDocument.inverted()
        let toCell = LiquifyLayerSettings.six(toDocument.concatenating(cells.inverted()))
        let fromCell = LiquifyLayerSettings.four(cells.concatenating(toPixels))
        // Sampling is held to the canvas, whose edge pixels carry on past it rather than pulling clear ones in.
        var inside = CGRect(x: 0, y: 0, width: width, height: height)
        if let document {
            let canvas = CGRect(origin: .zero, size: document).applying(toPixels)
            let whole = inside.intersection(CGRect(x: (canvas.minX - 0.01).rounded(.up), y: (canvas.minY - 0.01).rounded(.up),
                                                   width: (canvas.width + 0.02).rounded(.down), height: (canvas.height + 0.02).rounded(.down)))
            if !whole.isNull, whole.width >= 1, whole.height >= 1 { inside = whole }
        }
        let moved = CGRect(x: 0, y: 0, width: field.columns, height: field.rows).applying(cells.concatenating(toPixels))
            .integral.intersection(inside)
        guard !moved.isNull, !moved.isEmpty else { return image }
        return try WarpPixels.rewrite(image) { source, destination, rowBytes, format in
            field.values.withUnsafeBufferPointer { values in
                warp_grid(source, destination, rowBytes, Int32(width), Int32(height), format, values.baseAddress,
                          Int32(field.columns), Int32(field.rows), toCell, fromCell,
                          Int32(inside.minX), Int32(inside.minY), Int32(inside.maxX) - 1, Int32(inside.maxY) - 1,
                          Int32(moved.minX), Int32(moved.minY), Int32(moved.maxX), Int32(moved.maxY))
            }
        }
    }
}

nonisolated extension LayerAdjustment {
    /// Whether there's something to open for this adjustment: a liquify layer has sliders only for the warps it holds.
    var opensEditor: Bool {
        kind.isEditable || kind == .liquify && (liquifySettings?.face != nil || liquifySettings?.body != nil)
    }

    /// The liquify layer's settings with the sliders of the panel that was setting them: its faces' or its bodies'. All
    /// at 0, the layer holds no warp of that kind, and the next time finds the faces or bodies anew.
    mutating func take(_ settings: FilterSettings, kind: FilterKind, faces: [FaceLandmarks], bodies: [BodyPose]) {
        guard var liquify = liquifySettings else { return }
        if kind == .faceLiquify {
            let adjustments = settings.faceLiquify.normalized.faces
            liquify.setFace(adjustments.allSatisfy { $0 == FaceAdjustments() } || adjustments.count != faces.count
                            ? nil : FaceWarp(faces: faces, adjustments: adjustments))
        } else {
            let adjustments = settings.bodyLiquify.normalized
            liquify.setBody(adjustments.isNeutral ? nil : BodyWarp(bodies: bodies, adjustments: adjustments))
        }
        liquifySettings = liquify
    }
}

extension EditorSession {
    /// Whether Face-Aware or Body Liquify would set the active liquify layer's own warp, of the picture under it.
    func canSetLiquifyLayer(_ kind: FilterKind) -> Bool {
        _ = showsBusy
        guard kind == .faceLiquify || kind == .bodyLiquify, let layer = activeLayer, layer.isLiquifyLayer, canEditLayers,
              selectedLayerIDs.count == 1, textDraft == nil, brushStroke == nil, pixelMove == nil,
              document?.effectiveVisibleIDs.contains(layer.id) == true else { return false }
        return true
    }

    /// The panel for a liquify layer's faces or bodies, opening on the picture under it (`beginAdjustmentEditing`):
    /// with the faces and sliders it holds, or what is found there now.
    func liquifyEdit(for original: LayerAdjustment, of record: ProjectLayerRecord, on layer: ImageLayer, kind: FilterKind,
                     canvas: CGSize) throws -> FilterEdit? {
        var layer = layer
        guard var liquify = original.liquifySettings, var image = layer.asset?.image else { return nil }
        liquify.placement = liquify.placement(record.transform)
        let toDocument = liquify.placed(over: canvas), toCells = toDocument.inverted()
        // The picture the panel works on keeps the Liquify brush's moves (and the other kind of warp): faces and bodies
        // are looked for where hand pushes left them, and the sliders reshape that picture.
        let sourceImage = image
        var beneath = liquify
        if kind == .faceLiquify { beneath.setFace(nil) } else { beneath.setBody(nil) }
        var baked = false
        var placed = original
        placed.liquifySettings = beneath
        if beneath.drawn != nil, let warped = try? placed.liquify(image, region: nil, document: canvas) {
            image = warped
            baked = beneath.brush != nil
            layer.asset = ImportedImage(image: warped, thumbnail: try PixelAdjust.thumbnail(of: warped), name: "Adjustment input")
        }
        // The layer draws the brush over the face or body warp: what the brush moves is looked for on the pushed
        // picture, and stored one brush move back where the warp applies; the outlines show where it now appears.
        let brush = baked ? liquify.brush : nil
        let moves = brush?.values ?? []
        func move(atCell point: CGPoint) -> (x: CGFloat, y: CGFloat) {
            guard let brush, moves.count == brush.columns * brush.rows * 2 else { return (0, 0) }
            var vx: Float = 0, vy: Float = 0
            moves.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                warp_grid_sample(base, Int32(brush.columns), Int32(brush.rows), Float(point.x), Float(point.y), &vx, &vy)
            }
            return (CGFloat(vx), CGFloat(vy))
        }
        /// A point seen on the pushed picture, where the warp is stored for it.
        func storedCell(fromVisual point: CGPoint) -> CGPoint {
            let cell = point.applying(toCells)
            let shift = move(atCell: cell)
            return CGPoint(x: cell.x + shift.x, y: cell.y + shift.y)
        }
        /// Where a stored warp point shows now, with the brush over it.
        func shownPoint(fromCell cell: CGPoint) -> CGPoint {
            var visual = cell
            for _ in 0..<2 {
                let shift = move(atCell: visual)
                visual = CGPoint(x: cell.x - shift.x, y: cell.y - shift.y)
            }
            return visual.applying(toDocument)
        }
        var settings = FilterSettings()
        var faces: [FaceLandmarks] = [], bodies: [BodyPose] = []
        var shownFaces: [FaceLandmarks] = [], shownBodies: [BodyPose] = []
        if kind == .faceLiquify {
            if let stored = liquify.face, brush == nil {
                faces = stored.faces
                settings.faceLiquify.faces = stored.adjustments
                shownFaces = faces.map { $0.mapped { shownPoint(fromCell: $0) } }
            } else {
                var found = try FaceLiquify.detect(in: image)
                var onSource = false
                // A push strong enough to hide the face from the detector still opens on the faces it had before it.
                if found.isEmpty, baked, image !== sourceImage {
                    found = try FaceLiquify.detect(in: sourceImage)
                    onSource = !found.isEmpty
                }
                if found.isEmpty, let stored = liquify.face {
                    faces = stored.faces
                    settings.faceLiquify.faces = stored.adjustments
                    shownFaces = faces.map { $0.mapped { shownPoint(fromCell: $0) } }
                } else {
                    guard !found.isEmpty else {
                        brushError = String(localized: "No face found under this layer. The faces in the picture below should be large enough to see clearly, and not turned far away.")
                        return nil
                    }
                    if onSource {
                        faces = found.map { $0.mapped { $0.applying(toCells) } }
                        shownFaces = faces.map { $0.mapped { shownPoint(fromCell: $0) } }
                    } else {
                        shownFaces = found
                        faces = found.map { $0.mapped { storedCell(fromVisual: $0) } }
                    }
                    if let stored = liquify.face {
                        var fitted = FaceLiquifySettings(faces: stored.adjustments.count)
                        fitted.faces = stored.adjustments
                        settings.faceLiquify = fitted.fitted(to: faces.count)
                    } else {
                        settings.faceLiquify = FaceLiquifySettings(faces: faces.count)
                    }
                }
            }
        } else {
            if let stored = liquify.body, brush == nil {
                bodies = stored.bodies
                settings.bodyLiquify = stored.adjustments
                shownBodies = bodies.map { $0.mapped { shownPoint(fromCell: $0) } }
            } else {
                var found = try BodyLiquify.detect(in: image)
                var onSource = false
                if found.isEmpty, baked, image !== sourceImage {
                    found = try BodyLiquify.detect(in: sourceImage)
                    onSource = !found.isEmpty
                }
                if found.isEmpty, let stored = liquify.body {
                    bodies = stored.bodies
                    settings.bodyLiquify = stored.adjustments
                    shownBodies = bodies.map { $0.mapped { shownPoint(fromCell: $0) } }
                } else {
                    guard !found.isEmpty else {
                        brushError = String(localized: "No body found under this layer. The person in the picture below should show at least their shoulders or hips clearly.")
                        return nil
                    }
                    if onSource {
                        bodies = found.map { $0.mapped { $0.applying(toCells) } }
                        shownBodies = bodies.map { $0.mapped { shownPoint(fromCell: $0) } }
                    } else {
                        shownBodies = found
                        bodies = found.map { $0.mapped { storedCell(fromVisual: $0) } }
                    }
                    settings.bodyLiquify = liquify.body?.adjustments ?? BodyAdjustments()
                }
            }
        }
        let edit = try FilterEdit(kind: kind, layer: layer, selection: nil, settings: settings)
        edit.liquifyFaces = faces
        edit.liquifyBodies = bodies
        // The panel and the canvas's outlines work on the picture's own pixels.
        edit.faces = shownFaces
        edit.bodies = shownBodies
        return edit
    }
}

/// The pixels a warp reads and writes, in the layouts the C warps take.
nonisolated enum WarpPixels {
    /// A copy of `image` that `warp` has redrawn parts of: it is given the image's bytes, the copy's to write, the bytes a
    /// row and which layout they're in (`warp_field_8`, `_16` or `_half`). 8- and 16-bit and HDR pixels stay as they are.
    static func rewrite(_ image: CGImage, _ warp: (UnsafeRawPointer, UnsafeMutableRawPointer, Int, Int32) -> Void) throws -> CGImage {
        let width = image.width, height = image.height
        let float = image.bitmapInfo.contains(.floatComponents)
        let littleSixteen = image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little
        var source = image
        let format: Int32
        if image.bitsPerComponent == 8, image.bitsPerPixel == 32, !float {
            format = Int32(warp_field_8)
        } else if image.bitsPerComponent == 16, image.bitsPerPixel == 64, littleSixteen {
            format = Int32(float ? warp_field_half : warp_field_16)
        } else if image.bitsPerComponent == 16 {
            // Another 16-bit layout: put into the one a 16-bit layer uses.
            guard let drawn = try DeepLayer.canonical(image).makeImage() else { throw ExportError.render }
            source = drawn
            format = Int32(warp_field_16)
        } else {
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
            guard let drawn = context.makeImage() else { throw ExportError.render }
            source = drawn
            format = Int32(warp_field_8)
        }
        let rowBytes = source.bytesPerRow
        guard let provided = source.dataProvider?.data, let bytes = CFDataGetBytePtr(provided),
              CFDataGetLength(provided) >= rowBytes * height else { throw ExportError.render }
        let output = NSMutableData(bytes: bytes, length: rowBytes * height)
        // Held to the end of the call: optimized, Swift may let go of it right after its last use, its bytes.
        withExtendedLifetime(provided) { warp(bytes, output.mutableBytes, rowBytes, format) }
        guard let provider = CGDataProvider(data: output),
              let result = CGImage(width: width, height: height, bitsPerComponent: source.bitsPerComponent,
                                   bitsPerPixel: source.bitsPerPixel, bytesPerRow: rowBytes,
                                   space: source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: source.bitmapInfo,
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ExportError.render }
        return result
    }
}

/// Show Mesh on a Liquify layer: the grid bent by the layer's whole warp (face, body and brush moves), whether or not a
/// brush session is still running.
@MainActor extension LiquifyLayerSettings {
    /// The mesh bent by every move the layer holds: its brush, face and body warps.
    func mesh(over canvas: CGSize) -> (columns: Int, rows: Int, points: [CGPoint])? {
        Self.mesh(of: drawn, placed: placed(over: canvas), over: canvas)
    }

    /// The mesh bent by the brush's moves alone, to tell what a stroke still on the GPU adds to `mesh(over:)`.
    func brushMesh(over canvas: CGSize) -> (columns: Int, rows: Int, points: [CGPoint])? {
        Self.mesh(of: brush, placed: placed(over: canvas), over: canvas)
    }

    private static func mesh(of field: LiquifyField?, placed cells: CGAffineTransform, over canvas: CGSize)
        -> (columns: Int, rows: Int, points: [CGPoint])? {
        guard let field, canvas.width > 1, canvas.height > 1 else { return nil }
        let width = Int(canvas.width), height = Int(canvas.height)
        let (step, columns, rows) = LiquifySession.meshGrid(canvas)
        let toCell = cells.inverted()
        let values = field.values
        guard values.count == field.columns * field.rows * 2 else { return nil }
        var points: [CGPoint] = []
        points.reserveCapacity(columns * rows)
        values.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for row in 0..<rows {
                for column in 0..<columns {
                    let point = CGPoint(x: CGFloat(min(column * step, width - 1)), y: CGFloat(min(row * step, height - 1)))
                    let cell = point.applying(toCell)
                    var vx: Float = 0, vy: Float = 0
                    warp_grid_sample(base, Int32(field.columns), Int32(field.rows), Float(cell.x), Float(cell.y), &vx, &vy)
                    let dx = cells.a * CGFloat(vx) + cells.c * CGFloat(vy)
                    let dy = cells.b * CGFloat(vx) + cells.d * CGFloat(vy)
                    points.append(CGPoint(x: point.x - dx, y: point.y - dy))
                }
            }
        }
        return (columns, rows, points)
    }
}
