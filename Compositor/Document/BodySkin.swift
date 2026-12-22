import CoreGraphics
import Foundation
import Vision

/// The body's own skin beyond the face — neck, chest, arms, hands, legs — told from clothes and hair of the same color. What
/// has the color of a face's skin counts only where it also belongs to a body: joined to the neck under a face, or at a
/// hand or a limb Vision finds, and as smooth as skin rather than strands or weave.
nonisolated enum BodySkin {
    /// What Vision finds of the people in a picture. The points are 0…1 across it and down it.
    struct People: @unchecked Sendable {
        /// The people, white, at whatever size Vision made it.
        var person: CGImage
        /// Each hand's joints.
        var hands: [[CGPoint]] = []
        /// Forearms and shins, joint to joint, where they are more often bare than covered.
        var limbs: [Limb] = []
        /// Every body's joints.
        var bodies: [BodyPose] = []
    }

    struct Limb: Sendable {
        var from: CGPoint, to: CGPoint
        /// A forearm, with a hand past its end.
        var isArm = true
    }

    /// The people in `image`; nil when there's no one.
    static func people(in image: CGImage) -> People? {
        let segments = VNGeneratePersonSegmentationRequest()
        segments.qualityLevel = .accurate
        segments.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let hands = VNDetectHumanHandPoseRequest()
        hands.maximumHandCount = 12
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        guard (try? handler.perform([segments])) != nil, let buffer = segments.results?.first?.pixelBuffer,
              let person = Self.image(buffer) else { return nil }
        var found = People(person: person)
        // Either may find nothing, or not run at all: the neck is still found from the face.
        try? handler.perform([hands])
        for hand in hands.results ?? [] {
            let points = ((try? hand.recognizedPoints(.all)) ?? [:]).values.filter { $0.confidence > 0.3 }
            if points.count >= 6 { found.hands.append(points.map { CGPoint(x: $0.location.x, y: 1 - $0.location.y) }) }
        }
        let size = CGSize(width: image.width, height: image.height)
        for body in (try? BodyLiquify.detect(in: image)) ?? [] {
            found.bodies.append(BodyPose(joints: body.joints.mapValues { CGPoint(x: $0.x / size.width, y: $0.y / size.height) }))
            for (from, to, isArm) in [(BodyJoint.leftElbow, BodyJoint.leftWrist, true), (.rightElbow, .rightWrist, true),
                                      (.leftKnee, .leftAnkle, false), (.rightKnee, .rightAnkle, false)] {
                guard let a = body.joints[from], let b = body.joints[to] else { continue }
                found.limbs.append(Limb(from: CGPoint(x: a.x / size.width, y: a.y / size.height), to: CGPoint(x: b.x / size.width, y: b.y / size.height), isArm: isArm))
            }
        }
        return found
    }

    /// `people` with the ones a look at the whole picture misses, as it does those standing small behind a large face: each of
    /// `faces`, in the picture's pixels, with no person under its chin is looked at again close up. Nil when no one is found still.
    static func completed(_ people: People?, in image: CGImage, faces: [FacePlace]) throws -> People? {
        let width = people?.person.width ?? min(image.width, 1600), height = people?.person.height ?? max(1, image.height * width / image.width)
        var plane = MaskPlane(width: width, height: height)
        if let people { plane = try FaceMasks.plane(of: people.person, width: width, height: height) }
        let scale = (x: CGFloat(width) / CGFloat(image.width), y: CGFloat(height) / CGFloat(image.height))
        let missed = faces.filter { face in
            let chest = CGPoint(x: face.center.x - face.up.dx * face.width * 0.95, y: face.center.y - face.up.dy * face.width * 0.95)
            let x = Int(chest.x * scale.x), y = Int(chest.y * scale.y)
            return x >= 0 && y >= 0 && x < width && y < height && plane.data[y * width + x] < 128
        }.sorted { $0.width > $1.width }.prefix(12)
        guard !missed.isEmpty else { return people }
        for face in missed {
            let about = CGRect(x: face.center.x - face.width * 3, y: face.center.y - face.width * 1.4, width: face.width * 6, height: face.width * 7)
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)).integral
            let request = VNGeneratePersonSegmentationRequest()
            request.qualityLevel = .balanced
            request.outputPixelFormat = kCVPixelFormatType_OneComponent8
            guard about.width > 16, about.height > 16, let piece = image.cropping(to: about),
                  (try? VNImageRequestHandler(cgImage: piece).perform([request])) != nil, let buffer = request.results?.first?.pixelBuffer,
                  let person = Self.image(buffer) else { continue }
            let x0 = Int((about.minX * scale.x).rounded()), y0 = Int((about.minY * scale.y).rounded())
            let w = min(width - x0, Int((about.width * scale.x).rounded())), h = min(height - y0, Int((about.height * scale.y).rounded()))
            guard w > 1, h > 1 else { continue }
            plane.lay(try FaceMasks.plane(of: person, width: w, height: h), x0: x0, y0: y0)
        }
        guard !plane.isEmpty else { return nil }
        var result = try people ?? People(person: plane.image(width: width, height: height))
        result.person = try plane.image(width: width, height: height)
        return result
    }

    /// A one-component pixel buffer as a gray image of its own.
    private static func image(_ buffer: CVPixelBuffer) -> CGImage? {
        plane(buffer).flatMap { $0.isEmpty ? nil : try? $0.image(width: $0.width, height: $0.height) }
    }

    /// A one-component pixel buffer's bytes.
    static func plane(_ buffer: CVPixelBuffer) -> MaskPlane? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        var plane = MaskPlane(width: width, height: height)
        plane.data.withUnsafeMutableBytes { for y in 0..<height { memcpy($0.baseAddress! + y * width, base + y * stride, width) } }
        return plane
    }

    /// A face as the body under it is sized and colored by, in the working pixels.
    private struct Head {
        var frame: FaceFrame
        var width: Float
        var middle: (x: Float, y: Float)
        var tone: (y: Float, cb: Float, cr: Float)
        /// A point in the face's own directions, in eye distances from the middle of the eyes: across it, and up it.
        @inline(__always) func place(_ x: Float, _ y: Float) -> (across: Float, up: Float) {
            let dx = x - Float(frame.eyesMiddle.x), dy = y - Float(frame.eyesMiddle.y), unit = Float(frame.eyeDistance)
            return ((dx * Float(frame.across.dx) + dy * Float(frame.across.dy)) / unit, (dx * Float(frame.up.dx) + dy * Float(frame.up.dy)) / unit)
        }
        /// How far a point is from the face's middle, in face widths.
        @inline(__always) func distance(_ x: Float, _ y: Float) -> Float { hypot(x - middle.x, y - middle.y) / width }
        var standing: FacePlace {
            FacePlace(box: CGRect(x: CGFloat(middle.x - width / 2), y: CGFloat(middle.y), width: CGFloat(width), height: 0), frame: frame)
        }
    }

    /// `pixels` averaged `factor` by `factor`.
    private static func shrunk(_ pixels: [UInt8], width: Int, height: Int, by factor: Int) -> (pixels: [UInt8], width: Int, height: Int) {
        guard factor > 1 else { return (pixels, width, height) }
        let w = max(1, width / factor), h = max(1, height / factor), count = UInt32(factor * factor)
        var result = [UInt8](repeating: 255, count: w * h * 4)
        pixels.withUnsafeBufferPointer { source in
            result.withUnsafeMutableBufferPointer { target in
                for y in 0..<h { for x in 0..<w {
                    var r: UInt32 = 0, g: UInt32 = 0, b: UInt32 = 0
                    for dy in 0..<min(factor, height) {
                        let row = min(height - 1, y * factor + dy) * width
                        for dx in 0..<min(factor, width) {
                            let i = (row + min(width - 1, x * factor + dx)) * 4
                            r += UInt32(source[i]); g += UInt32(source[i + 1]); b += UInt32(source[i + 2])
                        }
                    }
                    let o = (y * w + x) * 4
                    target[o] = UInt8(r / count); target[o + 1] = UInt8(g / count); target[o + 2] = UInt8(b / count)
                } }
            }
        }
        return (result, w, h)
    }

    /// The body's skin, taking up where the faces' masks leave off: the two add up to the whole at a jaw.
    struct Found: Sendable {
        var skin: MaskPlane
        /// The same, full beside a face and easing off away from it: a retouch gentler on the body than on the face then has
        /// no step where the two meet.
        var eased: MaskPlane
        /// The bodies it is on, as `People` has them.
        var bodies: [BodyPose] = []
    }

    /// The body's skin in `pixels` (the working pixels the faces' `masks` are in); nil when none shows.
    static func find(pixels: [UInt8], masks: FaceMaskSet, frames: [FaceFrame], people: People) throws -> Found? {
        let width = masks.width, height = masks.height
        let heads = heads(pixels: pixels, masks: masks, frames: frames)
        guard !heads.isEmpty else { return nil }
        // Found on a small copy, where a pixel is the skin's color and not its grain, then drawn at the masks' size.
        // Small faces have thin arms, which want a finer one.
        let smallest = heads.map(\.width).min()!, side = Float(max(width, height))
        let factor = max(1, max(Int((side / 1920).rounded(.up)), min(Int((side / 1024).rounded(.up)), Int(smallest / 100))))
        let small = shrunk(pixels, width: width, height: height, by: factor), w = small.width, h = small.height
        let person = try FaceMasks.plane(of: people.person, width: w, height: h), face = try FaceMasks.plane(of: masks.face.image(width: width, height: height), width: w, height: h)
        // By each head's own size: what is a strand beside a child's face is the hair on a father's arm.
        let strands = try FaceMasks.inParallel(heads.map(\.frame)) { try self.strands(pixels, width: width, height: height, frame: $0, over: (w, h)) }

        let step = Float(factor), narrow = max(1, smallest / step)
        var luma = [Float](repeating: 0, count: w * h), blue = luma, red = luma
        var skin = luma
        // Which head each pixel goes by, and each head's own measures on the small copy.
        var nearest = [UInt8](repeating: 0, count: w * h)
        let places = heads.map(\.standing)
        let reaches = heads.map { max(1, Int(($0.width / step * 0.012).rounded())) }, gaps = heads.map { max(3, Int(($0.width / step * 0.11).rounded())) }
        let handZones = people.hands.map { hand in hand.map { (x: Float($0.x) * Float(w), y: Float($0.y) * Float(h)) } }
        func nearHand(_ x: Float, _ y: Float, _ reach: Float) -> Bool {
            handZones.contains { hand in hand.contains { hypot($0.x - x, $0.y - y) < reach } }
        }
        small.pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<h { for x in 0..<w {
                let i = y * w + x, c = FaceMasks.ycc(buffer.baseAddress! + i * 4)
                luma[i] = c.y; blue[i] = c.cb; red[i] = c.cr
                guard person.data[i] > 60, face.data[i] < 235 else { continue }
                let px = (Float(x) + 0.5) * step, py = (Float(y) + 0.5) * step
                var best = min(254, FacePlace.owner(px, py, of: places))
                // A father's arm round a child is over the child's own place: whose color it has is whose it is.
                var apart = hypot(c.cb - heads[best].tone.cb, c.cr - heads[best].tone.cr)
                if apart > 12, heads.count > 1 {
                    for (index, head) in heads.enumerated().prefix(254) where index != best {
                        let other = hypot(c.cb - head.tone.cb, c.cr - head.tone.cr), at = places[index].place(px, py)
                        if other < min(12, apart - 3), abs(at.across) < 2.5, at.up < 1.2, at.up > -8 { best = index; apart = other }
                    }
                }
                let distance = heads[best].distance(px, py)
                nearest[i] = UInt8(best)
                guard distance < 11 else { continue }
                // About the head there is hair in the skin's color, and ears: only a hand held to the face counts there.
                let at = heads[best].place(px, py)
                let reach = heads[best].width / step
                if at.up > -0.8, at.up < 2.8, abs(at.across) < 2.4, !nearHand(Float(x), Float(y), reach * 0.16) { continue }
                let tone = heads[best].tone
                let color = 1 - FaceMasks.smooth(hypot(c.cb - tone.cb, c.cr - tone.cr), 12, 27)
                let light = FaceMasks.smooth(c.y, tone.y * 0.32, tone.y * 0.52)
                skin[i] = color * light * (1 - Float(strands[best].data[i]) / 255)
            } }
        }
        // A collar, a sleeve's end or a strap is an edge, whatever its color; skin turns from light to shade more slowly.
        var open = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w where skin[y * w + x] > 0.4 {
            let i = y * w + x, reach = reaches[Int(nearest[i])]
            let l = y * w + max(0, x - reach), r = y * w + min(w - 1, x + reach), u = max(0, y - reach) * w + x, d = min(h - 1, y + reach) * w + x
            let light = max(abs(luma[l] - luma[r]), abs(luma[u] - luma[d]))
            let color = max(hypot(blue[l] - blue[r], red[l] - red[r]), hypot(blue[u] - blue[d], red[u] - red[d]))
            open[i] = light < 34 && color < 9
        } }

        // The pieces, and which of them are a body's.
        struct Piece { var count = 0, luma: Float = 0, blue: Float = 0, red: Float = 0, neck = 0, jaw = 0, hand = 0, head = 0, kept = false }
        var label = [Int32](repeating: 0, count: w * h), pieces: [Piece] = [Piece()], queue: [Int] = []
        for start in 0..<(w * h) where open[start] && label[start] == 0 {
            let id = Int32(pieces.count)
            var piece = Piece()
            label[start] = id
            queue.removeAll(keepingCapacity: true); queue.append(start)
            var next = 0
            piece.head = Int(nearest[start])
            while next < queue.count {
                let i = queue[next]; next += 1
                let x = i % w, y = i / w
                piece.count += 1; piece.luma += luma[i]; piece.blue += blue[i]; piece.red += red[i]
                let at = heads[Int(nearest[i])].place((Float(x) + 0.5) * step, (Float(y) + 0.5) * step)
                if at.up < -1.7, at.up > -2.8, abs(at.across) < 0.7 { piece.neck += 1 }
                if face.data[i] > 12 { piece.jaw += 1 }
                if nearHand(Float(x), Float(y), heads[Int(nearest[i])].width / step * 0.12) { piece.hand += 1 }
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h, open[ny * w + nx], label[ny * w + nx] == 0 else { continue }
                    label[ny * w + nx] = id
                    queue.append(ny * w + nx)
                }
            }
            let n = Float(piece.count)
            piece.luma /= n; piece.blue /= n; piece.red /= n
            pieces.append(piece)
        }
        guard pieces.count > 1 else { return nil }
        func size(_ piece: Piece) -> Float { heads[piece.head].width / step }
        // The neck begins at the jaw. A collar in the skin's color reaches into its place too, but holds less of it.
        var necks = [Int](repeating: 0, count: heads.count)
        for piece in pieces where piece.jaw > 0 { necks[piece.head] = max(necks[piece.head], piece.neck) }
        for index in 1..<pieces.count {
            let piece = pieces[index], area = size(piece) * size(piece), tone = heads[piece.head].tone
            let apart = hypot(piece.blue - tone.cb, piece.red - tone.cr)
            if Float(piece.neck) > max(6, area * 0.012), piece.neck * 3 > necks[piece.head], Float(piece.jaw) > size(piece) * 0.05, apart < 16 { pieces[index].kept = true }
            // A bare arm is a few times its hand; a sleeve joined to the hand in the skin's color runs on into the coat.
            if Float(piece.hand) > max(3, area * 0.0015), piece.hand * 3 > piece.count || (apart < 14 && piece.hand * 16 > piece.count) { pieces[index].kept = true }
        }
        // A bare forearm or shin with no hand found on it: its piece lies along most of the line between its joints.
        for limb in people.limbs {
            var along: [Int32: Int] = [:]
            for t in stride(from: Float(0.1), through: 0.9, by: 0.05) {
                let x = Int((Float(limb.from.x) + Float(limb.to.x - limb.from.x) * t) * Float(w)), y = Int((Float(limb.from.y) + Float(limb.to.y - limb.from.y) * t) * Float(h))
                guard x >= 0, y >= 0, x < w, y < h, label[y * w + x] > 0 else { continue }
                along[label[y * w + x], default: 0] += 1
            }
            for (id, hits) in along where hits >= 7 {
                let piece = pieces[Int(id)], tone = heads[piece.head].tone
                if hypot(piece.blue - tone.cb, piece.red - tone.cr) < 14.5 { pieces[Int(id)].kept = true }
            }
            // A hand too small or too folded to be found as one: a small piece at the wrist, not a sleeve's length of it.
            guard limb.isArm else { continue }
            let x = Float(limb.to.x + (limb.to.x - limb.from.x) * 0.25) * Float(w), y = Float(limb.to.y + (limb.to.y - limb.from.y) * 0.25) * Float(h)
            let near = Int(heads[min(254, FacePlace.owner(x * step, y * step, of: places))].width / step * 0.42)
            var about: [Int32: Int] = [:]
            for py in max(0, Int(y) - near)..<max(0, min(h, Int(y) + near)) { for px in max(0, Int(x) - near)..<max(0, min(w, Int(x) + near)) {
                if label[py * w + px] > 0, hypot(Float(px) - x, Float(py) - y) < Float(near) { about[label[py * w + px], default: 0] += 1 }
            } }
            for (id, hits) in about where hits >= 3 {
                let piece = pieces[Int(id)], tone = heads[piece.head].tone, area = size(piece) * size(piece)
                if hypot(piece.blue - tone.cb, piece.red - tone.cr) < 14.5, Float(piece.count) < area * 0.8, Float(piece.count) > area * 0.004 { pieces[Int(id)].kept = true }
            }
        }
        // Past a necklace's line or a strap's: a piece beside one kept, which goes on just as the skin before the line did.
        for _ in 0..<3 {
            var beside: [Int32: (all: Int, alike: Int)] = [:]
            for y in 0..<h { for x in 0..<w {
                let a = label[y * w + x]
                guard a > 0 else { continue }
                let gap = gaps[Int(nearest[y * w + x])]
                for (dx, dy) in [(gap, 0), (0, gap)] where x + dx < w && y + dy < h {
                    let b = label[(y + dy) * w + x + dx]
                    guard b > 0, b != a, pieces[Int(a)].kept != pieces[Int(b)].kept else { continue }
                    let i = y * w + x, j = (y + dy) * w + x + dx, loose = pieces[Int(a)].kept ? b : a
                    beside[loose, default: (0, 0)].all += 1
                    if abs(luma[i] - luma[j]) < 9, hypot(blue[i] - blue[j], red[i] - red[j]) < 3 { beside[loose]!.alike += 1 }
                }
            } }
            var changed = false
            for (loose, border) in beside {
                let piece = pieces[Int(loose)], area = size(piece) * size(piece)
                guard Float(piece.count) > area * 0.002, Float(piece.count) < area * 4 else { continue }
                if border.alike * 2 > border.all, Float(border.all) > size(piece) * 0.06 { pieces[Int(loose)].kept = true; changed = true }
            }
            if !changed { break }
        }
        // The kept pieces, back out over the edges that parted them, as far as the color goes.
        var kept = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) where label[i] > 0 && pieces[Int(label[i])].kept { kept[i] = true }
        for turn in 0..<(reaches.max()! + 2) {
            var grown = kept
            for y in 0..<h { for x in 0..<w where !kept[y * w + x] && skin[y * w + x] > 0.25 && turn < reaches[Int(nearest[y * w + x])] + 2 {
                if (x > 0 && kept[y * w + x - 1]) || (x < w - 1 && kept[y * w + x + 1]) || (y > 0 && kept[(y - 1) * w + x]) || (y < h - 1 && kept[(y + 1) * w + x]) {
                    grown[y * w + x] = true
                }
            } }
            kept = grown
        }
        let covered = kept.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard Float(covered) > max(12, narrow * narrow * 0.02) else { return nil }

        // Its edges from the skin's color at the masks' own size.
        var support = MaskPlane(width: w, height: h)
        for i in 0..<(w * h) where kept[i] { support.data[i] = 255 }
        let place = try FaceMasks.plane(of: support.blurred(sigma: 0.9).image(width: w, height: h), width: width, height: height)
        let who = try FaceMasks.plane(of: people.person, width: width, height: height)
        var body = MaskPlane(width: width, height: height), ease = body
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<height {
                let row = min(h - 1, y / factor) * w
                for x in 0..<width where place.data[y * width + x] > 6 {
                    let i = y * width + x, head = heads[Int(nearest[row + min(w - 1, x / factor)])], c = FaceMasks.ycc(buffer.baseAddress! + i * 4)
                    let color = 1 - FaceMasks.smooth(hypot(c.cb - head.tone.cb, c.cr - head.tone.cr), 12, 26)
                    let light = FaceMasks.smooth(c.y, head.tone.y * 0.28, head.tone.y * 0.48)
                    body.data[i] = UInt8(min(255, max(0, min(1, Float(place.data[i]) / 200) * min(1, Float(who.data[i]) / 200) * color * light * 255)))
                    ease.data[i] = UInt8(255 * (1 - 0.3 * FaceMasks.smooth(head.distance(Float(x), Float(y)), 0.8, 2)))
                }
            }
        }
        // A soft edge of each person's own size: the large ones' and the smaller ones'.
        let large = heads.map(\.width).max()! * Float(FaceSizes.alike), least = heads.map(\.width).filter { $0 >= large }.min()!
        let fine = body.blurred(sigma: max(0.8, Double(smallest) * 0.006))
        if smallest < large {
            body = body.blurred(sigma: max(0.8, Double(least) * 0.006))
            for y in 0..<height {
                let row = min(h - 1, y / factor) * w
                for x in 0..<width where heads[Int(nearest[row + min(w - 1, x / factor)])].width < large { body.data[y * width + x] = fine.data[y * width + x] }
            }
        } else { body = fine }
        body = body.subtracting(masks.face)
        return body.isEmpty ? nil : Found(skin: body, eased: body.multiplied(by: ease), bodies: people.bodies)
    }

    /// The faces with their own skin's tone; one whose skin can't be read is left out.
    private static func heads(pixels: [UInt8], masks: FaceMaskSet, frames: [FaceFrame]) -> [Head] {
        zip(frames, masks.boxes).compactMap { frame, box in
            var ys: [Float] = [], cbs: [Float] = [], crs: [Float] = []
            let rows = FaceMasks.span(box.minY, box.maxY, limit: masks.height), columns = FaceMasks.span(box.minX, box.maxX, limit: masks.width)
            let step = max(1, Int(box.width / 60))
            pixels.withUnsafeBufferPointer { buffer in
                for y in stride(from: rows.lowerBound, to: rows.upperBound, by: step) {
                    for x in stride(from: columns.lowerBound, to: columns.upperBound, by: step) where masks.skin.data[y * masks.width + x] > 200 {
                        let c = FaceMasks.ycc(buffer.baseAddress! + (y * masks.width + x) * 4)
                        ys.append(c.y); cbs.append(c.cb); crs.append(c.cr)
                    }
                }
            }
            guard ys.count >= 8 else { return nil }
            func middle(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
            return Head(frame: frame, width: Float(max(1, box.width)), middle: (Float(box.midX), Float(box.midY)), tone: (middle(ys), middle(cbs), middle(crs)))
        }
    }

    /// Where the picture is as busy as hair about a head and as far below it as hair falls, over a plane of `size`. Read on a
    /// copy where the eyes are about 120 pixels apart: a strand still shows there, and a large face takes no longer than a small one.
    private static func strands(_ pixels: [UInt8], width: Int, height: Int, frame: FaceFrame, over size: (width: Int, height: Int)) throws -> MaskPlane {
        let factor = max(1, Int(frame.eyeDistance / 120))
        let copy = shrunk(pixels, width: width, height: height, by: factor)
        var near = frame
        near.eyesMiddle = CGPoint(x: frame.eyesMiddle.x / CGFloat(factor), y: frame.eyesMiddle.y / CGFloat(factor))
        near.leftEyeCenter = CGPoint(x: frame.leftEyeCenter.x / CGFloat(factor), y: frame.leftEyeCenter.y / CGFloat(factor))
        near.rightEyeCenter = CGPoint(x: frame.rightEyeCenter.x / CGFloat(factor), y: frame.rightEyeCenter.y / CGFloat(factor))
        near.eyeDistance = frame.eyeDistance / CGFloat(factor)
        let plane = FaceMasks.strandTexture(pixels: copy.pixels, frame: near, width: copy.width, height: copy.height, reach: (7, 10))
        return try FaceMasks.plane(of: plane.image(width: plane.width, height: plane.height), width: size.width, height: size.height)
    }
}
