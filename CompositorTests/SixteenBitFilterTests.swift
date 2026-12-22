import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Tonal Contrast and Reduce Noise on 16-bit and HDR layers: run once on their own pixels, as a filter and as an adjustment
/// layer, a smooth gradient staying smooth and the picture what the 8-bit filter makes of it.
@MainActor
struct SixteenBitFilterTests {
    private static let width = 600, height = 120
    static let kinds: [AdjustmentKind] = [.tonalContrast, .reduceNoise]

    /// A slow ramp, 40 levels over its width, so a pixel differs from the next by a fifteenth of a level; or, `patterned`,
    /// a busy picture. Rows top-down.
    private func picture(patterned: Bool = false) throws -> CGImage {
        let context = try DeepLayer.context(width: Self.width, height: Self.height)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let at = (y * Self.width + x) * 4
            let level = patterned ? 128 + 60 * sin(Double(x) / 9) * cos(Double(y) / 7) + 20 * sin(Double(x * y) / 50) : 70 + 40 * Double(x) / Double(Self.width)
            pixels[at] = UInt16(level * 257); pixels[at + 1] = UInt16((level * 0.9 + 10) * 257); pixels[at + 2] = UInt16((level * 0.7 + 30) * 257)
            pixels[at + 3] = 65535
        } }
        return try #require(context.makeImage())
    }

    private func adjustment(_ kind: AdjustmentKind) -> LayerAdjustment {
        var adjustment = LayerAdjustment(kind: kind)
        if kind == .tonalContrast { adjustment.filterLayer.tonal = TonalLayerSettings() } else { adjustment.filterLayer.reduceNoise = ReduceNoiseLayerSettings() }
        return adjustment
    }

    /// The channel values, in 8-bit levels.
    private func levels(_ image: CGImage) throws -> [Double] {
        let context = try DeepLayer.canonical(image)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        return (0..<image.width * image.height * 4).map { Double(pixels[$0]) / 257 }
    }

    /// `image` as a layer, through the filter as OK applies it.
    private func filtered(_ image: CGImage, _ kind: AdjustmentKind) async throws -> ImportedImage {
        let session = EditorSession()
        session.createDocument(width: image.width, height: image.height)
        session.insert(try DeepLayer.wideAsset(image, name: "Deep"))
        session.beginFilter(try #require(kind.filterKind))
        await session.commitFilter()
        #expect(session.brushError == nil)
        return try #require(session.activeLayer?.asset)
    }

    @Test(arguments: Self.kinds) func aSmoothGradientStaysSmooth(_ kind: AdjustmentKind) async throws {
        let ramp = try picture()
        for (name, image) in [("layer", try adjustment(kind).applySixteenBit(ramp)), ("filter", try #require(try await filtered(ramp, kind).deep))] {
            #expect(image.bitsPerComponent == 16)
            let result = try levels(image), row = Self.height / 2 * Self.width
            var worst = 0.0, distinct = Set<Double>()
            // Away from the ends, where the picture stops.
            for x in 80..<Self.width - 80 {
                let here = result[(row + x) * 4], next = result[(row + x + 1) * 4]
                worst = max(worst, abs(next - here))
                distinct.insert(here)
            }
            #expect(worst < 0.2, "\(name): a step of \(worst) levels")
            #expect(distinct.count > 300, "\(name): \(distinct.count) tones")
        }
    }

    @Test(arguments: Self.kinds) func thePictureIsWhatTheFilterMakesAtEightBits(_ kind: AdjustmentKind) async throws {
        let source = try picture(patterned: true), eight = try levels(try adjustment(kind).apply(try DeepLayer.dithered(source)))
        let before = try levels(source)
        for (name, image) in [("layer", try adjustment(kind).applySixteenBit(source)), ("filter", try #require(try await filtered(source, kind).deep))] {
            let result = try levels(image)
            let off = zip(result, eight).map { abs($0 - $1) }
            #expect(off.reduce(0, +) / Double(off.count) < 0.6, "\(name)")
            // Tonal Contrast doubles what rounding to 8 bits took from a pixel.
            #expect(Double(off.count { $0 > 2 }) < Double(off.count) * 0.01, "\(name): \(off.max() ?? 0)")
            if kind == .tonalContrast { #expect(zip(result, before).contains { abs($0 - $1) > 4 }, "\(name) did something") }
        }
    }

    /// An HDR layer's light stays brighter than white, and the darker part of it comes out as a 16-bit layer's.
    @Test(arguments: Self.kinds) func lightBrighterThanWhiteIsKept(_ kind: AdjustmentKind) async throws {
        let context = try DeepLayer.context(width: Self.width, height: Self.height, hdr: true)
        BrushRaster.draw(try picture(), in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), mask: false, context: context)
        let half = try #require(context.data).assumingMemoryBound(to: Float16.self)
        for y in 0..<Self.height { for x in 0..<Self.width / 4 { for c in 0..<3 { half[(y * Self.width + x) * 4 + c] = 3 } } }
        let hdr = try #require(context.makeImage())
        for image in [try adjustment(kind).applySixteenBit(hdr), try #require(try await filtered(hdr, kind).deep)] {
            #expect(DeepLayer.isHDR(image))
            let result = try DeepLayer.hdr(image), pixels = try #require(result.data).assumingMemoryBound(to: Float16.self)
            let row = Self.height / 2 * Self.width
            #expect(abs(pixels[(row + 60) * 4] - 3) < 0.05)
            let expected = (70 + 40 * Double(450) / Double(Self.width)) / 255
            #expect(abs(Double(pixels[(row + 450) * 4]) - expected) < 0.01)
        }
    }
}
