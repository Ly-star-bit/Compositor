import CoreGraphics
import Vision

extension FaceLandmarks {
    /// The same face with every point moved by `transform`, as a face found in a crop goes back into its picture.
    nonisolated func mapped(_ transform: (CGPoint) -> CGPoint) -> FaceLandmarks {
        func map(_ points: [CGPoint]) -> [CGPoint] { points.map(transform) }
        let corners = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.maxY)].map(transform)
        let box = CGRect(x: min(corners[0].x, corners[1].x), y: min(corners[0].y, corners[1].y),
                         width: abs(corners[1].x - corners[0].x), height: abs(corners[1].y - corners[0].y))
        return FaceLandmarks(bounds: box, leftEye: map(leftEye), rightEye: map(rightEye), leftBrow: map(leftBrow),
                             rightBrow: map(rightBrow), nose: map(nose), outerLips: map(outerLips), contour: map(contour),
                             innerLips: map(innerLips), leftPupil: leftPupil.map(transform), rightPupil: rightPupil.map(transform), yaw: yaw)
    }
}

private extension CGRect {
    nonisolated var area: CGFloat { isNull ? 0 : width * height }
}

/// Finding the faces for a retouch, more carefully than Face-Aware Liquify needs: small faces in a wide shot are looked for
/// in tiles, and each face's features are placed again on a crop of the full-size photo, where they land closer than on the
/// shrunken copy (a first pass at 2048 pixels can put an iris a dozen pixels off on a squinting face).
nonisolated enum FaceDetection {
    /// The faces in `image`, left to right, their features refined. With `peopleOnly` a small one, found close up, has to be a
    /// person's: an animal or a pattern can pass for a face there.
    static func faces(in image: CGImage, peopleOnly: Bool = false) throws -> [FaceLandmarks] {
        var found = try FaceLiquify.detect(in: image)
        if found.isEmpty {
            // As they are: a closer look would cut them off at the picture's edges again.
            let close = try closeUp(in: image)
            if !close.isEmpty { return close.sorted { $0.bounds.midX < $1.bounds.midX } }
            found = try inTiles(image).filter { !peopleOnly || isPerson($0, in: image) }
        }
        if found.isEmpty, let brighter = brightened(image) { found = try FaceLiquify.detect(in: brighter) }
        return found.map { refined($0, in: image) }.sorted { $0.bounds.midX < $1.bounds.midX }
    }

    /// The faces a retouch of the whole picture works on: the ones a first look finds, and beside them the smaller ones it
    /// passes over once it has a large one, which are looked for while the first are worked on.
    static func everyone(in image: CGImage) throws -> (first: [FaceLandmarks], more: Later<[FaceLandmarks]>) {
        let seen = try FaceLiquify.detect(in: image)
        guard !seen.isEmpty else {
            let found = try faces(in: image)
            return (found, Later { [] })
        }
        let more = Later { try others(than: seen, in: image) }
        return (try FaceMasks.inParallel(seen) { refined($0, in: image) }.sorted { $0.bounds.midX < $1.bounds.midX }, more)
    }

    /// The face of a close-up, which goes on past the picture's edges or nearly fills it: only with room round it is one like
    /// that found at all. Its points may lie outside the picture, as those of any face cut off by an edge do.
    static func closeUp(in image: CGImage) throws -> [FaceLandmarks] {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        for border in [0.4, 0.8] as [CGFloat] {
            let faces = try detectWithBorder(border, in: image).filter { fills(whole, $0, in: whole) }
            if !faces.isEmpty { return try faces.count == 1 ? twoHeads(in: image) ?? faces : faces }
        }
        return []
    }

    /// Two heads side by side that fill the picture: seen whole they can pass for one face, with an eye from each. Each half of the
    /// picture shows its own then, where the halves of a single face show none, or the same one again.
    private static func twoHeads(in image: CGImage) throws -> [FaceLandmarks]? {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height), half = (whole.width / 2).rounded(.up)
        for border in [0.4, 0.8] as [CGFloat] {
            let sides = try FaceMasks.inParallel([0, whole.width - half]) { left -> FaceLandmarks? in
                let part = CGRect(x: left, y: 0, width: half, height: whole.height)
                guard let piece = image.cropping(to: part) else { return nil }
                return try detectWithBorder(border, in: piece).map { $0.mapped { CGPoint(x: $0.x + left, y: $0.y) } }
                    .filter { fills(whole, $0, in: part) }.max { $0.bounds.width < $1.bounds.width }
            }.compactMap { $0 }
            if sides.count == 2, overlap(sides[0].bounds, sides[1].bounds) < 0.4 { return sides }
        }
        return nil
    }

    /// Whether `face` is one of a close-up, its middle in `part` of the picture. Nothing small: that is what the tiles are for,
    /// which look at it closer.
    private static func fills(_ whole: CGRect, _ face: FaceLandmarks, in part: CGRect) -> Bool {
        let b = face.bounds
        return b.width > min(whole.width, whole.height) * 0.4 && part.contains(CGPoint(x: b.midX, y: b.midY)) && b.intersection(whole).area > b.area * 0.4
    }

    /// The faces in `image` seen with plain gray round it, a `border` of its longer side wide: a face that fills the picture and is
    /// cut off by its edges is found only with room round it.
    static func detectWithBorder(_ border: CGFloat, in image: CGImage, side: CGFloat = 2048) throws -> [FaceLandmarks] {
        let longest = CGFloat(max(image.width, image.height)), factor = min(1, side / (longest * (1 + border * 2)))
        let width = (CGFloat(image.width) * factor).rounded(), height = (CGFloat(image.height) * factor).rounded(), room = (longest * border * factor).rounded()
        let context = try BrushRaster.context(width: Int(width + room * 2), height: Int(height + room * 2), mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width + room * 2, height: height + room * 2))
        context.interpolationQuality = .high
        context.translateBy(x: room, y: room + height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let framed = context.makeImage() else { throw ExportError.render }
        let sx = CGFloat(image.width) / width, sy = CGFloat(image.height) / height
        return try FaceLiquify.detect(in: framed).map { $0.mapped { CGPoint(x: ($0.x - room) * sx, y: ($0.y - room) * sy) } }
    }

    /// The people `seen` leaves out: small faces found close up, large enough to have something to retouch, and not a face on a
    /// poster, a photo or a screen. Rather one too few than a face made of a pattern.
    static func others(than seen: [FaceLandmarks], in image: CGImage) throws -> [FaceLandmarks] {
        let short = CGFloat(min(image.width, image.height))
        let found = try inTiles(image, besides: seen.map(\.bounds), least: leastWidth(in: image)).filter { face in
            !seen.contains { isPart(face.bounds, of: $0.bounds, short: short) }
        }
        return zip(found, try FaceMasks.inParallel(found) { isPerson($0, in: image) }).filter(\.1).map(\.0)
    }

    /// Whether what looks like a face at `box` is only something of the person whose face is at `seen`, in a picture `short` pixels on
    /// its shorter side. Round a face that takes up much of the picture are its own hair, neck and shoulders, where curls can pass for one.
    static func isPart(_ box: CGRect, of seen: CGRect, short: CGFloat) -> Bool {
        seen.width > short * 0.4 && seen.insetBy(dx: seen.width * -0.5, dy: seen.height * -0.5).contains(CGPoint(x: box.midX, y: box.midY))
    }

    /// The narrowest face worth adding, in pixels: narrower, its eyes and lips are a few pixels each.
    static func leastWidth(in image: CGImage) -> CGFloat { max(72, CGFloat(max(image.width, image.height)) * 0.012) }

    /// Whether `face` is a person's standing there rather than one in a picture on the wall: there is a body under it, and no
    /// frame round it that the body keeps within.
    static func isPerson(_ face: FaceLandmarks, in image: CGImage) -> Bool {
        let b = face.bounds, bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        for reach in [3, 5.5] as [CGFloat] {
            let around = CGRect(x: b.midX - b.width * reach, y: b.midY - b.width * reach * 0.75, width: b.width * reach * 2, height: b.width * reach * 2)
                .intersection(bounds).integral
            guard around.width > 32, around.height > 32, let piece = image.cropping(to: around) else { return false }
            let frames = VNDetectRectanglesRequest(), body = VNGeneratePersonSegmentationRequest()
            frames.minimumSize = 0.2
            frames.maximumObservations = 12
            frames.minimumAspectRatio = 0.3
            frames.quadratureTolerance = 25
            frames.minimumConfidence = 0.4
            body.qualityLevel = .balanced
            body.outputPixelFormat = kCVPixelFormatType_OneComponent8
            guard (try? VNImageRequestHandler(cgImage: piece).perform([frames, body])) != nil,
                  let buffer = body.results?.first?.pixelBuffer, let person = BodySkin.plane(buffer) else { return false }
            /// Whether there is a person at a point, 0…1 across the part and down it.
            func covers(_ x: CGFloat, _ y: CGFloat) -> Bool {
                guard x >= 0, y >= 0, x < 1, y < 1 else { return false }
                let column = Int(x * CGFloat(person.width)), row = Int(y * CGFloat(person.height))
                return person.data[row * person.width + column] > 128
            }
            let middle = CGPoint(x: (b.midX - around.minX) / around.width, y: (b.midY - around.minY) / around.height)
            let chest = CGPoint(x: middle.x, y: middle.y + b.width * 1.1 / around.height)
            guard covers(middle.x, middle.y), chest.y >= 1 || covers(chest.x, chest.y) else { return false }
            for frame in frames.results ?? [] {
                let corners = [frame.topLeft, frame.topRight, frame.bottomRight, frame.bottomLeft].map { CGPoint(x: $0.x, y: 1 - $0.y) }
                if holds(corners, middle), !crosses(corners, covers) { return false }
            }
        }
        return true
    }

    /// Whether `point` is inside the four `corners`, in order round them.
    static func holds(_ corners: [CGPoint], _ point: CGPoint) -> Bool {
        let turns = corners.indices.map { index -> CGFloat in
            let a = corners[index], b = corners[(index + 1) % corners.count]
            return (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
        }
        return turns.allSatisfy { $0 > 0 } || turns.allSatisfy { $0 < 0 }
    }

    /// Whether someone inside a frame goes on past its edge, as a person before a window does and one in a photo can't.
    static func crosses(_ corners: [CGPoint], _ covers: (CGFloat, CGFloat) -> Bool) -> Bool {
        let middle = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
        var across = 0, count = 0
        for index in corners.indices {
            let a = corners[index], b = corners[(index + 1) % corners.count]
            for t in stride(from: CGFloat(0.02), to: 1, by: 0.02) {
                let edge = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                func off(_ by: CGFloat) -> CGPoint { CGPoint(x: edge.x + (edge.x - middle.x) * by, y: edge.y + (edge.y - middle.y) * by) }
                let within = off(-0.08), beyond = off(0.14)
                guard beyond.x > 0, beyond.y > 0, beyond.x < 1, beyond.y < 1 else { continue }
                count += 1
                if covers(within.x, within.y), covers(beyond.x, beyond.y) { across += 1 }
            }
        }
        return count > 0 && across >= 8
    }

    /// Faces too small to see in a shrunken whole, found in overlapping squares a half and a quarter of the short side,
    /// each moved back into the photo's pixels; one found only in a tile must be found again close up, which keeps the leaves
    /// and shadows that look a little like faces out.
    /// `besides`: faces known already, not looked for again; `least`: the narrowest one wanted.
    static func inTiles(_ image: CGImage, besides: [CGRect] = [], least: CGFloat = 0) throws -> [FaceLandmarks] {
        let side = min(image.width, image.height)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        /// Where tiles start along a side of `length`, half a tile apart, the last one flush with the far edge.
        func origins(_ length: CGFloat, _ tile: CGFloat) -> [CGFloat] {
            guard length > tile else { return [0] }
            return Array(stride(from: CGFloat(0), to: length - tile, by: max(1, tile / 2))) + [length - tile]
        }
        var tiles: [(rect: CGRect, side: CGFloat)] = []
        for fraction in [2, 4] as [CGFloat] {
            let tile = max(64, (CGFloat(side) / fraction).rounded())
            for top in origins(height, tile) {
                for left in origins(width, tile) {
                    let rect = CGRect(x: left, y: top, width: min(tile, width), height: min(tile, height)).integral
                    // A tile that is mostly a face known already has no room for another.
                    if besides.contains(where: { $0.insetBy(dx: -$0.width * 0.1, dy: -$0.height * 0.1).intersection(rect).area > rect.area * 0.6 }) { continue }
                    tiles.append((rect, tile))
                }
            }
        }
        let candidates = try FaceMasks.inParallel(tiles) { rect, tile -> [FaceLandmarks] in
            guard let piece = image.cropping(to: rect), let faces = try? FaceLiquify.detect(in: piece) else { return [] }
            return faces.compactMap { face in
                // A face against an inner edge of the tile is cut off there: the next tile has it whole.
                let b = face.bounds, slack = tile * 0.02
                let cut = (b.minX < slack && rect.minX > 0) || (b.maxX > rect.width - slack && rect.maxX < width)
                    || (b.minY < slack && rect.minY > 0) || (b.maxY > rect.height - slack && rect.maxY < height)
                return cut ? nil : face.mapped { CGPoint(x: $0.x + rect.minX, y: $0.y + rect.minY) }
            }
        }.flatMap { $0 }
        // The widest of each face, found once close up to be sure.
        var kept: [FaceLandmarks] = []
        for face in candidates.sorted(by: { $0.bounds.width > $1.bounds.width }) {
            if kept.contains(where: { overlap($0.bounds, face.bounds) > 0.3 }) || face.bounds.width < least { continue }
            // Nor in another's own face, where a nostril and an eye can pass for one.
            if besides.contains(where: { overlap($0, face.bounds) > 0.3 }) { continue }
            if (try? closeConfirms(face, in: image)) == true { kept.append(refined(face, in: image)) }
        }
        return kept
    }

    private static func closeConfirms(_ face: FaceLandmarks, in image: CGImage) throws -> Bool {
        guard let crop = cropRect(for: face, in: image), let piece = image.cropping(to: crop) else { return false }
        return try FaceLiquify.detect(in: piece).contains { overlap($0.bounds.offsetBy(dx: crop.minX, dy: crop.minY), face.bounds) > 0.3 }
    }

    /// How much of the smaller box lies in the other, 0…1.
    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let both = a.intersection(b)
        guard !both.isNull, !both.isEmpty else { return 0 }
        return both.width * both.height / max(1, min(a.width * a.height, b.width * b.height))
    }

    /// The part of `image` round `face`: its box grown by 60% each way.
    static func cropRect(for face: FaceLandmarks, in image: CGImage) -> CGRect? {
        let b = face.bounds
        guard b.width > 8, b.height > 8 else { return nil }
        let grown = b.insetBy(dx: -b.width * 0.6, dy: -b.height * 0.6).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
        return grown.width >= 32 && grown.height >= 32 ? grown : nil
    }

    /// `face` with its features placed again on a crop of the photo at about 1024 pixels: the crop shrunk if it is larger,
    /// enlarged if it is much smaller. The face found is the one that lies on the original; if none does, the original stays.
    static func refined(_ face: FaceLandmarks, in image: CGImage) -> FaceLandmarks {
        guard let rect = cropRect(for: face, in: image), let piece = image.cropping(to: rect) else { return face }
        let longest = CGFloat(max(piece.width, piece.height))
        let target: CGFloat = 1024
        // Left alone between 640 and 2048 (`detect` shrinks above that); small crops are enlarged for the detector's sake.
        let factor: CGFloat = longest < 640 ? min(4, target / longest) : (longest > 2048 ? target / longest : 1)
        var source = piece
        if factor != 1 {
            let width = max(1, Int((CGFloat(piece.width) * factor).rounded())), height = max(1, Int((CGFloat(piece.height) * factor).rounded()))
            guard let context = try? BrushRaster.context(width: width, height: height, mask: false) else { return face }
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(piece, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let scaled = context.makeImage() else { return face }
            source = scaled
        }
        guard let faces = try? FaceLiquify.detect(in: source) else { return face }
        // The crop's pixels back to the photo's.
        let sx = CGFloat(piece.width) / CGFloat(source.width), sy = CGFloat(piece.height) / CGFloat(source.height)
        let toPhoto: (CGPoint) -> CGPoint = { CGPoint(x: $0.x * sx + rect.minX, y: $0.y * sy + rect.minY) }
        let best = faces.map { $0.mapped(toPhoto) }.max { overlap($0.bounds, face.bounds) < overlap($1.bounds, face.bounds) }
        guard var best, overlap(best.bounds, face.bounds) > 0.5, !best.leftEye.isEmpty, !best.rightEye.isEmpty,
              !best.nose.isEmpty, !best.outerLips.isEmpty else { return face }
        // The landmarks tell a face straight ahead from one turned an eighth or a quarter round and nothing between.
        if best.yaw != 0, let turned = yaw(of: best.bounds, in: source, toPhoto) { best.yaw = turned }
        return best
    }

    /// How far the face at `bounds` is turned, to the degree, found in a crop whose pixels `toPhoto` puts in the photo's.
    private static func yaw(of bounds: CGRect, in crop: CGImage, _ toPhoto: (CGPoint) -> CGPoint) -> CGFloat? {
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: crop).perform([request])) != nil else { return nil }
        let width = CGFloat(crop.width), height = CGFloat(crop.height)
        let found = (request.results ?? []).map { face -> (yaw: CGFloat?, overlap: CGFloat) in
            let box = face.boundingBox
            let from = toPhoto(CGPoint(x: box.minX * width, y: (1 - box.maxY) * height)), to = toPhoto(CGPoint(x: box.maxX * width, y: (1 - box.minY) * height))
            return (face.yaw.map { CGFloat($0.doubleValue) }, overlap(CGRect(x: from.x, y: from.y, width: to.x - from.x, height: to.y - from.y), bounds))
        }.max { $0.overlap < $1.overlap }
        return found.flatMap { $0.overlap > 0.5 ? $0.yaw : nil }
    }

    /// `image` with its shadows opened up, for a second look at a low-key photo that showed no face.
    static func brightened(_ image: CGImage) -> CGImage? {
        guard let context = try? BrushRaster.context(width: image.width, height: image.height, mask: false) else { return nil }
        context.translateBy(x: 0, y: CGFloat(image.height))
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var table = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 { table[i] = UInt8(min(255, pow(Double(i) / 255, 0.55) * 255)) }
        for y in 0..<image.height {
            let row = data + y * context.bytesPerRow
            for x in 0..<image.width { row[x * 4] = table[Int(row[x * 4])]; row[x * 4 + 1] = table[Int(row[x * 4 + 1])]; row[x * 4 + 2] = table[Int(row[x * 4 + 2])] }
        }
        return context.makeImage()
    }
}
