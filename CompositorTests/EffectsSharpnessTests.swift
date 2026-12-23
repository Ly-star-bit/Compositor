import AppKit
import Testing
@testable import Compositor

/// A large layer with effects is as sharp on the canvas as one without, once nothing has changed for a moment; while its
/// settings change its effects come from a small copy, as quick as ever.
@MainActor @Suite(.serialized)
struct EffectsSharpnessTests {
    private struct Late: Error {}

    /// Fine stripes, which any copy smaller than the picture blurs.
    private func stripes(_ width: Int = 3000, _ height: Int = 2000) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Two kinds of row, every third row the other.
        for x in 0..<width {
            for (row, value) in [(0, x / 2 % 2 == 0 ? 40 : 210), (3, x / 2 % 2 == 0 ? 210 : 40)] as [(Int, UInt8)] {
                for channel in 0..<4 { data[row * context.bytesPerRow + x * 4 + channel] = channel == 3 ? 255 : value }
            }
        }
        for y in 0..<height where y != 0 && y != 3 { memcpy(data + y * context.bytesPerRow, data + y / 3 % 2 * 3 * context.bytesPerRow, width * 4) }
        return try #require(context.makeImage())
    }
    private func session() throws -> EditorSession {
        let image = try stripes(), session = EditorSession()
        session.createDocument(width: image.width, height: image.height)
        session.insert(ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Stripes"))
        return session
    }
    private func canvas(_ session: EditorSession, zoom: CGFloat?) throws -> (CanvasView, NSWindow) {
        let canvas = CanvasView(session: session), size = try #require(session.document?.size)
        canvas.frame = CGRect(x: 0, y: 0, width: 640, height: 420)
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: window.backingScaleFactor, documentSize: size)
        if let zoom { session.zoom(to: zoom) }
        canvas.synchronizeDisplay()
        return (canvas, window)
    }
    private func draw(_ canvas: CanvasView) throws -> [UInt8] {
        let renderer = try #require(GPUCanvasRenderer.shared), frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
        let image = try #require(renderer.context.createCGImage(frame, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space))
        return [UInt8](try #require(image.dataProvider?.data) as Data)
    }
    /// Gives up after a while, so that nothing coming fails the test rather than holding it.
    private func wait(_ what: String, until done: () throws -> Bool) async throws {
        let start = ContinuousClock.now
        while try !done() {
            guard start.duration(to: .now) < .seconds(10) else { Issue.record("\(what) never came"); throw Late() }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    private func apart(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(max(1, a.count))
    }

    /// How far each pixel is from the next.
    private func contrast(_ picture: [UInt8]) -> Double {
        var total = 0
        for index in stride(from: 0, to: picture.count - 8, by: 4) { total += abs(Int(picture[index]) - Int(picture[index + 4])) }
        return Double(total) / Double(picture.count / 4)
    }

    /// At 100% and 65%: the stroke lies outside the photo, so the photo looks as it
    /// does without one.
    @Test(arguments: [1, 0.65] as [CGFloat])
    func atRestAPhotoWithAStrokeIsAsSharpAsWithout(_ zoom: CGFloat) async throws {
        let session = try session(), (canvas, window) = try canvas(session, zoom: zoom)
        defer { _ = window }
        let plain = try draw(canvas)
        session.setEffects(LayerEffects(stroke: StrokeEffect(size: 12)))
        canvas.synchronizeDisplay()
        let id = try #require(session.activeLayerID)
        try await wait("a picture with the stroke") { _ = try draw(canvas); return session.effectsPreviews.rendered(id) != nil }
        let soft = try draw(canvas)
        try await wait("a sharp picture") { _ = try draw(canvas); return session.effectsPreviews.sharpPixels > 0 }
        let sharp = try draw(canvas)
        #expect(contrast(soft) < contrast(plain) * 0.6, "the small copy blurs them")
        #expect(apart(sharp, plain) < 1, "\(contrast(plain)) without the stroke, \(contrast(sharp)) with")
        // And it stays.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try draw(canvas) == sharp)
    }

    /// Zoomed out to where the small copy has a pixel for each of the screen's, none is made.
    @Test func zoomedOutTheSmallCopyDoes() async throws {
        let session = try session(), (canvas, window) = try canvas(session, zoom: nil)
        defer { _ = window }
        session.setEffects(LayerEffects(stroke: StrokeEffect(size: 12)))
        for _ in 0..<60 { _ = try draw(canvas); try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.effectsPreviews.sharpPixels == 0 && session.effectsPreviews.shares.isEmpty)
        // Zooming in asks for it, and hiding the layer lets it go.
        session.zoom(to: 1)
        try await wait("a sharp picture") { _ = try draw(canvas); return session.effectsPreviews.sharpPixels > 0 }
        let id = try #require(session.activeLayerID)
        session.toggleLayerVisibility(id)
        _ = canvas.gpuFrame(size: canvas.bounds.size)
        #expect(session.effectsPreviews.sharpPixels == 0)
    }

    /// The first change lets the large copy and its texture go; every picture until the settings rest is a small one.
    @Test func whileTheSettingsChangeTheEffectsComeFromTheSmallCopy() async throws {
        let cache = EffectsPreviewCache(), renderer = try #require(GPUCanvasRenderer.shared), image = try stripes()
        var layer = ImageLayer(name: "Stripes", blankSize: CGSize(width: image.width, height: image.height)), landed = 0
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "Stripes")
        func shown(_ size: CGFloat) throws -> CGImage? {
            layer.effects = LayerEffects(stroke: StrokeEffect(size: size))
            cache.prepare(layers: [layer], visible: [layer.id], scale: 1)
            return cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil, sharpens: true) { landed += 1 }?.image
        }
        try await wait("a sharp picture") { (try shown(4)?.width ?? 0) > image.width }
        let sharp = try #require(try shown(4))
        #expect(renderer.cachedLevels(of: sharp) == [0], "in its texture before it shows")
        for step in 0..<30 {
            let picture = try #require(try shown(5 + CGFloat(step)))
            #expect(picture.width <= 1536 && cache.sharpPixels == 0)
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(renderer.cachedLevels(of: sharp).isEmpty)
        // Back at settings whose small copy is kept, nothing else asks for a redraw: it does by itself.
        try await wait("the last settings' picture") { (try shown(34)?.width ?? 0) > image.width }
        _ = try shown(33)
        let before = landed
        _ = try shown(34)
        try await wait("a sharp picture") { landed > before && cache.sharpPixels > 0 }
        layer.effects = nil
        _ = cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil, sharpens: true) {}
        #expect(cache.sharpPixels == 0)
    }

    /// What a stroke left on the canvas is at full size already: it stays until the sharp copy takes its place.
    @Test func aStrokesOwnEffectsStayUntilTheSharpOnes() async throws {
        let cache = EffectsPreviewCache(), image = try stripes(), before = try stripes(3100, 2100)
        var layer = ImageLayer(name: "Stripes", blankSize: CGSize(width: image.width, height: image.height))
        layer.asset = ImportedImage(image: image, thumbnail: image, name: "Stripes")
        layer.effects = LayerEffects(stroke: StrokeEffect(size: 4))
        cache.seed(layer.id, image: before, placement: layer.transform)
        var widths: [Int] = []
        try await wait("a sharp picture") {
            cache.prepare(layers: [layer], visible: [layer.id], scale: 1)
            let picture = try #require(cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil, sharpens: true) {})
            if widths.last != picture.image.width { widths.append(picture.image.width) }
            return cache.sharpPixels > 0 && picture.image !== before
        }
        #expect(widths.first == before.width && widths.count == 2 && widths[1] > image.width, "\(widths)")
        // With other settings it doesn't come back.
        cache.seed(layer.id, image: before, placement: layer.transform)
        _ = cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil, sharpens: true) {}
        layer.effects = LayerEffects(stroke: StrokeEffect(size: 9))
        var landed = false
        _ = cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil, sharpens: true) { landed = true }
        try await wait("the new settings' effects") { landed }
        #expect(cache.preview(for: layer, mask: nil, transform: layer.transform, maskPlacement: nil, sharpens: true, completion: {})?.image !== before)
    }

    /// However many photos have effects, their sharp copies together stay within one number of pixels. Worked out only:
    /// nothing is drawn.
    @Test func theSharpCopiesShareOneBudget() throws {
        let image = try #require(try BrushRaster.context(width: 6000, height: 4000, mask: false).makeImage()), cache = EffectsPreviewCache()
        func shares(_ count: Int, scale: CGFloat, canvases: Int = 1) -> [CGFloat] {
            let layers = (0..<count).map { index in
                var layer = ImageLayer(name: "\(index)", blankSize: CGSize(width: 6000, height: 4000))
                layer.asset = ImportedImage(image: image, thumbnail: image, name: "Photo")
                layer.effects = LayerEffects(stroke: StrokeEffect(size: 10))
                return layer
            }
            cache.prepare(layers: layers, visible: Set(layers.map(\.id)), scale: scale, canvases: canvases)
            return layers.compactMap { cache.shares[$0.id] }
        }
        let budget = CGFloat(EffectsPreviewCache.sharpBudget)
        #expect(shares(1, scale: 1).allSatisfy { $0 >= 24_000_000 }, "one is drawn at its own size")
        for count in [1, 3, 6, 20] {
            let made = shares(count, scale: 1), compared = shares(count, scale: 1, canvases: 2)
            #expect(made.count == count && made.reduce(0, +) <= budget * 1.001)
            #expect(compared.reduce(0, +) <= budget * 0.501, "each side of a comparison has half")
        }
        #expect(shares(1, scale: 0.5)[0] < 6_100_000, "zoomed out it needs fewer")
        #expect(shares(3, scale: 0.2).isEmpty && shares(3, scale: 0).isEmpty)
    }
}
