import CoreGraphics
import Foundation

/// The faces' skin put right where its color says skin and it is none: blond hair over a cheek, a pale collar, a flower held to
/// the face. `PeopleSegments` tells hair and cloth by their look; petals pass for skin with it too, and are told by having far
/// more color than the person has.
extension FaceMaskSet {
    /// What is laid on skin.
    private nonisolated static let onSkin: [WritableKeyPath<FaceMaskSet, MaskPlane>] = [
        \.skin, \.underEyes, \.cheeks, \.highlights, \.rim, \.shine, \.wrinkles]

    /// Takes out of the skin, and of what is laid on it, what `found` knows to be something else and what is of a strange color.
    /// `places` are those of the faces in the masks, in the working pixels and in the order of the `boxes`. The strange things
    /// are given back, for the body's skin to leave out as well; nil when there are none.
    nonisolated mutating func keepToSkin(by found: PeopleSegments?, places: [FacePlace], pixels: [UInt8]) throws -> MaskPlane? {
        guard !places.isEmpty else { return nil }
        let seen = try found?.plane(.skin, width: width, height: height)
        if let found, let seen { try leaveOutHairAndCloth(found, seen: seen, places: places, pixels: pixels) }
        guard let strange = try FaceMasks.strangeThings(pixels: pixels, skin: seen.map(skin.union) ?? skin, faces: self, places: places) else { return nil }
        for plane in Self.onSkin { self[keyPath: plane] = self[keyPath: plane].subtracting(strange) }
        blemishes = blemishes?.subtracting(strange)
        return strange
    }

    private nonisolated mutating func leaveOutHairAndCloth(_ found: PeopleSegments, seen: MaskPlane, places: [FacePlace], pixels: [UInt8]) throws {
        // Of a face the finder hardly sees, its word counts for nothing.
        let isSeen = try BodySkin.seen(self, by: found)
        guard isSeen.count == places.count, isSeen.contains(true) else { return }
        let hair = try found.plane(.hair, width: width, height: height), beard = try found.plane(.beard, width: width, height: height)
        // Lids and lips are no skin to it, and it takes a little of what is about them along.
        let features = [eyeWhites, irises, lids, lips].reduce(brows) { $0.union($1) }.grown(by: 0.03, of: places)
        let light = tones(places: places, seen: seen, pixels: pixels)
        var out = MaskPlane(width: width, height: height)
        pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<height { for x in 0..<width {
                let i = y * width + x
                guard skin.data[i] > 0 || (blemishes?.data[i] ?? 0) > 0, seen.data[i] < 128 else { continue }
                let owner = FacePlace.owner(Float(x), Float(y), of: places)
                guard isSeen[owner], light[owner] > 0 else { continue }
                // What is in the dark it may only have missed; hair it is sure of anywhere, and a beard has a rule of its own.
                let lit = FaceMasks.smooth(FaceMasks.ycc(buffer.baseAddress! + i * 4).y, light[owner] * 0.4, light[owner] * 0.65)
                let other = lit * (1 - FaceMasks.smooth(Float(beard?.data[i] ?? 0), 70, 150)) * (1 - Float(features.data[i]) / 255)
                let sure = max(FaceMasks.smooth(Float(hair?.data[i] ?? 0), 120, 210), other)
                out.data[i] = UInt8(255 * sure * (1 - FaceMasks.smooth(Float(seen.data[i]), 30, 128)))
            } }
        }
        for plane in Self.onSkin { self[keyPath: plane] = self[keyPath: plane].subtracting(out) }
        blemishes = blemishes?.subtracting(out)
    }

    /// The middle lightness of each face's skin, 0 where too little of it shows.
    private nonisolated func tones(places: [FacePlace], seen: MaskPlane, pixels: [UInt8]) -> [Float] {
        pixels.withUnsafeBufferPointer { buffer in
            zip(boxes, places).map { box, place in
                let step = max(1, Int(place.width / 150))
                var values: [Float] = []
                for y in stride(from: max(0, Int(box.minY)), to: min(height, Int(box.maxY)), by: step) {
                    for x in stride(from: max(0, Int(box.minX)), to: min(width, Int(box.maxX)), by: step) where skin.data[y * width + x] > 200 && seen.data[y * width + x] > 200 {
                        values.append(FaceMasks.ycc(buffer.baseAddress! + (y * width + x) * 4).y)
                    }
                }
                return values.count > 50 ? values.sorted()[values.count / 2] : 0
            }
        }
    }
}

private extension MaskPlane {
    /// The mask wider all round by `share` of the width of whichever of `places` each part of it is on.
    nonisolated func grown(by share: CGFloat, of places: [FacePlace]) -> MaskPlane {
        let radii = places.map { max(1, Int($0.width * share)) }
        guard let most = radii.max() else { return self }
        var result = grown(by: most)
        for radius in Set(radii) where radius < most {
            let own = grown(by: radius)
            for y in 0..<height { for x in 0..<width {
                let i = y * width + x
                if result.data[i] > own.data[i], radii[FacePlace.owner(Float(x), Float(y), of: places)] == radius { result.data[i] = own.data[i] }
            } }
        }
        return result
    }
}

extension FaceMasks {
    /// What lies on `skin` and has far more color than the skin of whoever it is on: petals, a glove. Skin in the shade, an ear, a
    /// lid or a flush have some more too, but hardly ever as much, and a spot that does is small. Nil when there is nothing.
    nonisolated static func strangeThings(pixels: [UInt8], skin: MaskPlane, faces: FaceMaskSet, places: [FacePlace]) throws -> MaskPlane? {
        let width = skin.width, height = skin.height
        guard let least = places.map(\.width).min() else { return nil }
        // On a copy where the smallest face is some 150 pixels wide: a color is told by more than one pixel.
        let factor = max(1, min(Int(least / 150), max(width, height) / 400))
        let small = BodySkin.shrunk(pixels, width: width, height: height, by: factor), w = small.width, h = small.height
        let step = Float(factor)
        func at(_ x: Int, _ y: Int) -> Int { min(height - 1, y * factor + factor / 2) * width + min(width - 1, x * factor + factor / 2) }
        var color = [Float](repeating: 0, count: w * h), light = color, owner = [UInt8](repeating: 255, count: w * h)
        var own = [[(color: Float, light: Float)]](repeating: [], count: places.count)
        // Lips are redder than any skin, and so is the edge of them.
        let lips = faces.lips.grown(by: 0.03, of: places)
        small.pixels.withUnsafeBufferPointer { buffer in
            for y in 0..<h { for x in 0..<w where skin.data[at(x, y)] > 100 && lips.data[at(x, y)] < 40 {
                let i = y * w + x, c = ycc(buffer.baseAddress! + i * 4), px = (Float(x) + 0.5) * step, py = (Float(y) + 0.5) * step
                let index = min(254, FacePlace.owner(px, py, of: places))
                color[i] = hypot(c.cb - 128, c.cr - 128); light[i] = c.y; owner[i] = UInt8(index)
                if index < faces.boxes.count, faces.boxes[index].contains(CGPoint(x: CGFloat(px), y: CGFloat(py))), faces.skin.data[at(x, y)] > 200 { own[index].append((color[i], c.y)) }
            } }
        }
        // Each one's own color, where the light is on it, and that light.
        let tones = own.map { values -> (color: Float, light: Float, dimmest: Float)? in
            guard values.count > 50 else { return nil }
            let middle = values.map(\.light).sorted()[values.count / 2], lit = values.filter { $0.light >= middle }
            return (lit.map(\.color).sorted()[lit.count / 2], lit.map(\.light).sorted()[lit.count / 2], middle * 0.3)
        }
        /// How much more color there is than the person's own, in levels; 0 where that can't be said.
        let excess = (0..<w * h).map { i -> Float in
            guard owner[i] < 255, let tone = tones[Int(owner[i])], light[i] > tone.dimmest else { return 0 }
            // Skin has more in more light, as the lit edge of a face in the dark.
            let own = tone.color * max(1, light[i] / max(1, tone.light))
            return color[i] > own * 1.35 ? color[i] - own : 0
        }
        // On thirteen faces of all tones, under a hundredth of the skin had 20 more, in crumbs.
        let much: Float = 22, some: Float = 13
        var strange = MaskPlane(width: w, height: h), seen = [Bool](repeating: false, count: w * h), found = false
        for start in 0..<w * h where excess[start] > much && !seen[start] {
            var piece = [start], next = 0
            seen[start] = true
            func take(_ from: Int, over least: Float) {
                let x = from % w
                for j in [x > 0 ? from - 1 : from, x < w - 1 ? from + 1 : from, from - w, from + w] where j >= 0 && j < w * h && !seen[j] && excess[j] > least {
                    seen[j] = true
                    piece.append(j)
                }
            }
            while next < piece.count { take(piece[next], over: much); next += 1 }
            // A flushed spot is a hundredth of that.
            let size = Float(places[Int(owner[start])].width) / step
            guard Float(piece.count) > size * size * 0.012 else { continue }
            found = true
            // On from there to where it is paler, but not far: shaded skin may join it.
            next = 0
            for _ in 0..<max(1, Int(size * 0.2)) {
                let end = piece.count
                while next < end { take(piece[next], over: some); next += 1 }
            }
            for i in piece { strange.data[i] = 255 }
        }
        guard found else { return nil }
        // Its edge, where skin shows through, goes with it.
        strange = strange.closed(by: 2).grown(by: max(1, Int(least / CGFloat(factor) * 0.012))).blurred(sigma: 1)
        return try plane(of: strange.image(width: w, height: h), width: width, height: height)
    }

    /// Where a freckle or a mole is, 0…1: `channels` are the red, green and blue of the skin `weight` shows, `faceWidth` in the same
    /// pixels. Brown takes more blue out of the light than green; blood takes them alike, and so do shade and a pore. So a
    /// freckle is told by the one to the other, whatever the light on it, and redness doesn't count.
    nonisolated static func freckles(_ channels: [[Float]], weight: MaskPlane, faceWidth: Double) throws -> [Float] {
        // The spot, a freckle's size at the least, and the skin about it: first all of it, then without what were spots, as where
        // they lie close most of it is.
        let fine = max(0.6, faceWidth * 0.002), broad = max(2, faceWidth * 0.045)
        /// How much blue there is to the green, as far as skin is near; less than none beyond.
        func blue(_ weight: MaskPlane, _ sigma: Double) throws -> [Float] {
            let blurs = try inParallel([nil, channels[1], channels[2]]) { ($0.map { weighted($0, weight) } ?? weight).blurred(sigma: sigma) }
            return [Float](unsafeUninitializedCapacity: weight.data.count) { values, count in
                blurs[0].data.withUnsafeBufferPointer { weights in
                    blurs[1].data.withUnsafeBufferPointer { greens in
                        blurs[2].data.withUnsafeBufferPointer { blues in
                            for i in weights.indices {
                                let weight = max(0.004, Float(weights[i]) / 255)
                                values.initializeElement(at: i, to: weights[i] > 20 ? Float(blues[i]) / weight / max(1, Float(greens[i]) / weight) : -1)
                            }
                            count = weights.count
                        }
                    }
                }
            }
        }
        let spot = try blue(weight, fine)
        var bare = weight, result = [Float](repeating: 0, count: weight.data.count)
        for _ in 0..<2 {
            let round = try blue(bare, broad)
            result.withUnsafeMutableBufferPointer { result in
                bare.data.withUnsafeMutableBufferPointer { bare in
                    for i in result.indices where weight.data[i] > 200 {
                        // With hardly any bare skin about it there is nothing to tell by.
                        guard spot[i] >= 0, round[i] >= 0 else { result[i] = 0; continue }
                        result[i] = smooth(1 - spot[i] / max(0.05, round[i]), 0.03, 0.08)
                        bare[i] = UInt8(Float(weight.data[i]) * (1 - result[i]))
                    }
                }
            }
        }
        return result
    }
}
