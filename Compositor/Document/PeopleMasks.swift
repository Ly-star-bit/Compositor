import CoreGraphics
import Foundation

/// How the parts of people are put together: what `PeopleSegments` tells of skin, hair, beards and glasses, at its own size, and
/// the lips and eyes of each face, worked out on a smaller copy.
extension PeopleParts {
    /// A face among the people, in the copy of the picture its lips and eyes are worked out on.
    nonisolated struct KnownFace: Sendable {
        let face: FaceLandmarks
        let frame: FaceFrame
        let features: FaceFeatures?
        /// False on a statue's face or a drawn one.
        let hasSkin: Bool
        var place: FacePlace { FacePlace(box: face.bounds, frame: frame) }
    }

    /// The lips and the eyes of `faces` in `image`: the landmarks' outlines, put right by what the parts of each face say and by
    /// the colors in it.
    nonisolated static func lipsAndEyes(of faces: [KnownFace], in image: CGImage, _ found: PeopleSegments) throws -> (lips: MaskPlane, eyes: MaskPlane) {
        let size = FaceMasks.workingSize(image, side: workSide), none = MaskPlane(width: size.width, height: size.height)
        guard !faces.isEmpty else { return (none, none) }
        let pixels = try FaceMasks.workingPixels(image, width: size.width, height: size.height)
        guard let masks = try FaceMasks.masks(for: faces.map(\.face), over: pixels, width: size.width, height: size.height) else { return (none, none) }
        let heads = try FaceMasks.inParallel(faces) { try PeopleHead($0.face, frame: $0.frame, pixels: pixels, masks: masks, body: nil, person: nil) }
        let places = faces.map(\.place)
        var lips = masks.lips, eyes = masks.eyeWhites.union(masks.irises)
        for (index, known) in faces.enumerated() {
            func owns(_ x: Int, _ y: Int) -> Bool { FacePlace.owner(Float(x), Float(y), of: places) == index }
            let isShaded = known.isShaded(by: found, over: size)
            try known.features?.correct(lips: &lips, known.face, isShaded: isShaded, beard: { found.level(of: .beard, at: $0, $1, over: size) }, owns: owns)
            try heads[index]?.finish(known.face, eyes: &eyes, lips: &lips, frame: known.frame, pixels: pixels)
            guard isShaded else {
                try known.features?.correct(eyes: &eyes, known.face, owns: owns)
                continue
            }
            let hidden = known.eyesBox(grownBy: known.frame.eyeDistance * 0.3)
            for y in FaceMasks.span(hidden.minY, hidden.maxY, limit: size.height) {
                for x in FaceMasks.span(hidden.minX, hidden.maxX, limit: size.width) where owns(x, y) { eyes.data[y * size.width + x] = 0 }
            }
        }
        return (lips, eyes)
    }

    fileprivate nonisolated static func bounds(of points: [CGPoint], grownBy amount: CGFloat) -> CGRect {
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(), let top = points.map(\.y).min(), let bottom = points.map(\.y).max() else { return .zero }
        return CGRect(x: left - amount, y: top - amount, width: right - left + amount * 2, height: bottom - top + amount * 2)
    }

    /// `found` parted so that no two parts share a place, with the lips and eyes of `faces` out of the skin.
    /// `stray`: the pieces that only passed for skin.
    nonisolated init(_ found: PeopleSegments, stray: MaskPlane?, faces: [KnownFace], lips: MaskPlane, eyes: MaskPlane) throws {
        // Each a mask of the picture's size, taken over rather than copied.
        var skin = found.planes[.skin] ?? MaskPlane(width: 1, height: 1), hair = found.planes[.hair] ?? MaskPlane(width: 1, height: 1)
        let teeth = found.planes[.teeth], frames = found.planes[.glasses]
        // Hair on a face: `beard` without the brows, and `onFace` with them.
        var beard = found.planes[.beard], onFace = beard
        if var bare = beard, var whole = onFace {
            for (index, known) in faces.enumerated() { known.partBeard(&bare, &whole, over: lips.width, places: faces.map(\.place), index: index) }
            beard = bare
            onFace = whole
        }
        // The finder leaves a haze of a few levels over all it isn't sure of, and stops short of the whole where it is.
        let clean = (0...255).map { UInt8(min(1, max(0, (Float($0) / 255 - 0.05) / 0.9)) * 255) }
        // Thin frames are never wholly theirs.
        let framed = (0...255).map { UInt8(min(1, max(0, (Float($0) / 255 - 0.1) / 0.6)) * 255) }
        hair.data.withUnsafeMutableBufferPointer { hair in
            skin.data.withUnsafeMutableBufferPointer { skin in
                nonisolated(unsafe) let hair = hair, skin = skin
                func rest(_ plane: MaskPlane?) -> [UInt8] { plane.flatMap { $0.data.count == skin.count ? $0.data : nil } ?? [] }
                let onFace = rest(onFace), teeth = rest(teeth), frames = rest(frames)
                BrushRaster.inBands(count: skin.count) { start, count in
                    for i in start..<start + count {
                        if i < hair.count { hair[i] = clean[Int(hair[i])] }
                        guard skin[i] > 0 else { continue }
                        var left = min(clean[Int(skin[i])], i < hair.count ? 255 - hair[i] : 255)
                        // Between single hairs and in short stubble a place is part of each, as at the edge of the hair.
                        if !onFace.isEmpty { left = min(left, 255 - clean[Int(onFace[i])]) }
                        if !teeth.isEmpty { left = min(left, 255 - teeth[i]) }
                        if !frames.isEmpty { left = min(left, 255 - framed[Int(frames[i])]) }
                        skin[i] = left
                    }
                }
            }
        }
        for other in [stray, lips, eyes].compactMap({ $0 }) where !other.isEmpty { skin.leaveOut(other) }
        self.init(skin: skin, hair: hair, lips: lips, eyes: eyes)
        // What never gets past a doubt is a shadow on a shaven chin, or nothing.
        self.beard = beard.map { _ in MaskPlane(width: 1, height: 1) }
        self.glasses = frames.map { _ in MaskPlane(width: 1, height: 1) }
        if var beard, beard.data.contains(where: { $0 > 127 }) {
            beard.level(by: clean)
            self.beard = beard
        }
        if let frames, frames.data.contains(where: { $0 > 127 }) {
            var glasses = frames
            glasses.level(by: framed)
            for known in faces { known.fillLenses(in: &glasses, over: lips.width) }
            glasses.fillLenses()
            self.glasses = glasses
        }
        hasFace = !faces.isEmpty
    }
}

extension PeopleParts.KnownFace {
    /// Whether it has dark glasses on: of clear ones no more than the frames lies on the eyes; dark ones cover them.
    nonisolated func isShaded(by found: PeopleSegments, over size: (width: Int, height: Int, factor: CGFloat)) -> Bool {
        [face.leftEye, face.rightEye].map { found.share(of: .glasses, in: PeopleParts.bounds(of: $0, grownBy: 0), over: size) }.reduce(0, +) > 1.1
    }

    /// The box round both eyes, `amount` larger to all sides.
    nonisolated func eyesBox(grownBy amount: CGFloat) -> CGRect { PeopleParts.bounds(of: face.leftEye + face.rightEye, grownBy: amount) }

    /// A part of a mask round the face on cells a fortieth of the distance between the eyes wide, where a pixel no longer counts.
    private nonisolated struct Cells {
        let columns: Range<Int>, rows: Range<Int>
        let side: Int, w: Int, h: Int
        /// The mask's pixels to one of the picture the face is in, and to an eye distance.
        let scale: CGFloat, unit: CGFloat
        private let frame: FaceFrame

        /// From `down` to `up` of the eyes and `aside` to both sides, in eye distances; nil where none of that is in the picture.
        /// `width`, that of the picture the face is in.
        init?(_ frame: FaceFrame, of plane: MaskPlane, over width: Int, down: CGFloat, up: CGFloat, aside: CGFloat) {
            self.frame = frame
            scale = CGFloat(plane.width) / CGFloat(width)
            unit = frame.eyeDistance * scale
            side = max(1, Int((unit / 40).rounded()))
            let middle = CGPoint(x: frame.eyesMiddle.x * scale, y: frame.eyesMiddle.y * scale), unit = unit
            let corners = [(up, -aside), (up, aside), (down, -aside), (down, aside)].map { frame.point(middle, up: unit * $0.0, across: unit * $0.1) }
            columns = FaceMasks.span(corners.map(\.x).min()!, corners.map(\.x).max()!, limit: plane.width)
            rows = FaceMasks.span(corners.map(\.y).min()!, corners.map(\.y).max()!, limit: plane.height)
            w = columns.count / side
            h = rows.count / side
            guard w > 1, h > 1 else { return nil }
        }

        /// Where a cell's middle is in the picture the face is in, and on the face, in eye distances from between the eyes.
        func place(of i: Int) -> (point: CGPoint, up: CGFloat, across: CGFloat) {
            place(at: CGPoint(x: (CGFloat(columns.lowerBound + i % w * side) + CGFloat(side) / 2) / scale, y: (CGFloat(rows.lowerBound + i / w * side) + CGFloat(side) / 2) / scale))
        }
        /// The same for a point of that picture.
        func place(at point: CGPoint) -> (point: CGPoint, up: CGFloat, across: CGFloat) {
            let dx = point.x - frame.eyesMiddle.x, dy = point.y - frame.eyesMiddle.y
            return (point, (dx * frame.up.dx + dy * frame.up.dy) / frame.eyeDistance, (dx * frame.across.dx + dy * frame.across.dy) / frame.eyeDistance)
        }

        /// The cell a point of that picture is in.
        func cell(at point: CGPoint) -> Int? {
            let x = Int((point.x * scale).rounded(.down)) - columns.lowerBound, y = Int((point.y * scale).rounded(.down)) - rows.lowerBound
            return x >= 0 && y >= 0 && x / side < w && y / side < h ? y / side * w + x / side : nil
        }

        /// The cells beside, over and under one.
        func beside(_ i: Int) -> [Int] {
            let x = i % w, y = i / w
            return [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, y > 0 ? i - w : i, y < h - 1 ? i + w : i]
        }

        /// The most `plane` has on a cell, and how many of its pixels have more than `limit`: are more in it than out.
        func most(of plane: MaskPlane, on i: Int, over limit: UInt8 = 127) -> (level: UInt8, dense: Int) {
            var level: UInt8 = 0, dense = 0
            for y in 0..<side { for x in 0..<side {
                let value = plane.data[(rows.lowerBound + i / w * side + y) * plane.width + columns.lowerBound + i % w * side + x]
                level = max(level, value)
                if value > limit { dense += 1 }
            } }
            return (level, dense)
        }
    }

    /// Fills in the lenses of the `glasses` this face wears, a mask of frames: what they enclose round each eye. A thin frame is
    /// lost in places, and its gaps are closed as far as they need to be.
    fileprivate nonisolated func fillLenses(in glasses: inout MaskPlane, over width: Int) {
        guard let cells = Cells(frame, of: glasses, over: width, down: -1.2, up: 0.9, aside: 1.6) else { return }
        let w = cells.w, h = cells.h, all = (0..<w * h).map { cells.most(of: glasses, on: $0) }
        guard CGFloat(all.reduce(0) { $0 + $1.dense }) > cells.unit * cells.unit * 0.02 else { return }
        var frames = MaskPlane(width: w, height: h), lenses = frames
        for i in all.indices where all[i].level > 40 { frames.data[i] = 255 }
        var closed: [(eye: CGPoint, lens: MaskPlane, gap: Int)] = [], open: [CGPoint] = []
        for eye in [face.leftEye, face.rightEye] where eye.count >= 3 {
            let middle = CGPoint(x: eye.map(\.x).reduce(0, +) / CGFloat(eye.count), y: eye.map(\.y).reduce(0, +) / CGFloat(eye.count))
            guard let start = cells.cell(at: middle) else { continue }
            let known = closed.count
            for gap in 0...4 {
                let frames = frames.grown(by: gap)
                // An eye may lie just behind the frame.
                guard let first = [start, start + w * 3, start - w * 3, start + 3, start - 3].first(where: { $0 >= 0 && $0 < w * h && frames.data[$0] == 0 }) else { break }
                var lens = [first], next = 0, isIn = Set(lens)
                while next < lens.count, lens.count < 40 * 40 * 3 / 2 {
                    for near in cells.beside(lens[next]) where frames.data[near] == 0 && isIn.insert(near).inserted { lens.append(near) }
                    next += 1
                }
                // Out at the edge, or larger than any lens: there is a gap yet.
                guard next == lens.count, !lens.contains(where: { $0 % w == 0 || $0 % w == w - 1 || $0 / w == 0 || $0 / w == h - 1 }) else { continue }
                var one = MaskPlane(width: w, height: h)
                for i in lens { one.data[i] = 255 }
                closed.append((middle, one, gap))
                break
            }
            if closed.count == known { open.append(middle) }
        }
        // A pair of glasses has two lenses alike.
        if closed.count == 1, let other = open.first, let lens = mirrored(closed[0].lens, from: closed[0].eye, to: other, on: cells, frames) {
            closed.append((other, lens, closed[0].gap))
        }
        for one in closed { lenses = lenses.union(one.lens.grown(by: one.gap + 1)) }
        guard !lenses.isEmpty else { return }
        glasses.fillIn(lenses, over: cells.columns.lowerBound, cells.rows.lowerBound, side: cells.side)
    }

    /// `lens`, round the eye at `own`, as it would lie round the `other`; nil on a turned face, whose lenses aren't seen alike, and
    /// where not even half of a frame is seen round it or one runs through it.
    private nonisolated func mirrored(_ lens: MaskPlane, from own: CGPoint, to other: CGPoint, on cells: Cells, _ frames: MaskPlane) -> MaskPlane? {
        guard frame.farSide == 0 else { return nil }
        let from = cells.place(at: own), to = cells.place(at: other)
        var result = MaskPlane(width: cells.w, height: cells.h)
        for i in result.data.indices {
            let place = cells.place(of: i)
            let source = frame.point(frame.eyesMiddle, up: frame.eyeDistance * (from.up + place.up - to.up), across: frame.eyeDistance * (from.across - place.across + to.across))
            if let there = cells.cell(at: source) { result.data[i] = lens.data[there] }
        }
        let rim = result.grown(by: 3).subtracting(result.grown(by: 2)), near = frames.grown(by: 3)
        func share(of plane: MaskPlane, in area: MaskPlane) -> Double {
            Double(area.data.indices.count { area.data[$0] > 127 && plane.data[$0] > 127 }) / Double(max(1, area.data.count { $0 > 127 }))
        }
        return share(of: near, in: rim) > 0.5 && share(of: frames, in: result) < 0.1 ? result : nil
    }

    /// Takes this face's brows out of `beard`, a mask of all hair on faces, and what is no more than a shaven chin's shadow out
    /// of both it and `onFace`, the same with the brows; between a shadow and a beard some of it stays in both. `width`, that of
    /// the picture the face is in; `places`, those of all the faces, of which it is number `index`.
    fileprivate nonisolated func partBeard(_ beard: inout MaskPlane, _ onFace: inout MaskPlane, over width: Int, places: [FacePlace], index: Int) {
        guard let cells = Cells(frame, of: beard, over: width, down: -3, up: 1.5, aside: 1.7) else { return }
        let w = cells.w, h = cells.h, unit = cells.unit
        // The most there is on each cell, and how far up the face that is. Of a shadow the finder is never as sure as of hair,
        // however far it spreads.
        var level = [UInt8](repeating: 0, count: w * h), height = [CGFloat?](repeating: nil, count: w * h), sure = 0
        for i in 0..<w * h {
            let place = cells.place(of: i)
            guard abs(place.across) < 1.7, place.up < 1.5, place.up > -3, FacePlace.owner(Float(place.point.x), Float(place.point.y), of: places) == index else { continue }
            let most = cells.most(of: beard, on: i, over: 191)
            height[i] = place.up
            level[i] = most.level
            if place.up < -0.3 { sure += most.dense }
        }
        let shaven = UInt8(255 * (1 - FaceMasks.smooth(Float(CGFloat(sure) / (unit * unit)), 0.1, 0.35)))
        // What hangs together with the brows is theirs, what does with anything below the eyes the beard's, up to the whiskers
        // before the ears; between the two it goes to the nearer, the brows a little ahead.
        enum Owner { case none, brows, beard }
        var owner = [Owner](repeating: .none, count: w * h), next: [Int] = []
        for brow in features?.brows(owns: { FacePlace.owner(Float($0), Float($1), of: places) == index }) ?? face.leftBrow + face.rightBrow {
            guard let i = cells.cell(at: brow), owner[i] == .none else { continue }
            owner[i] = .brows
            next.append(i)
        }
        var step = 0
        while !next.isEmpty || step <= 8 {
            var reached: [Int] = []
            for i in next { for near in cells.beside(i) where owner[near] == .none && level[near] > 30 {
                owner[near] = owner[i]
                reached.append(near)
            } }
            step += 1
            if step == 8 {
                for i in 0..<w * h where owner[i] == .none && level[i] > 30 && height[i].map({ $0 < -0.5 }) == true {
                    owner[i] = .beard
                    reached.append(i)
                }
            }
            next = reached
        }
        var brows = MaskPlane(width: w, height: h), shadow = brows
        for i in 0..<w * h where owner[i] == .brows { brows.data[i] = 255 }
        // With their faint edges.
        brows = brows.grown(by: 4)
        var gone = brows
        for i in 0..<w * h {
            guard let up = height[i] else { gone.data[i] = 0; continue }
            if owner[i] == .beard { gone.data[i] = shaven } else { gone.data[i] = up > -0.3 ? 255 : max(gone.data[i], shaven) }
            if up <= -0.3, brows.data[i] == 0 { shadow.data[i] = shaven }
        }
        beard.leaveOut(gone, over: cells.columns.lowerBound, cells.rows.lowerBound, side: cells.side)
        if shaven > 0 { onFace.leaveOut(shadow, over: cells.columns.lowerBound, cells.rows.lowerBound, side: cells.side) }
    }
}

extension MaskPlane {
    /// Every value as `table` has it.
    fileprivate nonisolated mutating func level(by table: [UInt8]) {
        data.withUnsafeMutableBufferPointer { data in
            nonisolated(unsafe) let data = data
            BrushRaster.inBands(count: data.count) { start, count in for i in start..<start + count { data[i] = table[Int(data[i])] } }
        }
    }

    /// Nothing left where `other` is white, a mask of the same picture at any size.
    fileprivate nonisolated mutating func leaveOut(_ other: MaskPlane) {
        change(by: other, columns: 0..<width, rows: 0..<height, isFilled: false)
    }

    /// The same for a mask of the part of the picture that begins at `x0`, `y0`, each of its cells `side` pixels wide.
    fileprivate nonisolated mutating func leaveOut(_ cells: MaskPlane, over x0: Int, _ y0: Int, side: Int) {
        change(by: cells, columns: x0..<x0 + cells.width * side, rows: y0..<y0 + cells.height * side, isFilled: false)
    }

    /// All white where such cells are.
    fileprivate nonisolated mutating func fillIn(_ cells: MaskPlane, over x0: Int, _ y0: Int, side: Int) {
        change(by: cells, columns: x0..<x0 + cells.width * side, rows: y0..<y0 + cells.height * side, isFilled: true)
    }

    private nonisolated mutating func change(by other: MaskPlane, columns: Range<Int>, rows: Range<Int>, isFilled: Bool) {
        guard width > 0, other.width > 0, !columns.isEmpty, !rows.isEmpty else { return }
        // Smoothly between the middles of the other's places.
        func places(_ count: Int, _ others: Int) -> [(first: Int, second: Int, share: Float)] {
            (0..<count).map { i in
                let at = max(0, (Float(i) + 0.5) * Float(others) / Float(count) - 0.5), first = min(others - 1, Int(at))
                return (first, min(others - 1, first + 1), at - Float(first))
            }
        }
        let xs = places(columns.count, other.width), ys = places(rows.count, other.height), width = width
        // Most rows of a picture have no eyes and no lips in them.
        let isBare = (0..<other.height).map { y in !other.data[y * other.width..<(y + 1) * other.width].contains { $0 > 0 } }
        data.withUnsafeMutableBufferPointer { data in
            nonisolated(unsafe) let data = data
            DispatchQueue.concurrentPerform(iterations: rows.count) { row in
                let y = ys[row], line = (rows.lowerBound + row) * width + columns.lowerBound
                guard !isBare[y.first] || !isBare[y.second] else { return }
                other.data.withUnsafeBufferPointer { from in
                    let upper = y.first * other.width, lower = y.second * other.width
                    for (column, x) in xs.enumerated() where isFilled || data[line + column] > 0 {
                        let above = Float(from[upper + x.first]) * (1 - x.share) + Float(from[upper + x.second]) * x.share
                        let below = Float(from[lower + x.first]) * (1 - x.share) + Float(from[lower + x.second]) * x.share
                        let share = min(255, above * (1 - y.share) + below * y.share)
                        data[line + column] = isFilled ? max(data[line + column], UInt8(share)) : min(data[line + column], UInt8(255 - share))
                    }
                }
            }
        }
    }

    /// Fills in what the frames of glasses enclose, which of clear lenses the finder leaves out.
    fileprivate nonisolated mutating func fillLenses() {
        // On cells wide enough to close a frame that is lost in places, with room for a way round at the picture's edge.
        let side = max(1, Int((Double(max(width, height)) / 1000).rounded())), across = width / side, down = height / side, w = across + 2, h = down + 2
        var isFrame = [Bool](repeating: false, count: w * h)
        for y in 0..<down * side { for x in 0..<across * side where data[y * width + x] > 100 { isFrame[(y / side + 1) * w + x / side + 1] = true } }
        // All that can be reached from beyond the edge lies outside.
        var isOutside = [Bool](repeating: false, count: w * h), open = [0]
        isOutside[0] = true
        while let i = open.popLast() {
            let x = i % w, y = i / w
            for next in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, y > 0 ? i - w : i, y < h - 1 ? i + w : i] where !isOutside[next] && !isFrame[next] {
                isOutside[next] = true
                open.append(next)
            }
        }
        var lenses = MaskPlane(width: across, height: down)
        for y in 0..<down { for x in 0..<across where !isOutside[(y + 1) * w + x + 1] && !isFrame[(y + 1) * w + x + 1] { lenses.data[y * across + x] = 255 } }
        // Up to the middle of the frames, so that no gap is left between.
        if !lenses.isEmpty { fillIn(lenses.grown(by: 1), over: 0, 0, side: side) }
    }
}

extension PeopleSegments {
    /// The same with beards, teeth and glasses looked for again on each of `faces` (boxes in `image`) that is small in the
    /// picture, by itself: the finder looks at a picture as a whole, and in a group of people sees no more of thin frames than
    /// a haze. Skin and hair stay as they are, as with less round them it takes a sleeve for skin more easily.
    nonisolated func closer(on faces: [CGRect], in image: CGImage, find: PeopleEvidence.Finder) throws -> PeopleSegments {
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height), longest = CGFloat(max(image.width, image.height))
        let small = faces.filter { $0.width >= 32 && $0.width * 6 < longest }
            .map { (face: $0, area: $0.insetBy(dx: -$0.width / 2, dy: -$0.height / 2).intersection(whole).integral) }.filter { !$0.area.isEmpty }
        // A finder that tells none of them has nothing to look again for.
        guard !small.isEmpty, planes.keys.contains(where: { $0 != .skin && $0 != .hair }) else { return self }
        var result = planes
        for (one, found) in zip(small, try FaceMasks.inParallel(small, { image.cropping(to: $0.area).flatMap(find) })) {
            for part in [Part.beard, .teeth, .glasses] {
                guard let near = found?.planes[part], var plane = result.removeValue(forKey: part) else { continue }
                let factor = CGFloat(plane.width) / whole.width, x0 = Int(one.area.minX * factor), y0 = Int(one.area.minY * factor)
                let w = min(plane.width - x0, Int((one.area.width * factor).rounded())), h = min(plane.height - y0, Int((one.area.height * factor).rounded()))
                if w > 0, h > 0 {
                    let own = near.width == w && near.height == h ? near : try FaceMasks.plane(of: near.image(width: near.width, height: near.height), width: w, height: h)
                    // Whole on the face, and running out to where the look at it ended.
                    func share(_ at: Int, _ low: CGFloat, _ high: CGFloat, _ room: CGFloat) -> Float {
                        let place = (CGFloat(at) + 0.5) / factor
                        return Float(min(1, max(0, 1.25 - max(low - place, place - high) / room * 1.25)))
                    }
                    let across = (0..<w).map { share(x0 + $0, one.face.minX, one.face.maxX, one.face.width / 2) }
                    let down = (0..<h).map { share(y0 + $0, one.face.minY, one.face.maxY, one.face.height / 2) }
                    for y in 0..<h { for x in 0..<w {
                        let i = (y0 + y) * plane.width + x0 + x, weight = across[x] * down[y]
                        plane.data[i] = UInt8(Float(plane.data[i]) * (1 - weight) + Float(own.data[y * w + x]) * weight)
                    } }
                }
                result[part] = plane
            }
        }
        return PeopleSegments(planes: result)
    }

    /// How much a pixel of a picture `size` large is `part`, 0…1; nil where nothing tells.
    nonisolated func level(of part: Part, at x: Int, _ y: Int, over size: (width: Int, height: Int, factor: CGFloat)) -> Float? {
        guard let plane = planes[part], x < size.width, y < size.height else { return nil }
        return Float(plane.data[y * plane.height / size.height * plane.width + x * plane.width / size.width]) / 255
    }

    /// How much of `box`, a part of a picture `size` large, is `part`, 0…1.
    nonisolated func share(of part: Part, in box: CGRect, over size: (width: Int, height: Int, factor: CGFloat)) -> CGFloat {
        guard let plane = planes[part], size.width > 0, size.height > 0 else { return 0 }
        let across = CGFloat(plane.width) / CGFloat(size.width), down = CGFloat(plane.height) / CGFloat(size.height)
        let columns = FaceMasks.span(box.minX * across, box.maxX * across, limit: plane.width), rows = FaceMasks.span(box.minY * down, box.maxY * down, limit: plane.height)
        var sum = 0
        for y in rows { for x in columns { sum += Int(plane.data[y * plane.width + x]) } }
        return CGFloat(sum) / CGFloat(max(1, columns.count * rows.count) * 255)
    }
}
