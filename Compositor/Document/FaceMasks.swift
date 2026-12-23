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
    /// Only what the mask covers is worked on, and as far round it as the blur reaches: an eye is a hundredth of a portrait.
    func blurred(sigma: Double) -> MaskPlane {
        guard sigma >= 0.5, width > 1, height > 1, let covered else { return self }
        let box = (12 * sigma * sigma / 3 + 1).squareRoot()
        let radius = max(1, Int(((box - 1) / 2).rounded()))
        let x0 = Int32(max(0, covered.columns.lowerBound - radius * 3)), x1 = Int32(min(width, covered.columns.upperBound + radius * 3))
        let y0 = Int32(max(0, covered.rows.lowerBound - radius * 3)), y1 = Int32(min(height, covered.rows.upperBound + radius * 3))
        var result = self
        var scratch = [UInt8](repeating: 0, count: data.count), sums = [Int32](repeating: 0, count: Int(x1 - x0))
        for _ in 0..<3 {
            mask_box_rows(result.data, &scratch, Int32(width), Int32(radius), x0, x1, y0, y1)
            mask_box_columns(scratch, &result.data, &sums, Int32(width), Int32(height), Int32(radius), x0, x1, y0, y1)
        }
        return result
    }

    /// The columns and rows the mask shows anything in; nil when it shows nothing.
    private var covered: (columns: Range<Int>, rows: Range<Int>)? {
        data.withUnsafeBufferPointer { data in
            var left = width, right = 0, top = height, bottom = 0
            for y in 0..<height {
                let row = data[(y * width)..<((y + 1) * width)]
                guard let first = row.firstIndex(where: { $0 > 0 }), let last = row.lastIndex(where: { $0 > 0 }) else { continue }
                left = min(left, first - y * width); right = max(right, last - y * width + 1)
                top = min(top, y); bottom = y + 1
            }
            return right > left ? (left..<right, top..<bottom) : nil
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

    /// Both together: the sum, as coverages that share an edge add up to the whole there.
    func adding(_ other: MaskPlane) -> MaskPlane {
        var result = self
        for i in data.indices { result.data[i] = UInt8(min(255, Int(data[i]) + Int(other.data[i]))) }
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

    /// `part`, with its top left at `x0`, `y0`, over this: the more of the two everywhere.
    mutating func lay(_ part: MaskPlane, x0: Int, y0: Int) {
        for y in 0..<part.height {
            let from = y * part.width, to = (y0 + y) * width + x0
            for x in 0..<part.width { data[to + x] = max(data[to + x], part.data[from + x]) }
        }
    }

    /// Every value times `factor` (0…1).
    /// The mask the other way round: what it hides, it shows.
    func inverted() -> MaskPlane {
        var result = self
        for i in result.data.indices { result.data[i] = 255 - result.data[i] }
        return result
    }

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
    /// A soft band just under each lower lid, the fullness a smile puts there, and the thin shade under it that sets it off.
    var aegyo: MaskPlane
    var aegyoShade: MaskPlane
    /// Each face's box in the working pixels, for what is placed by the face as a whole (the relight).
    var boxes: [CGRect]
    var width: Int { skin.width }
    var height: Int { skin.height }

    /// Lays `part`, whose top left is at `x0`, `y0`, over this: the more of the two everywhere.
    mutating func lay(_ part: FaceMaskSet, x0: Int, y0: Int) {
        for plane in Self.planes { self[keyPath: plane].lay(part[keyPath: plane], x0: x0, y0: y0) }
        for plane in [\FaceMaskSet.teeth, \.blemishes] {
            guard let some = part[keyPath: plane] else { continue }
            var whole = self[keyPath: plane] ?? MaskPlane(width: width, height: height)
            whole.lay(some, x0: x0, y0: y0)
            self[keyPath: plane] = whole
        }
        boxes += part.boxes
    }

    /// The masks every face has.
    private static let planes: [WritableKeyPath<FaceMaskSet, MaskPlane>] = [
        \.skin, \.eyeWhites, \.irises, \.lips, \.underEyes, \.brows, \.cheeks, \.face, \.highlights, \.rim, \.lids, \.liner, \.lipGloss,
        \.hair, \.catchlights, \.shine, \.wrinkles, \.aegyo, \.aegyoShade]
}

extension FaceMaskSet {
    /// Masks that show nothing.
    init(width: Int, height: Int) {
        let none = MaskPlane(width: width, height: height)
        self.init(skin: none, eyeWhites: none, irises: none, lips: none, teeth: nil, underEyes: none, brows: none, cheeks: none, face: none,
                  highlights: none, rim: none, blemishes: nil, lids: none, liner: none, lipGloss: none, hair: none, catchlights: none,
                  shine: none, wrinkles: none, aegyo: none, aegyoShade: none, boxes: [])
    }
}

/// Face geometry in the working pixels, from the landmarks: the unit everything is sized by is the distance between
/// the eyes, and "up" is from the mouth to the eyes, so a face tilted is read as it lies. On a face turned well aside the eyes
/// are seen closer together than they are: the unit is then what it would be from the front, and `breadth` what is seen of it.
nonisolated struct FaceFrame: Sendable {
    var leftEyeCenter: CGPoint, rightEyeCenter: CGPoint
    var eyeDistance: CGFloat
    var up: CGVector
    var across: CGVector
    var mouthCenter: CGPoint
    var eyesMiddle: CGPoint
    /// The share of its width the face's middle shows, 1 from the front.
    var breadth: CGFloat = 1
    /// The side turned away, -1 the picture's left and 1 its right; 0 while neither is.
    var farSide: CGFloat = 0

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
        // A face a little turned is measured as it is seen; past about thirty degrees that makes everything too small for it.
        let degrees = abs(face.yaw) * 180 / .pi, turned = min(1, max(0, (degrees - 28) / 14))
        guard turned > 0 else { return }
        let angle = min(80, degrees) * turned * turned * (3 - 2 * turned) * .pi / 180
        // The angle and the landmarks are both guesses: the distance to the mouth, which a turn leaves alone, is the most it can be.
        let whole = min(eyeDistance / max(0.17, cos(angle)), max(eyeDistance, length * 0.98))
        breadth = eyeDistance / whole
        eyeDistance = whole
        // The nose points to the side turned away.
        let nose = mean(face.nose.isEmpty ? [eyesMiddle] : face.nose)
        farSide = (nose.x - eyesMiddle.x) * across.dx + (nose.y - eyesMiddle.y) * across.dy >= 0 ? 1 : -1
    }

    /// The share of its width something beside an eye shows, on the picture's left (-1) or right (1): on a turned face
    /// the near side shows about all of it, the far side little.
    func breadth(on side: CGFloat) -> CGFloat {
        guard breadth < 1 else { return 1 }
        // The eyes sit about twenty-five degrees round from the nose.
        let beside: CGFloat = 25 * .pi / 180, turn = acos(breadth)
        return max(0.15, cos(side == farSide ? turn + beside : turn - beside) / cos(beside))
    }

    /// How much of what is on that side is in sight, 0…1: past a half profile, the far eye goes behind the nose.
    func sight(of side: CGFloat) -> CGFloat {
        guard breadth < 1, side == farSide else { return 1 }
        let t = min(1, max(0, (acos(breadth) * 180 / .pi - 36) / 20))
        return 1 - t * t * (3 - 2 * t)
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
        let size = workingSize(photo, side: workSide)
        let pixels = try workingPixels(photo, width: size.width, height: size.height)
        var personPlane: MaskPlane?
        if includeHair, let person { personPlane = try plane(of: person, width: size.width, height: size.height) }
        return try masks(for: faces.map { $0.scaled(by: size.factor) }, over: pixels, width: size.width, height: size.height,
                         includeHair: includeHair, includeShine: includeShine, includeWrinkles: includeWrinkles, person: personPlane)
    }

    /// The size masks for `photo` are worked out at, `side` pixels at the most, and its pixels to one of the photo's.
    static func workingSize(_ photo: CGImage, side: Int) -> (width: Int, height: Int, factor: CGFloat) {
        let factor = min(1, CGFloat(side) / CGFloat(max(photo.width, photo.height)))
        return (max(1, Int((CGFloat(photo.width) * factor).rounded())), max(1, Int((CGFloat(photo.height) * factor).rounded())), factor)
    }

    /// The masks for `faces`, theirs in the working pixels they're found in, laid over `others`, the masks of more faces there.
    static func masks(for faces: [FaceLandmarks], over pixels: [UInt8], width: Int, height: Int, includeHair: Bool = false,
                      includeShine: Bool = false, includeWrinkles: Bool = false, person: MaskPlane? = nil,
                      others: FaceMaskSet? = nil) throws -> FaceMaskSet? {
        // Each in the part of the picture its face reaches, all at once.
        let found = try inParallel(faces) { face -> (set: FaceMaskSet, x0: Int, y0: Int)? in
            guard let room = room(for: face, width: width, height: height, includeHair: includeHair) else { return nil }
            let part = Self.part(of: pixels, width: width, columns: room.columns, rows: room.rows)
            let near = face.mapped { CGPoint(x: $0.x - CGFloat(room.columns.lowerBound), y: $0.y - CGFloat(room.rows.lowerBound)) }
            guard var set = try masks(for: near, pixels: part, width: room.columns.count, height: room.rows.count,
                                      includeHair: includeHair, includeShine: includeShine, includeWrinkles: includeWrinkles,
                                      person: person?.cropped(x0: room.columns.lowerBound, y0: room.rows.lowerBound,
                                                              x1: room.columns.upperBound, y1: room.rows.upperBound)) else { return nil }
            set.boxes = [face.bounds]
            return (set, room.columns.lowerBound, room.rows.lowerBound)
        }.compactMap { $0 }
        guard !found.isEmpty else { return others }
        var merged = others ?? FaceMaskSet(width: width, height: height)
        for face in found { merged.lay(face.set, x0: face.x0, y0: face.y0) }
        // Left to right, as the faces are listed.
        merged.boxes.sort { $0.midX < $1.midX }
        return merged
    }

    /// The columns and rows all of `face`'s masks lie in, with what they are measured against round them: its outline with a
    /// forehead and hair over it, and the soft edges of both.
    /// `includeHair`: with room below it for hair that falls over the shoulders.
    static func room(for face: FaceLandmarks, width: Int, height: Int, includeHair: Bool = false) -> (columns: Range<Int>, rows: Range<Int>)? {
        guard let frame = FaceFrame(face) else { return nil }
        let unit = frame.eyeDistance
        let points = face.contour + face.outerLips + face.nose + face.leftBrow + face.rightBrow + face.leftEye + face.rightEye
        var xs = points.map(\.x), ys = points.map(\.y)
        let hair = unit * 3.6, edge = unit * 1.4 + 8
        if includeHair {
            for side in [-hairRoom.across, hairRoom.across] {
                let end = frame.point(frame.eyesMiddle, up: -unit * hairRoom.up, across: unit * side)
                xs.append(end.x); ys.append(end.y)
            }
        }
        let columns = span(min(frame.eyesMiddle.x - hair, xs.min()! - edge), max(frame.eyesMiddle.x + hair, xs.max()! + edge), limit: width)
        let rows = span(min(frame.eyesMiddle.y - hair, ys.min()! - edge), max(frame.eyesMiddle.y + hair, ys.max()! + edge), limit: height)
        return columns.count > 1 && rows.count > 1 ? (columns, rows) : nil
    }
    /// How far from the eyes hair is looked for, in eye distances: to the sides, and up or down.
    private static let hairRoom: (across: CGFloat, up: CGFloat) = (3, 6)

    /// The RGBA bytes of a part of a picture `width` pixels wide.
    static func part(of pixels: [UInt8], width: Int, columns: Range<Int>, rows: Range<Int>) -> [UInt8] {
        var result = [UInt8]()
        result.reserveCapacity(columns.count * rows.count * 4)
        for y in rows { result.append(contentsOf: pixels[((y * width + columns.lowerBound) * 4)..<((y * width + columns.upperBound) * 4)]) }
        return result
    }

    /// `work` on each of `items`, as many at once as the machine has room for, in their order.
    static func inParallel<Item, Value>(_ items: [Item], _ work: @Sendable (Item) throws -> Value) throws -> [Value] {
        var results = [Result<Value, Error>?](repeating: nil, count: items.count)
        results.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let target = buffer, items = items
            DispatchQueue.concurrentPerform(iterations: items.count) { index in target[index] = Result { try work(items[index]) } }
        }
        return try results.map { try $0!.get() }
    }

    /// A gray mask image as a plane `width` × `height`, rows top-down.
    static func plane(of mask: CGImage, width: Int, height: Int) throws -> MaskPlane {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.interpolationQuality = .high
        BrushRaster.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
        var plane = MaskPlane(width: width, height: height)
        guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        for y in 0..<height { for x in 0..<width { plane.data[y * width + x] = bytes[y * context.bytesPerRow + x] } }
        return plane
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

    /// How far an eye is open, for work on the eye itself: 0 when it is shut, 1 when it is open or only narrow, between the two
    /// as it closes. By its outline, and as those of a pair are found alike when one of them winks, for one that isn't wide open
    /// by what shows in it too: the white and the iris, not the lid's skin.
    static func openness(of eye: [CGPoint], side: CGFloat, frame: FaceFrame, skinTone: (y: Float, cb: Float, cr: Float)?, pixels: [UInt8],
                         width: Int, height: Int) -> Float {
        let across = eye.map { $0.x * frame.across.dx + $0.y * frame.across.dy }, long = (across.max() ?? 0) - (across.min() ?? 0)
        guard eye.count >= 3, long > 1 else { return 0 }
        var area: CGFloat = 0
        for (a, b) in zip(eye, eye.dropFirst() + eye.prefix(1)) { area += a.x * b.y - b.x * a.y }
        // The outline's area to its width squared: some 0.06 for a shut eye, however its line runs, 0.2 for an open one. An eye
        // seen from the side is as tall, and narrower.
        let opening = Float(abs(area) / 2 / (long * long) * max(0.5, frame.breadth(on: side))), open = smooth(opening, 0.075, 0.13)
        guard open > 0, opening < 0.19, let skinTone, let inside = try? MaskPlane.polygon(eye, width: width, height: height) else { return open }
        let color = hypot(skinTone.cb - 128, skinTone.cr - 128)
        var all: Float = 0, eyes: Float = 0
        pixels.withUnsafeBufferPointer { buffer in
            for y in span(eye.map(\.y).min()!, eye.map(\.y).max()! + 1, limit: height) {
                for x in span(eye.map(\.x).min()!, eye.map(\.x).max()! + 1, limit: width) where inside.data[y * width + x] > 128 {
                    let c = ycc(buffer.baseAddress! + (y * width + x) * 4)
                    // Dark as an iris, or with clearly less of skin's own color in it, as whites and other irises have.
                    let along = ((c.cb - 128) * (skinTone.cb - 128) + (c.cr - 128) * (skinTone.cr - 128)) / max(1, color)
                    all += 1
                    if c.y < skinTone.y * 0.45 || along < color * 0.65 { eyes += 1 }
                }
            }
        }
        guard all > 0 else { return open }
        return open * max(smooth(eyes / all, 0.35, 0.55), smooth(opening, 0.17, 0.19))
    }

    /// `points` moved away from their middle by `amount`.
    private static func grown(_ points: [CGPoint], by amount: CGFloat) -> [CGPoint] {
        guard !points.isEmpty else { return [] }
        let cx = points.map(\.x).reduce(0, +) / CGFloat(points.count), cy = points.map(\.y).reduce(0, +) / CGFloat(points.count)
        return points.map { p in
            let dx = p.x - cx, dy = p.y - cy, d = max(0.001, hypot(dx, dy))
            return CGPoint(x: p.x + dx / d * amount, y: p.y + dy / d * amount)
        }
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
                let angle = CGFloat(step) / 12 * .pi, side = -sign * cos(angle)
                // Toward the ear of a turned face the hair comes lower than over the middle of a forehead.
                let temple = 1 + 2.4 * (1 - frame.breadth) * max(0, -side * frame.farSide)
                let height = temple > 1 ? pow(sin(angle), temple) : sin(angle)
                outline.append(frame.point(center, up: top * height, across: half * side))
            }
        } else {
            outline += face.leftBrow.reversed() + face.rightBrow.reversed()
        }
        let faceShape = try MaskPlane.polygon(outline, width: width, height: height).blurred(sigma: feather * 1.5)

        // On a turned face, what lies past its outline is what stands behind it, wherever the landmarks put an eye or a brow.
        func inSight(_ plane: MaskPlane, _ side: CGFloat) -> MaskPlane {
            guard frame.breadth < 1 else { return plane }
            let seen = plane.scaled(by: Double(frame.sight(of: side)))
            let clip = Float(min(1, (1 - frame.breadth) / 0.15))
            var result = seen
            for i in result.data.indices where seen.data[i] > 0 {
                result.data[i] = UInt8(Float(seen.data[i]) * (1 - clip * (1 - min(1, Float(faceShape.data[i]) / 160))))
            }
            return result
        }

        // Where skin is not: eyes, brows and lips, each a little larger than itself.
        let eyes = [face.leftEye, face.rightEye]
        var notSkin = MaskPlane(width: width, height: height)
        for eye in eyes where eye.count >= 3 {
            notSkin = notSkin.union(try MaskPlane.polygon(grown(eye, by: unit * 0.07), width: width, height: height))
        }
        for brow in [face.leftBrow, face.rightBrow] where brow.count >= 2 {
            notSkin = notSkin.union(try browShape(brow, lineWidth: max(2, unit * 0.16), edge: unit * 0.16, width: width, height: height))
        }
        notSkin = notSkin.union(try MaskPlane.polygon(grown(face.outerLips, by: unit * 0.05), width: width, height: height))
        notSkin = notSkin.blurred(sigma: feather)

        // Skin color, read from a patch of each cheek: where the pixels are far from it, or much darker, it's hair or
        // frames, not skin.
        let samples = cheekSamples(frame, face: face, unit: unit, pixels: pixels, width: width, height: height)
        // Light hair has skin's own color: what tells a fringe from the forehead under it is its strands. Only above the
        // brows, where a fringe hangs: below them the nose's edge, a lash line or a laugh line is as fine as a strand.
        let strands = strandTexture(pixels: pixels, frame: frame, width: width, height: height)
        let browLevel = Float(frame.eyesMiddle.x * frame.up.dx + frame.eyesMiddle.y * frame.up.dy + unit * 0.2)
        let upX = Float(frame.up.dx), upY = Float(frame.up.dy), fade = Float(max(1, unit * 0.15))
        var gate = MaskPlane(width: width, height: height)
        if let skinTone = samples {
            pixels.withUnsafeBufferPointer { buffer in
                for y in 0..<height {
                    for x in 0..<width where faceShape.data[y * width + x] > 4 {
                        let c = ycc(buffer.baseAddress! + (y * width + x) * 4)
                        let colorDistance = hypot(c.cb - skinTone.cb, c.cr - skinTone.cr)
                        let color = 1 - smooth(colorDistance, 16, 38)
                        let light = smooth(c.y, skinTone.y * 0.28, skinTone.y * 0.5)
                        let above = smooth(Float(x) * upX + Float(y) * upY - browLevel, 0, fade)
                        let smoothness = 1 - above * Float(strands.data[y * width + x]) / 255
                        gate.data[y * width + x] = UInt8(min(255, max(0, color * light * smoothness * 255)))
                    }
                }
            }
            gate = gate.blurred(sigma: feather)
        } else {
            gate.data = [UInt8](repeating: 255, count: gate.data.count)
        }
        let skin = faceShape.subtracting(notSkin).multiplied(by: gate)

        // Eyes: the opening, the iris a disk about the pupil, the white what's left that isn't dark or colored.
        // Of an eye that is shut, nothing: there is only its lid.
        var whites = MaskPlane(width: width, height: height), irises = whites, catchlights = whites
        for (eye, pupil, side) in [(face.leftEye, face.leftPupil, CGFloat(-1)), (face.rightEye, face.rightPupil, CGFloat(1))] where eye.count >= 3 {
            let xs = eye.map(\.x), ys = eye.map(\.y)
            let eyeWidth = max(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
            // An eye seen from the side is narrower than its iris is tall for.
            let tall = eyeWidth / max(0.5, frame.breadth(on: side)), wide = (eyeWidth * tall).squareRoot()
            let center = pupil ?? CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
            let opening = try MaskPlane.polygon(eye, width: width, height: height).blurred(sigma: max(0.6, Double(eyeWidth) * 0.02))
            let iris = try MaskPlane.ellipse(center: center, radiusX: wide * 0.22, radiusY: tall * 0.22, angle: 0,
                                             width: width, height: height).blurred(sigma: max(0.6, Double(eyeWidth) * 0.02))
            let open = Double(openness(of: eye, side: side, frame: frame, skinTone: samples, pixels: pixels, width: width, height: height))
            irises = irises.union(inSight(opening.multiplied(by: iris), side).scaled(by: open))
            let around = try MaskPlane.ellipse(center: center, radiusX: wide * 0.27, radiusY: tall * 0.27, angle: 0,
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
            whites = whites.union(inSight(white, side).scaled(by: open))

            // Catch lights: a small spot toward the upper left of each iris.
            let radius = eyeWidth * 0.22
            let spot = try MaskPlane.ellipse(center: frame.point(center, up: radius * 0.4, across: -radius * 0.4), radiusX: max(1, radius * 0.22),
                                             radiusY: max(1, radius * 0.22), angle: 0, width: width, height: height)
                .blurred(sigma: max(0.5, Double(radius) * 0.1))
            catchlights = catchlights.union(inSight(spot.multiplied(by: try .polygon(eye, width: width, height: height)), side).scaled(by: open))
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
                // The landmarks' opening often stops short of a wide smile's corners, where teeth still show between the
                // lips: the search reaches across most of the mouth, inside the lips' outline, and color tells tooth from lip.
                let middle = CGPoint(x: xs.reduce(0, +) / CGFloat(xs.count), y: ys.reduce(0, +) / CGFloat(ys.count))
                let innerAcross = face.innerLips.map { $0.x * frame.across.dx + $0.y * frame.across.dy }
                let innerWidth = max(1, (innerAcross.max() ?? 0) - (innerAcross.min() ?? 0))
                let stretch = min(2.4, max(1, mouthWidth * 0.86 / innerWidth)) - 1
                let wide = face.innerLips.map { point -> CGPoint in
                    let along = (point.x - middle.x) * frame.across.dx + (point.y - middle.y) * frame.across.dy
                    return CGPoint(x: point.x + frame.across.dx * along * stretch, y: point.y + frame.across.dy * along * stretch)
                }
                let within = try MaskPlane.polygon(grown(face.outerLips, by: -unit * 0.02), width: width, height: height)
                var tooth = try MaskPlane.polygon(grown(wide, by: unit * 0.012), width: width, height: height)
                    .multiplied(by: within).blurred(sigma: max(0.6, Double(unit) * 0.01))
                pixels.withUnsafeBufferPointer { buffer in
                    var peak: Float = 1
                    for i in 0..<inner.data.count where inner.data[i] > 200 {
                        peak = max(peak, ycc(buffer.baseAddress! + i * 4).y)
                    }
                    // The lips' own red, to tell them by: the middle of what the lips' mask holds.
                    var reds: [Float] = []
                    for i in stride(from: 0, to: lips.data.count, by: 3) where lips.data[i] > 200 {
                        reds.append(ycc(buffer.baseAddress! + i * 4).cr)
                    }
                    let lipRed: Float? = reds.count >= 8 ? median(of: reds) : nil
                    for i in 0..<tooth.data.count where tooth.data[i] > 0 {
                        let c = ycc(buffer.baseAddress! + i * 4)
                        // The teeth toward the corners of a smile are in the mouth's shade: half as bright still counts.
                        let bright = smooth(c.y, peak * 0.3, peak * 0.5)
                        var notRed = 1 - smooth(c.cr - 128, 14, 32)
                        if let lipRed { notRed *= smooth(lipRed - c.cr, 3, 12) }
                        tooth.data[i] = UInt8(min(255, max(0, Float(tooth.data[i]) * bright * notRed)))
                    }
                }
                tooth = tooth.blurred(sigma: 0.8)
                if !tooth.isEmpty {
                    teeth = tooth
                    // Lipstick stays off the teeth the landmarks' opening missed.
                    lips = lips.subtracting(tooth)
                }
            }
        }

        // Under the eyes: an oval below each, the dark circle's place, kept off the eye itself.
        var under = MaskPlane(width: width, height: height)
        for (eye, center, side) in [(face.leftEye, frame.leftEyeCenter, CGFloat(-1)), (face.rightEye, frame.rightEyeCenter, CGFloat(1))] where eye.count >= 3 {
            let at = frame.point(center, up: -unit * 0.2, across: 0)
            let oval = try MaskPlane.ellipse(center: at, radiusX: unit * 0.3 * frame.breadth(on: side), radiusY: unit * 0.15, angle: frame.tilt, width: width, height: height)
            let keepOut = try MaskPlane.polygon(grown(eye, by: unit * 0.03), width: width, height: height).blurred(sigma: feather)
            under = under.union(inSight(oval.blurred(sigma: Double(unit) * 0.06).subtracting(keepOut), side))
        }
        under = under.multiplied(by: faceShape).multiplied(by: gate)

        // Brows, and the cheeks: apple-shaped ovals under the outer eyes, toward the mouth.
        var brows = MaskPlane(width: width, height: height)
        for (brow, side) in [(face.leftBrow, CGFloat(-1)), (face.rightBrow, CGFloat(1))] where brow.count >= 2 {
            brows = brows.union(inSight(try browShape(brow, lineWidth: max(2, unit * 0.075), edge: unit * 0.04, width: width, height: height), side))
        }
        brows = brows.blurred(sigma: max(0.6, Double(unit) * 0.016))
        var cheeks = MaskPlane(width: width, height: height)
        for (center, side) in [(frame.leftEyeCenter, CGFloat(-1)), (frame.rightEyeCenter, CGFloat(1))] {
            let breadth = frame.breadth(on: side)
            let at = frame.point(center, up: -unit * 0.65, across: side * unit * 0.12 * breadth)
            cheeks = cheeks.union(inSight(try MaskPlane.ellipse(center: at, radiusX: unit * 0.28 * breadth, radiusY: unit * 0.2, angle: frame.tilt,
                                                                width: width, height: height).blurred(sigma: Double(unit) * 0.09), side))
        }
        cheeks = cheeks.multiplied(by: skin.blurred(sigma: 2))

        // Light along the nose's bridge and the forehead's middle.
        var highlights = MaskPlane(width: width, height: height)
        if let tip = noseBase(face, frame) {
            let length = hypot(tip.x - frame.eyesMiddle.x, tip.y - frame.eyesMiddle.y)
            let middle = CGPoint(x: (tip.x + frame.eyesMiddle.x) / 2, y: (tip.y + frame.eyesMiddle.y) / 2)
            highlights = try MaskPlane.ellipse(center: middle, radiusX: unit * 0.07 * frame.breadth, radiusY: max(unit * 0.2, length * 0.45), angle: frame.tilt,
                                               width: width, height: height)
        }
        highlights = highlights.union(try MaskPlane.ellipse(center: frame.point(frame.eyesMiddle, up: unit * 0.62, across: 0),
                                                            radiusX: unit * 0.34 * frame.breadth, radiusY: unit * 0.17, angle: frame.tilt,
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
            let breadth = frame.breadth(on: outer)
            let lid = try MaskPlane.ellipse(center: frame.point(eyeMiddle, up: unit * 0.13, across: outer * unit * 0.02 * breadth),
                                            radiusX: unit * 0.3 * breadth, radiusY: unit * 0.15, angle: frame.tilt, width: width, height: height)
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
            lids = lids.union(inSight(lidPlane, outer))
            // The upper lid: from one corner of the eye to the other through the points above the line between them (the
            // lower lid's lie under it), as one smooth curve, then a wing out and up from the outer corner.
            let line = upperLid(eye, frame: frame)
            if line.count >= 2 {
                let corner = outer < 0 ? line.first! : line.last!
                let wing = frame.point(corner, up: unit * 0.05, across: outer * unit * 0.1 * breadth)
                let points = outer < 0 ? [wing] + line : line + [wing]
                liner = liner.union(inSight(try MaskPlane.shape(width: width, height: height) { context in
                    context.setStrokeColor(gray: 1, alpha: 1)
                    context.setLineWidth(max(1.5, unit * 0.035))
                    context.setLineCap(.round); context.setLineJoin(.round)
                    context.move(to: points[0])
                    // Through the middles of the runs between points, each point the bend: no corners at the points.
                    for i in 1..<(points.count - 1) {
                        let next = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
                        context.addQuadCurve(to: next, control: points[i])
                    }
                    context.addLine(to: points[points.count - 1])
                    context.strokePath()
                }.blurred(sigma: max(0.5, Double(unit) * 0.008)), outer))
            }
        }
        // Shadow stays under the brows: a band about each, wider than its hairs.
        var browBand = MaskPlane(width: width, height: height)
        for brow in [face.leftBrow, face.rightBrow] where brow.count >= 2 {
            browBand = browBand.union(try browShape(brow, lineWidth: max(2, unit * 0.15), edge: unit * 0.15, width: width, height: height))
        }
        lids = lids.subtracting(browBand.blurred(sigma: Double(unit) * 0.03)).multiplied(by: faceShape)
        // Under each eye: a band along the lower lid a little below the lashes, and a thinner line of shade under that. Both
        // fade toward the eye's corners, where the fullness runs out.
        var aegyo = MaskPlane(width: width, height: height), aegyoShade = MaskPlane(width: width, height: height)
        for (eye, side) in [(face.leftEye, CGFloat(-1)), (face.rightEye, CGFloat(1))] where eye.count >= 3 {
            let lower = lowerLid(eye, frame: frame)
            guard lower.count >= 2 else { continue }
            let middle = CGPoint(x: eye.map(\.x).reduce(0, +) / CGFloat(eye.count), y: eye.map(\.y).reduce(0, +) / CGFloat(eye.count))
            let eyeWidth = (eye.map { dotAcross($0) }.max() ?? 0) - (eye.map { dotAcross($0) }.min() ?? 0)
            let reach = try MaskPlane.ellipse(center: frame.point(middle, up: -unit * 0.1, across: 0), radiusX: max(2, eyeWidth * 0.46),
                                              radiusY: unit * 0.16, angle: frame.tilt, width: width, height: height)
                .blurred(sigma: Double(unit) * 0.035)
            let band = try smoothStroke(lower.map { frame.point($0, up: -unit * 0.065, across: 0) }, lineWidth: max(1.5, unit * 0.07),
                                        width: width, height: height).blurred(sigma: max(0.6, Double(unit) * 0.02))
            let shade = try smoothStroke(lower.map { frame.point($0, up: -unit * 0.125, across: 0) }, lineWidth: max(1, unit * 0.03),
                                         width: width, height: height).blurred(sigma: max(0.6, Double(unit) * 0.022))
            aegyo = aegyo.union(inSight(band.multiplied(by: reach), side))
            aegyoShade = aegyoShade.union(inSight(shade.multiplied(by: reach), side))
        }
        var lipGloss = MaskPlane(width: width, height: height)
        // The lower lip's middle: half way between its foot and the lips' opening (or the mouth's middle, closed).
        if let foot = face.outerLips.map({ dotUp($0) }).min() {
            let opening = face.innerLips.map { dotUp($0) }.min() ?? dotUp(frame.mouthCenter)
            let thickness = max(0, opening - foot), level = (opening + foot) / 2, middle = dotAcross(frame.mouthCenter)
            let center = CGPoint(x: middle * frame.across.dx + level * frame.up.dx, y: middle * frame.across.dy + level * frame.up.dy)
            lipGloss = try MaskPlane.ellipse(center: center, radiusX: max(2, mouthWidth * 0.2), radiusY: max(1.5, thickness * 0.3),
                                             angle: frame.tilt, width: width, height: height)
                .blurred(sigma: max(0.6, Double(thickness) * 0.15)).multiplied(by: lips)
        }

        return FaceMaskSet(skin: skin, eyeWhites: whites, irises: irises, lips: lips, teeth: teeth, underEyes: under, brows: brows,
                           cheeks: cheeks, face: faceShape, highlights: highlights, rim: rim, blemishes: spots,
                           lids: lids, liner: liner, lipGloss: lipGloss,
                           hair: includeHair ? try hairMask(face: face, frame: frame, faceShape: faceShape, skin: skin, brows: brows, pixels: pixels,
                                                             person: person, skinTone: samples, strands: strandTexture(pixels: pixels, frame: frame, width: width, height: height, reach: hairRoom),
                                                             width: width, height: height)
                                             : MaskPlane(width: width, height: height),
                           catchlights: catchlights,
                           shine: includeShine ? (shineMask(pixels: pixels, skin: skin, unit: unit, width: width, height: height)
                                                  ?? MaskPlane(width: width, height: height)) : MaskPlane(width: width, height: height),
                           wrinkles: includeWrinkles ? (wrinkleMask(face: face, frame: frame, pixels: pixels, skin: skin, under: under,
                                                                    width: width, height: height) ?? MaskPlane(width: width, height: height))
                                                     : MaskPlane(width: width, height: height),
                           aegyo: aegyo, aegyoShade: aegyoShade, boxes: [face.bounds])
    }

    /// Spots on the skin. Each pixel is scored by how far it is darker or redder than the skin round it, in units of that skin's
    /// own spread (so a smooth cheek and a freckled one need different jumps to count). The pixels over the threshold are
    /// grouped into spots, and a group is kept only if it looks like a blemish: small, roundish, with skin all round it, and
    /// not a mole or a freckle, which stay: dark, round and not red, or brown. The mask is each whole spot, out to where the
    /// skin round it is itself again. Nil when there are none.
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

        func color(_ i: Int) -> SIMD3<Float> { SIMD3(Float(pixels[i * 4]), Float(pixels[i * 4 + 1]), Float(pixels[i * 4 + 2])) }
        // Spots: the pixels over the threshold, joined to the ones beside them.
        var label = [Int32](repeating: 0, count: count)
        var kept = MaskPlane(width: width, height: height), found: [(pixels: [Int], x: ClosedRange<Int>, y: ClosedRange<Int>, isRed: Bool)] = []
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
            var ringSkin = 0, ringTotal = 0, ringHigh = 0, about = SIMD3<Float>.zero, aboutCount: Float = 0
            for y in max(0, minY - reach)...min(height - 1, maxY + reach) {
                for x in max(0, minX - reach)...min(width - 1, maxX + reach) {
                    let i = y * width + x
                    if label[i] == next { continue }
                    let nearX = x < minX ? minX - x : (x > maxX ? x - maxX : 0), nearY = y < minY ? minY - y : (y > maxY ? y - maxY : 0)
                    guard nearX <= reach, nearY <= reach, nearX != 0 || nearY != 0 else { continue }
                    ringTotal += 1
                    if skin.data[i] > 200 { ringSkin += 1 }
                    if score[i] > threshold * 0.7 { ringHigh += 1 }
                    else if skin.data[i] > 200, score[i] < 1.5 { about += color(i); aboutCount += 1 }
                }
            }
            guard ringTotal > 0, Double(ringSkin) / Double(ringTotal) >= 0.85, Double(ringHigh) / Double(ringTotal) < 0.25 else { continue }
            if aboutCount > 0, isBrown(queue.reduce(SIMD3<Float>.zero) { $0 + color($1) } / Float(queue.count), on: about / aboutCount) { continue }
            for i in queue { kept.data[i] = 255 }
            found.append((queue, minX...maxX, minY...maxY, flushPeak > darkPeak))
        }
        // Not the nostrils and their shadow, nor the edge of the nose beside them.
        if let tip = noseBase(face, frame) {
            var nostrils = try MaskPlane.ellipse(center: tip, radiusX: unit * 0.3 * frame.breadth, radiusY: unit * 0.22, angle: frame.tilt, width: width, height: height)
            // The points of the nose go round it; all but the ones up its bridge.
            let bridge = face.nose.map { $0.x * frame.up.dx + $0.y * frame.up.dy }.max() ?? 0
            let wings = face.nose.filter { $0.x * frame.up.dx + $0.y * frame.up.dy < bridge - unit * 0.15 }
            if wings.count >= 2 { nostrils = nostrils.union(try browShape(wings, lineWidth: unit * 0.22, edge: unit * 0.22, width: width, height: height)) }
            found.removeAll { spot in
                let isThere = nostrils.data[(spot.y.lowerBound + spot.y.upperBound) / 2 * width + (spot.x.lowerBound + spot.x.upperBound) / 2] > 0
                if isThere { for i in spot.pixels { kept.data[i] = 0 } }
                return isThere
            }
        }
        guard !found.isEmpty else { return nil }
        // Each out to its foot, against the skin's lightness and redness without the spots in them.
        let plainLight = light, plainRed = red
        let clean = skin.subtracting(kept.blurred(sigma: Double(unit) * 0.02).scaled(by: 4))
        for i in 0..<count where clean.data[i] < 255 {
            light.data[i] = UInt8(Int(light.data[i]) * Int(clean.data[i]) / 255)
            red.data[i] = UInt8(Int(red.data[i]) * Int(clean.data[i]) / 255)
        }
        let cleanBlur = clean.blurred(sigma: sigma), cleanLight = light.blurred(sigma: sigma), cleanRed = red.blurred(sigma: sigma)
        let fineLight = plainLight.blurred(sigma: max(0.8, Double(unit) * 0.012)), fineRed = plainRed.blurred(sigma: max(0.8, Double(unit) * 0.012))
        let leastDark = max(1.5, darkSigma * 0.5), leastFlush = max(1.5, flushSigma * 0.5)
        for spot in found {
            let reach = max(2, Int(Double(max(spot.x.count, spot.y.count)) * 0.45 + Double(unit) * 0.012))
            let columns = max(0, spot.x.lowerBound - reach)...min(width - 1, spot.x.upperBound + reach)
            let rows = max(0, spot.y.lowerBound - reach)...min(height - 1, spot.y.upperBound + reach)
            queue = spot.pixels
            var head = 0, atEdge = 0
            while head < queue.count {
                let x = queue[head] % width, y = queue[head] / width
                head += 1
                if x == columns.lowerBound || x == columns.upperBound || y == rows.lowerBound || y == rows.upperBound { atEdge += 1 }
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where columns.contains(x + dx) && rows.contains(y + dy) {
                    let j = (y + dy) * width + x + dx
                    guard kept.data[j] == 0, skin.data[j] > 120, cleanBlur.data[j] > 60 else { continue }
                    let weight = Float(cleanBlur.data[j]) / 255
                    guard Float(cleanLight.data[j]) / weight - Float(fineLight.data[j]) > leastDark
                            || Float(fineRed.data[j]) - Float(cleanRed.data[j]) / weight > leastFlush else { continue }
                    kept.data[j] = 255
                    queue.append(j)
                }
            }
            // One that goes on past any spot's foot is a part of something larger: in a flush it is still a spot of its own, a
            // little wider than its middle, but a dark one is the shadow of a hair or a fold.
            guard atEdge * 8 > columns.count + rows.count else { continue }
            let near = reach / 2
            for i in queue {
                let x = i % width, y = i / width
                let isNear = x >= spot.x.lowerBound - near && x <= spot.x.upperBound + near && y >= spot.y.lowerBound - near && y <= spot.y.upperBound + near
                if !spot.isRed || !isNear { kept.data[i] = 0 }
            }
        }
        // A little wider than the spot, so that nothing of its edge shows.
        let spots = kept.blurred(sigma: max(1, Double(unit) * 0.012)).scaled(by: 3).multiplied(by: skin.scaled(by: 1.27))
        return spots.isEmpty ? nil : spots
    }

    /// Whether a spot is darker than the `skin` round it as a freckle or a mole is, and not a blemish. Blood takes green and blue out
    /// of the light alike and leaves the red; the brown of the skin takes a good part of the red as well, and of the blue more than
    /// of the green. The blue tells where the red is at its limit; without color nothing does.
    static func isBrown(_ spot: SIMD3<Float>, on skin: SIMD3<Float>) -> Bool {
        guard skin.x - skin.y > 6, spot.min() > 0 else { return false }
        let red = log(skin.x / spot.x), green = log(skin.y / spot.y), blue = log(skin.z / spot.z)
        return green > 0.02 && (skin.x < 251 ? red > green * 0.5 : blue > green * 1.2)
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
        guard var zone = try? MaskPlane.ellipse(center: frame.point(frame.eyesMiddle, up: unit * 0.85, across: 0), radiusX: unit * 0.9 * frame.breadth,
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

    /// The same with `sigma` of each face's own width, both in the working pixels, `scale` of those to one of the photo's.
    static func skinColorField(pixels: [UInt8], skin: MaskPlane, sizes: FaceSizes, scale: Double, sigma: (Double) -> Double,
                               width: Int, height: Int) throws -> CGImage? {
        guard let whole = try skinColorField(pixels: pixels, skin: skin, sigma: sigma(Double(sizes.largest) * scale), width: width, height: height) else { return nil }
        return try sizes.blended([whole], width: width, height: height, scale: CGFloat(scale), reach: { sigma(Double($0) * scale) * 3.2 }) { face, part in
            let columns = Int(part.minX)..<Int(part.maxX), rows = Int(part.minY)..<Int(part.maxY)
            let field = try skinColorField(pixels: Self.part(of: pixels, width: width, columns: columns, rows: rows),
                                           skin: skin.cropped(x0: columns.lowerBound, y0: rows.lowerBound, x1: columns.upperBound, y1: rows.upperBound),
                                           sigma: sigma(Double(face.width) * scale), width: columns.count, height: rows.count)
            // Without skin of its own to read, the larger faces' stands.
            return [try field ?? PortraitPixels.part(whole, part)]
        }[0]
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

    /// The hair's color as it is about a head: its middle chroma and lightness, and the lightness most of it lies between.
    struct HairTone: Equatable { var cb: Float, cr: Float, low: Float, middle: Float, high: Float }

    /// The tone of the hair over a head and down beside the eyes, wherever that is: what is the person's and not smooth skin.
    /// Nil where next to nothing is, as on a shaved head.
    static func hairTone(frame: FaceFrame, faceShape: MaskPlane, pixels: [UInt8], person: MaskPlane?, skinTone: (y: Float, cb: Float, cr: Float)?,
                         strands: MaskPlane?, width: Int, height: Int) -> HairTone? {
        let unit = frame.eyeDistance
        var all: [SIMD3<Float>] = [], fine: [SIMD3<Float>] = [], pale: [SIMD3<Float>] = [], looked = 0
        pixels.withUnsafeBufferPointer { buffer in
            for up in stride(from: -0.3 as CGFloat, through: 2.6, by: 0.04) {
                for across in stride(from: -2.2 as CGFloat, through: 2.2, by: 0.04) {
                    let at = frame.point(frame.eyesMiddle, up: unit * up, across: unit * across)
                    guard at.x >= 0, at.y >= 0, at.x < CGFloat(width), at.y < CGFloat(height) else { continue }
                    let i = Int(at.y) * width + Int(at.x), onFace = faceShape.data[i] > 20, strand = strands.map { Int($0.data[i]) } ?? 0
                    // On the face, only above the brows. Without a person's mask, only strands tell hair from what is behind it.
                    if onFace && up < 0.35 || person.map({ $0.data[i] < 200 }) ?? (strand < 128) { continue }
                    looked += 1
                    let c = ycc(buffer.baseAddress! + i * 4)
                    // Light hair has skin's color, and is told by its strands; between a fringe's, though, it is the forehead that shows.
                    if let skinTone, hypot(c.cb - skinTone.cb, c.cr - skinTone.cr) < 24, c.y > skinTone.y * 0.6 {
                        if !onFace, strand >= 200 { pale.append(SIMD3(c.y, c.cb, c.cr)) }
                        continue
                    }
                    all.append(SIMD3(c.y, c.cb, c.cr))
                    if strand >= 160 { fine.append(all[all.count - 1]) }
                }
            }
        }
        // The edge of a bald head looks like a few light strands too.
        if pale.count * 5 >= looked { all += pale; fine += pale }
        // A hat has no strands: where a good part of it all does, that part is the hair. Without them it takes more to be hair,
        // and not a shade on the skin.
        let isFine = fine.count * 4 >= all.count, hair = isFine ? fine : all
        guard hair.count >= 40, hair.count * (isFine ? 25 : 4) >= looked else { return nil }
        let light = hair.map(\.x).sorted()
        return HairTone(cb: median(of: hair.map(\.y)), cr: median(of: hair.map(\.z)), low: light[light.count / 10], middle: light[light.count / 2],
                        high: light[light.count * 9 / 10])
    }

    /// The hair about a face: where the person is and the pixels are near the hair's own color, read over the head and beside it;
    /// never the face itself below the brows, but for locks that hang beside the eyes. Without a person's mask, where the
    /// pixels are near that color and not skin. It fades out some way round the head, but goes on down hair that falls further.
    /// A soft mask to refine by hand, not a matte.
    static func hairMask(face: FaceLandmarks, frame: FaceFrame, faceShape: MaskPlane, skin: MaskPlane, brows: MaskPlane, pixels: [UInt8],
                         person: MaskPlane?, skinTone: (y: Float, cb: Float, cr: Float)? = nil, strands: MaskPlane? = nil,
                         width: Int, height: Int) throws -> MaskPlane {
        let unit = frame.eyeDistance, none = MaskPlane(width: width, height: height)
        guard let tone = hairTone(frame: frame, faceShape: faceShape, pixels: pixels, person: person, skinTone: skinTone, strands: strands,
                                  width: width, height: height) else { return none }
        let upX = Float(frame.up.dx), upY = Float(frame.up.dy), acrossX = Float(frame.across.dx), acrossY = Float(frame.across.dy), size = Float(unit)
        func across(_ p: CGPoint) -> Float { Float(p.x) * acrossX + Float(p.y) * acrossY }
        let eyeLevel = Float(frame.eyesMiddle.x) * upX + Float(frame.eyesMiddle.y) * upY, middle = across(frame.eyesMiddle)
        /// The outer ends of the eyes, from the middle between them.
        let leftEnd = middle - (face.leftEye.map(across).min() ?? across(frame.leftEyeCenter)), rightEnd = (face.rightEye.map(across).max() ?? across(frame.rightEyeCenter)) - middle
        // In less light all colors lie closer together.
        let reach = skinTone.map { min(1, max(0.5, $0.y / 200)) } ?? 1
        /// How much the hair is itself of the skin's color, as light hair is: its strands are all that tells it then.
        let alike = skinTone.map { (1 - smooth(hypot(tone.cb - $0.cb, tone.cr - $0.cr), 8 * reach, 20 * reach)) * smooth(tone.middle, $0.y * 0.6, $0.y * 0.8) } ?? 0
        let jaw = face.contour.map { across($0) - middle }, jawMiddle = ((jaw.min() ?? 0) + (jaw.max() ?? 0)) / 2,
            jawHalf = max(1, ((jaw.max() ?? 0) - (jaw.min() ?? 0)) / 2)
        /// `loose`: where hair in the light may be, whatever its color, as it is no smooth skin; `outer`: beside the eyes and past them.
        var hair = none, loose = none, outer = none
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<height {
                for x in 0..<width {
                    let i = y * width + x
                    if let person, person.data[i] < 40 { continue }
                    let c = ycc(buffer.baseAddress! + i * 4), strand = Float(strands?.data[i] ?? 0) / 255
                    // Hair runs from its shade to its shine: only what is darker or lighter than that is further off.
                    let distance = hypot(c.cb - tone.cb, c.cr - tone.cr) + max(0, tone.low - c.y, c.y - tone.high) * 0.55
                    var weight = 1 - smooth(distance, 14 * reach, 30 * reach), open: Float = 1
                    if let skinTone {
                        let skinColor = 1 - smooth(hypot(c.cb - skinTone.cb, c.cr - skinTone.cr), 16, 38)
                        let skinLike = skinColor * smooth(c.y, tone.middle + (skinTone.y - tone.middle) * 0.2, tone.middle + (skinTone.y - tone.middle) * 0.45)
                        weight *= 1 - skinLike * (1 - alike * strand)
                        open = 1 - skinLike * (1 - strand)
                    }
                    let up = (Float(x) * upX + Float(y) * upY - eyeLevel) / size, aside = Float(x) * acrossX + Float(y) * acrossY - middle
                    let beside = smooth((aside < 0 ? -aside - leftEnd : aside - rightEnd) / size, 0.05, 0.2), onFace = min(1, Float(faceShape.data[i]) / 100)
                    if onFace > 0, up < 0.2 {
                        // On the face below the brows: a lock beside the eyes, down to the mouth.
                        let on = 1 - onFace * (1 - beside * (1 - smooth(-up, 0.6, 1)) * (1 - alike))
                        weight *= on; open *= on
                    }
                    if up < -0.8, abs(aside - jawMiddle) < jawHalf * 0.95 {
                        // Under the jaw, what is smooth and no darker than the hair is the neck in its shade.
                        weight *= 1 - smooth(-up, 0.8, 1) * (1 - smooth(strand, 0.1, 0.4)) * smooth(c.y, tone.middle * 0.75, tone.middle * 1.1)
                            * (1 - smooth(abs(aside - jawMiddle) / jawHalf, 0.75, 0.95))
                    }
                    outer.data[i] = UInt8(beside * 255)
                    // Where there's no person mask, skin is told by its own color.
                    if person == nil { weight *= 1 - Float(skin.data[i]) / 255 }
                    hair.data[i] = UInt8(weight * 255)
                    loose.data[i] = UInt8(open * 255)
                }
            }
        }
        // Strands in the light among others are hair too, whatever their color: a few beside the face, and one here and there
        // before the forehead, which isn't hair for what hangs over it.
        let about = hair.blurred(sigma: Double(unit) * 0.04), round = hair.blurred(sigma: Double(unit) * 0.12)
        var dense = none
        for i in hair.data.indices where about.data[i] > 110 || round.data[i] > 90 {
            let lit = smooth(Float(round.data[i]), 90, 150) * Float(outer.data[i]) / 255 * smooth(Float(strands?.data[i] ?? 0), 90, 200)
            dense.data[i] = UInt8(max(smooth(Float(about.data[i]), 110, 180), lit) * 255)
            hair.data[i] = max(hair.data[i], UInt8(Int(dense.data[i]) * Int(loose.data[i]) / 255))
        }
        let chin = face.contour.map { (CGFloat(eyeLevel) - $0.x * frame.up.dx - $0.y * frame.up.dy) / unit }.max() ?? 1.8
        // The arms of glasses run back from the eyes: a thin line, where hair is a mass of its own.
        let band = try MaskPlane.ellipse(center: frame.eyesMiddle, radiusX: unit * 1.3, radiusY: unit * 0.5, angle: frame.tilt, width: width, height: height)
            .blurred(sigma: Double(unit) * 0.05)
        let mass = hair.blurred(sigma: Double(unit) * 0.09)
        for i in hair.data.indices where band.data[i] > 0 && hair.data[i] > 0 {
            let thin = 1 - smooth(Float(mass.data[i]), 90, 150)
            hair.data[i] = UInt8(Float(hair.data[i]) * (1 - thin * Float(band.data[i]) / 255))
        }
        hair = hair.multiplied(by: try hairReach(of: hair, chin: chin, frame: frame, strands: strands, width: width, height: height))
        // Not the brows and lashes, nor the skin between the strands that frame the face.
        var lashes = none
        for eye in [face.leftEye, face.rightEye] where eye.count >= 3 { lashes = lashes.union(try .polygon(grown(eye, by: unit * 0.1), width: width, height: height)) }
        let features = brows.union(lashes.blurred(sigma: Double(unit) * 0.03))
        for i in hair.data.indices where features.data[i] > 0 {
            // But for the hair that hangs over them.
            hair.data[i] = UInt8(Float(hair.data[i]) * (1 - Float(features.data[i]) / 255 * (1 - smooth(Float(mass.data[i]), 150, 200))))
        }
        hair = hair.subtracting(skin.scaled(by: 0.85).subtracting(dense))
        return hair.blurred(sigma: max(0.8, Double(unit) * 0.02))
    }

    /// How far round a head `hair` is taken: all of it beside and over the head, fading out softly beyond; below the chin, where
    /// clothes begin, only what goes on from that as strands, and that all the way down.
    private static func hairReach(of hair: MaskPlane, chin: CGFloat, frame: FaceFrame, strands: MaskPlane?, width: Int, height: Int) throws -> MaskPlane {
        let unit = frame.eyeDistance
        let near = try MaskPlane.ellipse(center: frame.point(frame.eyesMiddle, up: -unit * 0.1, across: 0), radiusX: unit * 2.3, radiusY: unit * 2.9,
                                         angle: frame.tilt, width: width, height: height).blurred(sigma: Double(unit) * 0.15)
        guard let strands else { return near }
        // On cells a twelfth of an eye distance wide: how much of each is hair, and strands.
        let cell = max(1, unit / 12), columns = Int((CGFloat(width) / cell).rounded(.up)), rows = Int((CGFloat(height) / cell).rounded(.up))
        var full = [Float](repeating: 0, count: columns * rows), fine = full, count = full
        for y in 0..<height {
            let row = min(rows - 1, Int(CGFloat(y) / cell)) * columns
            for x in 0..<width {
                let c = row + min(columns - 1, Int(CGFloat(x) / cell)), i = y * width + x
                full[c] += Float(hair.data[i]); fine[c] += Float(strands.data[i]); count[c] += 255
            }
        }
        /// A cell's place from between the eyes, in eye distances.
        let places = full.indices.map { c -> (up: CGFloat, across: CGFloat) in
            let dx = (CGFloat(c % columns) + 0.5) * cell - frame.eyesMiddle.x, dy = (CGFloat(c / columns) + 0.5) * cell - frame.eyesMiddle.y
            return ((dx * frame.up.dx + dy * frame.up.dy) / unit, (dx * frame.across.dx + dy * frame.across.dy) / unit)
        }
        func isHair(_ c: Int) -> Bool { full[c] > count[c] * 0.45 && fine[c] > count[c] * 0.3 && abs(places[c].across) < 3 }
        var reached = [Bool](repeating: false, count: columns * rows)
        var queue = full.indices.filter { places[$0].up > -chin && hypot(places[$0].across / 2.2, places[$0].up / 2.9) < 1 && isHair($0) }
        for c in queue { reached[c] = true }
        var head = 0
        while head < queue.count {
            let c = queue[head]; head += 1
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let x = c % columns + dx, y = c / columns + dy, next = y * columns + x
                guard x >= 0, y >= 0, x < columns, y < rows, !reached[next], isHair(next) else { continue }
                reached[next] = true
                queue.append(next)
            }
        }
        // Hair falls on both sides of a neck. What goes right across under the chin is a coat of its color, and so is all below it.
        var across: [Int: Int] = [:]
        for c in reached.indices where reached[c] && places[c].up < -chin && abs(places[c].across) < 1 { across[Int(-places[c].up * 6), default: 0] += 1 }
        let whole = 2 * unit / cell * unit / 6 / cell, coat = across.filter { CGFloat($0.value) > whole * 0.8 }.keys.min().map { -CGFloat($0) / 6 }
        var fallen = MaskPlane(width: columns, height: rows)
        for c in reached.indices where reached[c] && coat.map({ places[c].up > $0 }) != false { fallen.data[c] = 255 }
        let far = try plane(of: fallen.blurred(sigma: 1.5).image(width: columns, height: rows), width: width, height: height)
            .blurred(sigma: Double(cell) * 0.6)
        var result = near
        let upX = frame.up.dx, upY = frame.up.dy, level = frame.eyesMiddle.x * upX + frame.eyesMiddle.y * upY
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x, below = smooth(Float((level - CGFloat(x) * upX - CGFloat(y) * upY) / unit - chin), -0.4, 0.2)
                result.data[i] = max(UInt8(Float(near.data[i]) * (1 - below)), UInt8(smooth(Float(far.data[i]), 30, 160) * 255))
            }
        }
        return result
    }

    /// A brow, whole: what its points go round, with a line `edge` wide along it; or when they only run along it and not back,
    /// a line `lineWidth` wide through them.
    static func browShape(_ brow: [CGPoint], lineWidth: CGFloat, edge: CGFloat, width: Int, height: Int) throws -> MaskPlane {
        let path = zip(brow, brow.dropFirst()).map { hypot($0.x - $1.x, $0.y - $1.y) }.reduce(0, +)
        let length = brow.map { a in brow.map { hypot($0.x - a.x, $0.y - a.y) }.max() ?? 0 }.max() ?? 0
        let isOutline = brow.count >= 4 && path > length * 1.35
        return try MaskPlane.shape(width: width, height: height) { context in
            context.setFillColor(gray: 1, alpha: 1); context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(isOutline ? edge : lineWidth)
            context.setLineCap(.round); context.setLineJoin(.round)
            guard isOutline else { context.addLines(between: brow); context.strokePath(); return }
            // Round, each point the bend between the middles of the runs beside it.
            func middle(_ i: Int) -> CGPoint {
                let a = brow[i % brow.count], b = brow[(i + 1) % brow.count]
                return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            }
            context.move(to: middle(0))
            for i in 1...brow.count { context.addQuadCurve(to: middle(i), control: brow[i % brow.count]) }
            context.closePath()
            context.drawPath(using: .fillStroke)
        }
    }

    /// How far each pixel about a head looks like strands of hair rather than skin: the fine detail round it (its lightness
    /// against a light blur of itself, averaged over a patch) as a multiple of what the cheeks' own skin holds. 0 where it is
    /// as smooth as that skin, 255 from about three times it; 0 beyond the head. `reach` is how far from the eyes it looks,
    /// in eye distances across and up or down: the head by default, further for hair that falls over the shoulders.
    static func strandTexture(pixels: [UInt8], frame: FaceFrame, width: Int, height: Int, reach: (across: CGFloat, up: CGFloat) = (2.6, 3.4)) -> MaskPlane {
        var plane = MaskPlane(width: width, height: height)
        let unit = frame.eyeDistance
        let rows = span(frame.eyesMiddle.y - unit * reach.up, frame.eyesMiddle.y + unit * reach.up, limit: height)
        let columns = span(frame.eyesMiddle.x - unit * reach.across, frame.eyesMiddle.x + unit * reach.across, limit: width)
        let w = columns.count, h = rows.count
        guard w > 8, h > 8 else { return plane }
        var luma = [Float](repeating: 0, count: w * h)
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<h { for x in 0..<w { luma[y * w + x] = ycc(buffer.baseAddress! + ((rows.lowerBound + y) * width + columns.lowerBound + x) * 4).y } }
        }
        let fine = blurredFloat(luma, width: w, height: h, sigma: max(0.8, Double(unit) * 0.012))
        var detail = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) { detail[i] = abs(luma[i] - fine[i]) }
        let energy = blurredFloat(detail, width: w, height: h, sigma: max(1.5, Double(unit) * 0.04))
        // The skin's own, on both cheeks.
        var samples: [Float] = []
        let radius = max(2, unit * 0.1)
        for (center, side) in [(frame.leftEyeCenter, CGFloat(-1)), (frame.rightEyeCenter, CGFloat(1))] where frame.breadth(on: side) > 0.6 {
            let at = frame.point(center, up: -unit * 0.62, across: side * unit * 0.05)
            for dy in stride(from: -radius, through: radius, by: max(1, radius / 4)) {
                for dx in stride(from: -radius, through: radius, by: max(1, radius / 4)) {
                    let x = Int(at.x + dx) - columns.lowerBound, y = Int(at.y + dy) - rows.lowerBound
                    if x >= 0, y >= 0, x < w, y < h { samples.append(energy[y * w + x]) }
                }
            }
        }
        guard samples.count >= 8 else { return plane }
        // Skin smoothed already holds almost none: a floor, or its faintest grain would read as strands.
        let skinEnergy = max(1.2, median(of: samples))
        for y in 0..<h {
            for x in 0..<w {
                plane.data[(rows.lowerBound + y) * width + columns.lowerBound + x] = UInt8(min(255, smooth(energy[y * w + x] / skinEnergy, 1.8, 3.2) * 255))
            }
        }
        return plane
    }

    /// A stroke through `points` as one smooth curve — each point a bend, the line passing through the middles of the runs
    /// between them — with round ends.
    static func smoothStroke(_ points: [CGPoint], lineWidth: CGFloat, width: Int, height: Int) throws -> MaskPlane {
        guard points.count >= 2 else { return MaskPlane(width: width, height: height) }
        return try MaskPlane.shape(width: width, height: height) { context in
            context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(lineWidth)
            context.setLineCap(.round); context.setLineJoin(.round)
            context.move(to: points[0])
            if points.count > 2 {
                for i in 1..<(points.count - 1) {
                    let next = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
                    context.addQuadCurve(to: next, control: points[i])
                }
            }
            context.addLine(to: points[points.count - 1])
            context.strokePath()
        }
    }

    /// An eye's lower lid, corner to corner: its two corners and its points under the line joining them.
    static func lowerLid(_ eye: [CGPoint], frame: FaceFrame) -> [CGPoint] {
        func across(_ p: CGPoint) -> CGFloat { p.x * frame.across.dx + p.y * frame.across.dy }
        func up(_ p: CGPoint) -> CGFloat { p.x * frame.up.dx + p.y * frame.up.dy }
        let sorted = eye.sorted { across($0) < across($1) }
        guard let first = sorted.first, let last = sorted.last, sorted.count >= 3, across(last) - across(first) > 0.5 else { return [] }
        let between = sorted.dropFirst().dropLast().filter { point in
            let t = (across(point) - across(first)) / (across(last) - across(first))
            return up(point) < up(first) + (up(last) - up(first)) * t
        }
        return [first] + between + [last]
    }

    /// An eye's upper lid, from the corner nearer the picture's left to the other: its two corners (its ends across the
    /// face) and, between them, its points that lie above the line joining the corners.
    static func upperLid(_ eye: [CGPoint], frame: FaceFrame) -> [CGPoint] {
        func across(_ p: CGPoint) -> CGFloat { p.x * frame.across.dx + p.y * frame.across.dy }
        func up(_ p: CGPoint) -> CGFloat { p.x * frame.up.dx + p.y * frame.up.dy }
        let sorted = eye.sorted { across($0) < across($1) }
        guard let first = sorted.first, let last = sorted.last, sorted.count >= 3, across(last) - across(first) > 0.5 else { return [] }
        let between = sorted.dropFirst().dropLast().filter { point in
            let t = (across(point) - across(first)) / (across(last) - across(first))
            return up(point) > up(first) + (up(last) - up(first)) * t
        }
        return [first] + between + [last]
    }

    /// The face's skin tone, the middle of the pixels on both cheeks; nil when they can't be read.
    private static func cheekSamples(_ frame: FaceFrame, face: FaceLandmarks, unit: CGFloat, pixels: [UInt8], width: Int, height: Int)
        -> (y: Float, cb: Float, cr: Float)? {
        var ys: [Float] = [], cbs: [Float] = [], crs: [Float] = []
        let radius = max(2, unit * 0.1)
        pixels.withUnsafeBufferPointer { buffer in
            for (center, side) in [(frame.leftEyeCenter, CGFloat(-1)), (frame.rightEyeCenter, CGFloat(1))] where frame.breadth(on: side) > 0.6 {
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
