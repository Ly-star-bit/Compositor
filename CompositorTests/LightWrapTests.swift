import AppKit
import CoreImage
import Testing
@testable import Compositor

/// Filter › Light Wrap: the light of the layers beneath a cut-out on its edges.
@MainActor
struct LightWrapTests {
    private let width = 400, height = 300

    private func picture(_ draw: (CGContext) -> Void) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        draw(context)
        return try #require(context.makeImage())
    }
    private func fill(_ context: CGContext, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ rect: CGRect) {
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(rect)
    }
    /// Red light over the left half, black over the right.
    private func ground() throws -> CGImage {
        try picture {
            fill($0, 0, 0, 0, CGRect(x: 0, y: 0, width: width, height: height))
            fill($0, 1, 0.1, 0.1, CGRect(x: 0, y: 0, width: width / 2, height: height))
        }
    }
    /// A gray card in the middle of nothing, `down` to that row.
    private func card(down: Int = 240) throws -> CGImage {
        try picture { fill($0, 0.4, 0.4, 0.4, CGRect(x: 100, y: 60, width: 200, height: down - 60)) }
    }
    private func color(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let context = try BrushRaster.context(width: 1, height: 1, mask: false)
        BrushRaster.draw(image, in: CGRect(x: -x, y: -y, width: image.width, height: image.height), mask: false, context: context)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<4).map { Int(data[$0]) }
    }
    private func wrapped(_ layer: CGImage, over ground: CGImage, amount: Double = 50, mapping: CGAffineTransform = .identity,
                         shape: CGImage? = nil) throws -> CGImage {
        var settings = FilterSettings()
        settings.lightWrap.amount = amount
        var job = FilterJob(kind: .lightWrap, image: layer, settings: settings, scale: 1, selection: nil, mapping: mapping)
        let canvas = CGSize(width: ground.width, height: ground.height), shape = shape ?? layer
        job.backdrop = LightWrapBackdrop { .init(light: ground, shape: shape, canvas: canvas) }
        return try PixelFilter.run(job)
    }

    @Test func theLightBehindAnEdgeSpillsOntoIt() throws {
        let layer = try card(), after = try wrapped(layer, over: ground())
        let left = try color(after, 101, 150), right = try color(after, 298, 150), middle = try color(after, 200, 150)
        #expect(left[0] > 102 + 40 && left[0] > left[1] + 25, "red on the edge beside the light: \(left)")
        #expect(right.prefix(3).allSatisfy { abs($0 - 102) <= 2 }, "nothing beside the dark: \(right)")
        #expect(middle.prefix(3).allSatisfy { abs($0 - 102) <= 2 }, "nothing far inside: \(middle)")
        let further = try color(after, 108, 150)
        #expect(further[0] < left[0] && further[0] > 102, "it thins out inwards: \(further)")
        #expect(try color(after, 98, 150) == [0, 0, 0, 0], "and never leaves the layer")
        #expect(left[3] == 255)
    }

    /// A figure cut off by the picture's own edge has nothing behind it there.
    @Test func whereTheCanvasEndsThereIsNoLight() throws {
        let white = try picture { fill($0, 1, 1, 1, CGRect(x: 0, y: 0, width: width, height: height)) }
        let after = try wrapped(card(down: height), over: white)
        let foot = try color(after, 200, height - 1), top = try color(after, 200, 61)
        #expect(foot.prefix(3).allSatisfy { abs($0 - 102) <= 2 }, "along the canvas's edge: \(foot)")
        #expect(top[0] > 102 + 30, "the top: \(top)")
        // Down the side it's as strong at the foot as further up.
        let low = try color(after, 101, height - 2), high = try color(after, 101, 200)
        #expect(abs(low[0] - high[0]) <= 6, "the side, at the foot \(low) and above it \(high)")
    }

    /// The layer turned over, the light still falls on the side it comes from.
    @Test func theLayersPlaceIsFollowed() throws {
        var transform = LayerTransform(origin: .zero, size: CGSize(width: width, height: height))
        transform.flipX = true
        let mapping = BrushRaster.pixelToDocument(transform, width: width, height: height)
        let after = try wrapped(card(), over: ground(), mapping: mapping)
        #expect(try color(after, 298, 150)[0] > 102 + 40, "the layer's right is the canvas's left")
        #expect(try color(after, 101, 150)[0] <= 104)
        // On a canvas twice the size, the layer filling it, the light lies the same.
        let large = try BrushRaster.context(width: width * 2, height: height * 2, mask: false)
        BrushRaster.draw(try ground(), in: CGRect(x: 0, y: 0, width: width * 2, height: height * 2), mask: false, context: large)
        let shape = try BrushRaster.context(width: width * 2, height: height * 2, mask: false)
        BrushRaster.draw(try card(), in: CGRect(x: 0, y: 0, width: width * 2, height: height * 2), mask: false, context: shape)
        let twice = try wrapped(card(), over: try #require(large.makeImage()), mapping: CGAffineTransform(scaleX: 2, y: 2), shape: try #require(shape.makeImage()))
        let once = try wrapped(card(), over: ground())
        for x in [101, 104, 110] {
            let large = try color(twice, x, 150), small = try color(once, x, 150)
            #expect(abs(large[0] - small[0]) <= 4, "at \(x): \(large), \(small)")
        }
    }

    /// An HDR layer keeps what is brighter than white, on its edges and inside them.
    @Test func lightBrighterThanWhiteStays() throws {
        let context = try DeepLayer.context(width: width, height: height, hdr: true)
        context.setFillColor(CGColor(colorSpace: DeepLayer.hdrSpace, components: [1.8, 1.8, 1.8, 1])!)
        context.fill(CGRect(x: 100, y: 60, width: 200, height: 180))
        var settings = FilterSettings()
        settings.lightWrap.amount = 100
        var job = FilterJob(kind: .lightWrap, image: try #require(context.makeImage()), settings: settings, scale: 1, selection: nil, mapping: .identity)
        let light = try ground(), shape = try card(), canvas = CGSize(width: width, height: height)
        job.backdrop = LightWrapBackdrop { .init(light: light, shape: shape, canvas: canvas) }
        job.sixteenBit = true
        let out = try DeepLayer.context(width: width, height: height, hdr: true)
        BrushRaster.draw(try PixelFilter.run(job), in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: out)
        let values = try #require(out.data).assumingMemoryBound(to: Float16.self)
        for x in [102, 200, 297] {
            let value = Float(values[150 * out.bytesPerRow / 2 + x * 4])
            #expect(abs(value - 1.8) < 0.02, "at \(x): \(value)")
        }
    }

    private func session() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: width, height: height)
        let ground = try ground()
        session.insert(ImportedImage(image: ground, thumbnail: ground, name: "Ground"))
        return session
    }

    /// From the menu to OK, on a photo whose background its mask hides, as Remove Background leaves it: the light goes round
    /// what shows, and what's hidden keeps its colors.
    @Test func aMaskedLayerIsLitRoundWhatShows() async throws {
        let session = try session()
        let photo = try picture { fill($0, 0.4, 0.4, 0.4, CGRect(x: 0, y: 0, width: width, height: height)) }
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        let mask = try BrushRaster.context(width: width, height: height, mask: true)
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(CGRect(x: 100, y: 60, width: 200, height: 180))
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try #require(mask.makeImage())))
        session.beginFilter(.lightWrap)
        let edit = try #require(session.filterEdit)
        await edit.previewTask?.value
        #expect(edit.previewError == nil && edit.preparedPreview != nil)
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.brushError == nil)
        let after = try #require(session.activeLayer?.asset?.image)
        let lit = try color(after, 101, 150), hidden = try color(after, 40, 150)
        #expect(lit[0] > 102 + 40, "\(lit)")
        #expect(try color(after, 298, 150)[0] <= 104)
        #expect(hidden.prefix(3).allSatisfy { abs($0 - 102) <= 1 }, "under the mask: \(hidden)")
        #expect(session.activeLayer?.mask != nil)
        #expect(try color(try #require(session.document?.layers[0].asset?.image), 50, 150)[0] == 255, "the ground isn't touched")
        session.undo()
        #expect(try color(try #require(session.activeLayer?.asset?.image), 101, 150)[0] == 102)
    }

    @Test func withNothingBeneathItSaysSo() throws {
        let session = try session()
        session.beginFilter(.lightWrap)
        #expect(session.filterEdit == nil && session.brushError != nil)
        // A layer beneath that is hidden gives no light either.
        session.brushError = nil
        let layer = try card(), ground = try #require(session.activeLayerID)
        session.insert(ImportedImage(image: layer, thumbnail: layer, name: "Card"))
        session.toggleLayerVisibility(ground)
        session.beginFilter(.lightWrap)
        #expect(session.filterEdit == nil && session.brushError != nil)
    }
}
