import CoreGraphics
import Vision

/// A face's landmarks, as Vision finds them, in the layer's pixels (rows top-down). Sides are the picture's: `leftEye`
/// is the one nearer its left edge, whichever of the person's eyes that is.
nonisolated struct FaceLandmarks: Equatable, Sendable {
    var bounds: CGRect
    var leftEye: [CGPoint]
    var rightEye: [CGPoint]
    var leftBrow: [CGPoint]
    var rightBrow: [CGPoint]
    var nose: [CGPoint]
    var outerLips: [CGPoint]
    /// The jaw's line, from one side of the face round the chin to the other.
    var contour: [CGPoint]
    /// The opening between the lips, empty when Vision finds none.
    var innerLips: [CGPoint] = []
    var leftPupil: CGPoint? = nil
    var rightPupil: CGPoint? = nil
    /// How far the face is turned aside, in radians, either way; 0 for one that looks about straight ahead.
    var yaw: CGFloat = 0

    /// The same face in an image `factor` times the size, as a filter's preview is of its layer.
    func scaled(by factor: CGFloat) -> FaceLandmarks {
        func scale(_ points: [CGPoint]) -> [CGPoint] { points.map { CGPoint(x: $0.x * factor, y: $0.y * factor) } }
        return FaceLandmarks(bounds: bounds.applying(CGAffineTransform(scaleX: factor, y: factor)),
                             leftEye: scale(leftEye), rightEye: scale(rightEye), leftBrow: scale(leftBrow),
                             rightBrow: scale(rightBrow), nose: scale(nose), outerLips: scale(outerLips), contour: scale(contour),
                             innerLips: scale(innerLips), leftPupil: leftPupil.map { CGPoint(x: $0.x * factor, y: $0.y * factor) },
                             rightPupil: rightPupil.map { CGPoint(x: $0.x * factor, y: $0.y * factor) }, yaw: yaw)
    }
}

/// One face's sliders, as Photoshop's Face-Aware Liquify has them, each −100…100: positive makes the eyes bigger,
/// higher, wider, tilted up at their outer corners and farther apart; the nose higher and wider; a smile; the lips
/// fuller, the mouth wider and taller; the forehead taller, the chin longer, the jaw and the face wider.
/// One eye's own share of the eye sliders, added to what both eyes are given: for eyes that aren't a pair.
nonisolated struct EyeOffsets: Equatable, Sendable {
    var size = 0.0, height = 0.0, width = 0.0, tilt = 0.0
}

/// A named starting point for a face: a handful of the sliders set together.
nonisolated struct FacePreset: Identifiable, Sendable {
    var name: String
    var adjustments: FaceAdjustments
    var id: String { name }
    var title: String { name.localized }

    static let all: [FacePreset] = {
        func make(_ name: String, _ set: (inout FaceAdjustments) -> Void) -> FacePreset {
            var adjustments = FaceAdjustments()
            set(&adjustments)
            return FacePreset(name: name, adjustments: adjustments)
        }
        return [
            make("Slim Face") { $0.faceWidth = -35; $0.jawline = -25 },
            make("V Face") { $0.jawline = -45; $0.chinHeight = 20; $0.faceWidth = -20 },
            make("Small Face") { $0.faceWidth = -30; $0.jawline = -30; $0.chinHeight = -20; $0.forehead = -15 },
            make("Big Eyes") { $0.eyeSize = 35 },
            make("Smile") { $0.smile = 40; $0.mouthWidth = 10 },
            make("Slim Nose") { $0.noseWidth = -35 },
            make("Sweet") { $0.eyeSize = 25; $0.smile = 25; $0.faceWidth = -20; $0.jawline = -20; $0.noseWidth = -15 },
            make("Refined") { $0.eyeSize = 15; $0.noseWidth = -20; $0.faceWidth = -15; $0.jawline = -15; $0.chinHeight = 8 },
        ]
    }()
}

nonisolated struct FaceAdjustments: Equatable, Sendable {
    var eyeSize = 0.0, eyeHeight = 0.0, eyeWidth = 0.0, eyeTilt = 0.0, eyeDistance = 0.0
    /// What the eye on the picture's left and the one on its right take on top of the four sliders above.
    var leftEye = EyeOffsets(), rightEye = EyeOffsets()
    var noseHeight = 0.0, noseWidth = 0.0
    var smile = 0.0, upperLip = 0.0, lowerLip = 0.0, mouthWidth = 0.0, mouthHeight = 0.0
    var forehead = 0.0, chinHeight = 0.0, jawline = 0.0, faceWidth = 0.0

    static let range = -100.0...100.0

    private func mapped(_ change: (Double) -> Double) -> Self {
        var result = self
        result.eyeSize = change(eyeSize); result.eyeHeight = change(eyeHeight); result.eyeWidth = change(eyeWidth)
        result.eyeTilt = change(eyeTilt); result.eyeDistance = change(eyeDistance)
        for eye in [\FaceAdjustments.leftEye, \FaceAdjustments.rightEye] {
            result[keyPath: eye] = EyeOffsets(size: change(self[keyPath: eye].size), height: change(self[keyPath: eye].height),
                                              width: change(self[keyPath: eye].width), tilt: change(self[keyPath: eye].tilt))
        }
        result.noseHeight = change(noseHeight); result.noseWidth = change(noseWidth)
        result.smile = change(smile); result.upperLip = change(upperLip); result.lowerLip = change(lowerLip)
        result.mouthWidth = change(mouthWidth); result.mouthHeight = change(mouthHeight)
        result.forehead = change(forehead); result.chinHeight = change(chinHeight); result.jawline = change(jawline)
        result.faceWidth = change(faceWidth)
        return result
    }

    var normalized: Self { mapped { $0.isFinite ? min(Self.range.upperBound, max(Self.range.lowerBound, $0)) : 0 } }
    var isNeutral: Bool { self == FaceAdjustments() }
}

/// Face-Aware Liquify's settings: each face's sliders, in the order the faces were found (left to right), and the face
/// the panel shows.
nonisolated struct FaceLiquifySettings: Equatable, Sendable {
    var faces: [FaceAdjustments] = []
    var selected = 0

    init(faces count: Int = 0) { faces = Array(repeating: FaceAdjustments(), count: count) }

    /// The face the panel shows: what its sliders read and change.
    var current: FaceAdjustments {
        get { faces.indices.contains(selected) ? faces[selected] : FaceAdjustments() }
        set { if faces.indices.contains(selected) { faces[selected] = newValue } }
    }

    func adjustments(for face: Int) -> FaceAdjustments { faces.indices.contains(face) ? faces[face] : FaceAdjustments() }

    /// For `count` faces found in another picture (Last Filter): each takes the sliders of the face in its place, or
    /// past the last, the last one's.
    func fitted(to count: Int) -> Self {
        var result = Self(faces: count)
        for index in 0..<count { result.faces[index] = faces.isEmpty ? FaceAdjustments() : faces[min(index, faces.count - 1)] }
        result.selected = min(selected, max(0, count - 1))
        return result
    }

    var normalized: Self {
        var result = self
        result.faces = faces.map(\.normalized)
        result.selected = min(max(0, selected), max(0, faces.count - 1))
        return result
    }
}

/// Face-Aware Liquify: finds the faces in a layer, and reshapes each by its sliders, as Photoshop's does, without the
/// brush. Every slider is a few smooth pushes around the part it moves (see `warp_primitive`), sized from the face's
/// own landmarks, so it fits a face of any size, turned any way.
nonisolated enum FaceLiquify {
    /// The faces in `image`, left to right, with their landmarks in its pixels. Found on a copy no more than 2048 pixels
    /// across, which finds them as well as the whole and much sooner.
    static func detect(in image: CGImage) throws -> [FaceLandmarks] {
        let factor = min(1, 2048 / CGFloat(max(image.width, image.height)))
        var source = image
        if factor < 1 {
            let width = max(1, Int((CGFloat(image.width) * factor).rounded()))
            let height = max(1, Int((CGFloat(image.height) * factor).rounded()))
            let context = try BrushRaster.context(width: width, height: height, mask: false)
            // Smoothed as it shrinks (`BrushRaster.draw` keeps pixels sharp, for layers), so fine detail doesn't alias.
            context.interpolationQuality = .high
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let small = context.makeImage() else { throw ExportError.render }
            source = small
        }
        let request = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cgImage: source, options: [:]).perform([request])
        let size = CGSize(width: source.width, height: source.height)
        let toImage = CGSize(width: CGFloat(image.width) / size.width, height: CGFloat(image.height) / size.height)
        // Vision's points have y upward from the bottom; the layer's rows run down from the top.
        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            region?.pointsInImage(imageSize: size).map { CGPoint(x: $0.x * toImage.width, y: (size.height - $0.y) * toImage.height) } ?? []
        }
        var faces: [FaceLandmarks] = []
        for observation in request.results ?? [] {
            guard let marks = observation.landmarks else { continue }
            var leftEye = points(marks.leftEye), rightEye = points(marks.rightEye)
            var leftBrow = points(marks.leftEyebrow), rightBrow = points(marks.rightEyebrow)
            let nose = points(marks.nose), lips = points(marks.outerLips), contour = points(marks.faceContour)
            guard !leftEye.isEmpty, !rightEye.isEmpty, !nose.isEmpty, !lips.isEmpty else { continue }
            // Named by the side of the picture they're on, whichever way the face turns.
            var leftPupil = points(marks.leftPupil).first, rightPupil = points(marks.rightPupil).first
            if mean(leftEye).x > mean(rightEye).x { swap(&leftEye, &rightEye); swap(&leftPupil, &rightPupil) }
            if !leftBrow.isEmpty, !rightBrow.isEmpty, mean(leftBrow).x > mean(rightBrow).x { swap(&leftBrow, &rightBrow) }
            let box = observation.boundingBox
            let bounds = CGRect(x: box.minX * CGFloat(image.width), y: (1 - box.maxY) * CGFloat(image.height),
                                width: box.width * CGFloat(image.width), height: box.height * CGFloat(image.height))
            faces.append(FaceLandmarks(bounds: bounds, leftEye: leftEye, rightEye: rightEye, leftBrow: leftBrow, rightBrow: rightBrow,
                                       nose: nose, outerLips: lips, contour: contour,
                                       innerLips: points(marks.innerLips), leftPupil: leftPupil, rightPupil: rightPupil,
                                       yaw: CGFloat(observation.yaw?.doubleValue ?? 0)))
        }
        return faces.sorted { $0.bounds.midX < $1.bounds.midX }
    }

    private static func mean(_ points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(max(1, points.count)), y: sum.y / CGFloat(max(1, points.count)))
    }

    /// Every face's pushes for its sliders, in the pixels its landmarks are in.
    static func primitives(_ settings: FaceLiquifySettings, faces: [FaceLandmarks]) -> [warp_primitive] {
        faces.indices.flatMap { primitives(for: faces[$0], settings.adjustments(for: $0)) }
    }

    /// One face's pushes. Its own axes come from its eyes: `u` from the picture's left eye to its right, `v` at right
    /// angles to that, toward the mouth; every distance is a share of the distance between the eyes, `span`.
    static func primitives(for face: FaceLandmarks, _ adjustments: FaceAdjustments) -> [warp_primitive] {
        let a = adjustments.normalized
        guard !a.isNeutral, !face.leftEye.isEmpty, !face.rightEye.isEmpty, !face.nose.isEmpty, !face.outerLips.isEmpty else { return [] }
        typealias Vector = SIMD2<Double>
        func vector(_ point: CGPoint) -> Vector { Vector(Double(point.x), Double(point.y)) }
        func center(_ points: [CGPoint]) -> Vector { points.reduce(Vector.zero) { $0 + vector($1) } / Double(points.count) }
        func dot(_ p: Vector, _ q: Vector) -> Double { (p * q).sum() }
        let leftEye = center(face.leftEye), rightEye = center(face.rightEye)
        let span = ((rightEye - leftEye) * (rightEye - leftEye)).sum().squareRoot()
        guard span > 2 else { return [] }
        let u = (rightEye - leftEye) / span
        let eyes = (leftEye + rightEye) / 2
        let mouth = center(face.outerLips)
        var v = Vector(-u.y, u.x)
        if dot(mouth - eyes, v) < 0 { v = -v }
        /// How far along `axis` each point lies, past `eyes`: the least and the most.
        func extent(_ points: [CGPoint], _ axis: Vector) -> (low: Double, high: Double) {
            let along = points.map { dot(vector($0) - eyes, axis) }
            return (along.min() ?? 0, along.max() ?? 0)
        }
        /// The point of `points` lying farthest along `axis`.
        func farthest(_ points: [CGPoint], _ axis: Vector) -> Vector {
            vector(points.max { dot(vector($0), axis) < dot(vector($1), axis) } ?? .zero)
        }

        var result: [warp_primitive] = []
        /// A push centered on `center`, reaching `along` its way along `u` and `across` along `v`; `m` is its linear part
        /// (row by row), `t` its move.
        func push(_ center: Vector, along: Double, across: Double, m: (Double, Double, Double, Double) = (0, 0, 0, 0),
                  t: Vector = .zero) {
            // Into the ellipse's unit circle: each point's reach along u, then along v.
            result.append(warp_primitive(cx: Float(center.x), cy: Float(center.y),
                                         s00: Float(u.x / along), s01: Float(u.y / along), s10: Float(v.x / across), s11: Float(v.y / across),
                                         m00: Float(m.0), m01: Float(m.1), m10: Float(m.2), m11: Float(m.3),
                                         tx: Float(t.x), ty: Float(t.y)))
        }
        func round(_ center: Vector, _ radius: Double, m: (Double, Double, Double, Double) = (0, 0, 0, 0), t: Vector = .zero) {
            push(center, along: radius, across: radius, m: m, t: t)
        }
        /// A stretch by `amount` along `axis` (0.2 is a fifth longer), about the push's center.
        func stretch(_ axis: Vector, _ amount: Double) -> (Double, Double, Double, Double) {
            (amount * axis.x * axis.x, amount * axis.x * axis.y, amount * axis.y * axis.x, amount * axis.y * axis.y)
        }
        /// The move that makes that stretch one about `anchor` instead: `anchor`'s line across `axis` stays put.
        func stretchMove(_ axis: Vector, _ amount: Double, center: Vector, anchor: Vector) -> Vector {
            axis * (amount * dot(center - anchor, axis))
        }
        func amount(_ value: Double) -> Double { value / 100 }

        // Eyes: each one's own size, the pushes reaching a little past its corners and lids, and less far up toward the
        // brow, which a bigger or turned eye shouldn't drag along.
        // The sliders' left eye is the one on the picture's left, whichever the landmarks call it.
        let leftFirst = leftEye.x <= rightEye.x
        for (side, points, own) in [(-1.0, face.leftEye, leftFirst ? a.leftEye : a.rightEye),
                                    (1.0, face.rightEye, leftFirst ? a.rightEye : a.leftEye)] {
            // Both eyes' share and this eye's own, together within a slider's range.
            func both(_ shared: Double, _ own: Double) -> Double {
                min(FaceAdjustments.range.upperBound, max(FaceAdjustments.range.lowerBound, shared + own))
            }
            let eyeSize = both(a.eyeSize, own.size), eyeHeight = both(a.eyeHeight, own.height)
            let eyeWidth = both(a.eyeWidth, own.width), eyeTilt = both(a.eyeTilt, own.tilt)
            let eye = center(points)
            let along = extent(points, u)
            let width = max(along.high - along.low, 0.35 * span)
            let outward = u * side
            // Growing an eye goes further than shrinking it: with every eye slider down at once, shrinking as far
            // squeezed the lids almost flat.
            if eyeSize != 0 {
                let scale = amount(eyeSize) * (eyeSize > 0 ? 0.4 : 0.3)
                push(eye, along: 1.1 * width, across: 0.7 * width, m: (scale, 0, 0, scale))
            }
            if eyeHeight != 0 { push(eye, along: 1.4 * width, across: 1.1 * width, t: -v * (amount(eyeHeight) * 0.08 * span)) }
            if eyeWidth != 0 { push(eye, along: 1.1 * width, across: 0.7 * width, m: stretch(u, amount(eyeWidth) * 0.25)) }
            if eyeTilt != 0 {
                // Turning the outer corner up, by up to about 14°: M = turn × (up outwardᵀ − outward upᵀ) sends
                // `outward` to `up` (−v) and `up` to inward.
                let turn = amount(eyeTilt) * 0.25
                let up = -v
                push(eye, along: 1.1 * width, across: 0.8 * width,
                     m: (turn * (up.x * outward.x - outward.x * up.x), turn * (up.x * outward.y - outward.x * up.y),
                         turn * (up.y * outward.x - outward.y * up.x), turn * (up.y * outward.y - outward.y * up.y)))
            }
            if a.eyeDistance != 0 { push(eye, along: 1.5 * width, across: 1.0 * width, t: outward * (amount(a.eyeDistance) * 0.06 * span)) }
        }

        // Nose: its lower half, the tip and wings, which is what moves when a nose looks shorter or narrower.
        let noseDepth = face.nose.map { dot(vector($0) - eyes, v) }
        let lowerNose = zip(face.nose, noseDepth).filter { $0.1 >= ((noseDepth.min() ?? 0) + (noseDepth.max() ?? 0)) / 2 }.map(\.0)
        let noseBase = center(lowerNose.isEmpty ? face.nose : lowerNose)
        let noseAlong = extent(face.nose, u)
        let noseWidth = max(noseAlong.high - noseAlong.low, 0.3 * span)
        if a.noseHeight != 0 { push(noseBase, along: 0.55 * span, across: 0.45 * span, t: -v * (amount(a.noseHeight) * 0.06 * span)) }
        if a.noseWidth != 0 { push(noseBase, along: max(0.9 * noseWidth, 0.35 * span), across: 0.4 * span, m: stretch(u, amount(a.noseWidth) * 0.3)) }

        // Mouth: its corners, the top of the upper lip and the foot of the lower, and the line where the lips meet.
        let lips = face.outerLips
        let lipsAlong = extent(lips, u)
        let mouthWidth = max(lipsAlong.high - lipsAlong.low, 0.4 * span)
        let leftCorner = farthest(lips, -u), rightCorner = farthest(lips, u)
        let middle = lips.filter { abs(dot(vector($0) - mouth, u)) <= 0.2 * mouthWidth }
        let top = farthest(middle.isEmpty ? lips : middle, -v), foot = farthest(middle.isEmpty ? lips : middle, v)
        // Where the lips meet: between the corners, which lie on it.
        let seam = mouth + v * dot((leftCorner + rightCorner) / 2 - mouth, v)
        let upperHeight = max(dot(seam - top, v), 0.04 * span), lowerHeight = max(dot(foot - seam, v), 0.04 * span)
        if a.smile != 0 {
            for (side, corner) in [(-1.0, leftCorner), (1.0, rightCorner)] {
                round(corner, 0.35 * mouthWidth, t: (-v * 0.05 + u * (side * 0.015)) * (amount(a.smile) * span))
            }
        }
        if a.upperLip != 0 {
            // Stretched up from the seam: the lip's top rises, the seam stays.
            let middle = (top + seam) / 2, stretchBy = amount(a.upperLip) * 0.3
            push(middle, along: 0.6 * mouthWidth, across: 1.6 * upperHeight, m: stretch(v, stretchBy),
                 t: stretchMove(v, stretchBy, center: middle, anchor: seam))
        }
        if a.lowerLip != 0 {
            let middle = (foot + seam) / 2, stretchBy = amount(a.lowerLip) * 0.3
            push(middle, along: 0.6 * mouthWidth, across: 1.6 * lowerHeight, m: stretch(v, stretchBy),
                 t: stretchMove(v, stretchBy, center: middle, anchor: seam))
        }
        if a.mouthWidth != 0 { push(mouth, along: 0.85 * mouthWidth, across: 0.6 * mouthWidth, m: stretch(u, amount(a.mouthWidth) * 0.25)) }
        if a.mouthHeight != 0 {
            let stretchBy = amount(a.mouthHeight) * 0.25
            push(mouth, along: 0.7 * mouthWidth, across: 0.6 * mouthWidth, m: stretch(v, stretchBy),
                 t: stretchMove(v, stretchBy, center: mouth, anchor: seam))
        }

        // Face shape: the forehead above the brows, and the jaw's line, at the chin, the jaw's corners and the cheeks.
        if a.forehead != 0 {
            let brows = face.leftBrow + face.rightBrow
            let browTop = brows.isEmpty ? eyes - v * (0.3 * span) : eyes + v * extent(brows, v).low
            push(browTop - v * (0.45 * span), along: 0.95 * span, across: 0.6 * span, t: -v * (amount(a.forehead) * 0.08 * span))
        }
        let contour = face.contour
        if !contour.isEmpty {
            let chin = farthest(contour, v)
            if a.chinHeight != 0 { push(chin, along: 0.45 * span, across: 0.5 * span, t: v * (amount(a.chinHeight) * 0.08 * span)) }
            /// The contour's point on `side` nearest the depth `level` (along `v`, from the eyes), if it reaches there.
            func edge(_ side: Double, at level: Double) -> Vector? {
                let mid = dot(mouth - eyes, u)
                let candidates = contour.filter { (dot(vector($0) - eyes, u) - mid) * side > 0.2 * span }
                guard let nearest = candidates.min(by: { abs(dot(vector($0) - eyes, v) - level) < abs(dot(vector($1) - eyes, v) - level) }),
                      abs(dot(vector(nearest) - eyes, v) - level) < 0.35 * span else { return nil }
                return vector(nearest)
            }
            let noseLevel = noseDepth.max() ?? 0.6 * span
            let jawLevel = (dot(mouth - eyes, v) + dot(chin - eyes, v)) / 2
            for side in [-1.0, 1.0] {
                if a.jawline != 0, let jaw = edge(side, at: jawLevel) {
                    round(jaw, 0.45 * span, t: u * (side * amount(a.jawline) * 0.06 * span))
                }
                if a.faceWidth != 0, let cheek = edge(side, at: noseLevel) {
                    round(cheek, 0.55 * span, t: u * (side * amount(a.faceWidth) * 0.07 * span))
                }
            }
        }
        return result
    }

    /// The box around every push's ellipse, in whole pixels: nothing outside it moves.
    static func reach(of primitives: [warp_primitive]) -> CGRect {
        primitives.reduce(CGRect.null) { box, p in
            // The ellipse's half-widths: the rows of S⁻¹, each one's length.
            let determinant = Double(p.s00 * p.s11 - p.s01 * p.s10)
            guard determinant != 0 else { return box }
            let i00 = Double(p.s11) / determinant, i01 = -Double(p.s01) / determinant
            let i10 = -Double(p.s10) / determinant, i11 = Double(p.s00) / determinant
            let x = (i00 * i00 + i01 * i01).squareRoot(), y = (i10 * i10 + i11 * i11).squareRoot()
            return box.union(CGRect(x: Double(p.cx) - x, y: Double(p.cy) - y, width: 2 * x, height: 2 * y))
        }.integral
    }

    /// `image` with each face reshaped by its sliders; the faces' landmarks are in its pixels. `freedom`: with a
    /// selection, its coverage in the image's pixels (a byte each, rows top-down), which holds back what's outside it,
    /// a soft edge partly, as Liquify does. 8- and 16-bit and HDR pixels are each warped as they are.
    static func apply(_ settings: FaceLiquifySettings, faces: [FaceLandmarks], to image: CGImage, freedom: [UInt8]? = nil) throws -> CGImage {
        try warp(primitives(settings, faces: faces), image: image, freedom: freedom)
    }

    /// `image` moved by `primitives`, as `apply` does for a face's: shared with Body Liquify.
    static func warp(_ primitives: [warp_primitive], image: CGImage, freedom: [UInt8]? = nil) throws -> CGImage {
        let width = image.width, height = image.height
        guard !primitives.isEmpty, width >= 2, height >= 2 else { return image }
        let region = reach(of: primitives).intersection(CGRect(x: 0, y: 0, width: width, height: height))
        guard !region.isNull, !region.isEmpty else { return image }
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
        let freedom = freedom.flatMap { $0.count >= width * height ? $0 : nil }
        primitives.withUnsafeBufferPointer { pushes in
            func run(_ free: UnsafePointer<UInt8>?) {
                warp_field(bytes, output.mutableBytes, rowBytes, Int32(width), Int32(height), format, pushes.baseAddress,
                           Int32(pushes.count), free, width, Int32(region.minX), Int32(region.minY), Int32(region.maxX), Int32(region.maxY))
            }
            if let freedom { freedom.withUnsafeBufferPointer { run($0.baseAddress) } } else { run(nil) }
        }
        guard let provider = CGDataProvider(data: output),
              let result = CGImage(width: width, height: height, bitsPerComponent: source.bitsPerComponent,
                                   bitsPerPixel: source.bitsPerPixel, bytesPerRow: rowBytes,
                                   space: source.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: source.bitmapInfo,
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ExportError.render }
        return result
    }

    /// A selection's coverage on an image's pixel grid, a byte a pixel, rows top-down, for `apply`'s `freedom`.
    static func freedom(_ selection: SelectionClip, width: Int, height: Int, pixelToDocument: CGAffineTransform) throws -> [UInt8] {
        let coverage = try PixelAdjust.coverage(selection, width: width, height: height, pixelToDocument: pixelToDocument)
        // Drawn into a gray context as it is, unflipped, the image's top row stays the first in memory.
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { throw ExportError.render }
        context.draw(coverage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height))
    }
}

extension FaceLiquify {
    /// A line on the canvas tracing one feature: the jaw, a brow or the nose as an open line, an eye or the lips closed.
    struct Outline: Equatable, Sendable {
        var points: [CGPoint]
        var closed: Bool
    }

    /// Each face's features, as Photoshop's Face-Aware Liquify outlines them over the picture, where the sliders have
    /// moved them: the warp fills `p` from `p - displacement(p)` (`warp_field`), so what was at `q` now shows at the `p`
    /// with `p - displacement(p) = q`, found by stepping toward it. In the faces' own pixels.
    static func outlines(_ settings: FaceLiquifySettings, faces: [FaceLandmarks]) -> [[Outline]] {
        let primitives = primitives(settings, faces: faces)
        func moved(_ q: CGPoint) -> CGPoint {
            guard !primitives.isEmpty else { return q }
            var p = q
            for _ in 0..<8 {
                var dx: Float = 0, dy: Float = 0
                primitives.withUnsafeBufferPointer {
                    warp_field_displacement($0.baseAddress, Int32($0.count), Float(p.x), Float(p.y), &dx, &dy)
                }
                p = CGPoint(x: q.x + CGFloat(dx), y: q.y + CGFloat(dy))
            }
            return p
        }
        return faces.map { face in
            [(face.contour, false), (face.leftBrow, false), (face.rightBrow, false), (face.leftEye, true), (face.rightEye, true),
             (face.nose, false), (face.outerLips, true)]
                .filter { $0.0.count > 1 }
                .map { Outline(points: $0.0.map(moved), closed: $0.1) }
        }
    }

    /// The face under `point` (in the faces' pixels): the nearest whose box, a little enlarged, holds it.
    static func face(at point: CGPoint, in faces: [FaceLandmarks]) -> Int? {
        faces.indices.filter { faces[$0].bounds.insetBy(dx: -faces[$0].bounds.width * 0.15, dy: -faces[$0].bounds.height * 0.15).contains(point) }
            .min { hypot(faces[$0].bounds.midX - point.x, faces[$0].bounds.midY - point.y)
                < hypot(faces[$1].bounds.midX - point.x, faces[$1].bounds.midY - point.y) }
    }
}

