import CoreGraphics
import Foundation

/// How a new shape goes together with the mask that is there.
nonisolated enum CameraRawMaskCombination: String, CaseIterable, Sendable {
    case new = "New", add = "Add", subtract = "Subtract", intersect = "Intersect"
    var title: String { rawValue.localized }
}

/// A mask as the Camera Raw panel makes it: a shape of its own, or one put together with the mask that was there. The
/// layer keeps only the pixels, and the shape while it's the whole of the mask (`source`); the rest lasts as long as the
/// panel is open, so a shape being added can still be dragged about.
nonisolated struct CameraRawMaskRecipe: Equatable, Sendable {
    /// The mask under the shape, painted or made before.
    var base: LayerMask?
    var shape: CameraRawMaskSource?
    /// How the shape changes the base; no matter without one.
    var combination = CameraRawMaskCombination.add
    /// All of it the other way round. A shape alone is turned round in its own settings instead.
    var isInverted = false
    /// Turned off, as the layer's mask can be, it stays so however it's changed; another put in its place is on.
    var isEnabled = true

    /// What the layer remembers of it.
    var source: CameraRawMaskSource? { base == nil ? shape : nil }
}

/// The picture underneath a Camera Raw layer as its masks are made from it, with what has been found in it so far.
nonisolated final class CameraRawMaskPicture: @unchecked Sendable {
    enum Failure: LocalizedError {
        case noSubject, noPerson
        /// Of a mask kept to one person: nobody is there any more, or they have none of what it is of.
        case personGone, noneOnPerson(CameraRawMaskSource.Kind)
        var errorDescription: String? {
            switch self {
            case .noSubject: return String(localized: "No subject that stands out was found in the picture underneath.")
            case .noPerson: return String(localized: "No person was found in the picture underneath.")
            case .personGone: return String(localized: "The person this mask was kept to is no longer there.")
            case .noneOnPerson(let kind): return String(localized: "Nothing for “\(kind.title)” was found on this person.")
            }
        }
    }
    /// The sample is this many averages across and down, three bytes each.
    static let sampleSide = 16
    static let sampleLength = sampleSide * sampleSide * 3

    let image: CGImage
    var width: Int { image.width }
    var height: Int { image.height }
    private let lock = NSLock()
    private var pixels: CGContext?
    private var cutouts: [CameraRawMaskSource.Kind: CGImage] = [:]
    /// Who is in it, found once, by one who asks while the others wait; and the last cutout kept to one of them.
    private let peopleLock = NSLock()
    private var foundPeople: PeopleInPicture?
    private var kept: (kind: CameraRawMaskSource.Kind, person: Int, mask: CGImage)?
    /// What finds them.
    var findPeople: @Sendable (CGImage) throws -> PeopleInPicture = { try PeopleInPicture.find(in: $0) }
    /// The parts of the people in it, found once for all the kinds made from them.
    private var parts: PeopleParts?
    /// What finds them.
    var findParts: @Sendable (CGImage) throws -> PeopleParts? = { try PeopleParts.find(in: $0) }
    /// What finds their clothes, by itself: it is slower than some of the others, and goes without a face.
    var findClothes: @Sendable (CGImage) throws -> MaskPlane = { try PeopleClothes.find(in: $0) }

    init(_ image: CGImage) { self.image = image }
    /// `image` where it lies on a canvas of `size`: a layer clipped to another works on that one's box alone, and a mask
    /// covers the canvas.
    convenience init(_ image: CGImage, at place: LayerTransform, on size: CGSize) throws {
        if place.origin == .zero, image.width == Int(size.width), image.height == Int(size.height) { self.init(image); return }
        let page = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: false)
        BrushRaster.draw(image, in: CGRect(origin: place.origin, size: place.size), mask: false, context: page)
        guard let laid = page.makeImage() else { throw ExportError.render }
        self.init(laid)
    }

    /// Its pixels, premultiplied, four bytes each, the first row at the top. Laid out once.
    func withPixels<Result>(_ body: (UnsafePointer<UInt8>, Int) throws -> Result) throws -> Result {
        let context = try lock.withLock {
            if let pixels { return pixels }
            let made = try BrushRaster.copy(image)
            pixels = made
            return made
        }
        guard let data = context.data else { throw ExportError.render }
        return try withExtendedLifetime(context) { try body(UnsafePointer(data.assumingMemoryBound(to: UInt8.self)), context.bytesPerRow) }
    }

    /// The picture as a few averages, kept with a mask made from it (`CameraRawMaskSource.picture`).
    func sample() throws -> Data {
        let side = Self.sampleSide
        return try withPixels { bytes, stride in
            var result = Data(capacity: Self.sampleLength)
            for down in 0..<side {
                for across in 0..<side {
                    // Up to 32 by 32 pixels of each part, spread over it.
                    let left = across * width / side, right = max(left + 1, (across + 1) * width / side)
                    let top = down * height / side, bottom = max(top + 1, (down + 1) * height / side)
                    let stepX = max(1, (right - left) / 32), stepY = max(1, (bottom - top) / 32)
                    var sums = (0, 0, 0), count = 0
                    for y in Swift.stride(from: top, to: min(bottom, height), by: stepY) {
                        for x in Swift.stride(from: left, to: min(right, width), by: stepX) {
                            let pixel = bytes + y * stride + x * 4
                            sums.0 += Int(pixel[0]); sums.1 += Int(pixel[1]); sums.2 += Int(pixel[2])
                            count += 1
                        }
                    }
                    for sum in [sums.0, sums.1, sums.2] { result.append(UInt8((sum + count / 2) / max(1, count))) }
                }
            }
            return result
        }
    }

    /// The color at `point`, averaged over the pixels around it as the app's other eyedroppers do; nil where it's clear.
    func color(at point: CGPoint) throws -> AdjustmentColor? {
        let column = Int(point.x), row = Int(point.y)
        guard column >= 0, row >= 0, column < width, row < height else { return nil }
        return try withPixels { bytes, stride in
            var sums = [0, 0, 0, 0]
            for y in max(0, row - 1)...min(height - 1, row + 1) {
                for x in max(0, column - 1)...min(width - 1, column + 1) {
                    for channel in 0..<4 { sums[channel] += Int(bytes[y * stride + x * 4 + channel]) }
                }
            }
            guard sums[3] > 0 else { return nil }
            func straight(_ channel: Int) -> Double { min(1, Double(sums[channel]) / Double(sums[3])) }
            return AdjustmentColor(red: straight(0), green: straight(1), blue: straight(2))
        }
    }

    /// Whether two samples are of the same picture: drawn again, it can come out a level off here and there.
    static func matches(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 1 }
    }

    /// The subject or the person in the picture, white, at its size, their edge worked out from the picture's own colors so
    /// hair comes with them; or a part of the people in it. Found once for as long as the panel is open.
    func cutout(_ kind: CameraRawMaskSource.Kind) throws -> CGImage {
        // The background is what the subject isn't.
        let kind = kind == .person || kind.part != nil ? kind : .subject
        if let known = lock.withLock({ cutouts[kind] }) { return known }
        if kind == .clothes {
            let mask = try findClothes(image).image(width: width, height: height)
            lock.withLock { cutouts[kind] = mask }
            return mask
        }
        if let part = kind.part {
            let parts: PeopleParts?
            do { parts = try lock.withLock({ self.parts }) ?? findParts(image) } catch PeopleParts.Failure.noFaceToGoBy where part == .beard || part == .glasses {
                // No face would help: where all goes by the face, nothing can tell these.
                throw PeopleParts.Failure.noFinder(part)
            }
            guard let found = parts else { throw PeopleParts.Failure.nobody }
            lock.withLock { self.parts = found }
            let mask = try found.mask(part, width: width, height: height)
            lock.withLock { cutouts[kind] = mask }
            return mask
        }
        let found = kind == .person ? try CameraRawMaskCutout.people(in: image) : try CameraRawMaskCutout.subject(in: image)
        let refined = try CameraRawMaskCutout.refined(found, in: image)
        lock.withLock { cutouts[kind] = refined }
        return refined
    }
    /// Whether that has been found already, so it comes at once.
    func knows(_ kind: CameraRawMaskSource.Kind) -> Bool { lock.withLock { cutouts[kind] != nil } }

    /// Takes over who and what was found in `other`, the picture under a layer right below: the same people in the same places.
    func takeFindings(of other: CameraRawMaskPicture) {
        guard other !== self, other.width == width, other.height == height else { return }
        let (parts, cutouts) = other.lock.withLock { (other.parts, other.cutouts.filter { $0.key.part != nil }) }
        let people = other.peopleLock.withLock { other.foundPeople }
        lock.withLock {
            self.parts = self.parts ?? parts
            self.cutouts.merge(cutouts) { own, _ in own }
        }
        peopleLock.withLock { foundPeople = foundPeople ?? people }
    }

    /// The people in it told apart, which takes a moment the first time.
    func people() throws -> PeopleInPicture {
        try peopleLock.withLock {
            if let foundPeople { return foundPeople }
            let found = try findPeople(image)
            foundPeople = found
            return found
        }
    }

    /// The cutout of `shape`'s kind, kept to its one person if it has one. Every place of it is somebody's, so all of
    /// them together leave nothing out and take nothing twice. Someone small whom the outline of everyone passes over is there
    /// all the same.
    func cutout(_ shape: CameraRawMaskSource) throws -> CGImage {
        let everyone = try cutout(shape.kind)
        guard let point = shape.person, shape.kind.isOfPeople else { return everyone }
        let people = try people()
        guard let person = people.person(at: point) else { throw Failure.personGone }
        if let kept = lock.withLock({ kept }), kept.kind == shape.kind, kept.person == person { return kept.mask }
        let all = shape.kind == .person ? try people.outline(of: person, in: everyone, image) : everyone
        let share = people.share(of: person), page = CGRect(x: 0, y: 0, width: width, height: height)
        let context = try BrushRaster.context(width: width, height: height, mask: true), shares = try BrushRaster.context(width: width, height: height, mask: true)
        BrushRaster.draw(all, in: page, mask: true, context: context)
        shares.interpolationQuality = .high
        LayerMask.drawSmooth(try share.image(width: share.width, height: share.height), in: page, context: shares)
        guard let from = shares.data, let to = context.data, shares.bytesPerRow == width, context.bytesPerRow == width else { throw ExportError.render }
        nonisolated(unsafe) let weights = from.assumingMemoryBound(to: UInt8.self), pixels = to.assumingMemoryBound(to: UInt8.self)
        BrushRaster.inBands(count: width * height) { start, length in mask_combine(weights + start, pixels + start, length, Int32(MASK_INTERSECT), 0) }
        // The rim of a neighbor's isn't theirs; the eyes, the least there is to find, take several times as much of a head.
        let head = people.people[person].head, least = Int(head.width * head.height * 0.0015)
        guard (0..<width * height).reduce(0, { $0 + (pixels[$1] >= 128 ? 1 : 0) }) > least else { throw Failure.noneOnPerson(shape.kind) }
        guard let mask = context.makeImage() else { throw ExportError.render }
        lock.withLock { kept = (shape.kind, person, mask) }
        return mask
    }
}

/// Draws the Camera Raw panel's masks, at the document's size, off the main thread.
nonisolated enum CameraRawMaskRender {
    /// The pixels of `recipe` for a `size` document; nil where there is nothing to make a mask from. `place`: where a base
    /// that covers its layer lies. `picture`: what is underneath, for the shapes made from it.
    static func mask(_ recipe: CameraRawMaskRecipe, size: CGSize, place: LayerTransform, picture: CameraRawMaskPicture?) throws -> CGImage? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0, width * height <= DocumentLimits.maxSurfacePixels else { throw ProjectError.tooLarge }
        let result: CGContext
        switch (recipe.base, recipe.shape) {
        case (nil, nil): return nil
        case (nil, let shape?):
            result = try draw(shape, width: width, height: height, picture: picture)
        case (let base?, let shape):
            let under = try laidOut(base, place: place, width: width, height: height)
            if let shape {
                result = try draw(shape, width: width, height: height, picture: picture)
                guard let from = under.data, let to = result.data else { throw ExportError.render }
                let how = switch recipe.combination {
                case .new, .add: MASK_ADD
                case .subtract: MASK_SUBTRACT
                case .intersect: MASK_INTERSECT
                }
                nonisolated(unsafe) let below = from.assumingMemoryBound(to: UInt8.self), pixels = to.assumingMemoryBound(to: UInt8.self)
                inRows(width: width, height: height) { first, rows in
                    mask_combine(below + first * width, pixels + first * width, rows * width, Int32(how), recipe.isInverted ? 1 : 0)
                }
            } else {
                result = under
                if recipe.isInverted { try invert(result, count: width * height) }
            }
        }
        guard let image = result.makeImage() else { throw ExportError.render }
        return image
    }

    /// One shape's pixels.
    private static func draw(_ shape: CameraRawMaskSource, width: Int, height: Int, picture: CameraRawMaskPicture?) throws -> CGContext {
        let context = try gray(width: width, height: height)
        guard let data = context.data else { throw ExportError.render }
        nonisolated(unsafe) let pixels = data.assumingMemoryBound(to: UInt8.self)
        let inverted: Int32 = shape.isInverted ? 1 : 0
        switch shape.kind {
        case .linear:
            inRows(width: width, height: height) { first, rows in
                mask_linear(pixels + first * width, width, first, rows, Float(shape.start.x), Float(shape.start.y),
                            Float(shape.end.x), Float(shape.end.y), inverted)
            }
        case .radial:
            inRows(width: width, height: height) { first, rows in
                mask_radial(pixels + first * width, width, first, rows, Float(shape.center.x), Float(shape.center.y),
                            Float(shape.radiusX), Float(shape.radiusY), Float(-shape.rotation * .pi / 180), Float(shape.feather / 100), inverted)
            }
        case .luminance, .color:
            guard let picture, picture.width == width, picture.height == height else { throw ExportError.render }
            try picture.withPixels { bytes, stride in
                nonisolated(unsafe) let bytes = bytes
                inRows(width: width, height: height) { first, rows in
                    let from = bytes + first * stride, to = pixels + first * width
                    if shape.kind == .luminance {
                        mask_luminance(from, stride, to, width, first, rows, Float(shape.low / 100), Float(shape.high / 100),
                                       Float(shape.lowSmoothness / 100), Float(shape.highSmoothness / 100), inverted)
                    } else {
                        let color = [Float(shape.color.red), Float(shape.color.green), Float(shape.color.blue)]
                        mask_color(from, stride, to, width, first, rows, color, Float(shape.tolerance / 100 * colorReach),
                                   Float(shape.smoothness / 100 * colorReach), inverted)
                    }
                }
            }
        case .subject, .person, .background, .skin, .hair, .lips, .eyes, .beard, .glasses, .clothes:
            guard let picture, picture.width == width, picture.height == height else { throw ExportError.render }
            let found = try picture.cutout(shape)
            BrushRaster.draw(found, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
            if (shape.kind == .background) != shape.isInverted { try invert(context, count: width * height) }
        }
        return context
    }

    /// How far apart in Oklab the sliders reach at 100: about from a strong color to gray.
    static let colorReach = 0.3

    /// `mask` over the whole document, hiding past its own pixels as an adjustment's mask does.
    private static func laidOut(_ mask: LayerMask, place: LayerTransform, width: Int, height: Int) throws -> CGContext {
        let context = try gray(width: width, height: height)
        let image = mask.asset.image, placement = mask.placement ?? place
        let page = LayerTransform(origin: .zero, size: CGSize(width: width, height: height))
        if image.width == width, image.height == height, placement.samePlacement(as: page) {
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
            return context
        }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A mask of a single tone looks the same wherever it sits, and has no edge to soften.
        if image.width == 1, image.height == 1 {
            BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: true, context: context)
            return context
        }
        context.concatenate(BrushRaster.pixelToDocument(placement, width: image.width, height: image.height))
        context.interpolationQuality = .high
        LayerMask.drawSmooth(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), context: context)
        return context
    }

    private static func gray(width: Int, height: Int) throws -> CGContext {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        guard context.bytesPerRow == width else { throw ExportError.render }
        return context
    }

    private static func invert(_ context: CGContext, count: Int) throws {
        guard let data = context.data else { throw ExportError.render }
        nonisolated(unsafe) let pixels = data.assumingMemoryBound(to: UInt8.self)
        BrushRaster.inBands(count: count) { start, length in mask_invert(pixels + start, length) }
    }

    /// `body` over the rows, some on each core: the first row and how many.
    private static func inRows(width: Int, height: Int, _ body: @Sendable (Int, Int) -> Void) {
        let bands = width * height < 250_000 ? 1 : min(height, ProcessInfo.processInfo.activeProcessorCount * 2)
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            let first = height * band / bands, end = height * (band + 1) / bands
            if end > first { body(first, end - first) }
        }
    }

    // MARK: Show Mask

    /// The longest side the red is drawn at, over the canvas.
    static let overlayLimit = 2048

    /// `mask` in translucent red, as Liquify shows its freeze mask: half covered where the adjustment shows wholly.
    static func overlay(_ mask: CGImage) throws -> CGImage {
        let factor = min(1, CGFloat(overlayLimit) / CGFloat(max(mask.width, mask.height)))
        let width = max(1, Int(CGFloat(mask.width) * factor)), height = max(1, Int(CGFloat(mask.height) * factor))
        let small = try gray(width: width, height: height)
        small.interpolationQuality = .medium
        LayerMask.drawSmooth(mask, in: CGRect(x: 0, y: 0, width: width, height: height), context: small)
        let red = try BrushRaster.context(width: width, height: height, mask: false)
        guard let from = small.data, let to = red.data, red.bytesPerRow == width * 4 else { throw ExportError.render }
        nonisolated(unsafe) let shares = from.assumingMemoryBound(to: UInt8.self), pixels = to.assumingMemoryBound(to: UInt8.self)
        BrushRaster.inBands(count: width * height) { start, length in mask_red(shares + start, pixels + start * 4, length) }
        guard let image = red.makeImage() else { throw ExportError.render }
        return image
    }
}
