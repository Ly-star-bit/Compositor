import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Compositor

/// What the GPU is asked for on pictures larger than its textures, 16,384 pixels a side, or only a few pixels wide: a longer
/// texture ends the app, and a picture squeezed to next to nothing can hang the Mac. Worked out here, never drawn: only small
/// pictures are.
struct GPUSizeTests {
    private static func split(radial: Bool, distance: Float = 200, blur: Float = 400, reach: Float = 5_000, center: SIMD2<Float> = .zero)
        -> MetalDispersion.Parameters {
        MetalDispersion.Parameters(center: center, direction: SIMD2(0.8, 0.6), distance: distance, blur: blur, reach: reach,
                                   radial: radial ? 1 : 0, sides: 0, spectral: 32, smear: blur > 0 ? 24 : 1)
    }

    /// RGB Split on a tall screenshot, on one its padding takes past the limit, and Radial on a canvas made many times larger.
    @Test(arguments: [(3_000, 20_000), (30_000, 6_600), (16_300, 900), (2, 30_000), (16_385, 40)], [false, true])
    func rgbSplitFitsTheTextures(_ size: (Int, Int), radial: Bool) {
        for (blur, reach) in [(Float(0), Float(5_000)), (400, 5_000), (400, 20)] {
            let (parts, parameters) = MetalDispersion.parts(width: size.0, height: size.1, Self.split(radial: radial, blur: blur, reach: reach))
            let whole = CGRect(x: 0, y: 0, width: size.0, height: size.1)
            #expect(parts.map { max($0.streaks.width, $0.streaks.height, $0.source.width, $0.source.height) }.max() ?? .infinity <= 16_384)
            #expect(parts.reduce(0) { $0 + $1.output.width * $1.output.height } == whole.width * whole.height)
            #expect(parts.allSatisfy { whole.contains($0.output) && whole.contains($0.source) && $0.source.contains($0.output) })
            if !radial || reach == 5_000 { #expect(parameters.distance == 200 && parameters.blur == blur, "as the sliders have it") }
        }
    }

    /// Any picture whose textures fit is still worked out at once, as it was.
    @Test(arguments: [(6_000, 4_000), (12_000, 8_000), (40, 30), (1_200, 14_000)], [false, true])
    func rgbSplitTakesOrdinaryPicturesWhole(_ size: (Int, Int), radial: Bool) {
        let whole = CGRect(x: 0, y: 0, width: size.0, height: size.1)
        let given = Self.split(radial: radial, reach: Float(hypot(whole.width, whole.height) / 2), center: SIMD2(Float(whole.midX), Float(whole.midY)))
        let (parts, parameters) = MetalDispersion.parts(width: size.0, height: size.1, given)
        #expect(parts.count == 1 && parts[0].output == whole && parts[0].source == whole)
        #expect(parameters.distance == given.distance && parameters.blur == given.blur)
        #expect(abs(parts[0].streaks.minX + 202) <= 1 && parts[0].streaks.width == whole.width - 2 * parts[0].streaks.minX)
    }

    /// In parts it comes out as it does whole, the grain too.
    @Test(arguments: [false, true], [Float(0), 60])
    func rgbSplitInPartsIsTheSamePicture(radial: Bool, blur: Float) throws {
        guard let gpu = MetalDispersion.shared else { return }
        let width = 900, height = 420
        let picture = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(picture.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * picture.bytesPerRow + x * 4, alpha = (x / 90 + y / 70) % 3 == 0 ? 120 : 255
            for c in 0..<3 { bytes[at + c] = UInt8(((x * (3 + c) + y * 7) / 40 % 2 == 0 ? 220 : 30 + c * 20) * alpha / 255) }
            bytes[at + 3] = UInt8(alpha)
        } }
        let image = try #require(picture.makeImage())
        var parameters = Self.split(radial: radial, distance: 24, blur: blur, reach: 400, center: SIMD2(500, 200))
        parameters.sides = 5
        let whole = try BrushRaster.copy(image), cut = try BrushRaster.copy(image)
        try gpu.run(whole, parameters)
        try gpu.run(cut, parameters, longest: 600, side: 200)
        #expect(MetalDispersion.parts(width: width, height: height, parameters, longest: 600, side: 200).parts.count == 15)
        let from = try #require(whole.data).assumingMemoryBound(to: UInt8.self), to = try #require(cut.data).assumingMemoryBound(to: UInt8.self)
        var worst = 0, changed = 0
        for y in 0..<height { for x in 0..<width * 4 {
            worst = max(worst, abs(Int(from[y * whole.bytesPerRow + x]) - Int(to[y * cut.bytesPerRow + x])))
            if from[y * whole.bytesPerRow + x] != bytes[y * picture.bytesPerRow + x] { changed += 1 }
        } }
        #expect(worst <= 2 && changed > width * height, "\(worst), \(changed)")
    }

    /// Zoomed far in, the canvas works the split out at a smaller size and shows it as far apart as it is.
    @MainActor @Test(arguments: [false, true], [Float(0), 90])
    func rgbSplitZoomedInReachesAsFar(radial: Bool, blur: Float) throws {
        guard MetalDispersion.shared != nil, let renderer = GPUCanvasRenderer.shared else { return }
        // At 200%, as at every zoom up to 1600%, the sliders' most is worked out on the screen's own pixels.
        let screen = CGRect(x: 0, y: 0, width: 6_000, height: 4_000)
        for scale in [Float(1), 2, 4, 8, 16] where !radial || scale <= 8 {
            let most = Self.split(radial: radial, distance: 200 * scale, blur: 400 * scale, reach: 3_600 * scale)
            #expect(MetalDispersion.reduction(most, over: screen.applying(CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))) == 1)
        }
        let area = CGRect(x: 0, y: 0, width: 640, height: 400)
        let picture = CIImage(color: CIColor(red: 0.1, green: 0.2, blue: 0.3)).cropped(to: area)
        let bar = CIImage(color: CIColor(red: 0.9, green: 0.8, blue: 0.7)).cropped(to: CGRect(x: 260, y: 0, width: 120, height: 400))
        let image = bar.composited(over: picture)
        let parameters = Self.split(radial: radial, distance: 120, blur: blur, reach: 300, center: SIMD2(320, 200)), near: CGFloat = radial ? 75 : 30
        #expect(MetalDispersion.reduction(parameters, over: area, farthest: near) > 1.9)
        func drawn(_ farthest: CGFloat) throws -> [UInt8] {
            let split = try #require(MetalDispersion.apply(to: image, parameters, margin: 200, farthest: farthest))
            var bytes = [UInt8](repeating: 0, count: 640 * 400 * 4)
            renderer.context.render(split, toBitmap: &bytes, rowBytes: 640 * 4, bounds: area, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes
        }
        // Averaged over blocks, as the grain is another.
        func blocks(_ bytes: [UInt8]) -> [Double] {
            (0..<20).flatMap { row in (0..<32).flatMap { column in (0..<3).map { c in
                var sum = 0
                for y in 0..<20 { for x in 0..<20 { sum += Int(bytes[((row * 20 + y) * 640 + column * 20 + x) * 4 + c]) } }
                return Double(sum) / 400
            } } }
        }
        let own = blocks(try drawn(.infinity)), reduced = blocks(try drawn(near))
        let worst = zip(own, reduced).map { abs($0 - $1) }.max() ?? 255
        #expect(worst < 6, "\(worst)")
        #expect((own.max() ?? 0) - (own.min() ?? 0) > 40)
    }

    /// Retro Print's and Scanlines' glow, blurred at a fraction of the picture's size, keeps a pixel of it.
    @Test func aGlowNeverShrinksAPictureToNothing() {
        for (width, height) in [(2, 20_000), (30_000, 1), (12, 8_000), (3, 3)] {
            for sigma in [1, Double(max(width, height)) * 0.0075, 99] {
                let shrink = PixelFilter.glowShrink(sigma: sigma, width: width, height: height)
                #expect(shrink >= 1 && Double(min(width, height)) / shrink >= 1)
            }
        }
        // No ordinary picture's is touched.
        for (width, height) in [(6_000, 4_000), (3_000, 20_000), (400, 6_000), (32, 32)] {
            for sigma in [1, max(1, Double(max(width, height)) * 0.0075), 99] {
                #expect(PixelFilter.glowShrink(sigma: sigma, width: width, height: height) == max(1, (sigma / 4).rounded(.down)))
            }
        }
    }

    /// Liquify on a canvas too long for the GPU: what only the GPU can do says so.
    @MainActor @Test func liquifyOnACanvasTooLongForTheGPU() throws {
        #expect(MetalWarp.fits(width: 16_384, height: 9_000) && !MetalWarp.fits(width: 900, height: 16_385) && !MetalWarp.fits(width: 20_000, height: 40))
        guard MetalWarp.pipelines != nil else { return }
        let session = EditorSession()
        session.createDocument(width: 20_000, height: 40)
        let context = try BrushRaster.context(width: 40, height: 40, mask: false), image = try #require(context.makeImage())
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Small"))
        session.selectTool(.blur)
        session.blurMode = .liquify
        for brush in [LiquifyMode.reconstruct, .smooth, .freezeMask] {
            session.brushError = nil
            session.brushSettings.liquify = brush
            session.beginWarp(at: CGPoint(x: 20, y: 20))
            #expect(session.warpStroke == nil && session.brushError?.contains("16") == true)
        }
        session.addAdjustment(.liquify, opensEditor: false)
        session.brushError = nil
        session.brushSettings.liquify = .push
        session.beginWarp(at: CGPoint(x: 20, y: 20))
        #expect(session.warpStroke == nil && session.brushError?.contains("16") == true)
    }
}
