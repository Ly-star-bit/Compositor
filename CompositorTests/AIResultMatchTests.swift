import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Larger AI pictures and results matched to what's around them, with a service of the tests' own.
@MainActor
struct AIResultMatchTests {
    /// A picture `width` × `height`: each pixel's red, green and blue from `value`.
    private func picture(_ width: Int, _ height: Int, _ value: (Int, Int) -> (Int, Int, Int)) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * context.bytesPerRow + x * 4, color = value(x, y)
            pixels[at] = UInt8(min(255, max(0, color.0))); pixels[at + 1] = UInt8(min(255, max(0, color.1)))
            pixels[at + 2] = UInt8(min(255, max(0, color.2))); pixels[at + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    private func mask(_ width: Int, _ height: Int, white: CGRect) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(white)
        return try #require(context.makeImage())
    }

    private func rgb(_ image: CGImage, _ x: Int, _ y: Int) throws -> [Int] {
        let context = try BrushRaster.copy(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<3).map { Int(data[y * context.bytesPerRow + x * 4 + $0]) }
    }

    private func red(_ image: CGImage, in area: CGRect) throws -> (mean: Double, spread: Double) {
        let context = try BrushRaster.copy(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var values: [Double] = []
        for y in Int(area.minY)..<Int(area.maxY) { for x in Int(area.minX)..<Int(area.maxX) {
            values.append(Double(data[y * context.bytesPerRow + x * 4]))
        } }
        let mean = values.reduce(0, +) / Double(values.count)
        return (mean, (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot())
    }

    /// Noise the same for the same pixel, spread `amount` either way.
    private func speck(_ x: Int, _ y: Int, _ amount: Int) -> Int {
        var value = UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663)
        value ^= value >> 13; value &*= 0x5BD1_E995; value ^= value >> 15
        return Int(value % UInt32(amount * 2 + 1)) - amount
    }

    @Test func theColorDriftAroundTheAreaIsTakenOutOfTheWholeResult() throws {
        let original = try picture(120, 90) { x, y in (60 + x, 70 + y, 100 + (x + y) / 4) }
        let inside = CGRect(x: 40, y: 30, width: 40, height: 30)
        // The service gives everything a cast, and puts something of its own in the area.
        let result = try picture(120, 90) { x, y in
            inside.contains(CGPoint(x: x, y: y)) ? (150 + 18, 120 - 12, 80 + 9) : (60 + x + 18, 70 + y - 12, 100 + (x + y) / 4 + 9)
        }
        let matched = try AIResultMatch.matched(result, to: original, mask: try mask(120, 90, white: inside))
        for point in [(5, 5), (100, 80), (20, 60)] {
            let off = zip(try rgb(matched, point.0, point.1), try rgb(original, point.0, point.1)).map { abs($0 - $1) }
            #expect(off.max()! <= 2, "\(point): \(off)")
        }
        let filled = try rgb(matched, 60, 45)
        #expect(zip(filled, [150, 120, 80]).allSatisfy { abs($0 - $1) <= 3 }, "\(filled)")
    }

    @Test func grainIsAddedOnlyWhereTheResultIsSmootherThanThePhoto() throws {
        let inside = CGRect(x: 60, y: 50, width: 80, height: 60)
        let shown = try mask(200, 160, white: inside)
        let grainy = try picture(200, 160) { x, y in let noise = speck(x, y, 10); return (128 + noise, 128 + noise, 128 + noise) }
        let smooth = try picture(200, 160) { x, y in
            let noise = inside.contains(CGPoint(x: x, y: y)) ? 0 : speck(x, y, 10)
            return (128 + noise, 128 + noise, 128 + noise)
        }
        let matched = try AIResultMatch.matched(smooth, to: grainy, mask: shown)
        let wanted = try red(grainy, in: inside), got = try red(matched, in: inside)
        #expect(abs(got.mean - 128) < 1.5)
        #expect(got.spread > wanted.spread * 0.6 && got.spread < wanted.spread * 1.5, "\(got.spread) for \(wanted.spread)")
        // Around it, the picture is as it was.
        #expect(try rgb(matched, 10, 10) == rgb(grainy, 10, 10))

        let clean = try picture(200, 160) { _, _ in (128, 128, 128) }
        #expect(try red(try AIResultMatch.matched(clean, to: clean, mask: shown), in: inside).spread == 0)
    }

    @Test func largerPicturesAreSentOnlyWhereTheServiceMakesUseOfThem() {
        func limit(_ kind: AIProviderKind, _ model: String? = nil, _ task: AIImageTask = .fill) -> AIImageLimit {
            var config = AIProviderConfig(kind: kind)
            if let model { config.model = model }
            return AIImageService.largestPicture(for: config, task: task)
        }
        #expect(limit(.openAI) == AIImageLimit(side: 3840, pixels: 8_294_400))
        #expect(limit(.openAI, "gpt-image-1.5") == .standard)
        #expect(limit(.gemini) == .standard)
        #expect(limit(.gemini, "gemini-3.1-flash-lite-image") == .standard)
        #expect(limit(.gemini, "gemini-3-pro-image") == AIImageLimit(side: 4096))
        #expect(limit(.stability) == AIImageLimit(side: 4096, pixels: 9_437_184))
        #expect(limit(.stability, nil, .expand) == AIImageLimit(side: 2000))
        #expect(limit(.fal) == AIImageLimit(side: 2048))
    }

    @Test func openAIIsNeverAskedForMorePixelsThanItMakes() {
        for (width, height) in [(3000, 2764), (3839, 2161), (2881, 2879), (3840, 2160)] {
            let size = AIImageService.openAISize(width: width, height: height, model: "gpt-image-2.6-sunburst")
            #expect(size.width * size.height <= 8_294_400 && size.width % 16 == 0 && size.height % 16 == 0, "\(size)")
        }
    }

    @Test func theTwoChoicesAreKept() {
        let defaults = HeldDefaults()
        let store = AIProviderStore(defaults: defaults)
        #expect(!store.sendsLargeImages && store.matchesResults)
        store.sendsLargeImages = true
        store.matchesResults = false
        let again = AIProviderStore(defaults: defaults)
        #expect(again.sendsLargeImages && !again.matchesResults)
    }

    /// Fills a selection on a large photo, with a service that answers with what it was sent, 20 levels brighter.
    private func fill(large: Bool, matching: Bool) async throws -> (sent: CGSize, photo: [Int], result: [Int]) {
        let photo = try picture(2400, 1800) { x, y in (60 + x / 30, 70 + y / 30, 120) }
        let session = EditorSession()
        session.createDocument(width: 2400, height: 1800)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 400, y: 300, width: 1600, height: 1200), transform: nil))
        let store = AIProviderStore(defaults: HeldDefaults())
        _ = store.add(.openAI)
        store.sendsLargeImages = large
        store.matchesResults = matching
        let sent = Sent()
        let generation = AIGeneration(providers: store) { request, _, _ in
            sent.note(CGSize(width: request.image.width, height: request.image.height))
            let context = try BrushRaster.copy(request.image)
            let data = context.data!.assumingMemoryBound(to: UInt8.self)
            for index in 0..<context.width * context.height {
                for channel in 0..<3 { data[index * 4 + channel] = UInt8(min(255, Int(data[index * 4 + channel]) + 20)) }
            }
            return [context.makeImage()!]
        }
        generation.start(.fill, prompt: "a boat", count: 1, expansion: AIEdges(top: 0, left: 0, bottom: 0, right: 0), session: session)
        await generation.running?.value
        #expect(generation.error == nil)
        let result = try #require(session.activeLayer?.asset?.image)
        #expect(result.width == 2400 && result.height == 1800)
        return (sent.size, try rgb(photo, 900, 600), try rgb(result, 900, 600))
    }

    @Test func aLargeAreaGoesAtItsOwnSizeOnlyWhenAskedFor() async throws {
        let usual = try await fill(large: false, matching: false)
        #expect(usual.sent == CGSize(width: 1536, height: 1152))
        #expect(zip(usual.result, usual.photo).allSatisfy { abs($0 - $1 - 20) <= 1 }, "\(usual.result)")
        let large = try await fill(large: true, matching: true)
        #expect(large.sent.width >= 2390 && large.sent.height >= 1792, "\(large.sent)")
        #expect(zip(large.result, large.photo).allSatisfy { abs($0 - $1) <= 2 }, "\(large.result) for \(large.photo)")
    }

    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var value = CGSize.zero
        var size: CGSize { lock.withLock { value } }
        func note(_ size: CGSize) { lock.withLock { value = size } }
    }
}
