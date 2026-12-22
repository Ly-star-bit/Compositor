import CoreGraphics
import CoreImage
import Foundation

/// Filter › Remove Stray Hairs's sliders.
nonisolated struct StrayHairsSettings: Equatable, Sendable {
    static let percent: ClosedRange<Double> = 0...100
    static let thicknessRange: ClosedRange<Double> = 1...20
    /// From only the plainest single strands to nearly all, and closer to the hair.
    var amount = 50.0
    /// The widest strand taken for one, in the layer's pixels; locks wider than that stay.
    var thickness = 2.5
    /// How far from the hair, in percent of about a head's width.
    var distance = 50.0
}

/// The pixel work of Remove Stray Hairs, off the main thread: whose hair it is, the strands standing out from it
/// (`stray_find`), and the backdrop carried on through them (`stray_clear`).
nonisolated enum StrayHairs {
    enum Failure: LocalizedError {
        case noPerson, noFace
        var errorDescription: String? {
            switch self {
            case .noPerson: String(localized: "No person was found in this layer.")
            case .noFace: String(localized: "No face was found to tell the hair by. Select the hair and what is around it, then try again.")
            }
        }
    }

    /// The people in a photo and their hair, worked out once.
    struct Heads {
        let image: CGImage
        let person: CGImage
        /// The hair, and round the ears, where what hangs from them is left alone: smaller than the image, stretched over it.
        let hair: CGImage, ears: CGImage
        /// The hair's box, in the image's pixels, y down.
        let bounds: CGRect
        /// The distance between the eyes, which everything about a head is measured by.
        let unit: Double
    }

    /// Finds the heads in `image`; where no face shows, all of the person that `selected` covers counts as hair.
    static func heads(in image: CGImage, selected: CGImage?) throws -> Heads {
        guard let person = try PortraitLookMasks.person(in: image) else { throw Failure.noPerson }
        let factor = min(1, 1536 / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * factor).rounded())), height = max(1, Int((CGFloat(image.height) * factor).rounded()))
        let people = try FaceMasks.plane(of: person, width: width, height: height)
        let faces = try FaceDetection.faces(in: image)
        var hair = MaskPlane(width: width, height: height), ears = hair, unit = 0.0
        if !faces.isEmpty, let masks = try FaceMasks.masks(for: faces, in: image, workSide: 1536, includeHair: true, person: person) {
            let pixels = try FaceMasks.workingPixels(image, width: width, height: height)
            let frames = faces.compactMap { FaceFrame($0.scaled(by: factor)) }
            hair = self.hair(of: frames, skin: masks.skin, face: masks.face, person: people, pixels: pixels)
            for frame in frames {
                for side in [-1.25, 1.25] as [CGFloat] {
                    // From the top of the ear to where a long earring ends.
                    ears = ears.union(try MaskPlane.ellipse(center: frame.point(frame.eyesMiddle, up: -frame.eyeDistance * 0.9, across: side * frame.eyeDistance),
                                                            radiusX: frame.eyeDistance * 0.6, radiusY: frame.eyeDistance * 1.1, angle: frame.tilt,
                                                            width: width, height: height))
                }
                unit = max(unit, Double(frame.eyeDistance / factor))
            }
        }
        if hair.isEmpty {
            guard let selected else { throw Failure.noFace }
            hair = people.multiplied(by: try FaceMasks.plane(of: selected, width: width, height: height))
        }
        guard let box = box(of: hair) else { throw Failure.noFace }
        let bounds = CGRect(x: CGFloat(box.minX) / factor, y: CGFloat(box.minY) / factor, width: CGFloat(box.width) / factor, height: CGFloat(box.height) / factor)
        // A head seen from behind is some three times as wide as its eyes are apart.
        if unit == 0 { unit = Double(min(bounds.width, bounds.height)) / 3.5 }
        return Heads(image: image, person: person, hair: try hair.image(width: width, height: height), ears: try ears.image(width: width, height: height),
                     bounds: bounds, unit: max(4, unit))
    }

    /// A strand's likely width: a pixel or two in a small picture, a few where hairs stick together in a large one.
    static func thickness(forUnit unit: Double) -> Double { (min(8, 1.5 + unit / 150) * 2).rounded() / 2 }

    /// The hair of the heads in `frames`. About a head, down to the chin, it is what of the person isn't the face nor has
    /// its skin's color; further down, where clothes begin, only what has that hair's color and shows strands.
    private static func hair(of frames: [FaceFrame], skin: MaskPlane, face: MaskPlane, person: MaskPlane, pixels: [UInt8]) -> MaskPlane {
        let width = person.width, height = person.height
        var head = MaskPlane(width: width, height: height), result = head
        return pixels.withUnsafeBufferPointer { buffer in
            func tone(of plane: MaskPlane) -> (y: Float, cb: Float, cr: Float)? {
                var sum = (y: Float(0), cb: Float(0), cr: Float(0)), count: Float = 0
                for i in plane.data.indices where plane.data[i] > 200 {
                    let c = FaceMasks.ycc(buffer.baseAddress! + i * 4)
                    sum.y += c.y; sum.cb += c.cb; sum.cr += c.cr; count += 1
                }
                return count > 20 ? (sum.y / count, sum.cb / count, sum.cr / count) : nil
            }
            var strands = MaskPlane(width: width, height: height)
            for frame in frames {
                strands = strands.union(FaceMasks.strandTexture(pixels: pixels, frame: frame, width: width, height: height, reach: (4, 7)))
                let unit = Float(frame.eyeDistance)
                for y in 0..<height {
                    for x in 0..<width {
                        let dx = Float(x) - Float(frame.eyesMiddle.x), dy = Float(y) - Float(frame.eyesMiddle.y)
                        let across = abs(dx * Float(frame.across.dx) + dy * Float(frame.across.dy)), up = dx * Float(frame.up.dx) + dy * Float(frame.up.dy)
                        guard across < 2.6 * unit, up > -1.7 * unit, up < 3 * unit else { continue }
                        head.data[y * width + x] = 255
                    }
                }
            }
            let skinTone = tone(of: skin)
            /// How sure it is that a pixel of the person isn't skin; light hair has skin's color, but shows strands.
            func bare(_ i: Int) -> Float {
                guard let skinTone else { return 1 }
                let c = FaceMasks.ycc(buffer.baseAddress! + i * 4)
                let skinny = (1 - FaceMasks.smooth(hypot(c.cb - skinTone.cb, c.cr - skinTone.cr), 12, 28)) * FaceMasks.smooth(c.y, skinTone.y * 0.4, skinTone.y * 0.65)
                return 1 - skinny * (1 - Float(strands.data[i]) / 255)
            }
            for i in head.data.indices where head.data[i] > 0 && person.data[i] > 40 && face.data[i] < 128 {
                result.data[i] = UInt8(Float(person.data[i]) * bare(i))
            }
            guard let hairTone = tone(of: result) else { return result }
            for i in result.data.indices where head.data[i] == 0 && strands.data[i] > 0 && person.data[i] > 40 {
                let c = FaceMasks.ycc(buffer.baseAddress! + i * 4)
                let near = 1 - FaceMasks.smooth(hypot(c.cb - hairTone.cb, c.cr - hairTone.cr) + abs(c.y - hairTone.y) * 0.4, 18, 45)
                result.data[i] = UInt8(min(near, bare(i)) * Float(strands.data[i]))
            }
            // Between its strands it is hair too.
            let filled = result.blurred(sigma: Double(max(width, height)) * 0.004)
            for i in result.data.indices where face.data[i] < 128 { result.data[i] = min(person.data[i], max(result.data[i], UInt8(min(255, Int(filled.data[i]) * 2)))) }
            return result
        }
    }

    private static func box(of plane: MaskPlane) -> (minX: Int, minY: Int, width: Int, height: Int)? {
        var x0 = plane.width, x1 = -1, y0 = plane.height, y1 = -1
        for y in 0..<plane.height {
            for x in 0..<plane.width where plane.data[y * plane.width + x] > 128 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = y
            }
        }
        return x1 >= x0 ? (x0, y0, x1 - x0 + 1, y1 - y0 + 1) : nil
    }

    /// The lines found about the heads for one thickness and distance.
    struct Lines {
        /// The part of the image looked at, and how much of its size that was at.
        let region: CGRect
        let scale: Double
        let width: Int, height: Int
        let thickness: Double
        let strength: [Float]
        let person: [UInt8], share: [UInt8], density: [UInt8]
        /// The part of the backdrop too busy to tell strands in.
        let busy: Double
    }

    /// Looks for strands. Above some four pixels wide they are looked for in a smaller copy, where they are that.
    static func lines(about heads: Heads, thickness: Double, distance: Double) throws -> Lines {
        let reach = max(2, distance / 100 * 3 * heads.unit), margin = CGFloat(reach + 6 * thickness + 16)
        let region = heads.bounds.insetBy(dx: -margin, dy: -margin).integral.intersection(CGRect(x: 0, y: 0, width: heads.image.width, height: heads.image.height))
        let scale = min(1, 4 / thickness, (12_000_000 / Double(region.width * region.height)).squareRoot())
        let width = max(1, Int((Double(region.width) * scale).rounded())), height = max(1, Int((Double(region.height) * scale).rounded()))
        // Each of the pictures, its part in the region.
        func laid(_ image: CGImage, isMask: Bool) throws -> CGContext {
            let context = try BrushRaster.context(width: width, height: height, mask: isMask)
            context.scaleBy(x: CGFloat(width) / region.width, y: CGFloat(height) / region.height)
            context.translateBy(x: -region.minX, y: -region.minY)
            let whole = CGRect(x: 0, y: 0, width: heads.image.width, height: heads.image.height)
            if isMask { LayerMask.drawSmooth(image, in: whole, context: context) } else {
                context.interpolationQuality = scale < 1 ? .high : .none
                context.translateBy(x: 0, y: whole.height)
                context.scaleBy(x: 1, y: -1)
                context.setBlendMode(.copy)
                context.draw(image, in: whole)
            }
            return context
        }
        func bytes(_ context: CGContext) throws -> [UInt8] {
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
            return withExtendedLifetime(context) {
                var result = [UInt8](repeating: 0, count: width * height)
                for y in 0..<height { memcpy(&result[y * width], data + y * context.bytesPerRow, width) }
                return result
            }
        }
        let pixels = try laid(heads.image, isMask: false)
        let person = try bytes(laid(heads.person, isMask: true)), hair = try bytes(laid(heads.hair, isMask: true)), ears = try bytes(laid(heads.ears, isMask: true))
        guard let data = pixels.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        var strength = [Float](repeating: 0, count: width * height), share = [UInt8](repeating: 0, count: width * height), density = share, busy: Float = 0
        let status = withExtendedLifetime(pixels) {
            stray_find(data, pixels.bytesPerRow, person, hair, ears, width, height, Float(max(1, thickness * scale)), Float(reach * scale),
                       &strength, &share, &density, &busy)
        }
        guard status == 0 else { throw ExportError.render }
        return Lines(region: region, scale: scale, width: width, height: height, thickness: max(1, thickness * scale), strength: strength, person: person,
                     share: share, density: density, busy: Double(busy))
    }

    /// The strands `amount` (0 to 100) takes out, over `lines`' region; nil when that is none.
    static func marks(_ lines: Lines, amount: Double) throws -> [UInt8]? {
        var mask = [UInt8](repeating: 0, count: lines.width * lines.height), length = 0
        guard stray_mark(lines.strength, lines.share, lines.density, lines.width, lines.height, Float(lines.thickness), Float(amount / 100), &mask, &length) == 0 else {
            throw ExportError.render
        }
        return length > 0 ? mask : nil
    }

    /// `marks` over the whole image, as a layer mask, only where `selected` shows.
    static func mask(_ marks: [UInt8], of lines: Lines, in heads: Heads, selected: CGImage?) throws -> CGImage {
        let width = heads.image.width, height = heads.image.height
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(whole)
        if let selected {
            context.translateBy(x: 0, y: whole.maxY)
            context.scaleBy(x: 1, y: -1)
            context.clip(to: whole, mask: selected)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: 0, y: -whole.maxY)
        }
        LayerMask.drawSmooth(try gray(marks, width: lines.width, height: lines.height), in: lines.region, context: context)
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    private static func gray(_ data: [UInt8], width: Int, height: Int) throws -> CGImage {
        var plane = MaskPlane(width: width, height: height)
        plane.data = data
        return try plane.image(width: width, height: height)
    }

    /// The image with the backdrop carried on through every strand `amount` 100 would take out, and transparent away from
    /// them: what the mask then shows, and what painting it white shows more of.
    static func cleared(_ lines: Lines, in heads: Heads) throws -> CGImage {
        let width = heads.image.width, height = heads.image.height
        guard let most = try marks(lines, amount: 100) else {
            guard let empty = try BrushRaster.context(width: width, height: height, mask: false).makeImage() else { throw ExportError.render }
            return empty
        }
        let region = lines.region, w = Int(region.width), h = Int(region.height)
        guard let piece = heads.image.cropping(to: region) else { throw ExportError.render }
        let source = try BrushRaster.copy(piece), out = try BrushRaster.context(width: w, height: h, mask: false)
        func full(_ data: [UInt8]) throws -> [UInt8] {
            if lines.width == w, lines.height == h { return data }
            let context = try BrushRaster.context(width: w, height: h, mask: true)
            LayerMask.drawSmooth(try gray(data, width: lines.width, height: lines.height), in: CGRect(x: 0, y: 0, width: w, height: h), context: context)
            guard let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
            return withExtendedLifetime(context) {
                var result = [UInt8](repeating: 0, count: w * h)
                for y in 0..<h { memcpy(&result[y * w], bytes + y * context.bytesPerRow, w) }
                return result
            }
        }
        let marked = try full(most)
        guard let from = source.data?.assumingMemoryBound(to: UInt8.self), let to = out.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        let person = try full(lines.person), share = try full(lines.share), density = try full(lines.density)
        let status = withExtendedLifetime((source, out)) {
            stray_clear(from, source.bytesPerRow, person, share, density, marked, w, h, Float(lines.thickness / lines.scale), to, out.bytesPerRow)
        }
        guard status == 0, let filled = out.makeImage() else { throw ExportError.render }
        // A little past the marks, so the layer's own edge never shows inside the mask's.
        let shown = try gray(marked.map { $0 > 0 ? 255 : 0 }, width: w, height: h)
        let near = try grown(shown, by: 2)
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        let place = CGRect(x: region.minX, y: CGFloat(height) - region.maxY, width: region.width, height: region.height)
        context.interpolationQuality = .none
        context.clip(to: place, mask: near)
        context.draw(filled, in: place)
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }

    /// A hard mask with every white pixel grown to a square of `radius` either way.
    private static func grown(_ mask: CGImage, by radius: Int) throws -> CGImage {
        let extent = CGRect(x: 0, y: 0, width: mask.width, height: mask.height)
        let image = CIImage(cgImage: mask).applyingFilter("CIMorphologyRectangleMaximum", parameters: ["inputWidth": radius * 2 + 1, "inputHeight": radius * 2 + 1])
        return try PixelAdjust.render(image.cropped(to: extent), width: mask.width, height: mask.height, isMask: true)
    }
}
