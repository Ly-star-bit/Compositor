import CoreGraphics
import Foundation

/// A gray mask held as bytes while it's worked on: 0 hides, 255 reveals, rows top-down as a layer's pixels are.
nonisolated struct MaskPlane: Sendable {
    let width: Int, height: Int
    var data: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        data = [UInt8](repeating: 0, count: width * height)
    }

    var isEmpty: Bool { !data.contains { $0 > 8 } }

    /// What `draw` paints white, anti-aliased, on black. The context is the app's usual y-down one, so landmarks (rows
    /// top-down) are drawn as they are.
    static func shape(width: Int, height: Int, _ draw: (CGContext) -> Void) throws -> MaskPlane {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.setFillColor(gray: 1, alpha: 1)
        draw(context)
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        var plane = MaskPlane(width: width, height: height)
        for y in 0..<height {
            let row = bytes + y * context.bytesPerRow
            for x in 0..<width { plane.data[y * width + x] = row[x] }
        }
        return plane
    }

    static func polygon(_ points: [CGPoint], width: Int, height: Int) throws -> MaskPlane {
        try shape(width: width, height: height) { context in
            guard points.count >= 3 else { return }
            context.addLines(between: points)
            context.closePath()
            context.fillPath()
        }
    }

    static func ellipse(center: CGPoint, radiusX: CGFloat, radiusY: CGFloat, angle: CGFloat, width: Int, height: Int) throws -> MaskPlane {
        try shape(width: width, height: height) { context in
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: angle)
            context.fillEllipse(in: CGRect(x: -radiusX, y: -radiusY, width: radiusX * 2, height: radiusY * 2))
        }
    }

    /// Smoothed by a Gaussian of about `sigma` pixels (three box passes), so a mask's edge feathers into the skin.
    func blurred(sigma: Double) -> MaskPlane {
        guard sigma >= 0.5, width > 1, height > 1 else { return self }
        let box = (12 * sigma * sigma / 3 + 1).squareRoot()
        let radius = max(1, Int(((box - 1) / 2).rounded()))
        var current = data
        var scratch = [UInt8](repeating: 0, count: data.count)
        let width = self.width, height = self.height
        for _ in 0..<3 {
            Self.boxPass(current, into: &scratch, width: width, height: height, radius: radius, horizontal: true)
            Self.boxPass(scratch, into: &current, width: width, height: height, radius: radius, horizontal: false)
        }
        var result = self
        result.data = current
        return result
    }

    private static func boxPass(_ source: [UInt8], into target: inout [UInt8], width: Int, height: Int, radius: Int, horizontal: Bool) {
        let lines = horizontal ? height : width, length = horizontal ? width : height
        let step = horizontal ? 1 : width, stride = horizontal ? width : 1
        let size = Float(radius * 2 + 1)
        source.withUnsafeBufferPointer { src in
            target.withUnsafeMutableBufferPointer { dst in
                for line in 0..<lines {
                    let base = line * stride
                    var sum: Float = 0
                    for k in -radius...radius { sum += Float(src[base + min(length - 1, max(0, k)) * step]) }
                    for i in 0..<length {
                        dst[base + i * step] = UInt8(min(255, max(0, (sum / size).rounded())))
                        let add = min(length - 1, i + radius + 1), drop = max(0, i - radius)
                        sum += Float(src[base + add * step]) - Float(src[base + drop * step])
                    }
                }
            }
        }
    }

    /// Where both are: the product, as coverages.
    func multiplied(by other: MaskPlane) -> MaskPlane {
        var result = self
        for i in data.indices { result.data[i] = UInt8((Int(data[i]) * Int(other.data[i]) + 127) / 255) }
        return result
    }

    /// What this covers that `other` doesn't.
    func subtracting(_ other: MaskPlane) -> MaskPlane {
        var result = self
        for i in data.indices { result.data[i] = UInt8((Int(data[i]) * (255 - Int(other.data[i])) + 127) / 255) }
        return result
    }

    func union(_ other: MaskPlane) -> MaskPlane {
        var result = self
        for i in data.indices { result.data[i] = max(data[i], other.data[i]) }
        return result
    }

    /// The part of the mask in columns `x0..<x1` and rows `y0..<y1`, as a mask of its own.
    func cropped(x0: Int, y0: Int, x1: Int, y1: Int) -> MaskPlane {
        var result = MaskPlane(width: x1 - x0, height: y1 - y0)
        for y in y0..<y1 { for x in x0..<x1 { result.data[(y - y0) * result.width + (x - x0)] = data[y * width + x] } }
        return result
    }

    /// `part` laid into this mask with its top left at `x0`, `y0`.
    mutating func paste(_ part: MaskPlane, x0: Int, y0: Int) {
        for y in 0..<part.height { for x in 0..<part.width { data[(y0 + y) * width + (x0 + x)] = part.data[y * part.width + x] } }
    }

    /// Every value times `factor` (0…1).
    func scaled(by factor: Double) -> MaskPlane {
        var result = self
        for i in data.indices { result.data[i] = UInt8(min(255, max(0, (Double(data[i]) * factor).rounded()))) }
        return result
    }

    /// The mask as an 8-bit gray image, the form a layer mask takes, stretched smoothly to `width` × `height`.
    func image(width outWidth: Int, height outHeight: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(data) as CFData),
              let small = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw ExportError.render }
        if outWidth == width && outHeight == height { return small }
        guard let context = CGContext(data: nil, width: outWidth, height: outHeight, bitsPerComponent: 8, bytesPerRow: outWidth,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw ExportError.render }
        context.interpolationQuality = .high
        context.draw(small, in: CGRect(x: 0, y: 0, width: outWidth, height: outHeight))
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }
}

/// The parts of a face a retouch works on, each a mask at the working size, then at the photo's.
nonisolated struct FaceMaskSet: Sendable {
    /// The face's skin: its outline with a forehead, less eyes, brows and lips, and less what isn't skin colored
    /// (hair across the forehead, glasses).
    var skin: MaskPlane
    var eyeWhites: MaskPlane
    var irises: MaskPlane
    var lips: MaskPlane
    /// Nil while the mouth is closed.
    var teeth: MaskPlane?
    var underEyes: MaskPlane
    var brows: MaskPlane
    var cheeks: MaskPlane
    /// The whole face's outline with the forehead, no gating: for what shapes light across it.
    var face: MaskPlane
    /// The nose's bridge and the middle of the forehead, where light lands.
    var highlights: MaskPlane
    /// A band round the face's edge, where its shade falls away: the jaw, the temples, the sides of the nose.
    var rim: MaskPlane
    /// Small spots on the skin, darker or redder than what's round them; nil when there are none.
    var blemishes: MaskPlane?
    /// The eyelids, where eye shadow goes.
    var lids: MaskPlane
    /// A line along each upper lid, with a short wing past the outer corner.
    var liner: MaskPlane
    /// The middle of the lower lip, where a gloss catches the light.
    var lipGloss: MaskPlane
    /// The hair about the face: the person's, in the colors of the hair above the forehead. Empty unless asked for.
    var hair: MaskPlane
    /// A small spot on each iris where a window's reflection would sit.
    var catchlights: MaskPlane
    /// Skin that is both brighter and paler than the skin round it: the shine. Empty unless asked for.
    var shine: MaskPlane
    /// Fine lines on the forehead, in the smile folds and under the eyes. Empty unless asked for.
    var wrinkles: MaskPlane
    /// Each face's box in the working pixels, for what is placed by the face as a whole (the relight).
    var boxes: [CGRect]
    var width: Int { skin.width }
    var height: Int { skin.height }

    func union(_ other: FaceMaskSet) -> FaceMaskSet {
        FaceMaskSet(skin: skin.union(other.skin), eyeWhites: eyeWhites.union(other.eyeWhites), irises: irises.union(other.irises),
                    lips: lips.union(other.lips),
                    teeth: teeth.flatMap { a in other.teeth.map { a.union($0) } ?? a } ?? other.teeth,
                    underEyes: underEyes.union(other.underEyes), brows: brows.union(other.brows), cheeks: cheeks.union(other.cheeks),
                    face: face.union(other.face), highlights: highlights.union(other.highlights), rim: rim.union(other.rim),
                    blemishes: blemishes.flatMap { a in other.blemishes.map { a.union($0) } ?? a } ?? other.blemishes,
                    lids: lids.union(other.lids), liner: liner.union(other.liner), lipGloss: lipGloss.union(other.lipGloss),
                    hair: hair.union(other.hair), catchlights: catchlights.union(other.catchlights),
                    shine: shine.union(other.shine), wrinkles: wrinkles.union(other.wrinkles), boxes: boxes + other.boxes)
    }
}

/// Face geometry in the working pixels, from the landmarks: the unit everything is sized by is the distance between
/// the eyes, and "up" is from the mouth to the eyes, so a face turned or tilted is read as it lies.
nonisolated struct FaceFrame: Sendable {
    var leftEyeCenter: CGPoint, rightEyeCenter: CGPoint
    var eyeDistance: CGFloat
    var up: CGVector
    var across: CGVector
    var mouthCenter: CGPoint
    var eyesMiddle: CGPoint

    init?(_ face: FaceLandmarks) {
        func mean(_ p: [CGPoint]) -> CGPoint {
            CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(p.count), y: p.map(\.y).reduce(0, +) / CGFloat(p.count))
        }
        guard !face.leftEye.isEmpty, !face.rightEye.isEmpty, !face.outerLips.isEmpty else { return nil }
        leftEyeCenter = face.leftPupil ?? mean(face.leftEye)
        rightEyeCenter = face.rightPupil ?? mean(face.rightEye)
        // Pupils can sit off the eye's middle when it looks aside; the eye's own middle sizes the face steadily.
        let lc = mean(face.leftEye), rc = mean(face.rightEye)
        eyeDistance = hypot(rc.x - lc.x, rc.y - lc.y)
        guard eyeDistance > 4 else { return nil }
        eyesMiddle = CGPoint(x: (lc.x + rc.x) / 2, y: (lc.y + rc.y) / 2)
        mouthCenter = mean(face.outerLips)
        var dx = eyesMiddle.x - mouthCenter.x, dy = eyesMiddle.y - mouthCenter.y
        let length = hypot(dx, dy)
        guard length > 1 else { return nil }
        dx /= length; dy /= length
        up = CGVector(dx: dx, dy: dy)
        // Across, toward the picture's right.
        across = CGVector(dx: -dy, dy: dx)
        if across.dx < 0 { across = CGVector(dx: -across.dx, dy: -across.dy) }
    }

    func point(_ origin: CGPoint, up u: CGFloat, across a: CGFloat) -> CGPoint {
        CGPoint(x: origin.x + up.dx * u + across.dx * a, y: origin.y + up.dy * u + across.dy * a)
    }
    var tilt: CGFloat { atan2(across.dy, across.dx) }
}

nonisolated enum FaceMasks {
    /// The masks for `faces` found in `photo`, merged over all of them, at the photo's own size. Worked out on a copy no
    /// more than `workSide` pixels across.
    /// `person`, the people in the photo as a gray mask, and `includeHair` make the hair mask too.
    static func masks(for faces: [FaceLandmarks], in photo: CGImage, workSide: Int = 1536, includeHair: Bool = false,
                      includeShine: Bool = false, includeWrinkles: Bool = false, person: CGImage? = nil) throws -> FaceMaskSet? {
        let factor = min(1, CGFloat(workSide) / CGFloat(max(photo.width, photo.height)))
        let width = max(1, Int((CGFloat(photo.width) * factor).rounded())), height = max(1, Int((CGFloat(photo.height) * factor).rounded()))
        let pixels = try workingPixels(photo, width: width, height: height)
        var personPlane: MaskPlane?
        if includeHair, let person {
            let context = try BrushRaster.context(width: width, height: height, mask: true)
            context.interpolationQuality = .high
            BrushRaster.draw(person, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
            if let bytes = context.data?.assumingMemoryBound(to: UInt8.self) {
                var plane = MaskPlane(width: width, height: height)
                for y in 0..<height { for x in 0..<width { plane.data[y * width + x] = bytes[y * context.bytesPerRow + x] } }
                personPlane = plane
            }
        }
        var merged: FaceMaskSet?
        for face in faces {
            guard let set = try masks(for: face.scaled(by: factor), pixels: pixels, width: width, height: height,
                                      includeHair: includeHair, includeShine: includeShine, includeWrinkles: includeWrinkles,
                                      person: personPlane) else { continue }
            merged = merged.map { $0.union(set) } ?? set
        }
        return merged
    }

    /// RGBA bytes of `photo` shrunk smoothly to `width` × `height`, rows top-down.
    static func workingPixels(_ photo: CGImage, width: Int, height: Int) throws -> [UInt8] {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.interpolationQuality = .high
        // The context is y-down already: flip back so the image isn't drawn upside down.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        context.draw(photo, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height { memcpy(&bytes[y * width * 4], data + y * context.bytesPerRow, width * 4) }
        return bytes
    }

    /// BT.601 lightness and blue and red differences, 0…255.
    @inline(__always) static func ycc(_ p: UnsafePointer<UInt8>) -> (y: Float, cb: Float, cr: Float) {
        let r = Float(p[0]), g = Float(p[1]), b = Float(p[2])
        return (0.299 * r + 0.587 * g + 0.114 * b, 128 - 0.168736 * r - 0.331264 * g + 0.5 * b, 128 + 0.5 * r - 0.418688 * g - 0.081312 * b)
    }

    /// The whole pixels from `low` to `high`, kept inside 0..<limit: empty when they miss it altogether, as a feature of a face
    /// cut off by the picture's edge does (Vision places its points past the edge), never a range that runs backward.
    static func span(_ low: CGFloat, _ high: CGFloat, limit: Int) -> Range<Int> {
        guard low.isFinite, high.isFinite, limit > 0 else { return 0..<0 }
        let lower = Int(min(CGFloat(limit), max(0, low.rounded(.down))))
        let upper = Int(min(CGFloat(limit), max(CGFloat(lower), high.rounded(.up))))
        return lower..<upper
    }

    /// The nose's foot, where the nostrils are: its point lowest on the face, whichever way the face is turned.
    static func noseBase(_ face: FaceLandmarks, _ frame: FaceFrame) -> CGPoint? {
        face.nose.min { ($0.x * frame.up.dx + $0.y * frame.up.dy) < ($1.x * frame.up.dx + $1.y * frame.up.dy) }
    }

    @inline(__always) static func smooth(_ x: Float, _ low: Float, _ high: Float) -> Float {
        let t = min(1, max(0, (x - low) / max(1e-6, high - low)))
        return t * t * (3 - 2 * t)
    }

    /// The middle values of what's inside `plane` where it is mostly covered: a face's own skin tone.
    private static func median(of values: [Float]) -> Float {
        values.isEmpty ? 0 : values.sorted()[values.count / 2]
    }

    static func masks(for face: FaceLandmarks, pixels: [UInt8], width: Int, height: Int, includeHair: Bool = false,
                      includeShine: Bool = false, includeWrinkles: Bool = false, person: MaskPlane? = nil) throws -> FaceMaskSet? {
        guard let frame = FaceFrame(face) else { return nil }
        let unit = frame.eyeDistance
        let feather = max(0.8, Double(unit) * 0.035)

        // The outline with a forehead above the brows: the contour, closed by an arc whose top is a hairline's height
        // over the eyes.
        var outline = face.contour
        if let first = outline.first, let last = outline.last, outline.count >= 5 {
            let center = CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
            let half = hypot(first.x - last.x, first.y - last.y) / 2
            let along = frame.across.dx * (first.x - center.x) + frame.across.dy * (first.y - center.y)
            let sign: CGFloat = along >= 0 ? 1 : -1
            let eyesAbove = frame.up.dx * (frame.eyesMiddle.x - center.x) + frame.up.dy * (frame.eyesMiddle.y - center.y)
            let top = max(unit * 0.9, eyesAbove + unit * 1.1)
            // From the last point back over the top to the first.
            for step in 1..<12 {
                let angle = CGFloat(step) / 12 * .pi
                outline.append(frame.point(center, up: top * sin(angle), across: -sign * half * cos(angle)))
            }
        } else {
            outline += face.leftBrow.reversed() + face.rightBrow.reversed()
        }
        let faceShape = try MaskPlane.polygon(outline, width: width, height: height).blurred(sigma: feather * 1.5)

        // Where skin is not: eyes, brows and lips, each a little larger than itself.
        func grown(_ points: [CGPoint], by amount: CGFloat) -> [CGPoint] {
            guard !points.isEmpty else { return [] }
            let cx = points.map(\.x).reduce(0, +) / CGFloat(points.count), cy = points.map(\.y).reduce(0, +) / CGFloat(points.count)
            return points.map { p in
                let dx = p.x - cx, dy = p.y - cy, d = max(0.001, hypot(dx, dy))
                return CGPoint(x: p.x + dx / d * amount, y: p.y + dy / d * amount)
            }
        }
        let eyes = [face.leftEye, face.rightEye]
        var notSkin = MaskPlane(width: width, height: height)
        for eye in eyes where eye.count >= 3 {
            notSkin = notSkin.union(try MaskPlane.polygon(grown(eye, by: unit * 0.07), width: width, height: height))
        }
        for brow in [face.leftBrow, face.rightBrow] where brow.count >= 2 {
            let thick = try MaskPlane.shape(width: width, height: height) { context in
                context.setStrokeColor(gray: 1, alpha: 1)
                context.setLineWidth(max(2, unit * 0.16))
                context.setLineCap(.round); context.setLineJoin(.round)
                context.addLines(between: brow)
                context.strokePath()
            }
            notSkin = notSkin.union(thick)
        }
        notSkin = notSkin.union(try MaskPlane.polygon(grown(face.outerLips, by: unit * 0.05), width: width, height: height))
        notSkin = notSkin.blurred(sigma: feather)

        // Skin color, read from a patch of each cheek: where the pixels are far from it, or much darker, it's hair or
        // frames, not skin.
        let samples = cheekSamples(frame, face: face, unit: unit, pixels: pixels, width: width, height: height)
        var gate = MaskPlane(width: width, height: height)
        if let skinTone = samples {
            pixels.withUnsafeBufferPointer { buffer in
                for y in 0..<height {
                    for x in 0..<width where faceShape.data[y * width + x] > 4 {
                        let c = ycc(buffer.baseAddress! + (y * width + x) * 4)
                        let colorDistance = hypot(c.cb - skinTone.cb, c.cr - skinTone.cr)
                        let color = 1 - smooth(colorDistance, 16, 38)
                        let light = smooth(c.y, skinTone.y * 0.28, skinTone.y * 0.5)
                        gate.data[y * width + x] = UInt8(min(255, max(0, color * light * 255)))
                    }
                }
            }
            gate = gate.blurred(sigma: feather)
        } else {
            gate.data = [UInt8](repeating: 255, count: gate.data.count)
        }
        let skin = faceShape.subtracting(notSkin).multiplied(by: gate)

        // Eyes: the opening, the iris a disk about the pupil, the white what's left that isn't dark or colored.
        var whites = MaskPlane(width: width, height: height), irises = MaskPlane(width: width, height: height)
        for (eye, pupil) in [(face.leftEye, face.leftPupil), (face.rightEye, face.rightPupil)] where eye.count >= 3 {
            let xs = eye.map(\.x), ys = eye.map(\.y)
            let eyeWidth = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
            let center = pupil ?? CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
            let opening = try MaskPlane.polygon(eye, width: width, height: height).blurred(sigma: max(0.6, Double(eyeWidth) * 0.02))
            let iris = try MaskPlane.ellipse(center: center, radiusX: eyeWidth * 0.22, radiusY: eyeWidth * 0.22, angle: 0,
                                             width: width, height: height).blurred(sigma: max(0.6, Double(eyeWidth) * 0.02))
            irises = irises.union(opening.multiplied(by: iris))
            let around = try MaskPlane.ellipse(center: center, radiusX: eyeWidth * 0.27, radiusY: eyeWidth * 0.27, angle: 0,
                                               width: width, height: height).blurred(sigma: max(0.8, Double(eyeWidth) * 0.03))
            var white = opening.subtracting(around)
            // Whites are bright and gray: drop dark lashes and colored lids from it.
            pixels.withUnsafeBufferPointer { buffer in
                var peak: Float = 1
                let rows = span(ys.min()! - 1, ys.max()! + 2, limit: height), columns = span(xs.min()! - 1, xs.max()! + 2, limit: width)
                for y in rows {
                    for x in columns where white.data[y * width + x] > 100 {
                        peak = max(peak, ycc(buffer.baseAddress! + (y * width + x) * 4).y)
                    }
                }
                for y in rows {
                    for x in columns where white.data[y * width + x] > 0 {
                        let c = ycc(buffer.baseAddress! + (y * width + x) * 4)
                        let bright = smooth(c.y, peak * 0.4, peak * 0.62)
                        let gray = 1 - smooth(hypot(c.cb - 128, c.cr - 128), 14, 34)
                        white.data[y * width + x] = UInt8(min(255, max(0, Float(white.data[y * width + x]) * bright * max(gray, 0.35))))
                    }
                }
            }
            whites = whites.union(white)
        }

        // Catch lights: a small spot toward the upper left of each iris.
        var catchlights = MaskPlane(width: width, height: height)
        for (eye, pupil) in [(face.leftEye, face.leftPupil), (face.rightEye, face.rightPupil)] where eye.count >= 3 {
            let xs = eye.map(\.x), ys = eye.map(\.y)
            let eyeWidth = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
            let middle = pupil ?? CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
            let radius = eyeWidth * 0.22
            let spot = try MaskPlane.ellipse(center: frame.point(middle, up: radius * 0.4, across: -radius * 0.4), radiusX: max(1, radius * 0.22),
                                             radiusY: max(1, radius * 0.22), angle: 0, width: width, height: height)
                .blurred(sigma: max(0.5, Double(radius) * 0.1))
            let opening = try MaskPlane.polygon(eye, width: width, height: height)
            catchlights = catchlights.union(spot.multiplied(by: opening))
        }

        // Lips: between the outer outline and the opening.
        // The landmarks sit just inside the visible edge of the lips: the outline is grown a little to reach it.
        let lipsAcross = face.outerLips.map { $0.x * frame.across.dx + $0.y * frame.across.dy }
        let mouthWidth = (lipsAcross.max() ?? 0) - (lipsAcross.min() ?? 0)
        var lips = try MaskPlane.polygon(grown(face.outerLips, by: max(0.5, mouthWidth * 0.012)), width: width, height: height)
            .blurred(sigma: max(0.6, Double(unit) * 0.012))
        var teeth: MaskPlane?
        if face.innerLips.count >= 4 {
            let inner = try MaskPlane.polygon(face.innerLips, width: width, height: height)
            lips = lips.subtracting(inner.blurred(sigma: max(0.6, Double(unit) * 0.012)))
            // Teeth show only when the mouth is open: its opening tall enough, in the mouth's width.
            let ys = face.innerLips.map(\.y), xs = face.innerLips.map(\.x)
            let opening = ys.max()! - ys.min()!
            let mouth = max(1, xs.max()! - xs.min()!)
            if opening / mouth > 0.1 {
                var tooth: MaskPlane
                // The opening, a little in from its edge so lips don't tint; then only what's bright and not red.
                let shrunk = try MaskPlane.polygon(grown(face.innerLips, by: -unit * 0.025), width: width, height: height)
                tooth = shrunk.blurred(sigma: max(0.6, Double(unit) * 0.01))
                pixels.withUnsafeBufferPointer { buffer in
                    var peak: Float = 1
                    for i in stride(from: 0, to: tooth.data.count, by: 1) where tooth.data[i] > 200 {
                        peak = max(peak, ycc(buffer.baseAddress! + i * 4).y)
                    }
                    for i in 0..<tooth.data.count where tooth.data[i] > 0 {
                        let c = ycc(buffer.baseAddress! + i * 4)
                        let bright = smooth(c.y, peak * 0.45, peak * 0.7)
                        let notRed = 1 - smooth(c.cr - 128, 12, 30)
                        tooth.data[i] = UInt8(min(255, max(0, Float(tooth.data[i]) * bright * notRed)))
                    }
                }
                tooth = tooth.blurred(sigma: 0.8)
                if !tooth.isEmpty { teeth = tooth }
            }
        }

        // Under the eyes: an oval below each, the dark circle's place, kept off the eye itself.
        var under = MaskPlane(width: width, height: height)
        for (eye, center) in [(face.leftEye, frame.leftEyeCenter), (face.rightEye, frame.rightEyeCenter)] where eye.count >= 3 {
            let at = frame.point(center, up: -unit * 0.2, across: 0)
            let oval = try MaskPlane.ellipse(center: at, radiusX: unit * 0.3, radiusY: unit * 0.15, angle: frame.tilt, width: width, height: height)
            let keepOut = try MaskPlane.polygon(grown(eye, by: unit * 0.03), width: width, height: height).blurred(sigma: feather)
            under = under.union(oval.blurred(sigma: Double(unit) * 0.06).subtracting(keepOut))
        }
        under = under.multiplied(by: faceShape).multiplied(by: gate)

        // Brows, and the cheeks: apple-shaped ovals under the outer eyes, toward the mouth.
        var brows = MaskPlane(width: width, height: height)
        for brow in [face.leftBrow, face.rightBrow] where brow.count >= 2 {
            brows = brows.union(try MaskPlane.shape(width: width, height: height) { context in
                context.setStrokeColor(gray: 1, alpha: 1)
                context.setLineWidth(max(2, unit * 0.11))
                context.setLineCap(.round); context.setLineJoin(.round)
                context.addLines(between: brow)
                context.strokePath()
            })
        }
        brows = brows.blurred(sigma: max(0.6, Double(unit) * 0.012))
        var cheeks = MaskPlane(width: width, height: height)
        for (center, side) in [(frame.leftEyeCenter, CGFloat(-1)), (frame.rightEyeCenter, CGFloat(1))] {
            let at = frame.point(center, up: -unit * 0.65, across: side * unit * 0.12)
            cheeks = cheeks.union(try MaskPlane.ellipse(center: at, radiusX: unit * 0.28, radiusY: unit * 0.2, angle: frame.tilt,
                                                        width: width, height: height).blurred(sigma: Double(unit) * 0.09))
        }
        cheeks = cheeks.multiplied(by: skin.blurred(sigma: 2))

        // Light along the nose's bridge and the forehead's middle.
        var highlights = MaskPlane(width: width, height: height)
        if let tip = noseBase(face, frame) {
            let length = hypot(tip.x - frame.eyesMiddle.x, tip.y - frame.eyesMiddle.y)
            let middle = CGPoint(x: (tip.x + frame.eyesMiddle.x) / 2, y: (tip.y + frame.eyesMiddle.y) / 2)
            highlights = try MaskPlane.ellipse(center: middle, radiusX: unit * 0.07, radiusY: max(unit * 0.2, length * 0.45), angle: frame.tilt,
                                               width: width, height: height)
        }
        highlights = highlights.union(try MaskPlane.ellipse(center: frame.point(frame.eyesMiddle, up: unit * 0.62, across: 0),
                                                            radiusX: unit * 0.34, radiusY: unit * 0.17, angle: frame.tilt,
                                                            width: width, height: height))
        highlights = highlights.blurred(sigma: Double(unit) * 0.08).multiplied(by: skin.blurred(sigma: 2))

        // The face's edge: its outline less a smaller oval inside it, in the face's own up and across.
        var rim = MaskPlane(width: width, height: height)
        let along = face.contour.map { (a: $0.x * frame.across.dx + $0.y * frame.across.dy, u: $0.x * frame.up.dx + $0.y * frame.up.dy) }
        if let minA = along.map(\.a).min(), let maxA = along.map(\.a).max(), let chin = along.map(\.u).min() {
            let eyesUp = frame.eyesMiddle.x * frame.up.dx + frame.eyesMiddle.y * frame.up.dy
            let top = eyesUp + unit * 1.0
            let midA = (minA + maxA) / 2, midU = (top + chin) / 2
            let center = CGPoint(x: midA * frame.across.dx + midU * frame.up.dx, y: midA * frame.across.dy + midU * frame.up.dy)
            let inner = try MaskPlane.ellipse(center: center, radiusX: (maxA - minA) / 2 * 0.78, radiusY: (top - chin) / 2 * 0.8,
                                              angle: frame.tilt, width: width, height: height).blurred(sigma: Double(unit) * 0.14)
            rim = faceShape.subtracting(inner).multiplied(by: gate)
        }

        let spots = try blemishes(pixels: pixels, skin: skin, face: face, frame: frame, width: width, height: height)

        // Makeup's places: the lids above the eyes, a line along the upper lashes, a gloss on the lower lip.
        func dotUp(_ p: CGPoint) -> CGFloat { p.x * frame.up.dx + p.y * frame.up.dy }
        func dotAcross(_ p: CGPoint) -> CGFloat { p.x * frame.across.dx + p.y * frame.across.dy }
        var lids = MaskPlane(width: width, height: height), liner = MaskPlane(width: width, height: height)
        for (eye, center, outer) in [(face.leftEye, frame.leftEyeCenter, CGFloat(-1)), (face.rightEye, frame.rightEyeCenter, CGFloat(1))]
        where eye.count >= 3 {
            let eyeMiddle = CGPoint(x: eye.map(\.x).reduce(0, +) / CGFloat(eye.count), y: eye.map(\.y).reduce(0, +) / CGFloat(eye.count))
            let lid = try MaskPlane.ellipse(center: frame.point(eyeMiddle, up: unit * 0.2, across: outer * unit * 0.02),
                                            radiusX: unit * 0.31, radiusY: unit * 0.17, angle: frame.tilt, width: width, height: height)
            let opening = try MaskPlane.polygon(grown(eye, by: unit * 0.015), width: width, height: height)
            var lidPlane = lid.blurred(sigma: Double(unit) * 0.045).subtracting(opening.blurred(sigma: feather))
            // Full at the lash line, a third as strong toward the brow, as a shadow's crease gradient fades.
            let reach = Double(unit) * 0.3
            let lashLine = eye.map { dotUp($0) }.max() ?? dotUp(eyeMiddle)
            for y in span(eyeMiddle.y - unit * 0.6, eyeMiddle.y + unit * 0.6 + 1, limit: height) {
                for x in span(eyeMiddle.x - unit * 0.6, eyeMiddle.x + unit * 0.6 + 1, limit: width) {
                    let i = y * width + x
                    guard lidPlane.data[i] > 0 else { continue }
                    let above = Double(dotUp(CGPoint(x: x, y: y)) - lashLine)
                    let t = min(1, max(0, above / reach))
                    lidPlane.data[i] = UInt8(min(255, max(0, Double(lidPlane.data[i]) * (1 - 0.65 * t))))
                }
            }
            lids = lids.union(lidPlane)
            // The upper edge of the eye, from one corner to the other, then a wing out and up from the outer corner.
            let upper = eye.filter { dotUp($0) >= dotUp(eyeMiddle) - unit * 0.01 }.sorted { dotAcross($0) < dotAcross($1) }
            if upper.count >= 2 {
                var line = upper
                let end = outer < 0 ? upper.first! : upper.last!
                line = outer < 0 ? [frame.point(end, up: unit * 0.07, across: -unit * 0.1)] + line : line + [frame.point(end, up: unit * 0.07, across: unit * 0.1)]
                liner = liner.union(try MaskPlane.shape(width: width, height: height) { context in
                    context.setStrokeColor(gray: 1, alpha: 1)
                    context.setLineWidth(max(1.5, unit * 0.04))
                    context.setLineCap(.round); context.setLineJoin(.round)
                    context.addLines(between: line)
                    context.strokePath()
                }.blurred(sigma: max(0.5, Double(unit) * 0.008)))
            }
        }
        lids = lids.multiplied(by: faceShape)
        var lipGloss = MaskPlane(width: width, height: height)
        let lower = face.outerLips.filter { dotUp($0) <= dotUp(frame.mouthCenter) }
        if lower.count >= 3 {
            let centerPoint = CGPoint(x: lower.map(\.x).reduce(0, +) / CGFloat(lower.count), y: lower.map(\.y).reduce(0, +) / CGFloat(lower.count))
            let spread = (lower.map { dotAcross($0) }.max() ?? 0) - (lower.map { dotAcross($0) }.min() ?? 0)
            lipGloss = try MaskPlane.ellipse(center: frame.point(centerPoint, up: unit * 0.015, across: 0), radiusX: max(2, spread * 0.28),
                                             radiusY: max(1.5, unit * 0.035), angle: frame.tilt, width: width, height: height)
                .blurred(sigma: Double(unit) * 0.02).multiplied(by: lips)
        }

        return FaceMaskSet(skin: skin, eyeWhites: whites, irises: irises, lips: lips, teeth: teeth, underEyes: under, brows: brows,
                           cheeks: cheeks, face: faceShape, highlights: highlights, rim: rim, blemishes: spots,
                           lids: lids, liner: liner, lipGloss: lipGloss,
                           hair: includeHair ? hairMask(frame: frame, faceShape: faceShape, skin: skin, brows: brows, pixels: pixels,
                                                         person: person, width: width, height: height) : MaskPlane(width: width, height: height),
                           catchlights: catchlights,
                           shine: includeShine ? (shineMask(pixels: pixels, skin: skin, unit: unit, width: width, height: height)
                                                  ?? MaskPlane(width: width, height: height)) : MaskPlane(width: width, height: height),
                           wrinkles: includeWrinkles ? (wrinkleMask(face: face, frame: frame, pixels: pixels, skin: skin, under: under,
                                                                    width: width, height: height) ?? MaskPlane(width: width, height: height))
                                                     : MaskPlane(width: width, height: height),
                           boxes: [face.bounds])
    }

    /// Spots on the skin. Each pixel is scored by how far it is darker or redder than the skin round it, in units of that skin's
    /// own spread (so a smooth cheek and a freckled one need different jumps to count). The pixels over the threshold are
    /// grouped into spots, and a group is kept only if it looks like a blemish: small, roundish, with skin all round it, and
    /// not a mole (dark, round and not red, which stay). Nil when there are none.
    static func blemishes(pixels: [UInt8], skin: MaskPlane, face: FaceLandmarks, frame: FaceFrame, width: Int, height: Int,
                          threshold: Float = 4.5) throws -> MaskPlane? {
        let unit = frame.eyeDistance
        var light = MaskPlane(width: width, height: height), red = MaskPlane(width: width, height: height)
        pixels.withUnsafeBufferPointer { buffer in
            for i in 0..<(width * height) where skin.data[i] > 40 {
                let c = ycc(buffer.baseAddress! + i * 4)
                light.data[i] = UInt8(min(255, max(0, c.y)))
                red.data[i] = UInt8(min(255, max(0, c.cr - 64)))
            }
        }
        // Skin only counts where it is skin: its own average stands in beyond it, so its edge isn't a spot.
        let sigma = Double(unit) * 0.1
        let skinBlur = skin.blurred(sigma: sigma)
        let lightBlur = light.blurred(sigma: sigma), redBlur = red.blurred(sigma: sigma)
        let count = width * height
        var dark = [Float](repeating: 0, count: count), flush = [Float](repeating: 0, count: count)
        var interior: [Int] = []
        for i in 0..<count where skin.data[i] > 200 && skinBlur.data[i] > 235 {
            let weight = Float(skinBlur.data[i]) / 255
            dark[i] = Float(lightBlur.data[i]) / weight - Float(light.data[i])
            flush[i] = Float(red.data[i]) - Float(redBlur.data[i]) / weight
            interior.append(i)
        }
        guard interior.count > 200 else { return nil }
        /// The skin's own spread: the median absolute deviation of what's left over, as a standard deviation.
        func spread(_ values: [Float]) -> Float {
            let step = max(1, values.count / 6000)
            let sample = stride(from: 0, to: values.count, by: step).map { values[$0] }.sorted()
            let middle = sample[sample.count / 2]
            let deviations = sample.map { abs($0 - middle) }.sorted()
            return max(1.5, 1.4826 * deviations[deviations.count / 2])
        }
        let darkSigma = spread(interior.map { dark[$0] }), flushSigma = spread(interior.map { flush[$0] })
        var score = [Float](repeating: 0, count: count)
        for i in interior { score[i] = max(dark[i] / darkSigma, flush[i] / flushSigma) }

        // Spots: the pixels over the threshold, joined to the ones beside them.
        var label = [Int32](repeating: 0, count: count)
        var kept = MaskPlane(width: width, height: height)
        var next: Int32 = 0
        let minArea = max(4, Int(Double(unit * unit) * 0.0004)), longest = Double(unit) * 0.16
        var queue: [Int] = []
        for start in interior where score[start] > threshold && label[start] == 0 {
            next += 1
            label[start] = next
            queue.removeAll(keepingCapacity: true)
            queue.append(start)
            var head = 0
            var minX = width, maxX = 0, minY = height, maxY = 0, peak: Float = 0, darkPeak: Float = 0, flushPeak: Float = 0
            while head < queue.count {
                let i = queue[head]; head += 1
                let x = i % width, y = i / width
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                peak = max(peak, score[i]); darkPeak = max(darkPeak, dark[i] / darkSigma); flushPeak = max(flushPeak, flush[i] / flushSigma)
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < width, ny < height else { continue }
                    let j = ny * width + nx
                    if label[j] == 0, score[j] > threshold { label[j] = next; queue.append(j) }
                }
            }
            let w = Double(maxX - minX + 1), h = Double(maxY - minY + 1)
            let fill = Double(queue.count) / (w * h)
            // Too small to be real, too big or too long (a crease, a hair, a shadow), or too ragged.
            guard queue.count >= minArea, max(w, h) <= longest, max(w, h) / min(w, h) <= 3.2, fill >= 0.35 else { continue }
            // A mole: dark, round, solid, strongly so and not red. It stays.
            if darkPeak > threshold * 1.8, flushPeak < threshold * 0.6, fill >= 0.6, max(w, h) / min(w, h) <= 1.6 { continue }
            // Skin all round it, and none of the ring is itself a spot's edge: a patch beside a nostril or a lip corner fails.
            let reach = max(2, Int((max(w, h) * 0.8).rounded()))
            var ringSkin = 0, ringTotal = 0, ringHigh = 0
            for y in max(0, minY - reach)...min(height - 1, maxY + reach) {
                for x in max(0, minX - reach)...min(width - 1, maxX + reach) {
                    let i = y * width + x
                    if label[i] == next { continue }
                    let nearX = x < minX ? minX - x : (x > maxX ? x - maxX : 0), nearY = y < minY ? minY - y : (y > maxY ? y - maxY : 0)
                    guard nearX <= reach, nearY <= reach, nearX != 0 || nearY != 0 else { continue }
                    ringTotal += 1
                    if skin.data[i] > 200 { ringSkin += 1 }
                    if score[i] > threshold * 0.7 { ringHigh += 1 }
                }
            }
            guard ringTotal > 0, Double(ringSkin) / Double(ringTotal) >= 0.85, Double(ringHigh) / Double(ringTotal) < 0.25 else { continue }
            for i in queue { kept.data[i] = 255 }
        }
        // Not the nostrils and their shadow.
        if let tip = noseBase(face, frame) {
            let nostrils = try MaskPlane.ellipse(center: tip, radiusX: unit * 0.3, radiusY: unit * 0.22, angle: frame.tilt, width: width, height: height)
                .blurred(sigma: Double(unit) * 0.05)
            kept = kept.subtracting(nostrils)
        }
        // A little wider than the spot, so the smoothing covers its edge.
        let spots = kept.blurred(sigma: max(1, Double(unit) * 0.015)).scaled(by: 2.2).multiplied(by: skin)
        return spots.isEmpty ? nil : spots
    }

    /// `values` blurred by about `sigma` pixels (three box passes), for second differences that mustn't read the grain.
    static func blurredFloat(_ values: [Float], width: Int, height: Int, sigma: Double) -> [Float] {
        guard sigma >= 0.5, width > 1, height > 1 else { return values }
        let box = (12 * sigma * sigma / 3 + 1).squareRoot()
        let radius = max(1, Int(((box - 1) / 2).rounded()))
        let size = Float(radius * 2 + 1)
        var current = values, scratch = [Float](repeating: 0, count: values.count)
        func pass(_ source: [Float], into target: inout [Float], horizontal: Bool) {
            let lines = horizontal ? height : width, length = horizontal ? width : height
            let step = horizontal ? 1 : width, stride = horizontal ? width : 1
            for line in 0..<lines {
                let base = line * stride
                var sum: Float = 0
                for k in -radius...radius { sum += source[base + min(length - 1, max(0, k)) * step] }
                for i in 0..<length {
                    target[base + i * step] = sum / size
                    sum += source[base + min(length - 1, i + radius + 1) * step] - source[base + max(0, i - radius) * step]
                }
            }
        }
        for _ in 0..<3 {
            pass(current, into: &scratch, horizontal: true)
            pass(scratch, into: &current, horizontal: false)
        }
        return current
    }

    /// How much each pixel of `luma` lies on a thin dark line: the larger curvature of the smoothed lightness across it, in
    /// units of the picture's own spread of curvature, kept to where the smaller one (along it) is small, so a round dot or a
    /// step edge is no line. 0…1.
    static func lineScore(_ luma: [Float], width: Int, height: Int, sigma: Double) -> [Float] {
        guard width > 2, height > 2, luma.count == width * height else { return [Float](repeating: 0, count: luma.count) }
        let blurred = blurredFloat(luma, width: width, height: height, sigma: sigma)
        var big = [Float](repeating: 0, count: luma.count), small = big, slope = big
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let dxx = blurred[i - 1] - 2 * blurred[i] + blurred[i + 1], dyy = blurred[i - width] - 2 * blurred[i] + blurred[i + width]
                let dxy = (blurred[i + width + 1] - blurred[i + width - 1] - blurred[i - width + 1] + blurred[i - width - 1]) / 4
                let mean = (dxx + dyy) / 2, spread = (((dxx - dyy) / 2) * ((dxx - dyy) / 2) + dxy * dxy).squareRoot()
                big[i] = mean + spread; small[i] = mean - spread
                let gx = (blurred[i + 1] - blurred[i - 1]) / 2, gy = (blurred[i + width] - blurred[i - width]) / 2
                slope[i] = (gx * gx + gy * gy).squareRoot()
            }
        }
        // The curvature's usual size and spread, from a sample: what stands well above it is a line.
        let sample = stride(from: 0, to: big.count, by: max(1, big.count / 8000)).map { big[$0] }.sorted()
        let middle = sample[sample.count / 2]
        let deviation = max(0.05, 1.4826 * sample.map { abs($0 - middle) }.sorted()[sample.count / 2])
        var score = [Float](repeating: 0, count: luma.count)
        for i in luma.indices where big[i] > 0 {
            let strength = smooth((big[i] - middle) / deviation, 3, 6)
            let lineness = smooth(1 - abs(small[i]) / big[i], 0.45, 0.75)
            // The middle of a line is level; the shoulder of an edge is steep, and curves the same way.
            let edge = smooth(slope[i] / (Float(sigma) * big[i]), 0.35, 0.9)
            score[i] = strength * lineness * (1 - edge)
        }
        return score
    }

    /// Fine lines in the forehead, the smile folds and under the eyes, as a soft mask along them. Nil when none are found.
    static func wrinkleMask(face: FaceLandmarks, frame: FaceFrame, pixels: [UInt8], skin: MaskPlane, under: MaskPlane,
                            width: Int, height: Int) -> MaskPlane? {
        let unit = frame.eyeDistance
        // The places lines lie: the forehead above the brows, a band from each nose wing to the mouth's corner, under the eyes.
        guard var zone = try? MaskPlane.ellipse(center: frame.point(frame.eyesMiddle, up: unit * 0.85, across: 0), radiusX: unit * 0.9,
                                                radiusY: unit * 0.32, angle: frame.tilt, width: width, height: height) else { return nil }
        zone = zone.blurred(sigma: Double(unit) * 0.04)
        let acrossOf = { (p: CGPoint) in p.x * frame.across.dx + p.y * frame.across.dy }
        if let wingLeft = face.nose.min(by: { acrossOf($0) < acrossOf($1) }), let wingRight = face.nose.max(by: { acrossOf($0) < acrossOf($1) }),
           let cornerLeft = face.outerLips.min(by: { acrossOf($0) < acrossOf($1) }), let cornerRight = face.outerLips.max(by: { acrossOf($0) < acrossOf($1) }) {
            for (wing, corner, side) in [(wingLeft, cornerLeft, CGFloat(-1)), (wingRight, cornerRight, CGFloat(1))] {
                let from = frame.point(wing, up: -unit * 0.03, across: side * unit * 0.05), to = frame.point(corner, up: unit * 0.02, across: side * unit * 0.12)
                if let band = try? MaskPlane.shape(width: width, height: height, { context in
                    context.setStrokeColor(gray: 1, alpha: 1)
                    context.setLineWidth(max(2, unit * 0.22))
                    context.setLineCap(.round)
                    context.addLines(between: [from, to])
                    context.strokePath()
                }) { zone = zone.union(band.blurred(sigma: Double(unit) * 0.04)) }
            }
        }
        zone = zone.union(under).multiplied(by: skin)
        guard let box = box(of: zone, over: 40, margin: Int(unit * 0.1)) else { return nil }
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        guard w > 8, h > 8 else { return nil }
        var luma = [Float](repeating: 0, count: w * h)
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<h { for x in 0..<w { luma[y * w + x] = ycc(buffer.baseAddress! + ((box.y0 + y) * width + box.x0 + x) * 4).y } }
        }
        let scores = lineScore(luma, width: w, height: h, sigma: max(1, Double(unit) * 0.012))
        var lines = MaskPlane(width: w, height: h)
        let place = zone.cropped(x0: box.x0, y0: box.y0, x1: box.x1, y1: box.y1)
        var peak: UInt8 = 0
        for j in 0..<(w * h) {
            let value = UInt8(min(255, scores[j] * Float(place.data[j])))
            lines.data[j] = value
            peak = max(peak, value)
        }
        guard peak >= 60 else { return nil }
        var full = MaskPlane(width: width, height: height)
        full.paste(lines.blurred(sigma: max(0.8, Double(unit) * 0.01)).scaled(by: 1.6), x0: box.x0, y0: box.y0)
        return full
    }

    /// A `weights`-weighted copy of `values` (0…255 each) as bytes, for a blur that is a weighted average.
    private static func weighted(_ values: [Float], _ weights: MaskPlane) -> MaskPlane {
        var plane = MaskPlane(width: weights.width, height: weights.height)
        for i in values.indices { plane.data[i] = UInt8(min(255, max(0, (values[i] * Float(weights.data[i]) / 255).rounded()))) }
        return plane
    }

    /// The weighted average of `values` about each pixel, from `blurred`, the blur of `weighted(values, weights)`, and
    /// `weightBlur`, the blur of the weights: blur(x·w) / blur(w), so what carries no weight (lips, hair, background)
    /// counts for nothing in the average.
    private static func average(_ blurred: MaskPlane, _ weightBlur: MaskPlane, at i: Int) -> Float {
        Float(blurred.data[i]) / max(0.004, Float(weightBlur.data[i]) / 255)
    }

    /// The box round `plane`'s pixels over `threshold`, grown by `margin`, as columns `x0..<x1` and rows `y0..<y1`; nil if none.
    private static func box(of plane: MaskPlane, over threshold: UInt8, margin: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int)? {
        var minX = plane.width, minY = plane.height, maxX = -1, maxY = -1
        for y in 0..<plane.height {
            for x in 0..<plane.width where plane.data[y * plane.width + x] > threshold {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return (max(0, minX - margin), max(0, minY - margin), min(plane.width, maxX + margin + 1), min(plane.height, maxY + margin + 1))
    }

    /// The shine on a face's skin: where it is brighter and also paler than the skin round it, read on its smooth, low-frequency
    /// layer, against a reference skin tone worked out twice (the second time without the bright places the first found, so
    /// the shine doesn't pull its own reference up). 0 where there's none; nil when nothing reaches the threshold.
    static func shineMask(pixels: [UInt8], skin: MaskPlane, unit: CGFloat, width: Int, height: Int) -> MaskPlane? {
        guard let box = box(of: skin, over: 60, margin: Int(unit * 0.6)) else { return nil }
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        var weight = skin.cropped(x0: box.x0, y0: box.y0, x1: box.x1, y1: box.y1)
        // Only pixels that are surely skin count (the mask's soft edge still holds the lips' and hair's own colors), in the weights
        // as well as the values, so the two agree.
        for j in weight.data.indices where weight.data[j] <= 200 { weight.data[j] = 0 }
        var luma = [Float](repeating: 0, count: w * h), chroma = [Float](repeating: 0, count: w * h)
        // Chroma is held at 2.8 times its size, to fill a byte.
        let chromaScale: Float = 2.8
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<h { for x in 0..<w {
                let j = y * w + x
                guard weight.data[j] > 200 else { continue }
                let q = ycc(buffer.baseAddress! + ((box.y0 + y) * width + box.x0 + x) * 4)
                luma[j] = q.y
                chroma[j] = min(255, hypot(q.cb - 128, q.cr - 128) * chromaScale)
            } }
        }
        let low = Double(unit) * 0.05, reference = Double(unit) * 0.5
        let weightLow = weight.blurred(sigma: low), lumaLow = weighted(luma, weight).blurred(sigma: low)
        let chromaLow = weighted(chroma, weight).blurred(sigma: low)
        let weightRef = weight.blurred(sigma: reference), lumaRef = weighted(luma, weight).blurred(sigma: reference)
        // The reference again, over the skin that isn't itself shining.
        var rest = weight
        for j in 0..<(w * h) where weight.data[j] > 0 {
            let over = average(lumaLow, weightLow, at: j) - average(lumaRef, weightRef, at: j)
            rest.data[j] = UInt8(min(255, max(0, Float(weight.data[j]) * (1 - smooth(over, 8, 20)))))
        }
        let restRef = rest.blurred(sigma: reference)
        let lumaRef1 = weighted(luma, rest).blurred(sigma: reference), chromaRef1 = weighted(chroma, rest).blurred(sigma: reference)
        var score = MaskPlane(width: w, height: h)
        var peak: UInt8 = 0
        for j in 0..<(w * h) where weight.data[j] > 200 && weightLow.data[j] > 200 && restRef.data[j] > 40 {
            let brighter = average(lumaLow, weightLow, at: j) - average(lumaRef1, restRef, at: j)
            let paler = (average(chromaRef1, restRef, at: j) - average(chromaLow, weightLow, at: j)) / chromaScale
            let value = UInt8(min(255, smooth(brighter, 6, 20) * smooth(paler, 1.0, 4.5) * 255))
            score.data[j] = value
            peak = max(peak, value)
        }
        guard peak >= 38 else { return nil }
        var full = MaskPlane(width: width, height: height)
        full.paste(score.blurred(sigma: max(1, Double(unit) * 0.02)), x0: box.x0, y0: box.y0)
        return full
    }

    /// The skin's own color, smoothed: every pixel the weighted average of the skin round it (`sigma` pixels), so lips, hair
    /// and background take no part; as an image the size of the working pixels, beyond the skin the face's mean skin color.
    static func skinColorField(pixels: [UInt8], skin: MaskPlane, sigma: Double, width: Int, height: Int) throws -> CGImage? {
        guard let box = box(of: skin, over: 60, margin: Int(sigma * 2)) else { return nil }
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        var weight = skin.cropped(x0: box.x0, y0: box.y0, x1: box.x1, y1: box.y1)
        for j in weight.data.indices where weight.data[j] <= 200 { weight.data[j] = 0 }
        var channels = [[Float]](repeating: [Float](repeating: 0, count: w * h), count: 3)
        var sum = [Double](repeating: 0, count: 3), total = 0.0
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<h { for x in 0..<w {
                let j = y * w + x
                guard weight.data[j] > 200 else { continue }
                let p = buffer.baseAddress! + ((box.y0 + y) * width + box.x0 + x) * 4
                for c in 0..<3 { channels[c][j] = Float(p[c]); sum[c] += Double(p[c]) * Double(weight.data[j]) }
                total += Double(weight.data[j])
            } }
        }
        guard total > 0 else { return nil }
        let mean = (0..<3).map { UInt8(min(255, sum[$0] / total)) }
        let weightBlur = weight.blurred(sigma: sigma)
        let blurred = channels.map { weighted($0, weight).blurred(sigma: sigma) }
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        for y in 0..<height {
            let row = data + y * context.bytesPerRow
            for x in 0..<width { row[x * 4] = mean[0]; row[x * 4 + 1] = mean[1]; row[x * 4 + 2] = mean[2]; row[x * 4 + 3] = 255 }
        }
        for y in 0..<h {
            let row = data + (box.y0 + y) * context.bytesPerRow
            for x in 0..<w {
                let j = y * w + x
                // A little of the mean where the weight is thin, so a pixel with almost no skin near it stays sensible.
                let share = min(1, Float(weightBlur.data[j]) / 255 / 0.15)
                for c in 0..<3 {
                    let value = average(blurred[c], weightBlur, at: j)
                    row[(box.x0 + x) * 4 + c] = UInt8(min(255, max(0, value * share + Float(mean[c]) * (1 - share))))
                }
            }
        }
        return context.makeImage()
    }

    /// How much fine texture the skin holds: the mean distance of its lightness from its own smoothed lightness, over the interior
    /// of `skin`, 0 when it can't be read. Two pictures of the same face compare as the share of texture the second keeps.
    static func textureEnergy(pixels: [UInt8], skin: MaskPlane, sigma: Double, width: Int, height: Int) -> Double {
        var weight = MaskPlane(width: width, height: height)
        var luma = [Float](repeating: 0, count: width * height)
        pixels.withUnsafeBufferPointer { buffer in
            for i in 0..<(width * height) where skin.data[i] > 200 {
                weight.data[i] = 255
                luma[i] = ycc(buffer.baseAddress! + i * 4).y
            }
        }
        let weightBlur = weight.blurred(sigma: sigma), smoothed = weighted(luma, weight).blurred(sigma: sigma)
        var total = 0.0, count = 0
        for i in 0..<(width * height) where weight.data[i] > 0 && weightBlur.data[i] > 240 {
            total += Double(abs(luma[i] - average(smoothed, weightBlur, at: i)))
            count += 1
        }
        return count > 200 ? total / Double(count) : 0
    }

    /// The hair about a face: within a wide oval round the head, where the person is and the pixels are near the hair's own
    /// color, read from above the forehead; never the face below the brows. Without a person's mask, where the pixels are
    /// near that color and not skin. A soft mask to refine by hand, not a matte.
    static func hairMask(frame: FaceFrame, faceShape: MaskPlane, skin: MaskPlane, brows: MaskPlane, pixels: [UInt8],
                         person: MaskPlane?, width: Int, height: Int) -> MaskPlane {
        let unit = frame.eyeDistance
        var tone: (y: Float, cb: Float, cr: Float)?
        var ys: [Float] = [], cbs: [Float] = [], crs: [Float] = []
        pixels.withUnsafeBufferPointer { buffer in
            for across in [-0.5, 0, 0.5] as [CGFloat] {
                let at = frame.point(frame.eyesMiddle, up: unit * 1.35, across: across * unit)
                let r = max(2, unit * 0.08)
                for dy in stride(from: -r, through: r, by: max(1, r / 3)) {
                    for dx in stride(from: -r, through: r, by: max(1, r / 3)) {
                        let x = Int(at.x + dx), y = Int(at.y + dy)
                        guard x >= 0, y >= 0, x < width, y < height else { continue }
                        if let person, person.data[y * width + x] < 128 { continue }
                        let c = ycc(buffer.baseAddress! + (y * width + x) * 4)
                        ys.append(c.y); cbs.append(c.cb); crs.append(c.cr)
                    }
                }
            }
        }
        if ys.count >= 8 { tone = (median(of: ys), median(of: cbs), median(of: crs)) }
        guard let tone, let region = try? MaskPlane.ellipse(center: frame.point(frame.eyesMiddle, up: -unit * 0.1, across: 0), radiusX: unit * 2.2,
                                                             radiusY: unit * 3.0, angle: frame.tilt, width: width, height: height) else {
            return MaskPlane(width: width, height: height)
        }
        // Glasses, lashes and brows sit in a band across the eyes, a little wider than the face; hair doesn't.
        let eyeBand = (try? MaskPlane.ellipse(center: frame.eyesMiddle, radiusX: unit * 1.3, radiusY: unit * 0.5, angle: frame.tilt,
                                              width: width, height: height)) ?? MaskPlane(width: width, height: height)
        // Below the brows, the face is the face: its own skin and features.
        let browLevel = frame.eyesMiddle.x * frame.up.dx + frame.eyesMiddle.y * frame.up.dy + unit * 0.2
        var hair = MaskPlane(width: width, height: height)
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<height {
                for x in 0..<width where region.data[y * width + x] > 8 {
                    let i = y * width + x
                    if let person, person.data[i] < 40 { continue }
                    let below = (Double(x) * Double(frame.up.dx) + Double(y) * Double(frame.up.dy)) < browLevel
                    if below && faceShape.data[i] > 100 { continue }
                    let c = ycc(buffer.baseAddress! + i * 4)
                    let distance = hypot(c.cb - tone.cb, c.cr - tone.cr) + abs(c.y - tone.y) * 0.55
                    var weight = 1 - smooth(distance, 22, 62)
                    // Where there's no person mask, skin is told by its own color.
                    if person == nil { weight *= 1 - Float(skin.data[i]) / 255 }
                    hair.data[i] = UInt8(min(255, max(0, weight * Float(region.data[i]))))
                }
            }
        }
        // Not the brows, nor the skin between the strands that frame the face.
        hair = hair.subtracting(brows).subtracting(eyeBand.blurred(sigma: Double(unit) * 0.05)).subtracting(skin.scaled(by: 0.85))
        return hair.blurred(sigma: max(0.8, Double(unit) * 0.02))
    }

    /// The face's skin tone, the middle of the pixels on both cheeks; nil when they can't be read.
    private static func cheekSamples(_ frame: FaceFrame, face: FaceLandmarks, unit: CGFloat, pixels: [UInt8], width: Int, height: Int)
        -> (y: Float, cb: Float, cr: Float)? {
        var ys: [Float] = [], cbs: [Float] = [], crs: [Float] = []
        let radius = max(2, unit * 0.1)
        pixels.withUnsafeBufferPointer { buffer in
            for (center, side) in [(frame.leftEyeCenter, CGFloat(-1)), (frame.rightEyeCenter, CGFloat(1))] {
                let at = frame.point(center, up: -unit * 0.62, across: side * unit * 0.05)
                for dy in stride(from: -radius, through: radius, by: max(1, radius / 4)) {
                    for dx in stride(from: -radius, through: radius, by: max(1, radius / 4)) {
                        let x = Int(at.x + dx), y = Int(at.y + dy)
                        guard x >= 0, y >= 0, x < width, y < height else { continue }
                        let c = ycc(buffer.baseAddress! + (y * width + x) * 4)
                        ys.append(c.y); cbs.append(c.cb); crs.append(c.cr)
                    }
                }
            }
        }
        guard ys.count >= 8 else { return nil }
        return (median(of: ys), median(of: cbs), median(of: crs))
    }
}
