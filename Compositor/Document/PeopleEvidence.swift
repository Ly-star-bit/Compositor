import CoreGraphics
import Vision

/// Whether what `PeopleSegments` found is really someone's. It knows people and nothing else, so all it is shown has to be
/// some part of them: a cookie, a penguin's breast or a trunk out of focus comes out as skin, as surely as a cheek does.
nonisolated enum PeopleEvidence {
    /// The finder of `PeopleSegments`, as it is asked again here.
    typealias Finder = @Sendable (CGImage) -> PeopleSegments?

    /// Whether `found`, in a picture without a face that has skin, is a person's all the same.
    static func isSomeones(_ found: PeopleSegments, in image: CGImage, showsPeople: (CGImage) -> Bool, find: Finder) throws -> Bool {
        guard [PeopleSegments.Part.skin, .hair].contains(where: { found.planes[$0]?.data.contains { $0 > 127 } == true }) else { return false }
        return try showsPeople(image) || stands(found, in: image, find: find)
    }

    /// Whether someone is plainly in `image`: a body or its upper half, a hand, or people as what the picture shows.
    static func showsPeople(_ image: CGImage) -> Bool {
        let whole = VNDetectHumanRectanglesRequest(), upper = VNDetectHumanRectanglesRequest(), hands = VNDetectHumanHandPoseRequest(), subject = VNClassifyImageRequest()
        whole.upperBodyOnly = false
        upper.upperBodyOnly = true
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        for request in [whole, upper, subject, hands] as [VNRequest] { try? handler.perform([request]) }
        return !(whole.results ?? []).isEmpty || !(upper.results ?? []).isEmpty || !(hands.results ?? []).isEmpty
            || (subject.results ?? []).contains { $0.identifier == "people" && $0.confidence > 0.3 }
    }

    /// Whether the finder stands by what it found in `image`, shown the picture again set in a wide gray frame, a quarter the
    /// size, upside down and without its color. A hand or the back of a head close up, which nothing else tells for one, is
    /// found again each time or nearly; what only looked like skin, a petal or a bowling pin, is something else at least once.
    static func stands(_ found: PeopleSegments, in image: CGImage, find: Finder) throws -> Bool {
        guard let skin = try found.cells(.skin), let hair = try found.cells(.hair) else { return false }
        let part = skin.covered >= hair.covered ? (PeopleSegments.Part.skin, skin) : (.hair, hair)
        let shares = try FaceMasks.inParallel(Look.allCases.filter { $0 != .mirrored }) { look in
            try again(part.0, part.1, of: image, look, side: 1000, find: find).map { cells in
                Double(cells.count { $0 }) / Double(max(1, cells.count))
            } ?? 0
        }
        return shares.reduce(0, +) > 3
    }

    /// The pieces of `skin`, the finder's in `image`, that it doesn't find again in the picture's mirror image: a chair's
    /// leg, a sleeve, a cup. White over them, a cell each `cellSide`; nil when there are none. Nothing of the kind is safe to
    /// say of hair, which it can miss in the mirror by the headful.
    static func strayPieces(of found: PeopleSegments, in image: CGImage, find: Finder) throws -> MaskPlane? {
        guard let skin = try found.cells(.skin), let mirrored = try mirrorCells(skin, of: image, find: find) else { return nil }
        let w = skin.plane.width, h = skin.plane.height
        var seen = [Bool](repeating: false, count: w * h), stray = MaskPlane(width: w, height: h), rest = stray
        for start in 0..<w * h where skin.isIn(start) && !seen[start] {
            var piece = [start], head = 0
            seen[start] = true
            while head < piece.count {
                let i = piece[head], x = i % w, y = i / w
                head += 1
                for next in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, y > 0 ? i - w : i, y < h - 1 ? i + w : i] where !seen[next] && skin.isIn(next) {
                    seen[next] = true
                    piece.append(next)
                }
            }
            let isStray = piece.count { mirrored[$0] } * 10 < piece.count
            for i in piece { if isStray { stray.data[i] = 255 } else { rest.data[i] = 255 } }
        }
        return stray.isEmpty ? nil : stray.grown(by: 2).subtracting(rest.grown(by: 1))
    }

    /// The ways the picture is shown to the finder again.
    private enum Look: CaseIterable { case framed, small, turned, gray, mirrored }

    /// For each cell of `skin`, whether it is skin in the mirror image too; nil where nothing could be asked.
    private static func mirrorCells(_ skin: PeopleSegments.Cells, of image: CGImage, find: Finder) throws -> [Bool]? {
        guard skin.covered > 0, let places = try again(.skin, skin, of: image, .mirrored, side: 1280, least: 64, find: find) else { return nil }
        var result = [Bool](repeating: false, count: skin.plane.data.count), next = 0
        for i in result.indices where skin.isIn(i) { result[i] = places[next]; next += 1 }
        return result
    }

    /// Whether each covered cell of `part`, in their order, is that part again in `image` shown as `look` has it, on a copy no
    /// more than `side` pixels across; `least`, how much of it.
    private static func again(_ part: PeopleSegments.Part, _ cells: PeopleSegments.Cells, of image: CGImage, _ look: Look, side: Int, least: UInt8 = 128, find: Finder) throws -> [Bool]? {
        let size = FaceMasks.workingSize(image, side: look == .small ? side / 4 : side), picture = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let page = look == .framed ? CGSize(width: size.width * 2, height: size.height * 2) : picture.size
        let way: CGAffineTransform = switch look {
        case .framed: CGAffineTransform(translationX: picture.width / 2, y: picture.height / 2)
        case .turned: CGAffineTransform(translationX: picture.width, y: picture.height).rotated(by: .pi)
        case .mirrored: CGAffineTransform(translationX: picture.width, y: 0).scaledBy(x: -1, y: 1)
        case .small, .gray: .identity
        }
        let context = try BrushRaster.context(width: Int(page.width), height: Int(page.height), mask: false)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(origin: .zero, size: page))
        context.saveGState()
        context.concatenate(way)
        // Smoothly, as the finder is shown the picture itself.
        context.interpolationQuality = .high
        context.translateBy(x: 0, y: picture.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: picture)
        context.restoreGState()
        if look == .gray {
            context.setBlendMode(.saturation)
            context.fill(picture)
        }
        guard let shown = context.makeImage(), let plane = find(shown)?.planes[part] else { return nil }
        let w = cells.plane.width, h = cells.plane.height
        return (0..<w * h).filter(cells.isIn).map { i in
            let place = CGPoint(x: (CGFloat(i % w) + 0.5) / CGFloat(w) * picture.width, y: (CGFloat(i / w) + 0.5) / CGFloat(h) * picture.height).applying(way)
            let x = Int(place.x / page.width * CGFloat(plane.width)), y = Int(place.y / page.height * CGFloat(plane.height))
            return plane.data[min(plane.height - 1, max(0, y)) * plane.width + min(plane.width - 1, max(0, x))] >= least
        }
    }
}

extension PeopleSegments {
    /// A part on a coarse grid over the picture, for what hangs together and how much there is of it.
    nonisolated struct Cells: Sendable {
        let plane: MaskPlane
        let covered: Int
        @inline(__always) func isIn(_ i: Int) -> Bool { plane.data[i] > 100 }
    }
    /// How many cells the longer side has.
    nonisolated static let cellsAcross = 500

    nonisolated func cells(_ part: Part) throws -> Cells? {
        guard let plane = planes[part] else { return nil }
        let factor = min(1, CGFloat(Self.cellsAcross) / CGFloat(max(plane.width, plane.height)))
        let small = try FaceMasks.plane(of: plane.image(width: plane.width, height: plane.height), width: max(1, Int((CGFloat(plane.width) * factor).rounded())),
                                        height: max(1, Int((CGFloat(plane.height) * factor).rounded())))
        return Cells(plane: small, covered: small.data.count { $0 > 100 })
    }
}
