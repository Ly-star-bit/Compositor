import CoreGraphics
import CoreImage
import Vision

/// The Camera Raw panel's Subject and Person, found by Vision on this Mac: white over them, at the picture's size.
nonisolated enum CameraRawMaskCutout {
    /// The subject of `image` as Remove Background finds it; throws when nothing stands out.
    static func subject(in image: CGImage) throws -> CGImage {
        do { return try SubjectRemoval.subjectMask(image) }
        catch SubjectRemoval.Failure.noSubject { throw CameraRawMaskPicture.Failure.noSubject }
    }

    /// The people in `image`; throws when there are none. The person segmentation tells who is one but is soft about their
    /// outline and about children on a lap, and the subject's outline is sharp but takes anything, so it's the subjects
    /// that are mostly person, and the segmentation itself for people who are no subject of the picture.
    static func people(in image: CGImage) throws -> CGImage {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        let people = VNGeneratePersonSegmentationRequest(), subjects = VNGenerateForegroundInstanceMaskRequest()
        people.qualityLevel = .accurate
        people.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try handler.perform([people])
        guard let person = people.results?.first?.pixelBuffer else { throw CameraRawMaskPicture.Failure.noPerson }
        let segmented = CIImage(cvPixelBuffer: person)
        func drawn(width: Int, height: Int) throws -> CGContext {
            let scale = CGAffineTransform(scaleX: CGFloat(width) / segmented.extent.width, y: CGFloat(height) / segmented.extent.height)
            return try grays(PixelAdjust.render(segmented.clampedToExtent().transformed(by: scale), width: width, height: height, isMask: true))
        }
        // At least a two-hundredth of the picture, or it's a stray patch.
        let small = try drawn(width: 256, height: 256)
        guard let patch = small.data?.assumingMemoryBound(to: UInt8.self),
              (0..<256 * 256).reduce(0, { $0 + (patch[$1] > 127 ? 1 : 0) }) > 256 * 256 / 200 else { throw CameraRawMaskPicture.Failure.noPerson }

        try? handler.perform([subjects])
        guard let found = subjects.results?.first else { return try picture(drawn(width: image.width, height: image.height)) }
        // How much of each subject is person, and how much of the people the ones chosen take in.
        let labels = found.instanceMask, width = CVPixelBufferGetWidth(labels), height = CVPixelBufferGetHeight(labels)
        let shares = try drawn(width: width, height: height)
        var areas = [Int](repeating: 0, count: 256), persons = areas
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(labels)?.assumingMemoryBound(to: UInt8.self), let share = shares.data?.assumingMemoryBound(to: UInt8.self) {
            let stride = CVPixelBufferGetBytesPerRow(labels)
            for y in 0..<height {
                for x in 0..<width {
                    let label = Int(base[y * stride + x])
                    areas[label] += 1
                    if share[y * shares.bytesPerRow + x] > 127 { persons[label] += 1 }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(labels, .readOnly)
        let chosen = found.allInstances.filteredIndexSet { $0 < 256 && persons[$0] * 2 > areas[$0] }
        guard !chosen.isEmpty else { return try picture(drawn(width: image.width, height: image.height)) }
        let buffer = try found.generateScaledMaskForImage(forInstances: chosen, from: handler)
        let outlined = try bordered(PixelAdjust.render(CIImage(cvPixelBuffer: buffer), width: image.width, height: image.height, isMask: true))
        guard chosen.reduce(0, { $0 + persons[$1] }) * 10 < persons.reduce(0, +) * 9 else { return outlined }
        let both = try drawn(width: image.width, height: image.height)
        both.setBlendMode(.lighten)
        both.draw(outlined, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return try picture(both)
    }

    /// `mask` carried out to the picture's border: Vision's subject fades over the last pixels there, which would leave a
    /// line round a layer that covers someone cut off by the frame. It's found on a grid of 512 by 512 whatever the picture's
    /// size, and fades over a cell or two, half of it left on the border itself. One that ends before the border has next to
    /// nothing there, and is left as it is.
    static func bordered(_ mask: CGImage) throws -> CGImage {
        let context = try grays(mask), width = mask.width, height = mask.height, stride = context.bytesPerRow
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { throw ExportError.render }
        let reach = max(width, height) / 200 + 1
        guard width > reach * 2, height > reach * 2 else { return mask }
        /// The pixels from `border` in to `reach`, `step` apart.
        func carry(from border: Int, step: Int) {
            let inside = Int(pixels[border + reach * step])
            guard inside > 0 else { return }
            let share = min(1, (Double(pixels[border]) / Double(inside) - 0.15) / 0.2)
            guard share > 0 else { return }
            for index in 0..<reach {
                let at = border + index * step, value = Int(pixels[at])
                if value < inside { pixels[at] = UInt8(value + Int((Double(inside - value) * share).rounded())) }
            }
        }
        for x in 0..<width {
            carry(from: x, step: stride)
            carry(from: (height - 1) * stride + x, step: -stride)
        }
        for y in 0..<height {
            carry(from: y * stride, step: 1)
            carry(from: y * stride + width - 1, step: -1)
        }
        return try picture(context)
    }

    /// `found` with its edge worked out from the colors of `image`, as Select and Mask's Edge Detection does, so hair comes
    /// with it; where that would drop most of a stretch of the edge, as with dark hair before a dark backdrop, the edge
    /// stays as it was found.
    static func refined(_ found: CGImage, in image: CGImage) throws -> CGImage {
        let radius = RefineEdgeSettings.radius(forWidth: image.width, height: image.height)
        return try settled(RefineEdge.matte(image: image, mask: found, radius: radius), found: found, radius: radius)
    }

    /// `refined`, or `found` where that lost most of a stretch of the edge within `radius`.
    static func settled(_ refined: CGImage, found: CGImage, radius: Double) throws -> CGImage {
        let width = found.width, height = found.height, matte = try grays(refined), under = try grays(found)
        let scale = min(1, 512 / Double(max(width, height))), across = max(1, Int(Double(width) * scale)), down = max(1, Int(Double(height) * scale))
        let reach = max(1, Int((radius * scale * 0.6).rounded()))
        let before = try GuidedMatte.levels(of: found, width: across, height: down)
        let after = try GuidedMatte.levels(of: refined, width: across, height: down)
        let inside = GuidedMatte.box(before, width: across, height: down, radius: reach)
        // What the matte took of the mask within its reach of the edge, over what was there.
        var lost = before, edge = before
        for index in before.indices {
            edge[index] = inside[index] < 0.9 ? before[index] : 0
            lost[index] = min(edge[index], max(0, before[index] - after[index]))
        }
        let losses = GuidedMatte.box(lost, width: across, height: down, radius: reach), edges = GuidedMatte.box(edge, width: across, height: down, radius: reach)
        for index in before.indices {
            let share = min(1, max(0, (losses[index] / max(0.02, edges[index]) - 0.35) / 0.25))
            lost[index] = share * share * (3 - 2 * share)
        }
        let kept = try BrushRaster.context(width: width, height: height, mask: true)
        LayerMask.drawSmooth(try GuidedMatte.image(lost, width: across, height: down), in: CGRect(x: 0, y: 0, width: width, height: height), context: kept)
        guard let to = matte.data, let from = under.data, let shares = kept.data else { throw ExportError.render }
        withExtendedLifetime((matte, under, kept)) {
            mask_blend(to.assumingMemoryBound(to: UInt8.self), from.assumingMemoryBound(to: UInt8.self), shares.assumingMemoryBound(to: UInt8.self), width * height)
        }
        return try picture(matte)
    }

    private static func grays(_ mask: CGImage) throws -> CGContext {
        let context = try BrushRaster.context(width: mask.width, height: mask.height, mask: true)
        BrushRaster.draw(mask, in: CGRect(x: 0, y: 0, width: mask.width, height: mask.height), mask: true, context: context)
        return context
    }
    private static func picture(_ context: CGContext) throws -> CGImage {
        guard let image = context.makeImage() else { throw ExportError.render }
        return image
    }
}
