import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// Generate clicked again in the AI panel, with a service of the tests' own: the same thing asked for again is made from
/// what it was made from before and goes in the last result's place; anything else is made from what shows.
@MainActor
struct AIRetryTests {
    private static let width = 240, height = 160
    private nonisolated static let sides = AIEdges(top: 0, left: 40, bottom: 20, right: 0)

    /// Answers each run with plain pictures, a different gray for every run and result, and keeps what it was sent.
    @MainActor private final class Service {
        private(set) var sent: [CGImage] = []
        var failure: Error?
        /// Done while the service works.
        var meanwhile: (() async throws -> Void)?

        func answer(_ request: AIImageRequest) async throws -> [CGImage] {
            sent.append(request.image)
            try await meanwhile?()
            if let failure { throw failure }
            return try (0..<request.count).map { index in
                let context = try BrushRaster.context(width: request.image.width, height: request.image.height, mask: false)
                let gray = CGFloat(Self.gray(run: sent.count, index)) / 255
                context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
                return try #require(context.makeImage())
            }
        }

        static func gray(run: Int, _ index: Int) -> Int { run * 40 + index * 10 }
    }

    private func session() throws -> EditorSession {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let at = y * context.bytesPerRow + x * 4
            pixels[at] = UInt8(x); pixels[at + 1] = UInt8(y); pixels[at + 2] = 200; pixels[at + 3] = 255
        } }
        let photo = try #require(context.makeImage()), session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        select(session, CGRect(x: 90, y: 50, width: 60, height: 40))
        return session
    }

    private func select(_ session: EditorSession, _ rect: CGRect) {
        session.document?.selection = DocumentSelection(path: CGPath(rect: rect, transform: nil))
    }

    private func generation(_ service: Service) -> AIGeneration {
        let store = AIProviderStore(defaults: HeldDefaults())
        _ = store.add(.comfyUI)
        // The grays the service sends are looked for as they are, not matched to the photo round them.
        store.matchesResults = false
        return AIGeneration(providers: store) { request, _, _ in try await service.answer(request) }
    }

    private func run(_ generation: AIGeneration, _ session: EditorSession, _ task: AIImageTask = .fill, sides: AIEdges = Self.sides) async {
        generation.start(task, prompt: "a boat", count: 2, expansion: sides, session: session)
        await generation.running?.value
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image), row = context.bytesPerRow
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).flatMap { y in (0..<image.width * 4).map { data[y * row + $0] } }
    }

    /// The gray of the active layer, a result.
    private func gray(_ session: EditorSession) throws -> Int {
        Int(try bytes(try #require(session.activeLayer?.asset?.image))[0])
    }

    @Test func theSameAgainReplacesTheLastResult() async throws {
        let service = Service(), generation = generation(service), session = try session()
        await run(generation, session)
        #expect(generation.error == nil && session.document?.layers.count == 2)
        let layer = session.activeLayerID, first = session.document
        #expect(try gray(session) == Service.gray(run: 1, 0))

        await run(generation, session)
        #expect(try bytes(service.sent[1]) == bytes(service.sent[0]), "the last result was sent")
        #expect(session.document?.layers.count == 2 && session.activeLayerID == layer && generation.chosen == 0)
        #expect(try gray(session) == Service.gray(run: 2, 0))

        // One step back is the last result; asked for again from there, or another picked, it is replaced all the same.
        session.undo()
        #expect(session.document == first)
        await run(generation, session)
        #expect(try bytes(service.sent[2]) == bytes(service.sent[0]))
        #expect(session.document?.layers.count == 2 && session.activeLayerID == layer)
        await generation.choose(1, session: session)
        #expect(try gray(session) == Service.gray(run: 3, 1))
        await run(generation, session)
        #expect(try bytes(service.sent[3]) == bytes(service.sent[0]))
        #expect(session.document?.layers.count == 2)
        #expect(try gray(session) == Service.gray(run: 4, 0))
    }

    @Test(arguments: ["task", "selection", "photo clicked", "painted", "hidden"]) func anythingElseIsANextStep(_ change: String) async throws {
        let service = Service(), generation = generation(service), session = try session()
        await run(generation, session)
        let result = try #require(session.activeLayer)
        switch change {
        case "selection": select(session, CGRect(x: 80, y: 40, width: 80, height: 60))
        case "photo clicked": session.selectLayer(session.document?.layers.first?.id)
        case "painted":
            session.beginEdit("Paint")
            let index = try #require(session.document?.layers.firstIndex { $0.id == result.id })
            let context = try BrushRaster.copy(try #require(result.asset?.image))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 100, y: 60, width: 20, height: 20))
            let painted = try #require(context.makeImage())
            session.document?.layers[index].asset = ImportedImage(image: painted, thumbnail: painted, name: result.name)
            session.endEdit()
        case "hidden": session.document?.layers[1].isVisible = false
        default: break
        }
        let worked = session.document?.layers.first { $0.id == result.id }
        await run(generation, session, change == "task" ? .remove : .fill)
        #expect(session.document?.layers.count == 3 && session.activeLayerID != result.id)
        #expect(session.document?.layers.first { $0.id == result.id } == worked, "the first result was touched")
        // Made from what shows under the layer it goes over.
        let same = try bytes(service.sent[1]) == bytes(service.sent[0])
        #expect(same == ["photo clicked", "hidden"].contains(change))
    }

    @Test func expandAgainDoesNotGrowTheCanvasTwice() async throws {
        let service = Service(), generation = generation(service), session = try session()
        let grown = CGSize(width: 280, height: 180)
        await run(generation, session, .expand)
        #expect(generation.error == nil && session.document?.size == grown && session.document?.layers.count == 2)
        let first = session.document, layer = session.activeLayerID

        await run(generation, session, .expand)
        #expect(session.document?.size == grown && session.document?.layers.count == 2 && session.activeLayerID == layer)
        #expect(try bytes(service.sent[1]) == bytes(service.sent[0]))
        #expect(try gray(session) == Service.gray(run: 2, 0))
        #expect(session.activeLayer?.transform == first?.layers.last?.transform)
        session.undo()
        #expect(session.document == first)

        // Taken back altogether, it starts over.
        session.undo()
        #expect(session.document?.size == CGSize(width: Self.width, height: Self.height))
        await run(generation, session, .expand)
        #expect(session.document?.size == grown && session.document?.layers.count == 2)
        // Other sides are more of the picture as it is now.
        await run(generation, session, .expand, sides: AIEdges(top: 0, left: 0, bottom: 0, right: 30))
        #expect(session.document?.size == CGSize(width: 310, height: 180) && session.document?.layers.count == 3)
    }

    @Test func aRunThatFailsOrIsStoppedLeavesTheLastResults() async throws {
        let service = Service(), generation = generation(service), session = try session()
        await run(generation, session)
        let layer = session.activeLayerID, results = generation.candidates.map(ObjectIdentifier.init), before = session.document
        func isAsItWas() -> Bool {
            generation.candidates.map(ObjectIdentifier.init) == results && generation.thumbnails.count == 2 && generation.chosen == 0
        }

        var keptMeanwhile = false
        service.meanwhile = { keptMeanwhile = isAsItWas() }
        service.failure = AIImageError(errorDescription: "Busy")
        await run(generation, session)
        #expect(keptMeanwhile && generation.error == "Busy" && isAsItWas() && session.document == before)

        service.meanwhile = {
            generation.stop()
            try await Task.sleep(for: .seconds(20))
        }
        await run(generation, session)
        #expect(!generation.isRunning && generation.error == nil && isAsItWas() && session.document == before)

        // Another of them still goes in the same layer, and the next run is still the same thing again.
        await generation.choose(1, session: session)
        #expect(session.document?.layers.count == 2 && session.activeLayerID == layer)
        #expect(try gray(session) == Service.gray(run: 1, 1))
        service.meanwhile = nil
        service.failure = nil
        await run(generation, session)
        #expect(session.document?.layers.count == 2 && session.activeLayerID == layer && generation.chosen == 0)
        #expect(try bytes(try #require(service.sent.last)) == bytes(service.sent[0]))
    }

    /// The last result changed while the next was being made: that work isn't thrown away.
    /// Worked on, then shown with another result in it, it is still worked on.
    @Test func aResultWorkedOnIsKeptThroughAnotherChoice() async throws {
        let service = Service(), generation = generation(service), session = try session()
        await run(generation, session)
        session.beginEdit("Move")
        session.document?.layers[1].transform.origin.x += 7
        session.endEdit()
        await generation.choose(1, session: session)
        let worked = session.document?.layers[1]
        await run(generation, session)
        #expect(session.document?.layers.count == 3 && session.document?.layers[1] == worked)
    }

    /// One of the last results can't be put in anew while others are on their way: it would lie over them.
    @Test func anOldResultIsntPutOverTheNewOnes() async throws {
        let service = Service(), generation = generation(service), session = try session()
        await run(generation, session)
        session.undo()
        service.meanwhile = { await generation.choose(1, session: session) }
        await run(generation, session)
        #expect(session.document?.layers.count == 2)
        #expect(try gray(session) == Service.gray(run: 2, 0))
    }

    @Test func aResultWorkedOnMeanwhileIsKept() async throws {
        let service = Service(), generation = generation(service), session = try session()
        await run(generation, session)
        let layer = try #require(session.activeLayerID)
        service.meanwhile = { session.document?.layers[1].opacity = 0.5 }
        await run(generation, session)
        #expect(session.document?.layers.count == 3)
        #expect(session.document?.layers[1].id == layer && session.document?.layers[1].opacity == 0.5)
        #expect(session.document?.layers.last?.id == session.activeLayerID)
        #expect(try gray(session) == Service.gray(run: 2, 0))
    }
}
