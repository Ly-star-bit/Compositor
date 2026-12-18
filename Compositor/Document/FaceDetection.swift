import CoreGraphics
import Vision

extension FaceLandmarks {
    /// The same face with every point moved by `transform`, as a face found in a crop goes back into its picture.
    func mapped(_ transform: (CGPoint) -> CGPoint) -> FaceLandmarks {
        func map(_ points: [CGPoint]) -> [CGPoint] { points.map(transform) }
        let corners = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.maxY)].map(transform)
        let box = CGRect(x: min(corners[0].x, corners[1].x), y: min(corners[0].y, corners[1].y),
                         width: abs(corners[1].x - corners[0].x), height: abs(corners[1].y - corners[0].y))
        return FaceLandmarks(bounds: box, leftEye: map(leftEye), rightEye: map(rightEye), leftBrow: map(leftBrow),
                             rightBrow: map(rightBrow), nose: map(nose), outerLips: map(outerLips), contour: map(contour),
                             innerLips: map(innerLips), leftPupil: leftPupil.map(transform), rightPupil: rightPupil.map(transform))
    }
}

/// Finding the faces for a retouch, more carefully than Face-Aware Liquify needs: small faces in a wide shot are looked for
/// in tiles, and each face's features are placed again on a crop of the full-size photo, where they land closer than on the
/// shrunken copy (a first pass at 2048 pixels can put an iris a dozen pixels off on a squinting face).
nonisolated enum FaceDetection {
    /// The faces in `image`, left to right, their features refined.
    static func faces(in image: CGImage) throws -> [FaceLandmarks] {
        var found = try FaceLiquify.detect(in: image)
        if found.isEmpty { found = try inTiles(image) }
        if found.isEmpty, let brighter = brightened(image) { found = try FaceLiquify.detect(in: brighter) }
        return found.map { refined($0, in: image) }.sorted { $0.bounds.midX < $1.bounds.midX }
    }

    /// Faces too small to see in a shrunken whole, found in overlapping squares a half and a quarter of the short side,
    /// each moved back into the photo's pixels; one found only in a tile must be found again close up, which keeps the leaves
    /// and shadows that look a little like faces out.
    static func inTiles(_ image: CGImage) throws -> [FaceLandmarks] {
        let side = min(image.width, image.height)
        var candidates: [FaceLandmarks] = []
        let width = CGFloat(image.width), height = CGFloat(image.height)
        /// Where tiles start along a side of `length`, half a tile apart, the last one flush with the far edge.
        func origins(_ length: CGFloat, _ tile: CGFloat) -> [CGFloat] {
            guard length > tile else { return [0] }
            return Array(stride(from: CGFloat(0), to: length - tile, by: max(1, tile / 2))) + [length - tile]
        }
        for fraction in [2, 4] as [CGFloat] {
            let tile = max(64, (CGFloat(side) / fraction).rounded())
            for top in origins(height, tile) {
                for left in origins(width, tile) {
                    let rect = CGRect(x: left, y: top, width: min(tile, width), height: min(tile, height)).integral
                    guard let piece = image.cropping(to: rect), let faces = try? FaceLiquify.detect(in: piece) else { continue }
                    for face in faces {
                        // A face against an inner edge of the tile is cut off there: the next tile has it whole.
                        let b = face.bounds, slack = tile * 0.02
                        let cut = (b.minX < slack && rect.minX > 0) || (b.maxX > rect.width - slack && rect.maxX < width)
                            || (b.minY < slack && rect.minY > 0) || (b.maxY > rect.height - slack && rect.maxY < height)
                        if !cut { candidates.append(face.mapped { CGPoint(x: $0.x + rect.minX, y: $0.y + rect.minY) }) }
                    }
                }
            }
        }
        // The widest of each face, found once close up to be sure.
        var kept: [FaceLandmarks] = []
        for face in candidates.sorted(by: { $0.bounds.width > $1.bounds.width }) {
            if kept.contains(where: { overlap($0.bounds, face.bounds) > 0.3 }) { continue }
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
        guard let best, overlap(best.bounds, face.bounds) > 0.5, !best.leftEye.isEmpty, !best.rightEye.isEmpty,
              !best.nose.isEmpty, !best.outerLips.isEmpty else { return face }
        return best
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
