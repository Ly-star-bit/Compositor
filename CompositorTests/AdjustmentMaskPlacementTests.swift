import AppKit
import CoreImage
import Testing
@testable import Compositor

/// An adjustment layer whose mask lies somewhere of its own: it changes the pixels under the mask, wherever the picture is
/// drawn, and nothing past it.
@MainActor
struct AdjustmentMaskPlacementTests {
    private static let width = 120, height = 90
    private static let place = LayerTransform(origin: CGPoint(x: 50, y: 20), size: CGSize(width: 40, height: 30))
    enum Drawn: CaseIterable { case export, sixteenBit, live, gpu, cpu }

    private static func mask(_ width: Int = 40, _ height: Int = 30, _ gray: (Int, Int) -> UInt8) throws -> LayerMask {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width { bytes[y * context.bytesPerRow + x] = gray(x, y) } }
        return LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
    }

    /// A gray page with an Invert layer over it, whose mask lies at `place`.
    private func session(_ mask: LayerMask, at place: LayerTransform? = Self.place) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        let page = try #require(context.makeImage())
        session.insert(ImportedImage(image: page, thumbnail: page, name: "Page"))
        session.addAdjustment(.invert)
        let index = try #require(session.document?.layers.indices.last)
        session.document?.layers[index].mask = mask
        session.document?.layers[index].mask?.placement = place
        session.document?.layers[index].mask?.isLinked = false
        return session
    }

    /// The document's red channel, 0–255, drawn one of the ways the app draws it, a pixel for a pixel.
    private func picture(_ session: EditorSession, _ drawn: Drawn) throws -> [Int] {
        let document = try #require(session.document), size = document.size
        let context = try BrushRaster.context(width: document.width, height: document.height, mask: false)
        let page = CGRect(origin: .zero, size: size)
        switch drawn {
        case .export, .sixteenBit:
            BrushRaster.draw(try SnapshotCompositor.composite(try #require(session.projectSnapshot()), sixteenBit: drawn == .sixteenBit),
                             in: page, mask: false, context: context)
        case .live: session.drawLiveComposite(document, in: context)
        case .gpu, .cpu:
            let canvas = CanvasView(session: session)
            canvas.frame = CGRect(x: 0, y: 0, width: size.width + 40, height: size.height + 40)
            let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = canvas
            session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: size)
            session.zoom(to: 1)
            canvas.synchronizeDisplay()
            let shot: CGImage
            if drawn == .gpu {
                let renderer = try #require(GPUCanvasRenderer.shared), frame = try #require(canvas.gpuFrame(size: canvas.bounds.size))
                // The frame's y runs down, as the canvas's does; an image is made with it running up.
                let upright = frame.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.bounds.height))
                shot = try #require(renderer.context.createCGImage(upright, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space))
            } else {
                canvas.allowsGPU = false
                // Without the handles, which lie over it.
                canvas.subviews.forEach { $0.isHidden = true }
                let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.bounds.width), pixelsHigh: Int(canvas.bounds.height),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
                    .retagging(with: .sRGB))
                canvas.cacheDisplay(in: canvas.bounds, to: rep)
                shot = try #require(rep.cgImage)
            }
            BrushRaster.draw(shot, in: CGRect(x: -20, y: -20, width: shot.width, height: shot.height), mask: false, context: context)
        }
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return (0..<document.width * document.height).map { Int(bytes[$0 * 4]) }
    }

    /// The largest difference between two pictures of the page, but for its outermost pixels, which the canvas draws a line over.
    private func worst(_ a: [Int], _ b: [Int]) -> Int {
        guard a.count == b.count else { return 999 }
        return a.indices.map { index in
            let x = index % Self.width, y = index / Self.width
            return x < 2 || y < 2 || x >= Self.width - 2 || y >= Self.height - 2 ? 0 : abs(a[index] - b[index])
        }.max() ?? 0
    }

    private func reopened(_ session: EditorSession) async throws -> EditorSession {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: url) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let other = EditorSession()
        other.installProject(try await ProjectStore.shared.load(from: url), from: url)
        return other
    }

    @Test(arguments: Drawn.allCases) func theAdjustmentShowsUnderItsMaskAndNowhereElse(_ drawn: Drawn) async throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let made = try session(try Self.mask { x, _ in x < 20 ? 255 : 128 }), loaded = try await reopened(made)
        for session in [made, loaded] {
            let pixels = try picture(session, drawn)
            for y in 2..<Self.height - 2 { for x in 2..<Self.width - 2 {
                let value = pixels[y * Self.width + x]
                // Whole pixels, but for a soft one where the mask's halves meet.
                let expected = !(50..<90).contains(x) || !(20..<50).contains(y) ? 51 : x < 69 ? 204 : x > 71 ? 128 : value
                #expect(abs(value - expected) <= 2, "\(drawn) at \(x), \(y): \(value), not \(expected)")
                guard abs(value - expected) <= 2 else { return }
            } }
        }
    }

    /// Turned, stretched and past the page's edge, on every canvas alike, in strips as whole, and as a mask covering the
    /// page that holds the same.
    @Test func aTurnedMaskIsDrawnAlikeEverywhere() throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let place = LayerTransform(origin: CGPoint(x: 62, y: 38), size: CGSize(width: 70, height: 34), rotation: 24)
        let mask = try Self.mask { x, y in UInt8(max(0, 255 - Int(hypot(Double(x) - 20, (Double(y) - 15) * 1.3) * 14))) }
        let session = try session(mask, at: place)
        let export = try picture(session, .export)
        #expect(export.max() == 204 && export.first == 51)
        for drawn in Drawn.allCases {
            let off = worst(export, try picture(session, drawn))
            // Two ways of resampling a turned mask apart.
            #expect(off <= 8, "\(drawn): \(off)")
        }
        let snapshot = try #require(session.projectSnapshot())
        func bytes(_ strips: Int) throws -> Data { try #require(try SnapshotCompositor.composite(snapshot, strips: strips).dataProvider?.data) as Data }
        #expect(try bytes(5) == bytes(1))
        let page = LayerTransform(origin: .zero, size: CGSize(width: Self.width, height: Self.height))
        let whole = try #require(LayerMask(asset: mask.asset, placement: place).clipImage(placement: place, over: page, width: Self.width, height: Self.height))
        let covering = try self.session(LayerMask(asset: try LayerMask.asset(from: whole)), at: nil)
        let off = worst(export, try picture(covering, .export))
        #expect(off <= 8, "\(off)")
    }

    /// Painted, the canvas shows during the stroke what the stroke leaves: inside the mask, and past its edge, where the mask
    /// grows to hold the paint and nothing else comes to show.
    @Test(arguments: [false, true]) func paintingShowsWhatItLeaves(white: Bool) throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        for drawn in [Drawn.gpu, .cpu] {
            let session = try session(try Self.mask { _, _ in white ? 255 : 0 })
            session.isMaskSelected = true
            session.maskPaintWhite = !white
            session.selectTool(.brush)
            session.brushSettings = BrushSettings(diameter: 12, hardness: 1, red: 0, green: 0, blue: 0)
            #expect(session.canPaint)
            session.beginBrush(at: CGPoint(x: 60, y: 30))
            session.continueBrush(at: CGPoint(x: 80, y: 50))
            session.continueBrush(at: CGPoint(x: 100, y: 70))
            let during = try picture(session, drawn)
            #expect(session.finishBrushImmediately() && session.brushError == nil)
            let after = try picture(session, drawn), export = try picture(session, .export)
            #expect(worst(during, after) <= 3, "\(drawn), \(white ? "white" : "black"): \(worst(during, after))")
            #expect(worst(export, after) <= 3)
            for (x, y, inverted) in [(60, 30, !white), (80, 25, white), (100, 70, !white), (10, 10, false), (100, 30, false)] {
                #expect(abs(after[y * Self.width + x] - (inverted ? 204 : 51)) <= 3, "at \(x), \(y)")
            }
        }
    }

    enum Kind: CaseIterable { case plain, placed, unlinked }

    /// An adjustment moved along with its photo, or by itself, shows under its mask where the transform has it, before it is
    /// applied as after: a plain mask and a linked one of its own place go along, an unlinked one stays.
    @Test(arguments: Kind.allCases, [true, false]) func aTransformInProgressShows(_ kind: Kind, withThePhoto: Bool) throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        // Off its middle, so a turn shows too, and black at its edges.
        let session = try session(try Self.mask { x, y in UInt8(max(0, 255 - Int(hypot(Double(x) - 14, (Double(y) - 12) * 1.3) * 20))) },
                                  at: kind == .plain ? nil : Self.place)
        session.document?.layers[1].mask?.isLinked = kind != .unlinked
        if kind == .plain { session.document?.layers[1].transform = Self.place }
        // The photo lies on the page, under the adjustment.
        let context = try BrushRaster.context(width: 60, height: 60, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.4, green: 0.4, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 60))
        let square = try #require(context.makeImage())
        var photo = ImageLayer(name: "Photo", blankSize: CGSize(width: 60, height: 60))
        photo.asset = ImportedImage(image: square, thumbnail: square, name: "Photo")
        photo.transform = LayerTransform(origin: CGPoint(x: 40, y: 12), size: CGSize(width: 60, height: 60))
        session.document?.layers.insert(photo, at: 1)
        let adjustment = try #require(session.document?.layers[2])
        let still = try picture(session, .live)
        let box = withThePhoto ? photo.transform : adjustment.transform
        var draft = box
        draft.origin.x += 13; draft.origin.y -= 8
        draft.size = CGSize(width: box.size.width * 0.9, height: box.size.height * 0.9)
        draft.rotation = 17
        session.transformEdit = TransformEdit(layerID: withThePhoto ? photo.id : adjustment.id, draft: draft, persistent: true,
            group: withThePhoto ? TransformGroup(box: box, originals: [photo.id: photo.transform, adjustment.id: adjustment.transform]) : nil)
        func shown() throws -> [[Int]] {
            let snapshot = try #require(session.shownSnapshot())
            let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
            BrushRaster.draw(try SnapshotCompositor.composite(snapshot), in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), mask: false, context: context)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return [try picture(session, .live), try picture(session, .gpu), try picture(session, .cpu), (0..<Self.width * Self.height).map { Int(bytes[$0 * 4]) }]
        }
        let during = try shown()
        #expect((worst(during[0], still) > 40) == (withThePhoto || kind != .unlinked), "the transform shows")
        #expect(worst(during[0], during[1]) <= 12 && worst(during[0], during[2]) <= 12, "\(worst(during[0], during[1])), \(worst(during[0], during[2]))")
        #expect(during[0] == during[3], "composited away from the canvas as on it")
        session.commitTransform()
        let after = try shown()
        for (index, name) in ["live", "gpu", "cpu", "snapshot"].enumerated() {
            let off = worst(during[index], after[index])
            #expect(off == 0, "\(name), before and after it is applied: \(off)")
        }
        #expect(worst(during[0], try picture(session, .export)) == 0)
    }

    /// Whatever bakes a mask or carries it to a new canvas keeps the picture.
    @Test func thePictureSurvivesCanvasChangesAndMerging() async throws {
        let mask = try Self.mask { _, _ in 255 }
        let before = try picture(try session(mask), .export)
        func at(_ x: Int, _ y: Int, _ pixels: [Int], width: Int) -> Int { pixels[y * width + x] }

        let resized = try session(mask)
        resized.applyImageSize(try await ImageResizer.shared.resize(try #require(resized.projectSnapshot()),
            to: ImageSizeOptions(width: 240, height: 180, resolution: 72)))
        let double = try picture(resized, .export)
        #expect([(98, 60), (182, 60), (140, 38), (140, 102)].allSatisfy { at($0.0, $0.1, double, width: 240) == 51 })
        #expect([(102, 42), (178, 98)].allSatisfy { abs(at($0.0, $0.1, double, width: 240) - 204) <= 2 })

        let grown = try session(mask)
        grown.applyDocumentSize(try await CanvasResizer.shared.resize(try #require(grown.projectSnapshot()),
            to: CanvasSizeOptions(width: 140, height: 100, contentOffset: CGPoint(x: 15, y: 5))), actionName: "Canvas Size")
        let wider = try picture(grown, .export)
        for y in 0..<Self.height { for x in 0..<Self.width { #expect(at(x + 15, y + 5, wider, width: 140) == before[y * Self.width + x]) } }

        let turned = try session(mask)
        turned.rotateCanvas(clockwise: true)
        let quarter = try picture(turned, .export)
        let same = (0..<Self.height).allSatisfy { y in (0..<Self.width).allSatisfy { x in
            abs(at(Self.height - 1 - y, x, quarter, width: Self.height) - before[y * Self.width + x]) <= 2 } }
        #expect(same, "turned")

        // Taken in perspective by the page's own corners, but for a sliver: a white mask doesn't spill past its edge.
        let cropped = try session(mask)
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 119, y: 0), CGPoint(x: 119, y: 90), CGPoint(x: 0, y: 90)]
        cropped.applyDocumentSize(try PerspectiveCrop.crop(try #require(cropped.projectSnapshot()), corners: corners), actionName: "Perspective Crop")
        let upright = try picture(cropped, .export)
        #expect([(5, 5), (45, 30), (95, 30), (70, 15), (70, 55)].allSatisfy { at($0.0, $0.1, upright, width: 119) == 51 })
        #expect([(54, 24), (85, 45)].allSatisfy { abs(at($0.0, $0.1, upright, width: 119) - 204) <= 2 })

        let merged = try session(mask)
        await merged.mergeLayers()
        #expect(merged.document?.layers.count == 1)
        #expect(worst(before, try picture(merged, .export)) == 0)
    }
}
