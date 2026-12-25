import CoreGraphics
import Foundation

/// What a retouch's own masks leave open about a head, for masks a user sees: the skin past the face's outline (ears, temples,
/// a bald head, the neck under a beard), and the hair all of it, without a collar, a background or a shaded cheek of its color.
/// Told on cells a fortieth of the distance between the eyes wide, where a pore or a pixel's noise no longer counts, by three
/// things: how near a color is to the face's own skin or to the hair, how fine its detail is, and what it hangs together with.
nonisolated struct PeopleHead {
    /// The columns and rows of the picture it covers, a cell's side in its pixels, and how many cells that is.
    let columns: Range<Int>, rows: Range<Int>
    let side: Int
    let across: Int, down: Int
    /// Its skin, and what of that counts within the face's outline too; 0…255 a cell, as those below.
    private var skin: MaskPlane, inside: MaskPlane
    /// What of the skin is told by where it is rather than by its color: an ear, and a hole in the middle of the skin.
    private var placed: MaskPlane
    /// Hair past what the retouch's mask holds, and what of that one's is to be kept.
    private var hair: MaskPlane, kept: MaskPlane
    private var tones: Tones
    /// False in a black-and-white picture, where no more than the head and its neck can be told from what is worn.
    let hasColor: Bool

    /// The colors the head's own skin and hair have.
    struct Tones: Sendable {
        /// The skin's middle, and the lightness hardly any of it is darker than.
        var skin: SIMD3<Float>
        var low: Float
        /// The skin's color for its lightness, which shade leaves as it is, and how far it strays along that and aside from it.
        var hue: SIMD2<Float>, along: Float, aside: Float
        var hair: SIMD3<Float>?

        @inline(__always) static func share(_ c: SIMD3<Float>) -> SIMD2<Float> { SIMD2(c.y - 128, c.z - 128) / (c.x + 20) }

        /// How much a color (lightness, blue and red differences) is the skin's, in the light or in its shade, 0…1.
        @inline(__always) func isSkin(_ c: SIMD3<Float>) -> Float {
            let off = Self.share(c) - hue, length = max(0.01, (hue * hue).sum().squareRoot()), way = hue / length
            let on = (off * way).sum() / along, by = (off.x * way.y - off.y * way.x) / aside
            var result = 1 - FaceMasks.smooth((on * on + by * by).squareRoot(), 1, 1.5)
            // White cloth has no color of its own, where skin keeps some of its own in any light.
            result *= FaceMasks.smooth(c.x, low * 0.3, low * 0.5) * (length < 0.03 ? 1 : FaceMasks.smooth((Self.share(c) * way).sum() / length, 0.35, 0.5))
            guard let hair else { return result }
            // Nearer the skin than the hair, where the two are far enough apart to tell.
            let way3 = (skin - hair) * SIMD3(0.35, 1, 1)
            return (way3 * way3).sum() > 500 ? result * FaceMasks.smooth(share(of: c), 0.3, 0.5) : result
        }

        /// The same for what is known to be skin by its place: an ear is redder, darker or lit through, and has folds.
        @inline(__always) func isSkinThere(_ c: SIMD3<Float>) -> Float {
            let off = Self.share(c) - hue, length = max(0.01, (hue * hue).sum().squareRoot()), way = hue / length
            let on = (off * way).sum() / along, by = (off.x * way.y - off.y * way.x) / aside
            return (1 - FaceMasks.smooth((on * on + by * by).squareRoot(), 2, 3)) * FaceMasks.smooth(c.x, low * 0.2, low * 0.4)
        }

        /// How far a color lies from the hair's toward the skin's, 0…1; 1 where there is no hair.
        @inline(__always) func share(of c: SIMD3<Float>) -> Float {
            guard let hair else { return 1 }
            let weights = SIMD3<Float>(0.35, 1, 1), way = (skin - hair) * weights
            return ((c - hair) * weights * way).sum() / max(1, (way * way).sum())
        }

        /// Whether the hair's own color tells it from the skin.
        var hairIsApart: Bool {
            guard let hair else { return false }
            let way = (skin - hair) * SIMD3(0.6, 1, 1)
            return (way * way).sum() > 1600
        }
    }

    /// Nil where the face's skin can't be read.
    init?(_ face: FaceLandmarks, frame: FaceFrame, pixels: [UInt8], masks: FaceMaskSet, body: MaskPlane?, person: MaskPlane?) throws {
        let width = masks.width, height = masks.height, unit = frame.eyeDistance
        let corners = [(3.4, -3.4), (3.4, 3.4), (-6.4, -3.4), (-6.4, 3.4)].map { frame.point(frame.eyesMiddle, up: unit * $0.0, across: unit * $0.1) }
        let columns = FaceMasks.span(corners.map(\.x).min()!, corners.map(\.x).max()!, limit: width)
        let rows = FaceMasks.span(corners.map(\.y).min()!, corners.map(\.y).max()!, limit: height)
        let side = max(1, Int((unit / 40).rounded())), w = columns.count / side, h = rows.count / side
        guard w > 11, h > 11 else { return nil }
        self.columns = columns.lowerBound..<(columns.lowerBound + w * side)
        self.rows = rows.lowerBound..<(rows.lowerBound + h * side)
        self.side = side
        across = w
        down = h
        let x0 = columns.lowerBound, y0 = rows.lowerBound

        // Each cell's color, and how much of it each mask covers.
        func averaged(_ plane: MaskPlane) -> [Float] {
            var result = [Float](repeating: 0, count: w * h)
            let all = Float(side * side * 255)
            for y in 0..<h { for x in 0..<w {
                var sum = 0
                for dy in 0..<side {
                    let from = (y0 + y * side + dy) * width + x0 + x * side
                    for dx in 0..<side { sum += Int(plane.data[from + dx]) }
                }
                result[y * w + x] = Float(sum) / all
            } }
            return result
        }
        let faceSkin = averaged(masks.skin), outline = averaged(masks.face), hairs = averaged(masks.hair), bodySkin = body.map(averaged), people = person.map(averaged)
        let part = FaceMasks.part(of: pixels, width: width, columns: self.columns, rows: self.rows)
        let cells = BodySkin.shrunk(part, width: w * side, height: h * side, by: side)
        let color = cells.pixels.withUnsafeBufferPointer { buffer in
            (0..<w * h).map { i in let c = FaceMasks.ycc(buffer.baseAddress! + i * 4); return SIMD3(c.y, c.cb, c.cr) }
        }
        let moved = frame.moved(by: CGVector(dx: -CGFloat(x0), dy: -CGFloat(y0)), scale: 1), detail = try Self.detail(part, width: w * side, height: h * side, frame: moved, over: (w, h))
        // A cell's place in eye distances from the middle of the eyes.
        let place = (0..<w * h).map { i -> SIMD2<Float> in
            let dx = CGFloat(x0 + (i % w) * side) + CGFloat(side) / 2 - frame.eyesMiddle.x, dy = CGFloat(y0 + (i / w) * side) + CGFloat(side) / 2 - frame.eyesMiddle.y
            return SIMD2(Float((dx * frame.across.dx + dy * frame.across.dy) / unit), Float((dx * frame.up.dx + dy * frame.up.dy) / unit))
        }
        func own(_ p: CGPoint) -> SIMD2<Float> {
            let dx = p.x - frame.eyesMiddle.x, dy = p.y - frame.eyesMiddle.y
            return SIMD2(Float((dx * frame.across.dx + dy * frame.across.dy) / unit), Float((dx * frame.up.dx + dy * frame.up.dy) / unit))
        }
        let jaw = face.contour.map(own), chin = -(jaw.map(\.y).min() ?? -1.8), mouth = own(frame.mouthCenter).y
        let jawMiddle = ((jaw.map(\.x).min() ?? -0.9) + (jaw.map(\.x).max() ?? 0.9)) / 2, jawHalf = max(0.4, ((jaw.map(\.x).max() ?? 0.9) - (jaw.map(\.x).min() ?? -0.9)) / 2)

        // The skin's color, from what is surely skin.
        let sure = (0..<w * h).filter { faceSkin[$0] > 0.9 }
        guard sure.count >= 40 else { return nil }
        func middle(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
        func middles(_ of: [Int]) -> SIMD3<Float> { SIMD3(middle(of.map { color[$0].x }), middle(of.map { color[$0].y }), middle(of.map { color[$0].z })) }
        let light = sure.map { color[$0].x }.sorted(), shares = sure.map { Tones.share(color[$0]) }
        let hue = SIMD2(middle(shares.map(\.x)), middle(shares.map(\.y))), way = hue / max(0.01, (hue * hue).sum().squareRoot())
        let along = middle(shares.map { abs((($0 - hue) * way).sum()) }), aside = middle(shares.map { abs(($0.x - hue.x) * way.y - ($0.y - hue.y) * way.x) })
        var tones = Tones(skin: middles(sure), low: light[light.count / 20], hue: hue,
                          along: max(0.05, along * 5), aside: max(0.022, aside * 5), hair: nil)
        let isColored = (hue * hue).sum() > 0.0009
        hasColor = isColored
        // The hair's, from over the eyes. What is smooth there and of the skin's color is a bald head in its shade.
        let over = (0..<w * h).filter { hairs[$0] > 0.6 && place[$0].y > 0.1 }
        let bald = over.count { tones.isSkin(color[$0]) > 0.5 && detail[$0] < 0.3 && color[$0].x > tones.skin.x * 0.25 } * 5 > over.count * 3
        var top = over.filter { hairs[$0] > 0.75 && place[$0].y > 0.35 }
        // The retouch's mask passes over light hair on a rough skin, and dark hair without color looks like shade: the crown
        // is looked at by itself, for strands stronger than any skin's and for what is far darker than the face.
        let crown = (0..<w * h).filter { place[$0].y > 0.6 && abs(place[$0].x) < 1.3 && outline[$0] < 0.1 && (people?[$0] ?? 0) > 0.7 }
        if bald || top.count < 30, crown.count >= 60 {
            let strands = try Self.detail(part, width: w * side, height: h * side, frame: moved, over: (w, h), roughest: 3)
            let dark = crown.filter { color[$0].x < tones.skin.x * 0.55 }, fine = crown.filter { strands[$0] > 0.3 }
            top = dark.count * 2 > crown.count ? dark : fine.count * 7 > crown.count ? fine : []
        }
        if top.count >= 30 { tones.hair = middles(top) }
        self.tones = tones
        // In the dark no color can be told from another.
        guard tones.skin.x > 24 else { return nil }

        // How much each cell looks like skin: its color, and, where the hair has the skin's, that it has no strands.
        let apart = tones.hairIsApart
        var like = [Float](repeating: 0, count: w * h), open = [Bool](repeating: false, count: w * h), steps = like
        for i in 0..<w * h where people.map({ $0[i] > 0.5 }) != false {
            like[i] = tones.isSkin(color[i])
            // Where its color is the skin's own, a shine or a vein is no hair, whatever the retouch's mask says.
            if apart, outline[i] > 0.5, tones.share(of: color[i]) > 0.8 { continue }
            like[i] *= 1 - (apart ? FaceMasks.smooth(detail[i], 0.8, 1) : FaceMasks.smooth(detail[i], 0.3, 0.6))
            if tones.hair != nil { like[i] *= 1 - hairs[i] * FaceMasks.smooth(place[i].y, -0.3, 0.1) }
        }
        // Where the head's skin may be: about the head and down the neck, fading out there. The body's own is found with the bodies.
        func near(_ p: SIMD2<Float>) -> Float {
            if p.y > -chin { return p.y < 3.2 && abs(p.x) < 2.4 ? 1 : 0 }
            return (1 - FaceMasks.smooth(-chin - p.y, 1, 1.8)) * (1 - FaceMasks.smooth(abs(p.x - jawMiddle) - jawHalf * 1.1, 0, 0.8))
        }
        for y in 0..<h { for x in 0..<w where like[y * w + x] > 0.5 && near(place[y * w + x]) > 0.02 {
            let i = y * w + x, l = color[y * w + max(0, x - 2)], r = color[y * w + min(w - 1, x + 2)], u = color[max(0, y - 2) * w + x], d = color[min(h - 1, y + 2) * w + x]
            // A collar or a strap is an edge, whatever its color; skin turns from light to shade more slowly.
            steps[i] = max(abs(l.x - r.x) / (max(l.x, r.x) + 20), abs(u.x - d.x) / (max(u.x, d.x) + 20))
            let turn = max(((Tones.share(l) - Tones.share(r)) * (Tones.share(l) - Tones.share(r))).sum(), ((Tones.share(u) - Tones.share(d)) * (Tones.share(u) - Tones.share(d))).sum()).squareRoot()
            open[i] = steps[i] < 0.32 && turn < 0.06
        } }
        /// The cells of `through` joined to `from`, `from` with them, that weren't `reached` before; they are from now on.
        func joined(_ from: [Int], through: [Bool], _ reached: inout [Bool]) -> [Int] {
            var queue = from, head = 0
            for i in from { reached[i] = true }
            while head < queue.count {
                let i = queue[head]; head += 1
                let x = i % w, y = i / w
                for next in [x > 0 ? i - 1 : i, x < w - 1 ? i + 1 : i, y > 0 ? i - w : i, y < h - 1 ? i + w : i] where !reached[next] && through[next] {
                    reached[next] = true
                    queue.append(next)
                }
            }
            return queue
        }
        let known = (0..<w * h).filter { max(faceSkin[$0], isColored ? bodySkin?[$0] ?? 0 : 0) > 0.7 }
        var grown = [Bool](repeating: false, count: w * h), weight = place.map(near)
        if isColored {
            _ = joined(known, through: open, &grown)
        } else {
            // Without color a neck runs on into a shirt: what the skin is joined to under the jaw, or a beard hangs over, counts
            // where an edge closes it, however faint. Where none does, it fades out down the neck.
            func isNeck(_ p: SIMD2<Float>) -> Bool { p.y > -chin - 1.3 && abs(p.x - jawMiddle) < jawHalf * 1.2 }
            func out(_ cells: [Int]) -> Int { cells.count { place[$0].y < -chin && !isNeck(place[$0]) } }
            let under = (0..<w * h).filter { open[$0] && place[$0].y < -chin && place[$0].y > -chin - 0.6 && abs(place[$0].x - jawMiddle) < jawHalf * 0.5 }
            var hasNeck = false
            for most in [0.32, 0.2, 0.13, 0.08] as [Float] where !hasNeck {
                let through = (0..<w * h).map { open[$0] && (place[$0].y > -chin + 0.3 || steps[$0] < most) }
                var reached = [Bool](repeating: false, count: w * h)
                guard out(joined(known, through: through, &reached)) * 300 < w else { continue }
                hasNeck = under.count { reached[$0] } > 80
                for start in under where !hasNeck && through[start] && !reached[start] {
                    var more = reached
                    let neck = joined([start], through: through, &more), light = middle(neck.map { color[$0].x }) / tones.skin.x, wide = neck.map { place[$0].x }
                    // Nearly all across, and no lighter than the face, as a shirt is.
                    guard neck.count > 560, wide.max()! - wide.min()! > jawHalf * 1.2, out(neck) * 300 < w, light > 0.45, light < 1.05 else { continue }
                    hasNeck = true
                    reached = more
                }
                if hasNeck { grown = reached }
            }
            if !hasNeck {
                _ = joined(known, through: open, &grown)
                for i in 0..<w * h { weight[i] *= 1 - FaceMasks.smooth(-chin - place[i].y, 0, 0.8) }
            }
        }
        // Parted from the face by a beard, a sideburn or glasses: an ear, or the neck.
        var looked = grown
        for start in 0..<w * h where open[start] && !looked[start] {
            let piece = joined([start], through: open, &looked)
            let area = Float(piece.count) / 1600, alike = piece.reduce(0) { $0 + like[$1] } / Float(piece.count)
            let beside = piece.count { place[$0].y < 0.5 && outline[$0] < 0.5 && abs(place[$0].x - jawMiddle) < jawHalf + 0.6 }
            // Without color the lightness alone tells no neck from a shirt.
            let ear = piece.count { abs(place[$0].x - jawMiddle) > jawHalf * 0.85 && place[$0].y > -1.1 }
            guard alike > 0.8, area > 0.03, beside * 10 > piece.count * 7, isColored || ear * 10 > piece.count * 7 else { continue }
            for i in piece { grown[i] = true }
        }
        // Back out over the edges that parted it, as far as the color goes.
        for _ in 0..<3 {
            let before = grown
            for y in 0..<h { for x in 0..<w where !before[y * w + x] && like[y * w + x] > 0.3 && weight[y * w + x] > 0.02 {
                let i = y * w + x
                if (x > 0 && before[i - 1]) || (x < w - 1 && before[i + 1]) || (y > 0 && before[i - w]) || (y < h - 1 && before[i + w]) { grown[i] = true }
            } }
        }
        // An ear is lit unlike the cheeks and has folds: beside the jaw, from the eyes down to the mouth, what is a good deal
        // nearer the skin than the hair, in one piece of an ear's size.
        var placed = MaskPlane(width: w, height: h)
        for way in [-1, 1] as [Float] {
            var could = MaskPlane(width: w, height: h)
            for i in 0..<w * h {
                let out = (place[i].x - jawMiddle) * way - jawHalf
                guard out > -0.25, out < 0.65, place[i].y > -1.25, place[i].y < 0.4, faceSkin[i] < 0.5, people.map({ $0[i] > 0.5 }) != false else { continue }
                if grown[i] || tones.isSkinThere(color[i]) > 0.5 && tones.share(of: color[i]) > 0.3 && (apart || detail[i] < 0.5) { could.data[i] = 255 }
            }
            // No lock in the light that runs on from it.
            let wide = could.inverted().grown(by: 2).inverted().grown(by: 2)
            let whole = (0..<w * h).map { wide.data[$0] > 0 || could.data[$0] > 0 && (place[$0].x - jawMiddle) * way < jawHalf + 0.3 }
            var seen = [Bool](repeating: false, count: w * h), ear: [Int] = []
            for start in 0..<w * h where whole[start] && !seen[start] {
                let piece = joined([start], through: whole, &seen)
                if piece.count > ear.count { ear = piece }
            }
            let area = Float(ear.count) / 1600, middle = ear.reduce(0) { $0 + place[$1].y } / Float(max(1, ear.count))
            // It begins at the face's edge, where a lock in the light may hang past it.
            let fresh = ear.filter { !grown[$0] }, nearest = fresh.map { (place[$0].x - jawMiddle) * way - jawHalf }.min() ?? 0
            guard area > 0.04, area < 0.8, middle > -1, middle < 0.15, nearest < 0.15, tones.hair == nil || fresh.count(where: { hairs[$0] > 0.4 }) * 2 <= fresh.count else { continue }
            for i in ear { grown[i] = true; placed.data[i] = 255 }
        }
        // What the skin goes all the way round is skin too: a shine, a mole, an ear's folds. Within the face's outline its own
        // mask has decided what is skin and what a beard or a brow, but for its rim, where the two meet, and the temples and the
        // forehead, where shade can keep it off.
        var brows = MaskPlane(width: w, height: h)
        for (i, share) in averaged(masks.brows).enumerated() { brows.data[i] = UInt8(share * 255) }
        brows = brows.grown(by: 3)
        let isOpen = (0..<w * h).map { i in
            let p = place[i]
            return outline[i] < 0.9 || p.y > 0.8 || p.y > 0.25 && brows.data[i] < 10 || p.y > -0.5 && abs(p.x - jawMiddle) > jawHalf * 0.75
        }
        let rest = (0..<w * h).map { !grown[$0] && (outline[$0] < 0.5 || isOpen[$0]) }
        var seen = [Bool](repeating: false, count: w * h)
        for start in 0..<w * h where rest[start] && !seen[start] {
            let piece = joined([start], through: rest, &seen)
            guard piece.count < 560, !piece.contains(where: { $0 < w || $0 >= w * (h - 1) || $0 % w == 0 || $0 % w == w - 1 || place[$0].y < -chin }) else { continue }
            for i in piece where tones.isSkinThere(color[i]) > 0.3 { grown[i] = true; placed.data[i] = 255 }
        }
        // Well within the skin a shine, a vein or a stray hair is skin as well.
        var solid = MaskPlane(width: w, height: h)
        for i in 0..<w * h where grown[i] && isOpen[i] || faceSkin[i] > 0.7 { solid.data[i] = 255 }
        solid = solid.inverted().grown(by: 3).inverted()
        for i in 0..<w * h where solid.data[i] > 0 && place[i].y > -0.9 { placed.data[i] = 255 }
        skin = MaskPlane(width: w, height: h)
        inside = skin
        self.placed = placed
        for i in 0..<w * h where grown[i] {
            skin.data[i] = UInt8(weight[i] * 255)
            if isOpen[i] { inside.data[i] = 255 }
        }

        // The hair: what hangs together with that over the eyes. A beard is none of it, and what is joined by one no more.
        hair = MaskPlane(width: w, height: h)
        kept = hair
        guard let tone = tones.hair else { return }
        let chinPart = (0..<w * h).filter { outline[$0] > 0.7 && place[$0].y < mouth - 0.1 }
        let beard = chinPart.count { faceSkin[$0] < 0.35 } * 10 > chinPart.count * 4
        let lightest = top.map { color[$0].x }.sorted()[top.count * 9 / 10], darkest = top.map { color[$0].x }.sorted()[top.count / 10], reach = min(1, max(0.5, tones.skin.x / 200))
        func off(_ c: SIMD3<Float>, _ shade: Float = 0.55) -> Float { hypot(c.y - tone.y, c.z - tone.z) + max(0, (darkest - c.x) * shade, (c.x - lightest) * 0.55) }
        let grains = try Self.grain(part, width: w * side, height: h * side, unit: unit, over: (w, h)), ownGrain = middle(top.map { grains[$0] })
        var hairy = [Bool](repeating: false, count: w * h), added = hairy
        for i in 0..<w * h where !grown[i] {
            let p = place[i]
            if beard, p.y < -0.4, abs(p.x - jawMiddle) < jawHalf + 0.3 { continue }
            // From the mouth down a collar, a coat and the neck's shade can have the hair's color, but not its strands.
            let isStrands = grains[i] > ownGrain * 0.35 * FaceMasks.smooth(-p.y, 0.7, chin)
            hairy[i] = hairs[i] > 0.3 && isStrands
            guard hairs[i] < 0.95, faceSkin[i] < 0.5, outline[i] < 0.5, like[i] < 0.5, people.map({ $0[i] > 0.5 }) == true else { continue }
            // Hair is at its darkest in its own shade beside the head.
            let off = off(color[i], 0.2 + 0.35 * FaceMasks.smooth(-p.y, 0.7, 1.3))
            // Beside the head nearly all that isn't skin is hair.
            added[i] = off < (isColored || p.y > -chin ? 22 : 12) * reach && isStrands || p.y > -chin + 0.2 && detail[i] > 0.35
            if added[i] { hairy[i] = true }
        }
        // Where a coat of the hair's color and as finely patterned begins, all of the person is of it, from side to side and on down.
        var ofPerson = [Int](repeating: 0, count: 80), ofHair = ofPerson
        for i in 0..<w * h where place[i].y < -chin && (people?[i] ?? 0) > 0.5 {
            let row = min(79, Int((-chin - place[i].y) * 10))
            ofPerson[row] += 1
            if hairy[i] { ofHair[row] += 1 }
        }
        let isCoat = zip(ofPerson, ofHair).map { $0 > 200 && $1 * 10 > $0 * 8 }
        let coat = (4..<74).first { !isCoat[$0..<$0 + 5].contains(false) }.map { -chin - Float($0) / 10 }
        /// Where hair ends somewhere no edge shows, it fades out.
        var fade = place.map { p in (coat.map { FaceMasks.smooth(p.y - $0, -0.3, 0.2) } ?? 1) * FaceMasks.smooth(p.y, -6.3, -5.5) }
        // An ear in its shade has the hair's color: where no hair hangs beside the jaw, what is there beside the eyes is an ear.
        for way in [-1, 1] as [Float] where frame.breadth > 0.9 {
            func out(_ i: Int) -> Float { (place[i].x - jawMiddle) * way - jawHalf }
            let hang = (0..<w * h).filter { i in
                place[i].y < -1.05 && place[i].y > -1.4 && out(i) > -0.1 && out(i) < 0.8 && people.map { $0[i] > 0.5 } != false
            }
            guard hang.count(where: { hairy[$0] }) * 7 <= hang.count else { continue }
            for i in 0..<w * h where place[i].y < 0.1 && out(i) > -0.1 { fade[i] *= FaceMasks.smooth(place[i].y, -0.3, 0.1) }
        }
        // The arms of glasses run back from the eyes: a thin line, where hair is a mass of its own.
        let thin = Int(0.24 * Float(unit) / Float(side))
        for x in 0..<w {
            var from = 0
            for y in 0...h where y == h || !hairy[y * w + x] {
                if y > from, y - from < thin, abs(place[(from + y) / 2 * w + x].y) < 0.4 { for at in from..<y { hairy[at * w + x] = false; added[at * w + x] = false } }
                from = y + 1
            }
        }
        var all = [Bool](repeating: false, count: w * h)
        // From over the brows, which have its color too.
        for i in joined(top.filter { place[$0].y > 0.7 && hairy[$0] }, through: hairy, &all) {
            kept.data[i] = UInt8(fade[i] * 255)
            if added[i] { hair.data[i] = UInt8(fade[i] * 255) }
        }
    }

    /// The detail of each cell, 0…1, as a multiple of the cheeks' own: see `FaceMasks.strandTexture`.
    /// `roughest`, the most the cheeks may hold: freckles and pores are no strands.
    private static func detail(_ pixels: [UInt8], width: Int, height: Int, frame: FaceFrame, over size: (Int, Int), roughest: Float = .infinity) throws -> [Float] {
        let factor = max(1, Int(frame.eyeDistance / 120)), copy = BodySkin.shrunk(pixels, width: width, height: height, by: factor)
        let plane = FaceMasks.strandTexture(pixels: copy.pixels, frame: frame.moved(by: .zero, scale: 1 / CGFloat(factor)), width: copy.width, height: copy.height, reach: (4.8, 7.2), roughest: roughest)
        return try FaceMasks.plane(of: plane.image(width: plane.width, height: plane.height), width: size.0, height: size.1).data.map { Float($0) / 255 }
    }

    /// How strong the fine pattern of each cell is for its lightness: strands keep theirs in the shade, where smooth cloth has
    /// none. By the root, as strands are all over a place, where an edge is one line through it.
    private static func grain(_ pixels: [UInt8], width: Int, height: Int, unit: CGFloat, over size: (Int, Int)) throws -> [Float] {
        let factor = max(1, Int(unit / 120)), copy = BodySkin.shrunk(pixels, width: width, height: height, by: factor)
        let luma = copy.pixels.withUnsafeBufferPointer { buffer in (0..<copy.width * copy.height).map { FaceMasks.ycc(buffer.baseAddress! + $0 * 4).y } }
        let soft = FaceMasks.blurredFloat(luma, width: copy.width, height: copy.height, sigma: max(0.8, Double(unit) / Double(factor) * 0.012))
        var fine = [Float](repeating: 0, count: luma.count)
        for i in luma.indices { fine[i] = (abs(luma[i] - soft[i]) / (soft[i] + 8)).squareRoot() }
        fine = FaceMasks.blurredFloat(fine, width: copy.width, height: copy.height, sigma: max(1.5, Double(unit) / Double(factor) * 0.08))
        return (0..<size.0 * size.1).map { i in
            let x = (i % size.0 * 2 + 1) * copy.width / (size.0 * 2), y = (i / size.0 * 2 + 1) * copy.height / (size.1 * 2)
            let root = fine[min(copy.height - 1, y) * copy.width + min(copy.width - 1, x)]
            return root * root
        }
    }

    /// `skin` and `hair`, whole masks of the picture `pixels`, with this head's own put in where `owns` says a place is this head's.
    func lay(over skin: inout MaskPlane, _ hair: inout MaskPlane, masks: FaceMaskSet, pixels: [UInt8], person: MaskPlane?, unit: CGFloat, owns: (Float, Float) -> Bool) throws {
        let w = columns.count, h = rows.count, width = masks.width
        func enlarged(_ cells: MaskPlane) throws -> MaskPlane {
            try FaceMasks.plane(of: cells.blurred(sigma: 0.9).image(width: across, height: down), width: w, height: h)
        }
        let place = try enlarged(self.skin), within = try enlarged(self.inside), sure = try enlarged(self.placed), more = try enlarged(self.hair), keep = try enlarged(kept)
        var ownSkin = MaskPlane(width: w, height: h), ownHair = ownSkin
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x, at = (rows.lowerBound + y) * width + columns.lowerBound + x
                    guard place.data[i] > 6 || more.data[i] > 6 else { continue }
                    let c = FaceMasks.ycc(buffer.baseAddress! + at * 4), who = min(1, Float(person?.data[at] ?? 255) / 200)
                    let color = SIMD3(c.y, c.cb, c.cr), isSkin = max(tones.isSkin(color), Float(sure.data[i]) / 255 * tones.isSkinThere(color))
                    // Beside the outline all of it, inside it only some.
                    let beside = 1 - Float(masks.face.data[at]) / 255, share = Float(place.data[i]) * beside + Float(within.data[i]) * (1 - beside)
                    ownSkin.data[i] = UInt8(min(1, share / 200) * who * isSkin * 255)
                    ownHair.data[i] = UInt8(min(1, Float(more.data[i]) / 200) * FaceMasks.smooth(who, 0.55, 1) * 255)
                }
            }
        }
        ownSkin = ownSkin.blurred(sigma: max(0.8, Double(unit) * 0.015))
        ownHair = ownHair.blurred(sigma: max(0.8, Double(unit) * 0.015))
        for y in 0..<h {
            for x in 0..<w where owns(Float(columns.lowerBound + x), Float(rows.lowerBound + y)) {
                let i = y * w + x, at = (rows.lowerBound + y) * width + columns.lowerBound + x
                skin.data[at] = max(skin.data[at], ownSkin.data[i])
                let whole = max(Int(hair.data[at]) * min(255, Int(keep.data[i]) * 255 / 200) / 255, Int(ownHair.data[i]))
                hair.data[at] = UInt8(whole * (255 - Int(skin.data[at])) / 255)
            }
        }
    }
}

extension PeopleHead {
    /// `eyes` and `lips`, whole masks of the picture `pixels`, with this face's own put right: an eye's opening whole, with the
    /// foot of the iris and the white in the lid's shade, and lips without the teeth and the dark toward the mouth's corners.
    nonisolated func finish(_ face: FaceLandmarks, eyes: inout MaskPlane, lips: inout MaskPlane, frame: FaceFrame, pixels: [UInt8]) throws {
        let width = eyes.width, height = eyes.height, unit = frame.eyeDistance
        /// Each place `points` cover, softly, with its share and its color.
        func each(_ points: [CGPoint], _ body: (Int, CGPoint, Float, SIMD3<Float>) -> Void) throws {
            guard points.count >= 3 else { return }
            let columns = FaceMasks.span(points.map(\.x).min()! - 3, points.map(\.x).max()! + 3, limit: width)
            let rows = FaceMasks.span(points.map(\.y).min()! - 3, points.map(\.y).max()! + 3, limit: height)
            guard !columns.isEmpty, !rows.isEmpty else { return }
            let moved = points.map { CGPoint(x: $0.x - CGFloat(columns.lowerBound), y: $0.y - CGFloat(rows.lowerBound)) }
            let plane = try MaskPlane.polygon(moved, width: columns.count, height: rows.count).blurred(sigma: max(0.6, Double(unit) * 0.008))
            pixels.withUnsafeBufferPointer { buffer in
                for y in rows { for x in columns {
                    let share = plane.data[(y - rows.lowerBound) * columns.count + x - columns.lowerBound], c = FaceMasks.ycc(buffer.baseAddress! + (y * width + x) * 4)
                    if share > 0 { body(y * width + x, CGPoint(x: x, y: y), Float(share) / 255, SIMD3(c.y, c.cb, c.cr)) }
                } }
            }
        }
        // Behind dark glasses the landmarks still guess eyes, where nothing round them is skin.
        var lids = 0, skinned = 0
        for eye in [face.leftEye, face.rightEye] {
            try each(FaceMasks.grown(eye, by: unit * 0.17)) { _, _, share, c in
                guard share > 0.5 else { return }
                lids += 1
                if tones.isSkin(c) > 0.5 { skinned += 1 }
            }
        }
        let isHidden = skinned * 30 < lids
        for (eye, pupil, side) in [(face.leftEye, face.leftPupil, CGFloat(-1)), (face.rightEye, face.rightPupil, CGFloat(1))] {
            if isHidden { try each(FaceMasks.grown(eye, by: unit * 0.1)) { at, _, _, _ in eyes.data[at] = 0 } }
            var light: [Float] = []
            try each(eye) { at, _, _, c in if eyes.data[at] > 128 { light.append(c.x) } }
            // An eye that is shut has nothing in the mask.
            guard light.count >= 12, let left = eye.map(\.x).min(), let right = eye.map(\.x).max() else { continue }
            let bright = light.sorted()[light.count * 8 / 10], radius = (right - left) / max(0.5, frame.breadth(on: side)) * 0.22
            try each(FaceMasks.grown(eye, by: unit * 0.015)) { at, place, share, c in
                // Lashes are dark, and so may the iris be.
                let iris = pupil.map { 1 - FaceMasks.smooth(Float(hypot(place.x - $0.x, place.y - $0.y) / radius), 0.85, 1.05) } ?? 0
                let isEye = share * (1 - tones.isSkin(c)) * max(iris, FaceMasks.smooth(c.x, bright * 0.35, bright * 0.65))
                eyes.data[at] = max(eyes.data[at], UInt8(min(1, isEye) * 255))
            }
        }
        let across = face.innerLips.map { $0.x * frame.across.dx + $0.y * frame.across.dy }, up = face.innerLips.map { $0.x * frame.up.dx + $0.y * frame.up.dy }
        let outer = face.outerLips.map { $0.x * frame.across.dx + $0.y * frame.across.dy }
        guard across.count >= 4, outer.count >= 3 else { return }
        let inside = across.max()! - across.min()!, middle = (across.max()! + across.min()!) / 2
        guard inside > 1, (up.max()! - up.min()!) / inside > 0.1 else { return }
        // The landmarks' opening often stops short of a smile's corners.
        let stretch = max(1, (outer.max()! - outer.min()!) * 0.95 / inside) - 1
        let opening = zip(face.innerLips, across).map { CGPoint(x: $0.x + frame.across.dx * ($1 - middle) * stretch, y: $0.y + frame.across.dy * ($1 - middle) * stretch) }
        var own: [SIMD3<Float>] = []
        try each(face.outerLips) { at, _, _, c in if lips.data[at] > 200 { own.append(c) } }
        guard own.count >= 12 else { return }
        let red = own.map { Tones.share($0).y }.sorted()[own.count / 2], light = own.map(\.x).sorted()[own.count / 2]
        try each(FaceMasks.grown(opening, by: unit * 0.012)) { at, _, share, c in
            // Without color, teeth are what is a good deal lighter than the lips.
            let isLip = FaceMasks.smooth(c.x, light * 0.3, light * 0.5) * (red < 0.03 ? 1 - FaceMasks.smooth(c.x, light * 1.2, light * 1.45) : FaceMasks.smooth(Tones.share(c).y / red, 0.55, 0.8))
            lips.data[at] = UInt8(Float(lips.data[at]) * (1 - share * (1 - isLip)))
        }
    }
}

extension FaceFrame {
    /// The same face moved by `offset`, then in a picture `scale` times the size.
    nonisolated func moved(by offset: CGVector, scale: CGFloat) -> FaceFrame {
        func move(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x + offset.dx) * scale, y: (p.y + offset.dy) * scale) }
        var result = self
        result.leftEyeCenter = move(leftEyeCenter)
        result.rightEyeCenter = move(rightEyeCenter)
        result.mouthCenter = move(mouthCenter)
        result.eyesMiddle = move(eyesMiddle)
        result.eyeDistance = eyeDistance * scale
        return result
    }
}
