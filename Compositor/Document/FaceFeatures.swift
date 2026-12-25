import CoreGraphics
import Foundation

/// The lips and the eyes of one face put together from two accounts of them. The landmarks' outlines are sharp, but they are
/// those of the face Vision expects: on a turned face, in a beard or under a lock of hair they lie beside what shows. Its
/// parts of a face (`FaceSegments`) are coarse, two hundred across it, but tell what is there and what isn't. The outlines
/// hold where the parts agree with them, and what the parts are sure of is added where the outlines leave it out.
nonisolated struct FaceFeatures {
    private let parts: FaceSegments
    /// How much larger the working picture is than one place of the parts, across and down, and where the first one begins.
    private let side: CGSize, start: CGPoint

    /// `factor`: the working picture's size over that of the one the parts were found in. Nil where they tell nothing, as of a
    /// face small and out of focus, nearly all of which has no label.
    init?(_ parts: FaceSegments, factor: CGFloat) {
        guard parts.labels.count(where: { $0 == FaceSegments.Label.background.rawValue }) * 5 < parts.labels.count * 4 else { return nil }
        self.parts = parts
        side = CGSize(width: parts.box.width * factor / CGFloat(parts.width), height: parts.box.height * factor / CGFloat(parts.height))
        start = CGPoint(x: parts.box.minX * factor, y: parts.box.minY * factor)
    }

    /// Whether the parts see this face too, whatever else is or isn't found on it: its lips lie on the landmarks'.
    func agrees(with face: FaceLandmarks) -> Bool {
        let lips = face.outerLips, places = pieces(of: [.lips]) { _, _ in true }.flatMap { $0 }
        guard let x0 = lips.map(\.x).min(), let x1 = lips.map(\.x).max(), let y0 = lips.map(\.y).min(), let y1 = lips.map(\.y).max(), places.count > 60 else { return false }
        let box = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        return places.count { box.contains(middle(of: $0)) } * 2 > places.count
    }

    /// `lips`, a mask of the working picture by the landmarks, put right for this face, whose places `owns` tells.
    /// `isShaded`: with dark glasses on, which mislead the parts as a whole: they count then only where they agree.
    /// `beard`: how much of a beard a finder with an eye for single hairs sees at a place, nil without one. Where it sees next to
    /// none, and the parts have not even half of the lips, what they take for a beard, as they do lips in its shadow, stays.
    func correct(lips: inout MaskPlane, _ face: FaceLandmarks, isShaded: Bool, beard: (Int, Int) -> Float? = { _, _ in nil }, owns: (Int, Int) -> Bool) throws {
        guard let places = pieces(of: [.lips], about: face.outerLips, owns) else { return }
        // An opening between the lips stays out; where they are shut the landmarks' line between them is of no use.
        let xs = face.innerLips.map(\.x), ys = face.innerLips.map(\.y)
        let isOpen = xs.count >= 4 && (ys.max()! - ys.min()!) > (xs.max()! - xs.min()!) * 0.1
        try correct(&lips, places, about: face.outerLips, less: isOpen ? face.innerLips : [], onlyWhereAgreed: isShaded, beard: beard, owns: owns)
    }

    /// The same for `eyes`, each by itself: one eye may be shut, or hidden behind the nose.
    func correct(eyes: inout MaskPlane, _ face: FaceLandmarks, owns: (Int, Int) -> Bool) throws {
        func mean(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(max(1, p.count)), y: p.map(\.y).reduce(0, +) / CGFloat(max(1, p.count))) }
        for (eye, other) in [(face.leftEye, face.rightEye), (face.rightEye, face.leftEye)] {
            let own = mean(eye), others = mean(other)
            func isOwn(_ x: Int, _ y: Int) -> Bool {
                let dx = CGFloat(x), dy = CGFloat(y)
                return hypot(dx - own.x, dy - own.y) <= hypot(dx - others.x, dy - others.y) && owns(x, y)
            }
            guard var places = pieces(of: [.rightEyeWhite, .leftEyeWhite, .rightIris, .leftIris], about: eye, isOwn) else { continue }
            // Under a lowered lid the parts may see the white's lower rim, with next to nothing of the iris: shut, as the landmarks say.
            let irises = places.count { parts.labels[$0] == FaceSegments.Label.rightIris.rawValue || parts.labels[$0] == FaceSegments.Label.leftIris.rawValue }
            let box = rows(about: eye, places, in: eyes)
            let isShut = !box.rows.contains { y in box.columns.contains { eyes.data[y * eyes.width + $0] > 127 && isOwn($0, y) } }
            if isShut, irises * 5 < places.count { places = [] }
            try correct(&eyes, places, about: eye, less: [], onlyWhereAgreed: false, owns: isOwn)
        }
    }

    /// Where its brows are, a point in the working picture for each place of them that `owns` has.
    func brows(owns: (Int, Int) -> Bool) -> [CGPoint] { pieces(of: [.rightBrow, .leftBrow], owns).flatMap { $0 }.map(middle) }

    /// The middle of a place, in the working picture.
    private func middle(of place: Int) -> CGPoint {
        CGPoint(x: start.x + (CGFloat(place % parts.width) + 0.5) * side.width, y: start.y + (CGFloat(place / parts.width) + 0.5) * side.height)
    }

    /// The places with one of `labels` that belong to what `outline` goes round, in its reach. Nil where there are some and all
    /// lie elsewhere, on an ear or a chin: they are no judge of the outline then.
    private func pieces(of labels: [FaceSegments.Label], about outline: [CGPoint], _ owns: (Int, Int) -> Bool) -> [Int]? {
        let found = pieces(of: labels, owns)
        guard !found.isEmpty, let left = outline.map(\.x).min(), let right = outline.map(\.x).max(), let top = outline.map(\.y).min(), let bottom = outline.map(\.y).max() else { return [] }
        let reach = max(right - left, bottom - top) * 0.9, near = found.filter { piece in
            let points = piece.map(middle), count = CGFloat(piece.count)
            return hypot(points.map(\.x).reduce(0, +) / count - (left + right) / 2, points.map(\.y).reduce(0, +) / count - (top + bottom) / 2) < reach
        }
        return near.isEmpty ? nil : near.flatMap { $0 }
    }

    /// The pieces the places with one of `labels` make up that `owns` has, without the stray ones: those under a quarter of the
    /// largest.
    private func pieces(of labels: [FaceSegments.Label], _ owns: (Int, Int) -> Bool) -> [[Int]] {
        let wanted = Set(labels.map(\.rawValue)), width = parts.width, height = parts.height
        var open = parts.labels.indices.map { i -> Bool in
            guard wanted.contains(parts.labels[i]) else { return false }
            let place = middle(of: i)
            return owns(Int(place.x), Int(place.y))
        }
        var found: [[Int]] = []
        for first in open.indices where open[first] {
            var piece = [first], head = 0
            open[first] = false
            while head < piece.count {
                let i = piece[head], x = i % width, y = i / width
                head += 1
                for next in [x > 0 ? i - 1 : i, x < width - 1 ? i + 1 : i, y > 0 ? i - width : i, y < height - 1 ? i + width : i] where open[next] {
                    open[next] = false
                    piece.append(next)
                }
            }
            found.append(piece)
        }
        let most = found.map(\.count).max() ?? 0
        return found.filter { $0.count * 4 > most }
    }

    /// The part of the working picture that holds `outline` and `places`, with room for their soft edges.
    private func rows(about outline: [CGPoint], _ places: [Int], in plane: MaskPlane) -> (columns: Range<Int>, rows: Range<Int>) {
        let points = outline + places.map(middle), room = max(side.width, side.height) * 6 + 4
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(), let top = points.map(\.y).min(), let bottom = points.map(\.y).max() else { return (0..<0, 0..<0) }
        return (FaceMasks.span(left - room, right + room, limit: plane.width), FaceMasks.span(top - room, bottom + room, limit: plane.height))
    }

    /// `plane` kept about `places`, softly given up away from them, and filled in well inside them, but for the outline `less`.
    private func correct(_ plane: inout MaskPlane, _ places: [Int], about outline: [CGPoint], less: [CGPoint], onlyWhereAgreed: Bool,
                         beard: (Int, Int) -> Float? = { _, _ in nil }, owns: (Int, Int) -> Bool) throws {
        let area = rows(about: outline, places, in: plane), w = area.columns.count, h = area.rows.count
        guard w > 1, h > 1 else { return }
        var flat = [Float](repeating: 0, count: parts.labels.count)
        for i in places { flat[i] = 1 }
        let near = FaceMasks.blurredFloat(flat, width: parts.width, height: parts.height, sigma: 1), far = FaceMasks.blurredFloat(flat, width: parts.width, height: parts.height, sigma: 2.5)
        let hairy = FaceMasks.blurredFloat(parts.labels.map { $0 == FaceSegments.Label.beard.rawValue ? 1 : 0 }, width: parts.width, height: parts.height, sigma: 1)
        let hole = less.count < 3 ? nil : try MaskPlane.polygon(less.map { CGPoint(x: $0.x - CGFloat(area.columns.lowerBound), y: $0.y - CGFloat(area.rows.lowerBound)) }, width: w, height: h)
            .blurred(sigma: max(0.6, Double(side.width) * 0.8))
        var inner = [Float](repeating: 0, count: w * h), outer = inner, bare = inner, isOwn = [Bool](repeating: false, count: w * h)
        var both = 0, either = 0
        for y in 0..<h { for x in 0..<w where owns(area.columns.lowerBound + x, area.rows.lowerBound + y) {
            let i = y * w + x, px = area.columns.lowerBound + x, py = area.rows.lowerBound + y
            isOwn[i] = true
            // Between the middles of four places.
            let u = (CGFloat(px) + 0.5 - start.x) / side.width - 0.5, v = (CGFloat(py) + 0.5 - start.y) / side.height - 0.5
            let column = Int(u.rounded(.down)), row = Int(v.rounded(.down)), s = Float(u) - Float(column), t = Float(v) - Float(row)
            func value(_ field: [Float], _ x: Int, _ y: Int) -> Float { x >= 0 && y >= 0 && x < parts.width && y < parts.height ? field[y * parts.width + x] : 0 }
            func between(_ field: [Float]) -> Float {
                (value(field, column, row) * (1 - s) + value(field, column + 1, row) * s) * (1 - t) + (value(field, column, row + 1) * (1 - s) + value(field, column + 1, row + 1) * s) * t
            }
            inner[i] = between(near)
            outer[i] = between(far)
            if plane.data[py * plane.width + px] > 0, let beard = beard(px, py) { bare[i] = FaceMasks.smooth(between(hairy), 0.1, 0.5) * (1 - FaceMasks.smooth(beard, 0.2, 0.5)) }
            let isIn = plane.data[py * plane.width + px] > 127 || (hole?.data[i] ?? 0) > 127, isPart = inner[i] > 0.5
            if isIn && isPart { both += 1 }
            if isIn || isPart { either += 1 }
        } }
        let agreement = Float(both) / Float(max(1, either)), trust = FaceMasks.smooth(agreement, 0.35, 0.6)
        if onlyWhereAgreed, agreement < 0.35 { return }
        // Where the two are much of one mind the outline has the finer edge; where they aren't, the parts have the place.
        let low = 0.3 + 0.32 * trust, high = 0.7 + 0.27 * trust
        for y in 0..<h { for x in 0..<w where isOwn[y * w + x] {
            let i = y * w + x, at = (area.rows.lowerBound + y) * plane.width + area.columns.lowerBound + x
            let own = Float(plane.data[at]) * max(FaceMasks.smooth(outer[i], 0.03, 0.22), bare[i] * (1 - trust))
            let sure = FaceMasks.smooth(inner[i], low, high) * Float(255 - Int(hole?.data[i] ?? 0) )
            plane.data[at] = UInt8(max(own, sure))
        } }
    }
}
