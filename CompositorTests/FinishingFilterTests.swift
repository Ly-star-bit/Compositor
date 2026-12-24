import AppKit
import Testing
@testable import Compositor

@MainActor
struct FinishingFilterTests {
    private func pixels(_ image: CGImage) throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self),
                                         count: image.width * image.height * 4))
    }

    private func apply(_ kind: FilterKind, to source: CGImage, settings: FilterSettings) throws -> [UInt8] {
        let image = try PixelFilter.run(FilterJob(kind: kind, image: source, settings: settings,
                                                  scale: 1, selection: nil, mapping: .identity))
        return try pixels(image)
    }

    @Test func vignetteDarkensCornersWhileKeepingCenterAndAlpha() throws {
        let context = try BrushRaster.context(width: 41, height: 41, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.8, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 41, height: 41))
        let source = try #require(context.makeImage())
        var settings = FilterSettings()
        settings.vignetteAmount = 80
        let result = try apply(.vignette, to: source, settings: settings)
        let corner = 0, center = (20 * 41 + 20) * 4
        #expect(Int(result[center]) > Int(result[corner]) + 50)
        #expect(abs(Int(result[center]) - 204) <= 2)
        #expect(stride(from: 3, to: result.count, by: 4).allSatisfy { result[$0] == 255 })
    }

    @Test func vignetteBlendsSelectedColorOnlyAtEdges() throws {
        let context = try BrushRaster.context(width: 41, height: 41, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 41, height: 41))
        let source = try #require(context.makeImage())
        var settings = FilterSettings()
        settings.vignetteAmount = 100
        settings.vignetteHighlights = 0
        settings.vignetteColor = AdjustmentColor(red: 1, green: 0, blue: 0)
        let result = try apply(.vignette, to: source, settings: settings)
        let corner = 0, center = (20 * 41 + 20) * 4
        #expect(Int(result[corner]) > Int(result[corner + 1]) + 80)
        #expect(abs(Int(result[center]) - Int(result[center + 1])) <= 2)
        #expect(abs(Int(result[center]) - 128) <= 2)
        #expect(stride(from: 3, to: result.count, by: 4).allSatisfy { result[$0] == 255 })
    }

    @Test func bloomSpreadsLightFromBrightPixels() throws {
        let context = try BrushRaster.context(width: 65, height: 65, mask: false)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 65, height: 65))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 30, y: 30, width: 5, height: 5))
        let source = try #require(context.makeImage())
        var settings = FilterSettings()
        settings.bloomAmount = 100
        settings.bloomRadius = 12
        let result = try apply(.bloomGlow, to: source, settings: settings)
        let nearLight = (32 * 65 + 40) * 4
        let corner = (2 * 65 + 2) * 4
        #expect(result[nearLight] > result[corner])
        #expect(result[nearLight] > 0)
        #expect(stride(from: 3, to: result.count, by: 4).allSatisfy { result[$0] == 255 })

        let transparent = try BrushRaster.context(width: 65, height: 65, mask: false)
        transparent.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        transparent.fill(CGRect(x: 30, y: 30, width: 5, height: 5))
        let isolatedLight = try #require(transparent.makeImage())
        let spread = try apply(.bloomGlow, to: isolatedLight, settings: settings)
        #expect(spread[nearLight + 3] > 0, "bloom must remain visible beyond a transparent layer's bright pixels")
    }

    @Test func bloomThresholdSelectsSourcesButKeepsHalosOnDarkPixels() throws {
        let context = try BrushRaster.context(width: 160, height: 32, mask: false)
        context.setFillColor(gray: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 160, height: 32))
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 36, y: 0, width: 8, height: 32))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 116, y: 0, width: 8, height: 32))
        let source = try #require(context.makeImage())
        let original = try pixels(source)
        var settings = FilterSettings()
        settings.bloomRadius = 5
        let all = try apply(.bloomGlow, to: source, settings: settings)
        settings.bloomThreshold = 75
        let bright = try apply(.bloomGlow, to: source, settings: settings)
        let dimEdge = (16 * 160 + 34) * 4, lightEdge = (16 * 160 + 114) * 4
        #expect(all[dimEdge] > original[dimEdge])
        #expect(bright[dimEdge] == original[dimEdge])
        #expect(bright[dimEdge + 6 * 4] == original[dimEdge + 6 * 4])
        #expect(bright[lightEdge] > original[lightEdge])
        #expect(stride(from: 3, to: bright.count, by: 4).allSatisfy { bright[$0] == 255 })
        settings.bloomThreshold = 100
        settings.bloomAmount = 50
        let white = try apply(.bloomGlow, to: source, settings: settings)
        settings.bloomAmount = 100
        let stronger = try apply(.bloomGlow, to: source, settings: settings)
        #expect(white[lightEdge] > original[lightEdge])
        #expect(stronger[lightEdge] > white[lightEdge])
    }

    /// Lamps of one size on black, each at `x`, and what Light Sources makes of them.
    private func lights(_ lamps: [(x: Int, red: CGFloat, green: CGFloat, blue: CGFloat)], radius: Double = 30, amount: Double = 100) throws -> [UInt8] {
        let context = try BrushRaster.context(width: 900, height: 120, mask: false)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 120))
        for lamp in lamps {
            context.setFillColor(CGColor(srgbRed: lamp.red, green: lamp.green, blue: lamp.blue, alpha: 1))
            context.fillEllipse(in: CGRect(x: lamp.x - 8, y: 52, width: 16, height: 16))
        }
        var settings = FilterSettings()
        settings.setBloomStyle(.lights)
        settings.bloomRadius = radius; settings.bloomAmount = amount
        return try apply(.bloomGlow, to: try #require(context.makeImage()), settings: settings)
    }
    private func at(_ x: Int, _ pixels: [UInt8]) -> [Int] { (0..<3).map { Int(pixels[(60 * 900 + x) * 4 + $0]) } }

    /// Light Sources goes by a color's brightest channel: a red or blue lamp, dim by luminance, shines as a white one does,
    /// in its own color.
    @Test func everyColorOfLampShines() throws {
        let made = try lights([(150, 1, 1, 1), (450, 1, 0, 0), (750, 0, 0, 1)])
        let white = at(170, made), red = at(470, made), blue = at(770, made)
        #expect(white[0] > 90, "white: \(white)")
        #expect(abs(red[0] - white[0]) <= 3 && red[1] <= 3, "red: \(red), against \(white)")
        #expect(abs(blue[2] - white[2]) <= 3 && blue[0] <= 3, "blue: \(blue), against \(white)")
        // Further off there's still some of it, less and less.
        let halo = [20, 40, 60, 80].map { at(450 + $0, made)[0] }
        #expect(zip(halo, halo.dropFirst()).allSatisfy(>) && halo[3] > 5, "the halo: \(halo)")
    }

    /// Wherever in the picture a lamp stands it shines alike: worked out in parts, none of them came out of place.
    @Test func lampsShineAlikeWhereverTheyStand() throws {
        let places = [60, 250, 450, 650, 840], made = try lights(places.map { ($0, 1, 1, 1) }, radius: 24)
        let glow = places.map { at($0 + 14, made)[0] }
        #expect(glow.allSatisfy { abs($0 - glow[2]) <= 6 } && glow[2] > 60, "\(glow)")
    }

    /// A wide bright area isn't taken for a lamp cut off at white, so it doesn't flood what's round it.
    @Test func aWideBrightAreaDoesNotFloodThePicture() throws {
        let context = try BrushRaster.context(width: 600, height: 400, mask: false)
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        var settings = FilterSettings()
        settings.setBloomStyle(.lights)
        settings.bloomRadius = 30
        let made = try apply(.bloomGlow, to: try #require(context.makeImage()), settings: settings)
        func gray(_ x: Int) -> Int { Int(made[(200 * 600 + x) * 4]) }
        #expect(gray(330) > gray(599) + 10, "it glows: \(gray(330))")
        #expect(gray(330) < 170, "\(gray(330))")
        #expect(gray(150) == 255 && abs(gray(599) - 26) <= 6)
    }

    /// The style comes with a threshold that picks lights out, and gives it back to Soft, unless it was set by hand.
    @Test func theStyleBringsItsThreshold() {
        var settings = FilterSettings()
        settings.setBloomStyle(.lights)
        #expect(settings.bloomThreshold == FilterSettings.lightsThreshold)
        settings.setBloomStyle(.soft)
        #expect(settings.bloomThreshold == 0 && settings.bloomStyle == .soft)
        settings.bloomThreshold = 40
        settings.setBloomStyle(.lights)
        settings.setBloomStyle(.soft)
        #expect(settings.bloomThreshold == 40)
    }

    /// An HDR layer keeps its light brighter than white, and glows by it.
    @Test func lightSourcesKeepLightBrighterThanWhite() throws {
        func made(_ level: CGFloat) throws -> (lamp: Float, beside: Float) {
            let context = try DeepLayer.context(width: 300, height: 120, hdr: true)
            context.setFillColor(CGColor(colorSpace: DeepLayer.hdrSpace, components: [0, 0, 0, 1])!)
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 120))
            context.setFillColor(CGColor(colorSpace: DeepLayer.hdrSpace, components: [level, level, level, 1])!)
            context.fill(CGRect(x: 142, y: 52, width: 16, height: 16))
            var settings = FilterSettings()
            settings.setBloomStyle(.lights)
            var job = FilterJob(kind: .bloomGlow, image: try #require(context.makeImage()), settings: settings, scale: 1, selection: nil, mapping: .identity)
            job.sixteenBit = true
            let out = try DeepLayer.context(width: 300, height: 120, hdr: true)
            BrushRaster.draw(try PixelFilter.run(job), in: CGRect(x: 0, y: 0, width: 300, height: 120), mask: false, context: out)
            let values = try #require(out.data).assumingMemoryBound(to: Float16.self), row = 60 * out.bytesPerRow / 2
            return (Float(values[row + 150 * 4]), Float(values[row + 180 * 4]))
        }
        let white = try made(1), bright = try made(4)
        #expect(abs(bright.lamp - 4) < 0.05, "\(bright.lamp)")
        #expect(bright.beside > white.beside, "\(bright.beside) against \(white.beside)")
    }

    @Test func tonalContrastIncreasesMidtoneDetailWithoutChangingAlpha() throws {
        let context = try BrushRaster.context(width: 64, height: 16, mask: false)
        for stripe in 0..<8 {
            let gray: CGFloat = stripe.isMultiple(of: 2) ? 0.4 : 0.6
            context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
            context.fill(CGRect(x: stripe * 8, y: 0, width: 8, height: 16))
        }
        let source = try #require(context.makeImage())
        let original = try pixels(source)
        var settings = FilterSettings()
        settings.tonalAmount = 100
        settings.tonalShadows = 0
        settings.tonalMidtones = 100
        settings.tonalHighlights = 0
        settings.tonalRadius = 6
        let result = try apply(.tonalContrast, to: source, settings: settings)
        let dark = (8 * 64 + 5) * 4, light = (8 * 64 + 13) * 4
        #expect(result[dark] < original[dark])
        #expect(result[light] > original[light])
        #expect(stride(from: 3, to: result.count, by: 4).allSatisfy { result[$0] == 255 })
    }

    @Test func retroPrintKeepsAlphaAndRepeatsThePreviewTexture() throws {
        let context = try BrushRaster.context(width: 72, height: 64, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.4, green: 0.6, blue: 0.9, alpha: 0.5))
        context.fill(CGRect(x: 8, y: 0, width: 56, height: 64))
        let source = try #require(context.makeImage())
        let original = try pixels(source)
        var job = FilterJob(kind: .retroPrint, image: source, settings: FilterSettings(),
                            scale: 1, selection: nil, mapping: .identity, seed: 42)
        let preview = try pixels(PixelFilter.run(job))
        #expect(preview != original)
        #expect(try pixels(PixelFilter.run(job)) == preview)
        let offsets = stride(from: 0, to: preview.count, by: 4)
        #expect(offsets.allSatisfy { preview[$0 + 3] == original[$0 + 3] })
        #expect(offsets.allSatisfy { i in (0..<3).allSatisfy { preview[i + $0] <= preview[i + 3] } })
        job.seed = 43
        #expect(try pixels(PixelFilter.run(job)) != preview)
    }

    @Test func retroPrintGlowDiffusesHighlightsWithoutLiftingDistantBlacks() throws {
        let context = try BrushRaster.context(width: 200, height: 32, mask: false)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 32))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 90, y: 0, width: 20, height: 32))
        let source = try #require(context.makeImage())
        var settings = FilterSettings()
        settings.retroPrint = RetroPrintSettings(ink: 0, grain: 0, separation: 0, distress: 0)
        let result = try apply(.retroPrint, to: source, settings: settings)
        #expect(result[89 * 4] > 0)
        #expect(result[0] == 0)
        #expect(result[100 * 4] == 255)
    }

    @Test func retroPrintScreenAndPlateOffsetWorkIndependently() throws {
        let context = try BrushRaster.context(width: 64, height: 8, mask: false)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 8))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 32, y: 0, width: 1, height: 8))
        let source = try #require(context.makeImage())
        var settings = FilterSettings()
        settings.retroPrint = RetroPrintSettings(ink: 0, grain: 0, separation: 0, distress: 0, glow: 0)
        let original = try pixels(source)
        #expect(try apply(.retroPrint, to: source, settings: settings) == original)
        settings.retroPrint.separation = 2
        let shifted = try apply(.retroPrint, to: source, settings: settings)
        #expect(shifted[30 * 4] == 255 && shifted[32 * 4 + 1] == 255 && shifted[34 * 4 + 2] == 255)
        settings.retroPrint.separation = 0
        settings.retroPrint.ink = 100
        let printed = try apply(.retroPrint, to: source, settings: settings)
        #expect(Set((0..<24).map { printed[4 * $0] }).count > 1)
        settings.retroPrint.dotSize *= 2
        #expect(try apply(.retroPrint, to: source, settings: settings) != printed)
    }

    @Test func eachFilterCommitsAsOneUndoStepAndKeepsLayerEffects() async throws {
        for kind in [FilterKind.vignette, .bloomGlow, .tonalContrast, .retroPrint] {
            let session = EditorSession()
            session.createDocument(width: 48, height: 48)
            let context = try BrushRaster.context(width: 24, height: 24, mask: false)
            context.setFillColor(CGColor(srgbRed: 0.7, green: 0.7, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 3, y: 3, width: 18, height: 18))
            let image = try #require(context.makeImage())
            session.insert(ImportedImage(image: image, thumbnail: image, name: "Sample"))
            let effects = LayerEffects(stroke: StrokeEffect(size: 3))
            let index = try #require(session.document?.layers.firstIndex(where: { $0.id == session.activeLayerID }))
            session.document?.layers[index].effects = effects
            session.beginFilter(kind)
            #expect(session.filterEdit?.kind == kind)
            let undoCount = session.history.undoCount
            await session.commitFilter()
            #expect(session.filterEdit == nil)
            #expect(session.history.undoCount == undoCount + 1)
            #expect(session.activeLayer?.effects == effects)
        }
    }
}
