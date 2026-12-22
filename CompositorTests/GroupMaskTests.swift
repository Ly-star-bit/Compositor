import AppKit
import CoreImage
import Testing
@testable import Compositor

/// Adjustment layers with a mask go along when their folder, or a selection they are in, is moved in any way; without one,
/// or with one that has nothing to tell apart, they cover the canvas and stay.
@MainActor
struct GroupMaskTests {
    private static let width = 240, height = 160
    private static let place = LayerTransform(origin: CGPoint(x: 40, y: 30), size: CGSize(width: 120, height: 80))
    private static let canvas = LayerTransform(origin: .zero, size: CGSize(width: width, height: height))
    enum Move: CaseIterable { case drag, nudge, sizeAndTurn, align, flip, duplicate }
    enum Drawn: CaseIterable { case live, gpu, cpu, snapshot }

    private static func image(_ width: Int, _ height: Int, mask: Bool = false, _ tone: (Int, Int) -> Int) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: mask)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let value = UInt8(min(255, max(0, tone(x, y)))), at = y * context.bytesPerRow + x * (mask ? 1 : 4)
            bytes[at] = value
            if !mask { bytes[at + 1] = value; bytes[at + 2] = value; bytes[at + 3] = 255 }
        } }
        return try #require(context.makeImage())
    }
    private static func mask(_ width: Int, _ height: Int, _ tone: (Int, Int) -> Int) throws -> LayerMask {
        LayerMask(asset: try LayerMask.asset(from: try image(width, height, mask: true, tone)))
    }
    /// A soft spot, off the middle, on black.
    private static func spot(_ width: Int, _ height: Int) throws -> LayerMask {
        try mask(width, height) { x, y in 300 - Int(hypot((Double(x) / Double(width) - 0.4) * 120, (Double(y) / Double(height) - 0.4) * 80) * 20) }
    }
    /// All white but for a hole, as when one is painted out of a mask that reveals all.
    private static func hole() throws -> LayerMask {
        try mask(width, height) { x, y in Int(hypot(Double(x) - 90, Double(y) - 60) * 14) - 160 }
    }

    /// A gray page, and over it a folder with a photo and an Invert layer; `selecting` says what is selected.
    private struct Made { let session: EditorSession, photo: UUID, adjustment: UUID, folder: UUID, outer: UUID }
    enum Selecting: CaseIterable { case folder, folderAbove, both }
    private func made(_ mask: LayerMask?, over transform: LayerTransform = canvas, selecting: Selecting = .folder) throws -> Made {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        session.viewport.resize(to: CGSize(width: Self.width + 40, height: Self.height + 40), backingScale: 1, documentSize: session.document?.size)
        func pixels(_ name: String, _ image: CGImage, at place: LayerTransform) -> ImageLayer {
            var layer = ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: name), origin: .zero)
            layer.transform = place
            return layer
        }
        func folder(_ name: String) -> ImageLayer {
            var layer = ImageLayer(name: name, blankSize: Self.canvas.size)
            layer.isGroup = true
            return layer
        }
        let page = pixels("Page", try Self.image(Self.width, Self.height) { _, _ in 60 }, at: Self.canvas)
        var photo = pixels("Photo", try Self.image(120, 80) { x, y in 90 + (x + y) / 4 }, at: Self.place)
        let outer = folder("Outer")
        var inner = folder("Inner"), adjustment = ImageLayer(name: "Invert", blankSize: Self.canvas.size)
        inner.parentID = outer.id
        photo.parentID = selecting == .folderAbove ? outer.id : selecting == .folder ? inner.id : nil
        if selecting == .both { inner.parentID = nil }
        adjustment.adjustment = LayerAdjustment(kind: .invert)
        adjustment.transform = transform
        adjustment.mask = mask
        adjustment.parentID = inner.id
        session.document?.layers = selecting == .both ? [page, photo, inner, adjustment] : [page, outer, inner, photo, adjustment]
        switch selecting {
        case .folder: session.selectLayers([inner.id], primary: inner.id)
        case .folderAbove: session.selectLayers([outer.id], primary: outer.id)
        case .both: session.selectLayers([photo.id, inner.id], primary: photo.id)
        }
        return Made(session: session, photo: photo.id, adjustment: adjustment.id, folder: inner.id, outer: outer.id)
    }

    private func perform(_ move: Move, _ session: EditorSession) {
        switch move {
        case .drag:
            session.beginTransform(persistent: false)
            if var draft = session.transformEdit?.draft { draft.origin.x += 31; draft.origin.y += 17; session.previewTransform(draft) }
            session.commitTransform()
        case .nudge: session.nudgeLayer(dx: 10, dy: -10)
        case .sizeAndTurn:
            session.beginTransform()
            if var draft = session.transformEdit?.draft { draft.origin.x += 12; draft.size.width *= 0.8; draft.size.height *= 0.8; draft.rotation = 20; session.previewTransform(draft) }
            session.commitTransform()
        case .align: session.alignLayers(.right)
        case .flip: session.flipLayers(horizontally: true)
        case .duplicate: session.duplicateAndNudgeLayer(dx: 31, dy: 17)
        }
    }

    /// The document's red channel, drawn one of the ways the app draws it, as it shows now.
    private func picture(_ session: EditorSession, _ drawn: Drawn) throws -> [Int] {
        let document = try #require(session.document), size = document.size, page = CGRect(origin: .zero, size: size)
        let context = try BrushRaster.context(width: document.width, height: document.height, mask: false)
        switch drawn {
        case .live: session.drawLiveComposite(document, in: context)
        case .snapshot: BrushRaster.draw(try SnapshotCompositor.composite(try #require(session.shownSnapshot())), in: page, mask: false, context: context)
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
                let upright = frame.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.bounds.height))
                shot = try #require(renderer.context.createCGImage(upright, from: canvas.bounds, format: .RGBA8, colorSpace: renderer.space))
            } else {
                canvas.allowsGPU = false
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
    /// The largest difference but for the outermost pixels, which the canvas draws a line over.
    private func worst(_ a: [Int], _ b: [Int], where counts: (Int, Int) -> Bool = { _, _ in true }) -> Int {
        guard a.count == b.count else { return 999 }
        return a.indices.map { index in
            let x = index % Self.width, y = index / Self.width
            return x < 2 || y < 2 || x >= Self.width - 2 || y >= Self.height - 2 || !counts(x, y) ? 0 : abs(a[index] - b[index])
        }.max() ?? 0
    }

    /// The document of `session` with the adjustment worked into the photo and the page beforehand.
    private func merged(_ session: EditorSession, selecting: Selecting = .folder) throws -> EditorSession {
        let whole = try picture(session, .live), flat = try made(nil, selecting: selecting)
        func put(_ image: CGImage, _ index: Int?) throws {
            let index = try #require(index)
            flat.session.document?.layers[index].asset = ImportedImage(image: image, thumbnail: image, name: "Merged")
        }
        try put(try Self.image(120, 80) { x, y in whole[(y + 30) * Self.width + x + 40] }, flat.session.document?.layers.firstIndex { $0.id == flat.photo })
        // The page is one tone, the adjustment's or its own.
        try put(try Self.image(Self.width, Self.height) { _, _ in whole[4 * Self.width + 4] }, 0)
        flat.session.document?.layers.removeAll { $0.adjustment != nil }
        return flat.session
    }

    /// The same group merged into one picture beforehand, moved the same way: every tool comes to the same document.
    @Test(arguments: Move.allCases, Selecting.allCases) func aMaskedAdjustmentGoesWithItsFolder(_ move: Move, _ selecting: Selecting) throws {
        for over in [Self.canvas, Self.place] {
            let made = try made(try Self.spot(over.size == Self.canvas.size ? 240 : 60, over.size == Self.canvas.size ? 160 : 40), over: over, selecting: selecting)
            let session = made.session
            let flat = try merged(session, selecting: selecting), still = try picture(session, .live)
            #expect(worst(still, try picture(flat, .live)) <= 1)
            let before = session.document
            perform(move, session)
            perform(move, flat)
            let after = try picture(session, .live)
            #expect(worst(after, still) > 20, "it moved")
            // Turned, the picture and the mask are resampled apart.
            let off = worst(after, try picture(flat, .live))
            #expect(off <= (move == .sizeAndTurn ? 14 : 2), "\(move) \(selecting): \(off)")
            // One step takes it all back.
            session.undo()
            #expect(session.document?.layers == before?.layers)
        }
    }

    /// What stays: no mask, one that is the same all over, and one that isn't linked.
    @Test(arguments: Move.allCases) func theOthersStay(_ move: Move) throws {
        var unlinked = try Self.spot(240, 160)
        unlinked.isLinked = false
        for mask in [nil, LayerMask.solid(revealing: true), unlinked] {
            let made = try made(mask), before = try #require(made.session.document?.layers.first { $0.id == made.adjustment })
            perform(move, made.session)
            #expect(made.session.document?.layers.first { $0.id == made.adjustment } == before)
        }
    }

    /// A mask over the canvas with a hole in it: the hole goes along, and the rest still covers the canvas, before the move is
    /// applied as after. A nudge more finds the room made by the first.
    @Test(arguments: [Move.drag, .nudge, .sizeAndTurn, .flip]) func theCanvasStaysCovered(_ move: Move) throws {
        let made = try made(try Self.hole()), session = made.session
        func page(_ pixels: [Int]) -> Int { pixels.indices.map { index in
            let x = index % Self.width, y = index / Self.width
            // Only the page, past the photo and wherever it goes.
            let edge = x < 6 && x >= 2 || x >= Self.width - 6 && x < Self.width - 2 || y < 6 && y >= 2 || y >= Self.height - 6 && y < Self.height - 2
            return edge ? abs(pixels[index] - 195) : 0
        }.max() ?? 0 }
        #expect(page(try picture(session, .live)) <= 1)
        let place = try #require(session.document?.layers.first { $0.id == made.photo }).transform
        perform(move, session)
        let after = try picture(session, .live)
        #expect(page(after) <= 1, "\(page(after))")
        // The hole's middle, where the photo shows as it is.
        let moved = try #require(session.document?.layers.first { $0.id == made.photo }).transform
        let hole = CGPoint(x: 90, y: 60).applying(place.unitToDocument.inverted()).applying(moved.unitToDocument)
        #expect(abs(after[Int(hole.y) * Self.width + Int(hole.x)] - (90 + 80 / 4)) <= 3)
        if move == .nudge {
            let mask = session.document?.layers.first { $0.id == made.adjustment }?.mask?.asset.image
            session.nudgeLayer(dx: 3, dy: -2)
            #expect(session.document?.layers.first { $0.id == made.adjustment }?.mask?.asset.image === mask)
            #expect(page(try picture(session, .live)) <= 1)
        }
    }

    /// A mask that fades from one side of the canvas to the other goes on past its edges as it meets them.
    @Test func aFadeGoesOnAsItsEdge() throws {
        // The page is 60, and 195 inverted.
        for (dx, tones) in [(40, [10: 195, 41: 195]), (-40, [230: 60, 198: 60])] {
            let made = try made(try Self.mask(240, 160) { x, _ in 255 - x * 255 / 239 })
            made.session.nudgeLayer(dx: CGFloat(dx), dy: 0)
            let after = try picture(made.session, .live)
            for (x, tone) in tones { #expect(abs(after[150 * Self.width + x] - tone) <= 3, "\(dx) at \(x): \(after[150 * Self.width + x])") }
        }
    }

    enum Shape: CaseIterable { case drag, turn, perspective, horizon, folded }

    /// While it lasts, a transform shows on every canvas what applying it leaves.
    @Test(arguments: Shape.allCases, [false, true]) func itShowsBeforeItIsApplied(_ shape: Shape, covering: Bool) throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let made = try made(covering ? try Self.hole() : try Self.spot(240, 160)), session = made.session
        let still = try picture(session, .live)
        let flat = try merged(session)
        for session in [session, flat] {
            session.beginTransform()
            var draft = try #require(session.transformEdit?.draft)
            func corners(_ points: [(CGFloat, CGFloat)]) { session.beginDistort(); session.previewCorners(points.map { CGPoint(x: $0.0, y: $0.1) }) }
            switch shape {
            case .drag: draft.origin.x += 31; draft.origin.y += 17; session.previewTransform(draft)
            case .turn: draft.rotation = 24; draft.size.width *= 0.9; session.previewTransform(draft)
            case .perspective: corners([(50, 25), (170, 40), (160, 120), (35, 105)])
            // So steep that the canvas's far side lies past where the perspective ends.
            case .horizon: corners([(90, 60), (110, 60), (190, 130), (20, 130)])
            case .folded: corners([(50, 30), (60, 100), (170, 120), (40, 110)])
            }
        }
        let during = try Drawn.allCases.map { try picture(session, $0) }
        #expect(worst(during[1], still) > 20)
        #expect(worst(during[1], during[2]) <= 24, "\(worst(during[1], during[2]))")
        let distorts = session.transformEdit?.corners != nil
        // A distortion in progress shows on the canvas alone; elsewhere the photo and the mask lie together, undistorted.
        let shows: [Drawn] = distorts ? [.gpu, .cpu] : Drawn.allCases
        #expect(worst(during[0], during[3]) == 0 && (!distorts || worst(during[0], still) == 0))
        session.commitTransform()
        #expect(session.brushError == nil)
        let after = try Drawn.allCases.map { try picture(session, $0) }
        for (index, drawn) in Drawn.allCases.enumerated() where shows.contains(drawn) {
            #expect(worst(during[index], after[index]) <= 24, "\(drawn), applied: \(worst(during[index], after[index]))")
        }
        // The adjustment went where the photo did, and nowhere else.
        flat.commitTransform()
        let off = worst(after[0], try picture(flat, .live))
        #expect(off <= 24, "\(off)")
        if let folder = ProcessInfo.processInfo.environment["OUT"] {
            for (name, pixels) in [("during", during[1]), ("after", after[0])] {
                let shown = try Self.image(Self.width, Self.height) { x, y in pixels[y * Self.width + x] }
                try NSBitmapImageRep(cgImage: shown).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(shape)-\(covering)-\(name).png"))
            }
        }
    }
}
