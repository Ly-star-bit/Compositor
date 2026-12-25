import CoreGraphics
import Foundation

/// Camera Raw's Skin Tone: the skin where a layer applies drawn together toward one color, so that a red nose, pale ears and
/// a yellow neck come to match. It is a point color with Uniformity, ahead of the ones picked by hand, whose color goes along
/// with the sliders. In a group everyone goes toward a color of their own.
nonisolated struct CameraRawSkinTone: Codable, Equatable, Sendable {
    static let usual = 50.0
    /// How much of a point color's Uniformity the slider's end is: with all of it, skin looks painted.
    static let most = 0.8

    /// What the skin goes toward, as it is in the picture under the layer, before any slider.
    var color: AdjustmentColor
    /// 0…100.
    var uniformity = Self.usual
    /// Found in the face of whoever the mask is of, and found again when it's another's. Otherwise picked on the picture.
    var isAutomatic = true
    /// Several people evened together, each toward a color of their own; `color` is then that of whoever shows the most skin, and
    /// `uniformity` goes for all who have none of their own. Nil for one color for all there is.
    var group: SkinToneGroup?

    var normalized: Self {
        Self(color: color.clamped, uniformity: ImageAdjustmentPixels.clamp(uniformity, 0...100, Self.usual), isAutomatic: isAutomatic, group: group?.normalized)
    }

    /// How much the skin of `person` in a group is evened, 0…100.
    func uniformity(of person: SkinToneGroup.Person) -> Double { person.color == nil || person.isLeftOut ? 0 : person.uniformity ?? uniformity }
    /// Whether it changes anything.
    var adjusts: Bool { group.map { $0.people.contains { uniformity(of: $0) > 0 } } ?? (uniformity > 0) }

    /// Toward `color`, which is the tone's own once the sliders ahead of the point colors have been over it.
    func point(toward color: AdjustmentColor) -> CameraRawPointColor { Self.point(toward: color, uniformity: uniformity) }
    static func point(toward color: AdjustmentColor, uniformity: Double) -> CameraRawPointColor {
        var point = CameraRawPointColor(uniformity: uniformity * most)
        point.pick(red: color.red, green: color.green, blue: color.blue)
        return point
    }
}

nonisolated extension CameraRawSkinTone {
    /// What isn't named but the color keeps its default.
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(color: try values.decode(AdjustmentColor.self, forKey: .color))
        try values.read(.uniformity, into: &uniformity)
        try values.read(.isAutomatic, into: &isAutomatic)
        group = try values.decodeIfPresent(SkinToneGroup.self, forKey: .group)
    }
}

nonisolated extension CameraRawSettings {
    /// These with Skin Tone made the first of the point colors, as the C kernels and the shader draw it. `longSide`: the
    /// layer's own, which Shadows goes by; `brightness` is what the adaptive sliders read from the picture; `place` takes the
    /// picture's pixels to where they lie in the document, for whose each is in a group.
    ///
    /// The tone's color is one of the picture before any slider, and what is to be drawn to it has been through the sliders. So
    /// it goes through them here: warmed with the picture, it is the skin's own color still, and doesn't pull it back.
    func withSkinTone(brightness: CameraRawTables.Brightness, longSide: Double, place: CGAffineTransform) -> Self {
        guard let tone = skinTone else { return self }
        var result = self
        result.skinTone = nil
        guard tone.adjusts else { return result }
        var ahead = result.ahead(ofPoint: 0)
        ahead.optics = CameraRawOpticsSettings()
        ahead.geometry = CameraRawGeometrySettings()
        func carried(_ colors: [AdjustmentColor]) -> [AdjustmentColor] {
            CameraRawCarried.colors(colors, through: ahead, brightness: brightness, longSide: longSide)
        }
        guard let group = tone.group else {
            result.mixer.skin = tone.point(toward: carried([tone.color])[0])
            return result
        }
        // Also those left out, so that putting one in again takes no other color along.
        let known = group.people.indices.filter { group.people[$0].color != nil }
        var points = [CameraRawPointColor](repeating: CameraRawPointColor(), count: group.people.count)
        for (index, color) in zip(known, carried(known.compactMap { group.people[$0].color })) {
            points[index] = CameraRawSkinTone.point(toward: color, uniformity: tone.uniformity(of: group.people[index]))
        }
        result.mixer.skins = DrawnSkinTones(points: points, map: group.map, toCells: place.concatenating(group.place.inverted()))
        return result
    }

    /// These after what lies under their layer was moved, sized, turned or flipped in the document by `move`: Skin Tone for several
    /// people goes by where they are.
    func moved(by move: CGAffineTransform) -> Self {
        guard let group = skinTone?.group, move != .identity else { return self }
        var result = self
        result.skinTone?.group = group.moved(by: move)
        return result
    }
}

/// Single colors taken through Camera Raw's sliders. The last few lots are kept: while Uniformity is dragged, every picture asks for
/// the same ones.
nonisolated enum CameraRawCarried {
    private struct Key: Equatable {
        let colors: [AdjustmentColor], settings: CameraRawSettings, brightness: [Double], longSide: Double
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: [(key: Key, colors: [AdjustmentColor])] = []

    /// `colors` as `settings`, which leave every pixel in its place, make each in a picture this bright and this long.
    static func colors(_ colors: [AdjustmentColor], through settings: CameraRawSettings, brightness: CameraRawTables.Brightness, longSide: Double) -> [AdjustmentColor] {
        guard !settings.isIdentity, !colors.isEmpty else { return colors }
        let key = Key(colors: colors, settings: settings, brightness: [brightness.brightest, brightness.luminance, brightness.logBrightest], longSide: longSide)
        if let known = lock.withLock({ kept.first { $0.key == key }?.colors }) { return known }
        var made = colors
        made.withUnsafeMutableBufferPointer { made in
            nonisolated(unsafe) let made = made
            DispatchQueue.concurrentPerform(iterations: colors.count) { index in
                if let color = try? graded(colors[index], by: settings, brightness: brightness, longSide: longSide) { made[index] = color }
            }
        }
        lock.withLock {
            kept.insert((key, made), at: 0)
            if kept.count > 8 { kept.removeLast() }
        }
        return made
    }

    /// A small picture of nothing but `color`, graded as any other, but for Shadows, which goes by how bright all of the
    /// picture is: a dark face in a bright one is lifted far more than a picture as dark all over.
    private static func graded(_ color: AdjustmentColor, by settings: CameraRawSettings, brightness: CameraRawTables.Brightness, longSide: Double) throws -> AdjustmentColor {
        let side = 8, context = try DeepLayer.context(width: side, height: side)
        guard let data = context.data else { throw ExportError.render }
        let levels = [color.red, color.green, color.blue, 1].map { UInt16((min(1, max(0, $0)) * 65535).rounded()) }
        for y in 0..<side {
            let row = (data + y * context.bytesPerRow).assumingMemoryBound(to: UInt16.self)
            for x in 0..<side { for channel in 0..<4 { row[x * 4 + channel] = levels[channel] } }
        }
        guard let image = context.makeImage() else { throw ExportError.render }
        var brightness = brightness
        if settings.shadows != 0 {
            var gray = [Double](repeating: brightness.luminance / 255, count: 3)
            for var stage in CameraRawTables.stages(for: settings, brightness: brightness, part: .beforeShadows) {
                camera_raw_stage_color(&stage, Int32(CameraRawTables.size), &gray)
            }
            brightness.shadowsReference = log2(max(1e-4, zip([0.2126, 0.7152, 0.0722], gray).reduce(0) { $0 + $1.0 * ColorLook.linear($1.1) }))
        }
        let made = try DeepLayer.canonical(try settings.apply(image, scale: CGFloat(Double(side) / max(1, longSide)), brightness: brightness, sixteenBit: true))
        guard let graded = made.data else { throw ExportError.render }
        let pixel = (graded + side / 2 * made.bytesPerRow).assumingMemoryBound(to: UInt16.self) + side / 2 * 4
        return AdjustmentColor(red: Double(pixel[0]) / 65535, green: Double(pixel[1]) / 65535, blue: Double(pixel[2]) / 65535)
    }
}

// MARK: Finding it

nonisolated extension CameraRawSkinTone {
    enum Failure: LocalizedError {
        case noSkin, noColor
        /// The mask, or the selection, is of something else.
        case outside
        var errorDescription: String? {
            switch self {
            case .noSkin: return String(localized: "No skin to go by was found in the picture underneath.")
            case .outside: return String(localized: "There is no skin where the mask or the selection is.")
            case .noColor: return String(localized: "The skin here has hardly any color, so there is nothing to even out.")
            }
        }
    }

    /// Someone's skin color, or everyone's, and who there is.
    struct Found: Sendable {
        let color: AdjustmentColor
        let people: PeopleInPicture
        /// Whose it is, by their number among those; nil with nobody told apart, and for several people.
        let person: Int?
        /// For several people each one's own, `color` being that of whoever shows the most skin. Nil for one person's.
        let group: SkinToneGroup?
        /// Which of them show any skin, and which of those the mask is of.
        let bare: Set<Int>, inside: Set<Int>
        /// The place their mask remembers them by; nil where there's no one else, and for several people.
        var point: CGPoint? { people.people.count > 1 ? person.map { people.people[$0].point } : nil }
    }

    /// The color most of a face has where it is evenly lit. Of the person at `place`; else of everyone whose skin is in `mask`,
    /// white over what counts and the size of the picture, but for those of `done` while there's anyone else. With only one of
    /// them left it is that one's alone, for the mask to be kept to them, unless that `keepsMask` as it is.
    static func find(in picture: CameraRawMaskPicture, at place: CGPoint? = nil, within mask: CGImage? = nil, keepsMask: Bool = false,
                     after done: (PeopleInPicture) -> Set<Int> = { _ in [] }) throws -> Found {
        let skin = try picture.cutout(.skin), people = (try? picture.people()) ?? .nobody
        var shown = [Double](repeating: 0, count: people.people.count), counted = shown
        // Skin isn't what a mask is of where it only touches some, as one of hair does.
        func isOf(_ inside: Double, skin: Double, mask: Double) -> Bool { inside > 0 && (inside > skin * 0.2 || inside > mask * 0.25) }
        var area = 0.0
        if people.width > 0 {
            let there = try FaceMasks.plane(of: skin, width: people.width, height: people.height)
            let within = try mask.map { try FaceMasks.plane(of: $0, width: people.width, height: people.height) }
            area = within.map { $0.data.reduce(0) { $0 + Double($1) } / 255 } ?? 0
            for i in people.owners.indices where there.data[i] > 127 {
                let owner = Int(people.owners[i] & ~PeopleInPicture.unclaimed)
                guard shown.indices.contains(owner) else { continue }
                shown[owner] += 1
                counted[owner] += within.map { Double($0.data[i]) / 255 } ?? 1
            }
        }
        // Less than a fiftieth of the head is an ear, or a neighbor's.
        let across = Double(people.width) / max(1, Double(people.size.width))
        let bare = Set(shown.indices.filter { shown[$0] > pow(Double(people.people[$0].head.width) * across, 2) * 0.02 })
        let inside = mask == nil ? bare : bare.filter { isOf(counted[$0], skin: shown[$0], mask: area) }
        if let mask, inside.isEmpty {
            // With no one told apart, any skin the mask is of will do.
            let side = 256, mask = try FaceMasks.plane(of: mask, width: side, height: side).data, all = try FaceMasks.plane(of: skin, width: side, height: side).data
            func sum(_ value: (Int) -> Double) -> Double { mask.indices.reduce(0) { $0 + value($1) } / 255 }
            guard bare.isEmpty, isOf(sum { all[$0] > 127 ? Double(mask[$0]) : 0 }, skin: sum { Double(all[$0]) }, mask: sum { Double(mask[$0]) }) else { throw Failure.outside }
        }
        let others = inside.subtracting(done(people)), choice = others.isEmpty ? inside : others
        /// The color of `person`, or with no one told apart that of all the skin there is.
        func color(of person: Int?) throws -> AdjustmentColor {
            let head = person.map { people.people[$0].head }
            guard let typical = try head.flatMap({ try typical(in: $0, of: person, people, picture, skin, face: $0.width / 1.7) })
                // A face turned away or behind something: the rest of their skin.
                ?? typical(in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height), of: person, people, picture, skin, face: nil) else { throw Failure.noSkin }
            guard typical.strength > 0.06 else { throw Failure.noColor }
            return typical.color
        }
        if let place {
            guard let known = people.person(at: place) else { throw CameraRawMaskPicture.Failure.personGone }
            guard bare.contains(known) else { throw CameraRawMaskPicture.Failure.noneOnPerson(.skin) }
            return Found(color: try color(of: known), people: people, person: known, group: nil, bare: bare, inside: [known])
        }
        let byMost = choice.sorted { (counted[$0], shown[$0], -$0) > (counted[$1], shown[$1], -$1) }
        guard byMost.count > 1 || keepsMask && inside.count > 1 else {
            return Found(color: try color(of: byMost.first), people: people, person: byMost.first, group: nil, bare: bare, inside: inside)
        }
        // Also of those who aren't evened now, who may be put in again.
        let colors = people.people.indices.map { bare.contains($0) ? try? color(of: $0) : nil }
        guard let first = byMost.compactMap({ colors[$0] }).first else { throw Failure.noColor }
        return Found(color: first, people: people, person: nil, group: try SkinToneGroup(people, colors: colors, leftOut: inside.subtracting(choice)), bare: bare, inside: inside)
    }

    /// This tone going by what was `found` anew. What was set by hand for someone stays theirs, by where they are; `was` is where the
    /// one it was for is, if it was one person's.
    func finding(_ found: Found, was place: CGPoint? = nil) -> Self {
        /// What was set for the one who is number `index` now.
        func known(_ index: Int) -> SkinToneGroup.Person? {
            if let group { return group.people.indices.first { found.people.person(at: group.point(of: $0)) == index }.map { group.people[$0] } }
            guard let place, found.people.person(at: place) == index else { return nil }
            return SkinToneGroup.Person(point: place, color: color, isAutomatic: isAutomatic)
        }
        var result = Self(color: found.color, uniformity: uniformity)
        if var now = found.group {
            for index in now.people.indices {
                guard let known = known(index) else { continue }
                now.people[index].uniformity = known.uniformity
                // Whoever it was for alone is in, also where another layer evens them as well.
                now.people[index].isLeftOut = known.isLeftOut
                if !known.isAutomatic { now.people[index].color = known.color; now.people[index].isAutomatic = false }
            }
            result.group = now
        } else if let known = found.person.flatMap(known) {
            result.uniformity = known.uniformity ?? uniformity
            if !known.isAutomatic, let color = known.color { result.color = color; result.isAutomatic = false }
        }
        return result
    }

    /// One place's color, for its light; it counts by `weight`, how much of a color that light lets a surface have.
    private struct Shade { var light: Float, red: Float, blue: Float, weight: Float }

    /// The typical color of the skin in `area`, and how strong it is for its light. Nil where there's too little of it.
    ///
    /// Color is taken as `point_gather` does: levels away from gray at the same luminance, over how much a surface has of them in
    /// that light. A shiny forehead, a shaded jaw and red cheeks say less of a person's own color than what lies between.
    private static func typical(in area: CGRect, of person: Int?, _ people: PeopleInPicture, _ picture: CameraRawMaskPicture, _ skin: CGImage,
                                face: CGFloat?) throws -> (color: AdjustmentColor, strength: Float)? {
        let area = area.integral.intersection(CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        guard !area.isEmpty, let piece = picture.image.cropping(to: area), let mask = skin.cropping(to: area) else { return nil }
        let size = FaceMasks.workingSize(piece, side: face == nil ? 512 : 224), width = size.width, height = size.height
        let pixels = try FaceMasks.workingPixels(piece, width: width, height: height), cover = try FaceMasks.workingPixels(mask, width: width, height: height)
        func light(_ i: Int) -> Float { (0.2126 * Float(pixels[i * 4]) + 0.7152 * Float(pixels[i * 4 + 1]) + 0.0722 * Float(pixels[i * 4 + 2])) / 255 }
        var lights = MaskPlane(width: width, height: height)
        for i in lights.data.indices { lights.data[i] = UInt8((light(i) * 255).rounded()) }
        let around = face.map { lights.blurred(sigma: Double($0 * size.factor) / 8) }

        var all: [Shade] = [], matte: [Bool] = []
        for y in 0..<height { for x in 0..<width {
            let i = y * width + x
            guard cover[i * 4] > 204, pixels[i * 4 + 3] == 255 else { continue }
            if let person {
                let place = CGPoint(x: area.minX + (CGFloat(x) + 0.5) * area.width / CGFloat(width), y: area.minY + (CGFloat(y) + 0.5) * area.height / CGFloat(height))
                guard people.nearest(to: place) == person else { continue }
            }
            let light = light(i), full = max(0.0025, light * (1 - light)), most = full.squareRoot()
            all.append(Shade(light: light, red: (Float(pixels[i * 4]) / 255 - light) / most, blue: (Float(pixels[i * 4 + 2]) / 255 - light) / most, weight: full))
            // Shine is lighter than what is around it.
            matte.append(around.map { light - Float($0.data[i]) / 255 < 0.04 } ?? true)
        } }
        guard all.count >= 30 else { return nil }
        let sorted = all.map(\.light).sorted(), low = max(sorted[sorted.count / 4], 0.17), high = max(sorted[sorted.count * 3 / 4], low + 0.05)
        var even = zip(all, matte).filter { $1 && (low...high).contains($0.light) }.map(\.0)
        if even.count < 30 { even = all }

        func middle(_ shades: [Shade]) -> SIMD2<Float> {
            func median(_ value: KeyPath<Shade, Float>) -> Float {
                let order = shades.sorted { $0[keyPath: value] < $1[keyPath: value] }, half = order.reduce(0) { $0 + $1.weight } / 2
                var sum: Float = 0
                return order.first { sum += $0.weight; return sum >= half }![keyPath: value]
            }
            return SIMD2(median(\.red), median(\.blue))
        }
        let middling = middle(even)
        // A little toward what is least flushed: a red nose is evened to the cheeks, not the cheeks to it.
        func flush(_ shade: Shade) -> Float { shade.red + 0.87 * shade.blue }
        let edge = even.map(flush).sorted()[even.count * 65 / 100], away = middle(even.filter { flush($0) <= edge }) - middling
        let color = middling + away * min(1, 0.032 / max(1e-6, (away * away).sum().squareRoot()))
        let lit = even.map(\.light).sorted()[even.count / 2], most = (lit * (1 - lit)).squareRoot()
        let made = [color.x, -(0.2126 * color.x + 0.0722 * color.y) / 0.7152, color.y].map { Double(lit + $0 * most) }
        return (AdjustmentColor(red: made[0], green: made[1], blue: made[2]).clamped, (color * color).sum().squareRoot())
    }
}
