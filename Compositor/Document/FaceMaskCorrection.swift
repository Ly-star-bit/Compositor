import CoreGraphics
import Foundation

/// The retouch's own masks of lips, teeth and eyes put right as the Camera Raw panel's are (`PeopleParts.lipsAndEyes`), and its
/// hair as the same finder sees it. A retouch has the whites and the irises apart, and its own ideas of what in an eye is worth
/// brightening, so where the landmarks have a face right its masks stay as they were; what follows an eye's outline without
/// being the eye (shadow, liner, the lines under it) stays too.
extension FaceMaskSet {
    /// `faces`: those of the people in the masks, in the working pixels, with what `found` and the parts of a face say of each.
    nonisolated mutating func correct(by found: PeopleSegments, faces: [PeopleParts.KnownFace], pixels: [UInt8]) throws {
        guard !faces.isEmpty else { return }
        let size = (width: width, height: height, factor: CGFloat(1)), places = faces.map(\.place)
        let mouth = teeth.map(lips.union) ?? lips
        var corrected = mouth
        for (index, known) in faces.enumerated() {
            func owns(_ x: Int, _ y: Int) -> Bool { FacePlace.owner(Float(x), Float(y), of: places) == index }
            let isShaded = known.isShaded(by: found, over: size)
            try known.features?.correct(lips: &corrected, known.face, isShaded: isShaded, beard: { found.level(of: .beard, at: $0, $1, over: size) }, pixels: pixels, owns: owns)
            if isShaded { hideEyes(of: known, owns: owns) } else { try correctEyes(of: known, pixels: pixels, owns: owns) }
        }
        setMouth(corrected, was: mouth, found, size)
    }

    /// The lips, the gloss and the teeth, from the mouth they make up together as it `was` and as it is now.
    private nonisolated mutating func setMouth(_ mouth: MaskPlane, was: MaskPlane, _ found: PeopleSegments, _ size: (width: Int, height: Int, factor: CGFloat)) {
        for i in mouth.data.indices where mouth.data[i] != was.data[i] {
            let left = was.data[i] == 0 ? 0 : min(1, Float(mouth.data[i]) / Float(was.data[i])), before = Float(lips.data[i])
            let tooth = Float(teeth?.data[i] ?? 0) * left
            teeth?.data[i] = UInt8(tooth)
            // What the parts call lips has the teeth between them in it.
            let added = Float(max(0, Int(mouth.data[i]) - Int(was.data[i]))) * (1 - (found.level(of: .teeth, at: i % width, i / width, over: size) ?? 0))
            lips.data[i] = UInt8(min(255 - tooth, before * left + added))
            if lipGloss.data[i] > 0 { lipGloss.data[i] = UInt8(Float(lipGloss.data[i]) * min(1, Float(lips.data[i]) / max(1, before))) }
        }
    }

    /// The part of the masks an eye of `known` is in.
    private nonisolated func area(round middle: CGPoint, _ known: PeopleParts.KnownFace) -> (columns: Range<Int>, rows: Range<Int>) {
        let reach = known.frame.eyeDistance * 0.9
        return (FaceMasks.span(middle.x - reach, middle.x + reach, limit: width), FaceMasks.span(middle.y - reach, middle.y + reach, limit: height))
    }

    /// Nothing of the eyes, which dark glasses cover.
    private nonisolated mutating func hideEyes(of known: PeopleParts.KnownFace, owns: (Int, Int) -> Bool) {
        let hidden = known.eyesBox(grownBy: known.frame.eyeDistance * 0.3)
        for y in FaceMasks.span(hidden.minY, hidden.maxY, limit: height) { for x in FaceMasks.span(hidden.minX, hidden.maxX, limit: width) where owns(x, y) {
            let i = y * width + x
            eyeWhites.data[i] = 0; irises.data[i] = 0; catchlights.data[i] = 0
        } }
    }

    /// The whites, the irises and the light in them: given up where the parts see no eye, and laid where they see one beside the
    /// landmarks'. Where the two put the iris in different places, it goes where the parts have it.
    private nonisolated mutating func correctEyes(of known: PeopleParts.KnownFace, pixels: [UInt8], owns: (Int, Int) -> Bool) throws {
        guard let features = known.features else { return }
        func middle(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.map(\.x).reduce(0, +) / CGFloat(max(1, p.count)), y: p.map(\.y).reduce(0, +) / CGFloat(max(1, p.count))) }
        let eyes = [known.face.leftEye, known.face.rightEye], middles = eyes.map(middle)
        /// Which of the two a place is nearer to.
        func isOf(_ eye: Int, _ x: Int, _ y: Int) -> Bool {
            let own = hypot(CGFloat(x) - middles[eye].x, CGFloat(y) - middles[eye].y), other = hypot(CGFloat(x) - middles[1 - eye].x, CGFloat(y) - middles[1 - eye].y)
            return own < other || own == other && eye == 0
        }
        // The openings whole, as far as the masks have the eyes in them open and in sight.
        var openings = MaskPlane(width: width, height: height)
        for (index, eye) in eyes.enumerated() where eye.count >= 3 {
            let (columns, rows) = area(round: middles[index], known)
            guard !columns.isEmpty, !rows.isEmpty else { continue }
            let across = (eye.map(\.x).max() ?? 0) - (eye.map(\.x).min() ?? 0)
            let opening = try MaskPlane.polygon(eye.map { CGPoint(x: $0.x - CGFloat(columns.lowerBound), y: $0.y - CGFloat(rows.lowerBound)) }, width: columns.count, height: rows.count)
                .blurred(sigma: max(0.6, Double(across) * 0.02))
            var most: UInt8 = 0
            for y in rows { for x in columns where isOf(index, x, y) { most = max(most, irises.data[y * width + x], eyeWhites.data[y * width + x]) } }
            openings.lay(opening.scaled(by: Double(most) / 255), x0: columns.lowerBound, y0: rows.lowerBound)
        }
        var corrected = openings
        try features.correct(eyes: &corrected, known.face, owns: owns)
        for index in eyes.indices where eyes[index].count >= 3 {
            let (columns, rows) = area(round: middles[index], known)
            func isOwn(_ x: Int, _ y: Int) -> Bool { isOf(index, x, y) && owns(x, y) }
            guard rows.contains(where: { y in columns.contains { corrected.data[y * width + $0] != openings.data[y * width + $0] && isOwn($0, y) } }) else { continue }
            let iris = features.irises(owns: isOwn)
            // How far the two have the iris in one place, and how light the white is.
            var both = 0, either = 0, peak: Float = 1, most: UInt8 = 0
            // An eye half shut has its iris fainter all over.
            for y in rows { for x in columns where isOwn(x, y) { most = max(most, irises.data[y * width + x]) } }
            func color(_ i: Int) -> (y: Float, cb: Float, cr: Float) { pixels.withUnsafeBufferPointer { FaceMasks.ycc($0.baseAddress! + i * 4) } }
            for y in rows { for x in columns where isOwn(x, y) {
                let i = y * width + x, share = iris?(x, y) ?? 0, there = irises.data[i] > most / 2, seen = share > 0.5 && corrected.data[i] > 127
                if there, seen { both += 1 }
                if there || seen { either += 1 }
                if corrected.data[i] > 100, share < 0.5 { peak = max(peak, color(i).y) }
            } }
            let trust = iris == nil ? 1 : FaceMasks.smooth(Float(both) / Float(max(1, either)), 0.3, 0.5)
            for y in rows { for x in columns where isOwn(x, y) {
                let i = y * width + x, was = Float(openings.data[i]), now = Float(corrected.data[i])
                guard now > 0 || irises.data[i] > 0 || eyeWhites.data[i] > 0 || catchlights.data[i] > 0 else { continue }
                let left = was == 0 ? 0 : min(1, now / was), added = max(0, now - was), seen = iris?(x, y) ?? 0
                // An iris in its place keeps its outline too where the eye is wider open than the masks have it.
                let share = was == 0 ? seen : seen + (min(1, Float(irises.data[i]) / was) - seen) * trust * min(1, was / Float(max(1, most)))
                // As the masks have the whites: bright and gray, without lashes and lids.
                var white: Float = 0
                if now > 0 {
                    let c = color(i)
                    white = FaceMasks.smooth(c.y, peak * 0.4, peak * 0.62) * max(0.35, 1 - FaceMasks.smooth(hypot(c.cb - 128, c.cr - 128), 14, 34)) * (1 - share)
                }
                func blend(_ own: Float, _ parts: Float) -> UInt8 { UInt8(min(255, max(0, own * trust + parts * (1 - trust)))) }
                irises.data[i] = blend(Float(irises.data[i]) * left + added * share, now * share)
                eyeWhites.data[i] = blend(Float(eyeWhites.data[i]) * left + added * white, now * white)
                catchlights.data[i] = blend(Float(catchlights.data[i]) * left, Float(catchlights.data[i]) * left * share)
            } }
        }
    }
}

extension PeopleParts.KnownFace {
    /// `faces`, found in `image`, in the working pixels of `size`, with what the finders say of each; nothing of a face neither
    /// sees, in leaves or on a bookshelf, so that its masks are left alone.
    nonisolated static func all(_ faces: [FaceLandmarks], features: [FaceSegments?], _ found: PeopleSegments, size: (width: Int, height: Int, factor: CGFloat)) -> [Self] {
        zip(faces, features).compactMap { face, parts in
            let near = face.scaled(by: size.factor), features = parts.flatMap { FaceFeatures($0, factor: size.factor) }
            let hasSkin = found.share(of: .skin, in: near.bounds, over: size) > 0.15
            guard hasSkin || features?.agrees(with: near) == true, let frame = FaceFrame(near) else { return nil }
            return Self(face: near, frame: frame, features: features, hasSkin: hasSkin)
        }
    }
}

extension PeopleSegments {
    /// Whether the hair of someone whose `face` this is, in the pixels of `size`, shows but the finder is hardly sure of any of it, as of a
    /// head turned aside and out of focus.
    nonisolated func doubtsHair(of face: CGRect, over size: (width: Int, height: Int)) -> Bool {
        guard let hair = planes[.hair] else { return false }
        let head = face.insetBy(dx: -face.width * 0.3, dy: -face.height * 0.4)
            .applying(CGAffineTransform(scaleX: CGFloat(hair.width) / CGFloat(size.width), y: CGFloat(hair.height) / CGFloat(size.height)))
        var half = 0, sure = 0
        for y in FaceMasks.span(head.minY, head.maxY, limit: hair.height) { for x in FaceMasks.span(head.minX, head.maxX, limit: hair.width) {
            let level = hair.data[y * hair.width + x]
            if level > 150 { sure += 1 } else if level > 30 { half += 1 }
        } }
        return half > sure * 10 && CGFloat(half) > head.width * head.height * 0.03
    }

    /// The hair of the people whose `faces` these are, in the pixels of the mask asked for. It follows the finder's strands, and
    /// leaves alone a head no face was found on, turned away from the camera, unless its hair touches that of someone whose face
    /// was: then nothing tells the two apart.
    nonisolated func hair(of faces: [FaceLandmarks], width: Int, height: Int) throws -> MaskPlane {
        let people = faces.compactMap { face in FaceFrame(face).map { own in
            // Turned to the side, the eyes are closer together than the head is large.
            var frame = own
            frame.eyeDistance = max(own.eyeDistance, face.bounds.width * 0.36)
            return (place: FacePlace(box: face.bounds, frame: own), frame: frame)
        } }, frames = people.map(\.frame), places = people.map(\.place)
        guard !frames.isEmpty, var hair = try plane(.hair, width: width, height: height) else { return MaskPlane(width: width, height: height) }
        // The haze the finder leaves over all it isn't sure of.
        let clean = (0...255).map { UInt8(min(1, max(0, (Float($0) / 255 - 0.05) / 0.9)) * 255) }
        for i in hair.data.indices { hair.data[i] = clean[Int(hair.data[i])] }
        // On cells a tenth of the distance between the eyes wide: the pieces of it that hang together.
        let side = max(1, max(width, height) / 640, Int((frames.map(\.eyeDistance).min() ?? 0) / 10)), w = (width + side - 1) / side, h = (height + side - 1) / side
        var sums = [Int](repeating: 0, count: w * h)
        for y in 0..<height { for x in 0..<width { sums[y / side * w + x / side] += Int(hair.data[y * width + x]) } }
        /// 0 none, 1 hair, 2 hair of someone here; and of the cells round it, whose is nearest.
        var kind = sums.map { UInt8($0 > side * side * 60 ? 1 : 0) }, queue: [Int] = []
        let near = frames.map { frame -> (frame: FaceFrame, columns: Range<Int>, rows: Range<Int>) in
            let reach = frame.eyeDistance * 2.2, scale = CGFloat(side)
            return (frame, FaceMasks.span((frame.eyesMiddle.x - reach) / scale, (frame.eyesMiddle.x + reach) / scale, limit: w),
                    FaceMasks.span((frame.eyesMiddle.y - reach) / scale, (frame.eyesMiddle.y + reach) / scale, limit: h))
        }
        for (frame, columns, rows) in near { for y in rows { for x in columns where kind[y * w + x] == 1 {
            let dx = (CGFloat(x) + 0.5) * CGFloat(side) - frame.eyesMiddle.x, dy = (CGFloat(y) + 0.5) * CGFloat(side) - frame.eyesMiddle.y
            let up = (dx * frame.up.dx + dy * frame.up.dy) / frame.eyeDistance, across = (dx * frame.across.dx + dy * frame.across.dy) / frame.eyeDistance
            if hypot(across / 1.5, up / 2.2) < 1 { kind[y * w + x] = 2; queue.append(y * w + x) }
        } } }
        /// Goes on from `queue` over the cells `takes` says, up to `reach` cells away at a time.
        func spread(reach: Int, _ take: (_ from: Int, _ to: Int) -> Bool) {
            var next = 0
            while next < queue.count {
                let i = queue[next], x = i % w, y = i / w
                next += 1
                for ny in max(0, y - reach)...min(h - 1, y + reach) { for nx in max(0, x - reach)...min(w - 1, x + reach) where take(i, ny * w + nx) { queue.append(ny * w + nx) } }
            }
        }
        // A strap or a clip across it doesn't part it.
        spread(reach: 2) { _, to in
            guard kind[to] == 1 else { return false }
            kind[to] = 2
            return true
        }
        // What hangs apart from it, beyond a thick tie, a ribbon or a hand: 3 where it is nobody's here.
        for first in kind.indices where kind[first] == 1 {
            kind[first] = 3; queue = [first]
            spread(reach: 2) { _, to in
                guard kind[to] == 1 else { return false }
                kind[to] = 3
                return true
            }
            let points = queue.map { CGPoint(x: (CGFloat($0 % w) + 0.5) * CGFloat(side), y: (CGFloat($0 / w) + 0.5) * CGFloat(side)) }, count = CGFloat(points.count)
            let middle = CGPoint(x: points.map(\.x).reduce(0, +) / count, y: points.map(\.y).reduce(0, +) / count)
            if frames[FacePlace.owner(Float(middle.x), Float(middle.y), of: places)].hasLooseHair(at: points, middle: middle) { for i in queue { kind[i] = 2 } }
        }
        guard kind.contains(2) else { return MaskPlane(width: width, height: height) }
        guard kind.contains(3) else { return hair }
        // The fine ends of each piece go with it.
        queue = kind.indices.filter { kind[$0] > 0 }
        spread(reach: 1) { from, to in
            guard kind[to] == 0 else { return false }
            kind[to] = kind[from]
            return true
        }
        var kept = MaskPlane(width: w, height: h)
        for i in kind.indices where kind[i] == 2 { kept.data[i] = 255 }
        for y in 0..<height { for x in 0..<width where kept.data[y / side * w + x / side] == 0 { hair.data[y * width + x] = 0 } }
        return hair
    }
}

private extension FaceFrame {
    /// Whether a piece of hair apart from the rest of this person's, at `points` round their `middle`, is a bun, a pigtail or a
    /// tail of theirs, and not the head of someone beside them or before them whose face isn't seen.
    nonisolated func hasLooseHair(at points: [CGPoint], middle: CGPoint) -> Bool {
        func place(_ p: CGPoint) -> (up: CGFloat, across: CGFloat) {
            let dx = p.x - eyesMiddle.x, dy = p.y - eyesMiddle.y
            return ((dx * up.dx + dy * up.dy) / eyeDistance, (dx * across.dx + dy * across.dy) / eyeDistance)
        }
        // As far round a head as hair told by its color is taken.
        let close = points.count { let at = place($0); return hypot(at.across / 2.3, (at.up + 0.1) / 2.9) < 1 }, own = place(middle)
        if close * 2 > points.count { return true }
        // Farther out, down to the chest, it goes on from there or lies below; and it is long or small, where a head is round.
        guard abs(own.across) < 3, own.up > -5, close > 0 || abs(own.across) < 2.3 && own.up < 0 else { return false }
        var xx: CGFloat = 0, yy: CGFloat = 0, xy: CGFloat = 0
        for p in points { let dx = p.x - middle.x, dy = p.y - middle.y; xx += dx * dx; yy += dy * dy; xy += dx * dy }
        let half = (xx + yy) / 2, spread = hypot((xx - yy) / 2, xy), unit = eyeDistance * CGFloat(points.count).squareRoot()
        let long = 4 * (half + spread).squareRoot() / unit, wide = 4 * max(0, half - spread).squareRoot() / unit
        return wide < 0.8 || wide < 1.4 && long > wide * 1.7
    }
}

/// The masks a makeup is painted by.
nonisolated enum MakeupMasks {
    /// Those of everyone in `image`; nil where no face is found. `known`: the faces, for a picture whose faces needn't be looked
    /// for; `person`, the people in it, which hair goes by where the finder has nothing.
    static func find(in image: CGImage, _ options: MakeupOptions, known: [FaceLandmarks]? = nil, finders: PeopleParts.Finders = .init(),
                     person: @escaping @Sendable (CGImage) throws -> CGImage? = { try PortraitLookMasks.person(in: $0) }) throws -> FaceMaskSet? {
        let size = FaceMasks.workingSize(image, side: 2560), wantsHair = options.hair.isOn, corrects = options.lipstick.isOn || options.lenses.isOn
        // Once for all of it, beside the faces.
        let seen = Later { wantsHair || corrects ? try BodySkin.segments(in: image, width: size.width, height: size.height, find: finders.segments) : nil }
        let faces: [FaceLandmarks]
        if let known { faces = known } else {
            let (first, more) = try finders.faces(image)
            guard !first.isEmpty else { return nil }
            faces = try first + more.value()
        }
        let pixels = try FaceMasks.workingPixels(image, width: size.width, height: size.height)
        func masks(of faces: [FaceLandmarks], includeHair: Bool = false) throws -> FaceMaskSet? {
            let people = includeHair ? try? person(image).map { try FaceMasks.plane(of: $0, width: size.width, height: size.height) } : nil
            return try FaceMasks.masks(for: faces.map { $0.scaled(by: size.factor) }, over: pixels, width: size.width, height: size.height, includeHair: includeHair, person: people)
        }
        guard let found = try seen.value()?.nearer(to: faces.map(\.bounds), in: image, find: finders.segments) else { return try masks(of: faces, includeHair: wantsHair) }
        let features = Later { corrects ? finders.features(image, faces.map(\.bounds)) : [] }
        guard var result = try masks(of: faces) else { return nil }
        if wantsHair {
            // Whoever the finder misses, in a picture hardly lit, or whose hair it isn't sure of has their hair told by its color as before.
            let framed = faces.compactMap { face in FaceFrame(face.scaled(by: size.factor)).map { (face: face, frame: $0) } }.sorted { $0.face.bounds.midX < $1.face.bounds.midX }
            let isSeen = try zip(BodySkin.seen(result, by: found), framed).map { $0 && !found.doubtsHair(of: $1.face.bounds, over: (image.width, image.height)) }, missed = zip(framed, isSeen).filter { !$1 }.map(\.0.face)
            result.hair = try found.hair(of: zip(framed, isSeen).filter(\.1).map { $0.0.face.scaled(by: size.factor) }, width: result.width, height: result.height)
            if !missed.isEmpty, let others = try masks(of: missed, includeHair: true) { result.hair = result.hair.union(others.hair) }
        }
        if corrects { try result.correct(by: found, faces: PeopleParts.KnownFace.all(faces, features: features.value(), found, size: size), pixels: pixels) }
        return result
    }
}
