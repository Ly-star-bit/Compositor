import CoreGraphics
import Testing
@testable import Compositor

/// The canvas draws a large layer's effects from a smaller copy of it: every size, distance and blur goes down with the
/// pixels, so each effect is as wide on the canvas as in the export.
@MainActor @Suite(.serialized)
struct EffectsPreviewSizeTests {
    private static let box = CGRect(x: 500, y: 400, width: 1400, height: 800)

    /// A box in the middle of a transparent layer larger than the copy.
    private func layer() throws -> ImageLayer {
        let context = try BrushRaster.context(width: 2400, height: 1600, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(Self.box)
        let image = try #require(context.makeImage())
        var layer = ImageLayer(name: "Box", blankSize: CGSize(width: image.width, height: image.height))
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "Box")
        return layer
    }

    /// The colors along the line through the box's left edge, `distances` layer pixels out from it (in, below zero).
    private func colors(_ made: (image: CGImage, inset: CGFloat), at distances: [CGFloat]) throws -> [[Int]] {
        let context = try BrushRaster.copy(made.image), data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let scale = (CGFloat(made.image.width) - 2 * made.inset) / 2400
        return distances.map { distance in
            let x = Int(((Self.box.minX - distance) * scale + made.inset).rounded(.down)), y = Int((Self.box.midY * scale + made.inset).rounded(.down))
            return (0..<4).map { Int(data[y * context.bytesPerRow + x * 4 + $0]) }
        }
    }

    enum Kind: CaseIterable { case stroke, shadow, innerShadow, outerGlow, innerGlow }

    @Test(arguments: Kind.allCases) func anEffectIsAsWideOnTheCanvasAsInTheExport(_ kind: Kind) async throws {
        var layer = try layer(), effects = LayerEffects()
        // Lit from the right, so a shadow is cast across the edge looked at.
        switch kind {
        case .stroke: effects.stroke = StrokeEffect(size: 45, red: 1)
        case .shadow: effects.shadow = ShadowEffect(angle: 0, distance: 40, blur: 60, red: 1, opacity: 1)
        case .innerShadow: effects.innerShadow = InnerShadowEffect(angle: 180, distance: 40, blur: 60, red: 1, opacity: 1)
        case .outerGlow: effects.outerGlow = OuterGlowEffect(size: 60, opacity: 1)
        case .innerGlow: effects.innerGlow = InnerGlowEffect(size: 60, opacity: 1)
        }
        layer.effects = effects
        let cache = EffectsPreviewCache()
        cache.prepare(layers: [layer])
        var landed = false
        _ = cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil) { landed = true }
        for _ in 0..<500 where !landed { try await Task.sleep(for: .milliseconds(10)) }
        let shown = try #require(cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil) {})
        try #require(shown.image.width < 2400, "from a smaller copy")
        let exported = try LayerEffectsRenderer.render(#require(layer.asset?.image), mask: nil, effects: effects)
        let distances: [CGFloat] = [-120, -90, -65, -50, -35, -20, -8, 8, 20, 35, 55, 70, 90, 120]
        let canvas = try colors((shown.image, shown.inset), at: distances), export = try colors(exported, at: distances)
        let plain = try colors((#require(layer.asset?.image), 0), at: distances)
        #expect(zip(export, plain).contains { zip($0, $1).contains { abs($0 - $1) > 40 } }, "the effect shows")
        for (distance, (a, b)) in zip(distances, zip(canvas, export)) {
            #expect(zip(a, b).allSatisfy { abs($0 - $1) <= 8 }, "\(kind), \(distance) out: \(a) on the canvas, \(b) in the export")
        }
    }
}
