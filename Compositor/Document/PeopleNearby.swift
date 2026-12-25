import CoreGraphics

/// People who are small in a picture. Vision, and Google's model too, look at a picture as a whole and at a size of their own,
/// where a face in a row of a dozen is a few pixels wide. So whoever they pass over is looked at again close up, and what is
/// found there is laid over the rest.
nonisolated struct PeopleNearby: Sendable {
    /// A part of the picture to look at, in its pixels, round one of the faces or several beside one another.
    struct Part: Sendable {
        var area: CGRect
        /// The width of the smallest face in it.
        var face: CGFloat
    }
    let whole: CGRect

    init(_ image: CGImage) { whole = CGRect(x: 0, y: 0, width: image.width, height: image.height) }

    /// Where someone is by their `face`: from above the hair to the knees, or with the `legs` to the feet, and as far to both
    /// sides as their arms are likely to reach.
    func body(under face: CGRect, legs: Bool = false) -> Part {
        Part(area: CGRect(x: face.midX - face.width * 3, y: face.midY - face.width * 1.4, width: face.width * 6, height: face.width * (legs ? 12 : 7))
            .intersection(whole).integral, face: face.width)
    }

    /// The parts to look at for all of `faces`. Neighbors share one as long as it isn't too large to see them well in. Leaves out
    /// what would be nearly all of the picture again.
    func parts(round faces: [CGRect], legs: Bool = false) -> [Part] {
        var parts: [Part] = []
        for part in faces.map({ body(under: $0, legs: legs) }).sorted(by: { $0.area.minX < $1.area.minX }) {
            if let last = parts.last {
                let both = Part(area: last.area.union(part.area), face: min(last.face, part.face))
                if max(both.area.width, both.area.height) <= both.face * (legs ? 12 : 10) { parts[parts.count - 1] = both; continue }
            }
            parts.append(part)
        }
        return parts.filter { $0.area.width >= 32 && $0.area.height >= 32 && $0.area.width * $0.area.height < whole.width * whole.height * 0.8 }
    }

    /// Where `part` lies on a plane of the picture, `width` × `height`, and how much what is found in it counts along each side:
    /// wholly, and running out over half a face toward its ends, where it cuts someone off; not at the picture's own edges.
    func place(_ part: Part, width: Int, height: Int) -> (x0: Int, y0: Int, across: [Float], down: [Float]) {
        func side(_ low: CGFloat, _ high: CGFloat, _ end: CGFloat, _ count: Int) -> (start: Int, shares: [Float]) {
            let factor = CGFloat(count) / end, start = Int((low * factor).rounded()), length = max(0, min(count, Int((high * factor).rounded())) - start)
            return (start, (0..<length).map { i in
                let at = (CGFloat(start + i) + 0.5) / factor, room = part.face / 2
                return FaceMasks.smooth(Float(min(low <= 0 ? room : at - low, high >= end ? room : high - at)), 0, Float(room))
            })
        }
        let across = side(part.area.minX, part.area.maxX, whole.width, width), down = side(part.area.minY, part.area.maxY, whole.height, height)
        return (across.start, down.start, across.shares, down.shares)
    }

    /// `found`, a mask of `part`, over `plane`, one of the whole picture: the more of the two everywhere. `most`: how much of it
    /// may be laid over the level a place has, all of it if not given.
    func lay(_ found: MaskPlane, of part: Part, over plane: inout MaskPlane, most: (_ level: UInt8, _ place: CGPoint) -> Float = { _, _ in 1 }) throws {
        let place = place(part, width: plane.width, height: plane.height), w = place.across.count, h = place.down.count
        guard w > 0, h > 0 else { return }
        let own = found.width == w && found.height == h ? found : try FaceMasks.plane(of: found.image(width: found.width, height: found.height), width: w, height: h)
        let factor = whole.width / CGFloat(plane.width)
        for y in 0..<h { for x in 0..<w {
            let i = (place.y0 + y) * plane.width + place.x0 + x, there = plane.data[i], new = Float(own.data[y * w + x]) * place.across[x] * place.down[y]
            guard new > Float(there) else { continue }
            let share = most(there, CGPoint(x: (CGFloat(place.x0 + x) + 0.5) * factor, y: (CGFloat(place.y0 + y) + 0.5) * factor))
            plane.data[i] = max(there, UInt8(min(new, share * 255)))
        } }
    }
}

nonisolated extension PeopleSegments {
    /// The same with everyone looked for again close up whose own face's skin was hardly seen. `faces`: those of all the people, in
    /// the pixels of `image`; one in leaves or on a chair's back has no skin close up either. And so with the hands and arms of
    /// the others where the finder was only half sure of them, as it can be of two clasped: close up they are skin, or aren't.
    func nearer(to faces: [CGRect], in image: CGImage, find: PeopleEvidence.Finder) throws -> PeopleSegments {
        guard planes[.skin] != nil, !faces.isEmpty else { return self }
        let nearby = PeopleNearby(image), seen = faces.filter { sees($0, in: image) }
        let parts = nearby.parts(round: faces.filter { !sees($0, in: image) }), others = try doubtful(seen, nearby)
        guard !parts.isEmpty || !others.isEmpty else { return self }
        var result = planes
        for (index, found) in try FaceMasks.inParallel(parts + others.map(\.part), { image.cropping(to: $0.area).flatMap(find) }).enumerated() {
            let other = index < parts.count ? nil : others[index - parts.count]
            for (kind, own) in found?.planes ?? [:] where other == nil || kind == .skin || kind == .hair && other!.isBald {
                guard var plane = result.removeValue(forKey: kind) else { continue }
                if let other {
                    // Skin only where there was a doubt, and not on a face, which was seen well enough; and that head's hair.
                    try nearby.lay(own, of: other.part, over: &plane) { level, place in
                        guard kind == .skin else { return 1 - FaceMasks.smooth(Float(hypot(place.x - other.face.midX, place.y - other.face.midY) / other.face.width), 1.6, 2.4) }
                        return level < 12 ? 0 : FaceMasks.smooth(Float(level), 12, 50) * Self.apart(from: seen, place)
                    }
                } else { try nearby.lay(own, of: parts[index], over: &plane) }
                result[kind] = plane
            }
        }
        return PeopleSegments(planes: result)
    }

    /// `stray`, the pieces of `first`'s skin that only passed for it, without those that are mostly skin after all, looked at close up.
    func confirmed(_ stray: MaskPlane?, since first: PeopleSegments) throws -> MaskPlane? {
        guard var left = stray, let now = try cells(.skin)?.plane, let then = try first.cells(.skin), now.data.count == left.data.count, now.data != then.plane.data else { return stray }
        let w = left.width, h = left.height
        var seen = [Bool](repeating: false, count: w * h)
        for start in 0..<w * h where left.data[start] > 0 && !seen[start] {
            var piece = [start], next = 0
            seen[start] = true
            while next < piece.count {
                let i = piece[next], x = i % w
                next += 1
                for near in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, max(i - w, x), min(i + w, (h - 1) * w + x)] where left.data[near] > 0 && !seen[near] {
                    seen[near] = true
                    piece.append(near)
                }
            }
            let sure = piece.filter(then.isIn)
            if sure.count(where: { Int(now.data[$0]) - Int(then.plane.data[$0]) > 40 }) * 2 > sure.count { for i in piece { left.data[i] = 0 } }
        }
        return left.isEmpty ? nil : left
    }

    /// Whether the skin of a face, a box in `image`, was seen at all: a third of the box, as eyes, lips, hair and glasses are none.
    func sees(_ face: CGRect, in image: CGImage) -> Bool {
        share(of: .skin, in: face, over: (image.width, image.height, 1)) > 1.0 / 3
    }

    /// Whether enough of a face's box in `image` is skin for it to be someone's: what passes for a face in leaves has none.
    func isFace(_ face: CGRect, in image: CGImage) -> Bool {
        share(of: .skin, in: face, over: (image.width, image.height, 1)) > 0.15
    }

    /// 0 on one of `faces`, chin and beard and all, going over to 1 round it.
    private static func apart(from faces: [CGRect], _ place: CGPoint) -> Float {
        faces.reduce(1) { min($0, FaceMasks.smooth(Float(hypot((place.x - $1.midX) / $1.width, (place.y - $1.midY) / $1.height) * 2), 1.1, 1.5)) }
    }

    /// Someone whose face was seen and who is looked at again: `isBald`, for hair, as the head has none.
    private struct Doubt { var face: CGRect, part: PeopleNearby.Part, isBald: Bool }

    /// Those of `faces` that are small and have something on the body under them, larger than an edge, that is neither skin nor
    /// none, or, smaller yet, no hair.
    private func doubtful(_ faces: [CGRect], _ nearby: PeopleNearby) throws -> [Doubt] {
        let whole = nearby.whole, longest = max(whole.width, whole.height), small = faces.filter { $0.width * 6 < longest }
        guard faces.count > 1, !small.isEmpty, let cells = try cells(.skin)?.plane else { return [] }
        let factor = CGFloat(cells.width) / whole.width
        return small.compactMap { box in
            let part = nearby.body(under: box), area = part.area.applying(CGAffineTransform(scaleX: factor, y: factor)), face = part.face * factor, reach = max(1, Int(face / 12))
            let isBald = box.width * 12 < longest && share(of: .hair, in: box.insetBy(dx: -box.width * 0.3, dy: -box.height * 0.5), over: (Int(whole.width), Int(whole.height), 1)) < 0.03
            let columns = max(reach, Int(area.minX))..<max(reach, min(cells.width - reach, Int(area.maxX)))
            var doubt = 0
            for y in max(reach, Int(area.minY))..<max(reach, min(cells.height - reach, Int(area.maxY))) {
                for x in columns where (30...170).contains(cells.data[y * cells.width + x]) {
                    let isBroad = (-reach...reach).allSatisfy { dy in (-reach...reach).allSatisfy { dx in (25...190).contains(cells.data[(y + dy) * cells.width + x + dx]) } }
                    if isBroad, Self.apart(from: faces, CGPoint(x: (CGFloat(x) + 0.5) / factor, y: (CGFloat(y) + 0.5) / factor)) == 1 { doubt += 1 }
                }
            }
            return isBald || CGFloat(doubt) > face * face * 0.03 ? Doubt(face: box, part: part, isBald: isBald) : nil
        }
    }
}
