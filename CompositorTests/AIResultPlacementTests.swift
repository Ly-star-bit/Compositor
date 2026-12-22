import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// An AI result put in after the canvas changed while it was made: it goes where the part of the picture it was made for
/// has gone, or says that it no longer fits.
@MainActor
struct AIResultPlacementTests {
    private static let width = 240, height = 160
    private static let region = CGRect(x: 100, y: 50, width: 60, height: 40)

    private func photo() throws -> CGImage {
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<Self.height { for x in 0..<Self.width {
            let at = y * context.bytesPerRow + x * 4
            pixels[at] = UInt8(x); pixels[at + 1] = UInt8(y); pixels[at + 2] = UInt8(128 + 60 * sin(Double(x) / 13) * cos(Double(y) / 9)); pixels[at + 3] = 255
        } }
        return try #require(context.makeImage())
    }

    private func session() throws -> EditorSession {
        let session = EditorSession(), photo = try photo()
        session.createDocument(width: Self.width, height: Self.height)
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        return session
    }

    private func gray(_ value: CGFloat, _ size: CGSize) throws -> CGImage {
        let context = try BrushRaster.context(width: Int(size.width), height: Int(size.height), mask: true)
        context.setFillColor(gray: value, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        return try #require(context.makeImage())
    }

    /// `image` with red, green and blue changed round, so it shows where it lies and which way up.
    private func recolored(_ image: CGImage) throws -> CGImage {
        let context = try BrushRaster.copy(image), pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<image.height { for x in 0..<image.width {
            let at = y * context.bytesPerRow + x * 4, red = pixels[at]
            pixels[at] = pixels[at + 1]; pixels[at + 1] = red
        } }
        return try #require(context.makeImage())
    }

    private func generation(_ session: EditorSession, results: Int = 1) throws -> AIGeneration {
        let generation = AIGeneration(), document = try #require(session.document)
        let job = AIJob(task: .fill, documentID: document.id, region: Self.region, mask: try gray(1, Self.region.size), canvas: nil,
                        sentFrom: document.size, place: document.place, anchor: session.activeLayerID, name: "Result")
        let result = try recolored(try #require(try photo().cropping(to: Self.region)))
        generation.offer(Array(repeating: result, count: results), for: job)
        return generation
    }

    private func bytes(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image), row = context.bytesPerRow
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).flatMap { y in (0..<image.width * 4).map { data[y * row + $0] } }
    }

    private func shown(_ session: EditorSession) throws -> CGImage {
        try SnapshotCompositor.composite(try #require(session.projectSnapshot()))
    }

    private func worst(_ a: CGImage, _ b: CGImage) throws -> Int {
        guard a.width == b.width, a.height == b.height else { return 255 }
        return zip(try bytes(a), try bytes(b)).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    private func crop(_ session: EditorSession, _ rect: CGRect) async {
        session.selectTool(.crop)
        session.cropRect = rect
        await session.commitCrop()
        session.selectTool(.move)
    }

    private func resize(_ session: EditorSession, _ width: Int, _ height: Int) async throws {
        session.applyImageSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()),
                                                                    to: ImageSizeOptions(width: width, height: height, resolution: 72)))
    }

    /// Changes to the canvas, by name, and how far off resampling may leave a pixel.
    static let changes = ["none": 0, "crop": 0, "clockwise": 0, "counterclockwise": 0, "horizontal": 0, "vertical": 0, "canvas size": 0,
                          "several": 0, "undone": 0, "image size": 3, "turned and resized": 3]

    private func change(_ session: EditorSession, _ name: String) async throws {
        switch name {
        case "crop": await crop(session, CGRect(x: 30, y: 20, width: 150, height: 100))
        case "clockwise": session.rotateCanvas(clockwise: true)
        case "counterclockwise": session.rotateCanvas(clockwise: false)
        case "horizontal": session.flipCanvas(horizontally: true)
        case "vertical": session.flipCanvas(horizontally: false)
        case "canvas size":
            let options = CanvasSizeOptions(width: 300, height: 170, anchor: 4)
            session.applyDocumentSize(try await CanvasResizer.shared.resize(try #require(session.projectSnapshot()), to: options), actionName: "Canvas Size")
        case "several":
            // Cuts through the result's area too.
            await crop(session, CGRect(x: 30, y: 20, width: 90, height: 100))
            session.rotateCanvas(clockwise: true)
            session.flipCanvas(horizontally: true)
        case "undone":
            session.rotateCanvas(clockwise: true)
            await crop(session, CGRect(x: 0, y: 0, width: 40, height: 40))
            session.undo()
            session.undo()
            session.flipCanvas(horizontally: false)
            session.undo()
            session.redo()
        case "image size": try await resize(session, 480, 320)
        case "turned and resized":
            session.rotateCanvas(clockwise: true)
            try await resize(session, 320, 480)
        default: break
        }
    }

    /// Put in after the change, the picture is what it is put in before it.
    @Test(arguments: Array(Self.changes.keys.sorted())) func goesWhereItsPartOfThePictureWent(_ name: String) async throws {
        let before = try session(), expected = try generation(before)
        await expected.choose(0, session: before)
        #expect(before.document?.layers.count == 2)
        try await change(before, name)

        let after = try session(), late = try generation(after)
        try await change(after, name)
        let changed = after.document
        await late.choose(0, session: after)
        #expect(late.error == nil && late.chosen == 0)
        #expect(after.document?.layers.count == 2)
        let off = try worst(try shown(after), try shown(before))
        #expect(off <= Self.changes[name]!, "\(name): \(off)")
        // Not just the picture alone.
        #expect(try worst(try shown(after), try SnapshotCompositor.composite(try #require({ () -> ProjectSnapshot? in
            let plain = after; plain.undo(); return plain.projectSnapshot() }()))) > 20)
        #expect(after.document == changed)
    }

    @Test func saysItNoLongerFits() async throws {
        // Its part of the picture cropped away.
        let cropped = try session(), away = try generation(cropped)
        await crop(cropped, CGRect(x: 0, y: 0, width: 90, height: 100))
        await away.choose(0, session: cropped)
        #expect(away.error != nil && away.chosen == nil && cropped.document?.layers.count == 1)
        cropped.undo()
        await away.choose(0, session: cropped)
        #expect(away.error == nil && away.chosen == 0 && cropped.document?.layers.last?.transform.origin == Self.region.origin)

        // Straightened.
        let upright = try session(), straight = try generation(upright, results: 2)
        let corners = [CGPoint(x: 20, y: 10), CGPoint(x: 220, y: 20), CGPoint(x: 200, y: 150), CGPoint(x: 30, y: 140)]
        await upright.commitPerspectiveCrop(corners)
        await straight.choose(0, session: upright)
        #expect(straight.error != nil && upright.document?.layers.count == 1)
        upright.undo()
        await straight.choose(0, session: upright)
        #expect(straight.error == nil && upright.document?.layers.count == 2)
        // Another in place of the one that was straightened with the picture.
        await upright.commitPerspectiveCrop(corners)
        let kept = upright.document
        await straight.choose(1, session: upright)
        #expect(straight.error != nil && upright.document == kept)

        // Read from disk again, all there is to go by is its size.
        let reread = try session(), old = try generation(reread)
        let place = try #require(reread.document?.place)
        await crop(reread, CGRect(x: 90, y: 40, width: 100, height: 100))
        reread.document?.place = CanvasPlace()
        #expect(reread.document?.place.move(since: place) == nil)
        await old.choose(0, session: reread)
        #expect(old.error != nil && reread.document?.layers.count == 1)
    }

    /// Another result in place of one that Image Size has drawn anew since, turned with the canvas before.
    @Test func anotherResultGoesTheSameWay() async throws {
        for turns in [false, true] {
            let session = try session(), generation = try generation(session, results: 2)
            await generation.choose(0, session: session)
            if turns { session.rotateCanvas(clockwise: true) }
            try await resize(session, turns ? 320 : 480, turns ? 480 : 320)
            let before = try shown(session)
            await generation.choose(1, session: session)
            #expect(generation.chosen == 1 && session.document?.layers.count == 2)
            let off = try worst(try shown(session), before)
            #expect(off <= 6, "turned \(turns): \(off)")
        }
    }

    /// Expand's result comes with a wider canvas: 40 more on the left, 20 at the bottom.
    private func expansion(_ session: EditorSession) throws -> AIGeneration {
        let grown = CGSize(width: 280, height: 180), document = try #require(session.document)
        let context = try BrushRaster.context(width: 280, height: 180, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(origin: .zero, size: grown))
        let red = try #require(context.makeImage())
        let border = try BrushRaster.context(width: 280, height: 180, mask: true)
        border.setFillColor(gray: 1, alpha: 1)
        border.fill(CGRect(origin: .zero, size: grown))
        border.setFillColor(gray: 0, alpha: 1)
        border.fill(CGRect(x: 40, y: 0, width: 240, height: 160))
        let generation = AIGeneration()
        generation.offer([red, red], for: AIJob(task: .expand, documentID: document.id, region: CGRect(origin: .zero, size: grown),
            mask: try #require(border.makeImage()), canvas: CanvasSizeOptions(width: 280, height: 180, contentOffset: CGPoint(x: 40, y: 0)),
            sentFrom: document.size, place: document.place, anchor: nil, name: "Result"))
        return generation
    }

    @Test(arguments: ["none", "clockwise", "counterclockwise", "horizontal", "vertical", "image size", "turned and resized"])
    func expandGrowsTheSidesItWasAskedFor(_ name: String) async throws {
        let before = try session(), first = try expansion(before)
        await first.choose(0, session: before)
        #expect(before.document?.size == CGSize(width: 280, height: 180))
        switch name {
        case "image size": try await resize(before, 560, 360)
        case "turned and resized":
            before.rotateCanvas(clockwise: true)
            try await resize(before, 360, 560)
        default: try await change(before, name)
        }
        let after = try session(), late = try expansion(after)
        try await change(after, name)
        await late.choose(0, session: after)
        #expect(late.error == nil && after.document?.size == before.document?.size, "\(name): \(String(describing: after.document?.size))")
        // Resampled, the photo's edge fades where it meets the border.
        if name.contains("size") {
            let a = try bytes(try shown(after)), b = try bytes(try shown(before))
            #expect(Double(zip(a, b).map { abs(Int($0) - Int($1)) }.reduce(0, +)) / Double(a.count) < 0.5, "\(name)")
        } else {
            #expect(try worst(try shown(after), try shown(before)) == 0, "\(name)")
        }
        // Its layer deleted and another chosen: the canvas has its border already.
        after.deleteActiveLayer()
        await late.choose(1, session: after)
        #expect(late.error == nil && after.document?.size == before.document?.size && after.document?.layers.count == 2)
    }

    @Test func expandSaysWhenTheEdgeItWasMadeForIsGone() async throws {
        let session = try session(), generation = try expansion(session)
        await crop(session, CGRect(x: 20, y: 0, width: 200, height: 160))
        await generation.choose(0, session: session)
        #expect(generation.error != nil && session.document?.size == CGSize(width: 200, height: 160) && session.document?.layers.count == 1)
        session.undo()
        await generation.choose(0, session: session)
        #expect(generation.error == nil && session.document?.size == CGSize(width: 280, height: 180))
    }
}
