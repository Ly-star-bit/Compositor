import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Filter › Diffusion Filter: Film Simulation's diffusion filter on its own.
@MainActor
struct DiffusionFilterTests {
    /// A lamp on a dark ground at the left, a darker patch on a gray ground at the right; with `cut`, the bottom quarter
    /// is transparent.
    private func picture(width: Int = 600, height: Int = 400, cut: Bool = false) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let w = Double(width), h = Double(height)
        func fill(_ level: Double, _ x: Double, _ y: Double, _ across: Double, _ down: Double) {
            context.setFillColor(CGColor(srgbRed: level / 255, green: level / 255, blue: level / 255, alpha: 1))
            context.fill(CGRect(x: x * w, y: y * h, width: across * w, height: down * h))
        }
        fill(40, 0, 0, 1, 1)
        fill(128, 0.5, 0, 0.5, 1)
        fill(255, 0.2, 0.42, 0.1, 0.16)
        fill(70, 0.7, 0.42, 0.1, 0.16)
        if cut { context.clear(CGRect(x: 0, y: 0.75 * h, width: w, height: 0.25 * h)) }
        return try #require(context.makeImage())
    }

    private struct Read {
        let bytes: [UInt8], width: Int
        subscript(_ x: Int, _ y: Int) -> Int { Int(bytes[(y * width + x) * 4]) }
        func alpha(_ x: Int, _ y: Int) -> Int { Int(bytes[(y * width + x) * 4 + 3]) }
    }

    private func read(_ image: CGImage) throws -> Read {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: false)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: false, context: context)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Read(bytes: Array(UnsafeBufferPointer(start: data, count: image.width * image.height * 4)), width: image.width)
    }

    /// The average light of the red channel, linear.
    private func light(_ image: Read) -> Double {
        var sum = 0.0
        for i in stride(from: 0, to: image.bytes.count, by: 4) {
            let value = Double(image.bytes[i]) / 255
            sum += value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return sum / Double(image.bytes.count / 4)
    }

    private func filtered(_ image: CGImage, _ change: (inout DiffusionFilterSettings) -> Void = { _ in }) throws -> CGImage {
        var settings = DiffusionFilterSettings()
        change(&settings)
        return try DiffusionFiltering.apply(settings, to: image, sixteenBit: false)
    }

    @Test func lightSpreadsWithoutThePictureBrightening() throws {
        let source = try picture(), before = try read(source), after = try read(try filtered(source) )
        // Just right of the lamp, and just inside the darker patch on gray. The picture's long side stands for 35 mm of
        // film, so on 600 pixels the light goes only a few pixels.
        #expect(after[184, 200] > before[184, 200] + 8, "no halo: \(after[184, 200])")
        #expect(after[422, 200] > before[422, 200] + 2, "the patch didn't lift: \(after[422, 200])")
        // The lamp gives light away, so it can only dim.
        #expect(after[150, 200] <= 255 && after[150, 200] > 190, "\(after[150, 200])")
        #expect(abs(after[10, 10] - 40) <= 8, "far from any light: \(after[10, 10])")
        let ratio = light(after) / light(before)
        #expect(ratio > 0.97 && ratio < 1.03, "light not conserved: \(ratio)")
    }

    @Test func theFiltersDiffer() throws {
        let source = try picture()
        var made: [DiffusionFilterSettings.Family: Read] = [:]
        for family in DiffusionFilterSettings.Family.allCases { made[family] = try read(try filtered(source) { $0.family = family }) }
        let black = try #require(made[.blackProMist]), white = try #require(made[.proMist])
        // White mist spreads more, and farther, than black mist.
        #expect(white[220, 200] > black[220, 200], "black \(black[220, 200]) white \(white[220, 200])")
        #expect(Set(made.values.map(\.bytes)).count == DiffusionFilterSettings.Family.allCases.count)
        let strong = try read(try filtered(source) { $0.strength = 2 })
        #expect(strong[184, 200] > black[184, 200])
        let warm = try read(try filtered(source) { $0.warmth = 1.5 })
        let at = (200 * 600 + 182) * 4
        #expect(Int(warm.bytes[at]) - Int(warm.bytes[at + 2]) > Int(black.bytes[at]) - Int(black.bytes[at + 2]))
    }

    @Test func noStrengthLeavesThePictureAlone() throws {
        let source = try picture()
        #expect(try filtered(source) { $0.strength = 0 } === source)
        let sliver = try picture(width: 600, height: 4)
        #expect(try filtered(sliver) === sliver)
        let strip = try picture(width: 2408, height: 8)
        #expect(try filtered(strip) === strip)
    }

    /// The panel's preview, then OK, at strength 1 on `asset`.
    private func previewedAndApplied(_ asset: ImportedImage) async throws -> (preview: Read, layer: ImportedImage) {
        let session = EditorSession()
        session.createDocument(width: 600, height: 400)
        session.insert(asset)
        session.beginFilter(.diffusionFilter)
        var settings = FilterSettings()
        settings.diffusion.strength = 1
        session.updateFilter(settings, preview: true)
        let edit = try #require(session.filterEdit)
        for _ in 0 ..< 1000 where edit.preparedPreview == nil || edit.preparedSettings?.diffusion != settings.diffusion {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(edit.previewError == nil)
        #expect(edit.preparedSettings?.diffusion == settings.diffusion)
        let preview = try read(try #require(edit.preparedPreview))
        await session.commitFilter()
        #expect(session.brushError == nil)
        return (preview, try #require(session.activeLayer?.asset))
    }

    @Test func aSixteenBitLayerPreviewsAndStaysSixteenBits() async throws {
        let source = try picture(), deep = try #require(try DeepLayer.canonical(source).makeImage())
        let made = try await previewedAndApplied(try DeepLayer.wideAsset(deep, name: "Deep"))
        let result = try #require(made.layer.deep), before = try read(source), after = try read(result)
        #expect(result.bitsPerComponent == 16 && !DeepLayer.isHDR(result))
        #expect(made.preview[184, 200] > before[184, 200] + 8, "no halo in the preview: \(made.preview[184, 200])")
        #expect(after[184, 200] > before[184, 200] + 8, "no halo: \(after[184, 200])")
    }

    @Test func anHDRLayerKeepsWhatIsBrighterThanWhite() async throws {
        let context = try DeepLayer.context(width: 600, height: 400, hdr: true)
        context.setFillColor(CGColor(colorSpace: DeepLayer.hdrSpace, components: [0.15, 0.15, 0.15, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        context.setFillColor(CGColor(colorSpace: DeepLayer.hdrSpace, components: [4, 4, 4, 1])!)
        context.fill(CGRect(x: 120, y: 168, width: 60, height: 64))
        let bright = try #require(context.makeImage())
        let made = try await previewedAndApplied(try DeepLayer.wideAsset(bright, name: "HDR"))
        let result = try #require(made.layer.deep)
        #expect(DeepLayer.isHDR(result))
        let out = try DeepLayer.context(width: 600, height: 400, hdr: true)
        BrushRaster.draw(result, in: CGRect(x: 0, y: 0, width: 600, height: 400), mask: false, context: out)
        let values = try #require(out.data).assumingMemoryBound(to: Float16.self)
        func value(_ x: Int, _ y: Int) -> Float { Float(values[y * out.bytesPerRow / 2 + x * 4]) }
        #expect(value(150, 200) > 2, "the lamp: \(value(150, 200))")
        // A lamp four times white throws a far stronger halo than one at white would.
        #expect(value(184, 200) > 0.45, "the halo: \(value(184, 200))")
        #expect(made.preview[184, 200] > 110, "no halo in the preview: \(made.preview[184, 200])")
    }

    /// The panel previews a copy no larger than 2048 pixels, so that must look like the full picture made small.
    @Test func aSmallPreviewLooksLikeTheFullPicture() throws {
        let full = try picture(width: 2400, height: 1600)
        func half(_ image: CGImage) throws -> CGImage {
            let context = try BrushRaster.context(width: image.width / 2, height: image.height / 2, mask: false)
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width / 2, height: image.height / 2))
            return try #require(context.makeImage())
        }
        let madeThenShrunk = try read(try half(try filtered(full))), shrunkThenMade = try read(try filtered(try half(full)))
        let off = zip(madeThenShrunk.bytes, shrunkThenMade.bytes).map { abs(Int($0) - Int($1)) }
        let mean = Double(off.reduce(0, +)) / Double(off.count)
        #expect(mean < 1.5, "\(mean)")
        #expect(off.count { $0 > 6 } < off.count / 100, "max \(off.max() ?? 0)")
    }

    @Test func transparencyStaysAndItsEdgeDoesNotDarken() throws {
        let source = try picture(cut: true), before = try read(source), after = try read(try filtered(source) { $0.strength = 2 })
        for (x, y) in [(10, 10), (10, 299), (10, 301), (450, 299), (450, 350)] { #expect(after.alpha(x, y) == before.alpha(x, y)) }
        #expect(after.alpha(10, 350) == 0)
        // Right beside what's cut away, the gray is as far from the lamp and the patch as at the top edge.
        #expect(abs(after[560, 298] - after[560, 1]) <= 6, "edge \(after[560, 298]) top \(after[560, 1])")
    }

    @Test func sixteenBitsInSixteenOut() throws {
        let made = try DiffusionFiltering.apply(DiffusionFilterSettings(), to: try picture(), sixteenBit: true)
        #expect(made.bitsPerComponent == 16)
        let eight = try read(try filtered(try picture())), deep = try read(made)
        #expect(zip(eight.bytes, deep.bytes).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
    }

    @Test func appliesFromTheFilterMenuWithinTheSelection() async throws {
        #expect(FilterMenuSettings.otherFilters.contains(.diffusionFilter))
        let session = EditorSession()
        session.createDocument(width: 600, height: 400)
        let source = try picture()
        session.insert(ImportedImage(image: source, thumbnail: source, name: "Lamp"))
        // The left half only.
        session.setSelection(DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 300, height: 400), transform: nil),
                                               antialiased: false, feather: 0), name: "Left")
        session.beginFilter(.diffusionFilter)
        var settings = FilterSettings()
        settings.diffusion.strength = 1
        session.updateFilter(settings, preview: true)
        await session.commitFilter()
        #expect(session.brushError == nil)
        let after = try read(try #require(session.activeLayer?.asset?.image)), before = try read(source)
        #expect(after[184, 200] > before[184, 200] + 8, "nothing applied: \(after[184, 200])")
        #expect(abs(after[450, 200] - before[450, 200]) <= 1, "outside the selection changed: \(after[450, 200])")
    }
}
