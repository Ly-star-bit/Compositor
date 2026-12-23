import AppKit
import Testing
@testable import Compositor

/// A liquify layer moved with the photo it warps, in every way layers move together: it comes to the same picture as the
/// photo with the warp worked into its pixels, moved the same way.
@MainActor struct LiquifyGroupMoveTests {
    private static let side = 800, place = CGPoint(x: 60, y: 40)
    enum Move: CaseIterable { case nudge, drag, folder, flipAcross, flipDown, align, duplicate, scale, uneven, turn, quarter, mirrored, perspective, folded }
    enum Mask: CaseIterable { case none, page, spot, unlinked, off }
    enum Drawn: CaseIterable { case live, snapshot, gpu, cpu }

    private static func mask(_ kind: Mask) throws -> LayerMask? {
        guard kind != .none else { return nil }
        let context = try BrushRaster.context(width: side, height: side, mask: true)
        context.setFillColor(gray: kind == .page ? 1 : 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        // Over the page but for the photo's lower left, or over the face alone.
        context.setFillColor(gray: kind == .page ? 0 : 1, alpha: 1)
        context.fill(kind == .page ? CGRect(x: 60, y: 400, width: 200, height: 300) : CGRect(x: 160, y: 100, width: 260, height: 420))
        var mask = LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
        mask.isLinked = kind != .unlinked
        mask.isEnabled = kind != .off
        return mask
    }

    /// The photo at `place`, `warped` by a liquify layer over it with a face's sliders and a stroke's moves, both selected.
    private static func session(_ kind: Mask = .none, warped: Bool = true, image: CGImage? = nil) throws -> EditorSession {
        let session = EditorSession(), image = try image ?? FaceLiquifyTests.photo()
        session.createDocument(width: side, height: side)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.document?.layers[0].transform.origin = place
        guard warped, let photo = session.document?.layers.first?.id else { return session }
        let face = FaceLiquifyTests.face().mapped { CGPoint(x: $0.x + place.x, y: $0.y + place.y) }
        let id = try LiquifyLayerTests.addFaceLayer(session, face: face)
        var adjustment = try #require(session.activeLayer?.adjustment), settings = try #require(adjustment.liquifySettings)
        var values = [Float](repeating: 0, count: settings.columns * settings.rows * 2)
        for y in 0..<settings.rows { for x in 0..<settings.columns {
            let far = hypot(Double(x) - 480, Double(y) - 600) / 80
            if far < 1 { values[(y * settings.columns + x) * 2] = Float(-18 * (1 - far * far) * (1 - far * far)) }
        } }
        settings.setBrush(LiquifyField(columns: settings.columns, rows: settings.rows, values: values))
        adjustment.liquifySettings = settings
        session.updateAdjustment(id, value: adjustment)
        let index = try #require(session.document?.layers.firstIndex { $0.id == id })
        session.document?.layers[index].mask = try mask(kind)
        session.selectLayers([id, photo], primary: photo)
        return session
    }

    /// The same with the warp in the photo's own pixels, and with none at all.
    private static func references(_ session: EditorSession) async throws -> (flat: EditorSession, plain: EditorSession) {
        let whole = try await LiquifyLayerTests.export(session)
        let worked = try #require(whole.cropping(to: CGRect(origin: place, size: LiquifyLayerTests.size)))
        return (try Self.session(warped: false, image: worked), try Self.session(warped: false))
    }

    /// `move`, up to where it would be applied for those that show first.
    private static func begin(_ move: Move, _ session: EditorSession) throws {
        if move == .folder {
            var folder = ImageLayer(name: "Folder", blankSize: try #require(session.document?.size))
            folder.isGroup = true
            for index in try #require(session.document?.layers.indices) { session.document?.layers[index].parentID = folder.id }
            session.document?.layers.insert(folder, at: 0)
            session.selectLayers([folder.id], primary: folder.id)
        }
        session.beginTransform()
        var draft = try #require(session.transformEdit?.draft)
        #expect(draft.origin == place && draft.size == LiquifyLayerTests.size)
        func corners(_ points: [(CGFloat, CGFloat)]) { session.beginDistort(); session.previewCorners(points.map { CGPoint(x: $0.0, y: $0.1) }) }
        switch move {
        case .drag, .folder: draft.origin.x += 90; draft.origin.y -= 25
        case .scale: draft.size.width *= 0.8; draft.size.height *= 0.8
        case .uneven: draft.size.width *= 1.15; draft.size.height *= 0.7
        case .turn: draft.rotation = 17
        case .quarter: draft.rotation = 90
        case .mirrored: draft.flipX = true; draft.rotation = -12; draft.size.width *= 0.9
        case .perspective: return corners([(130, 60), (560, 30), (690, 740), (40, 700)])
        case .folded: return corners([(60, 40), (100, 300), (640, 720), (80, 760)])
        default: break
        }
        session.previewTransform(draft)
    }
    private static func perform(_ move: Move, _ session: EditorSession) throws {
        switch move {
        case .nudge: session.nudgeLayer(dx: 70, dy: 30)
        case .flipAcross: session.flipLayers(horizontally: true)
        case .flipDown: session.flipLayers(horizontally: false)
        case .align: session.alignLayers(.right)
        case .duplicate: session.duplicateAndNudgeLayer(dx: 100, dy: 35)
        default: try begin(move, session); session.commitTransform()
        }
        #expect(session.brushError == nil)
    }

    private static func exact(_ move: Move) -> Bool { [.nudge, .drag, .folder, .flipAcross, .flipDown, .align].contains(move) }

    /// A copy lies over what it was copied from, warped once more by its own layer; folded, there's no perspective.
    private static let moves: [(Move, Mask)] = Move.allCases.filter { $0 != .duplicate && $0 != .folded }.map { ($0, .none) }
        + [.nudge, .flipAcross, .turn, .perspective].flatMap { move in [.page, .spot, .off].map { (move, $0) } }
    @Test(arguments: moves) func theWarpGoesWithThePhoto(_ move: Move, _ mask: Mask) async throws {
        let session = try Self.session(mask), (flat, plain) = try await Self.references(session), before = session.document
        let first = try await LiquifyLayerTests.export(session)
        // What the warp pushed past the photo's edge isn't in the photo it was worked into.
        let still = try LiquifyLayerTests.difference(first, try await LiquifyLayerTests.export(flat))
        try Self.perform(move, session); try Self.perform(move, flat); try Self.perform(move, plain)
        let after = try await LiquifyLayerTests.export(session)
        let apart = try LiquifyLayerTests.difference(after, try await LiquifyLayerTests.export(flat))
        let dropped = try LiquifyLayerTests.difference(after, try await LiquifyLayerTests.export(plain))
        // Resampled before the warp on one side and after it on the other, but for a move by whole pixels. In perspective a
        // face's pushes are worked out anew from where its features have gone, which is close but not the same.
        #expect(apart.mean < (Self.exact(move) ? still.mean + 0.001 : dropped.mean / (move == .perspective ? 2.5 : 4)),
                "\(apart), before \(still), without the warp \(dropped)")
        // One step takes it back, and one brings it again.
        session.undo()
        if move != .folder { #expect(session.document?.layers == before?.layers) }
        #expect(try LiquifyLayerTests.difference(first, try await LiquifyLayerTests.export(session)).most == 0)
        session.redo()
        #expect(try LiquifyLayerTests.difference(after, try await LiquifyLayerTests.export(session)).most == 0)
        // And it opens as it was saved.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("liquify-move-\(UUID()).comp")
        defer { try? FileManager.default.removeItem(at: folder) }
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: folder)
        let opened = EditorSession()
        opened.installProject(try await ProjectStore.shared.load(from: folder), from: folder)
        #expect(try LiquifyLayerTests.difference(after, try await LiquifyLayerTests.export(opened)).most <= 1)
    }

    /// What applying the move leaves is what was shown while it lasted.
    @Test(arguments: [Move.drag, .folder, .scale, .uneven, .turn, .mirrored, .perspective, .folded].map { ($0, Mask.none) }
        + [(.turn, .page), (.turn, .unlinked), (.folded, .spot), (.perspective, .page), (.perspective, .spot), (.perspective, .off)])
    func itShowsBeforeItIsApplied(_ move: Move, _ mask: Mask) throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let session = try Self.session(mask)
        let still = try picture(session, .gpu)
        try Self.begin(move, session)
        // A distortion in progress shows on the canvas alone.
        let shows: [Drawn] = session.transformEdit?.corners == nil ? Drawn.allCases : [.gpu, .cpu]
        let during = try shows.map { try picture(session, $0) }
        session.commitTransform()
        #expect(session.brushError == nil)
        for (shown, drawn) in zip(during, shows) {
            let after = try picture(session, drawn), off = Self.apart(shown, after)
            #expect(Self.apart(still, after).mean > 5)
            // The graphics processor resamples a photo in perspective a little differently than applying it does.
            #expect(move == .perspective && drawn == .gpu ? off.mean < 0.1 : off.most <= 1, "\(drawn): \(off)")
        }
    }

    /// The mean and the largest difference but for the canvas's outermost pixels, which it draws a line over.
    private static func apart(_ a: [UInt8], _ b: [UInt8]) -> (most: Int, mean: Double) {
        guard a.count == b.count else { return (999, 999) }
        var most = 0, total = 0
        for y in 2..<side - 2 where !LiquifyLayerTests.same(a, b, y * side * 4..<(y + 1) * side * 4) { for x in 2..<side - 2 { for c in 0..<3 {
            let off = abs(Int(a[(y * side + x) * 4 + c]) - Int(b[(y * side + x) * 4 + c]))
            most = max(most, off); total += off
        } } }
        return (most, Double(total) / Double(side * side * 3))
    }

    /// The document drawn one of the ways the app draws it, as it shows now.
    private func picture(_ session: EditorSession, _ drawn: Drawn) throws -> [UInt8] {
        let document = try #require(session.document), page = CGRect(origin: .zero, size: document.size)
        let context = try BrushRaster.context(width: document.width, height: document.height, mask: false)
        switch drawn {
        case .live: session.drawLiveComposite(document, in: context)
        case .snapshot: BrushRaster.draw(try SnapshotCompositor.composite(try #require(session.shownSnapshot())), in: page, mask: false, context: context)
        case .gpu, .cpu:
            session.viewport.resize(to: document.size, backingScale: 1, documentSize: nil)
            session.zoom(to: 1)
            let canvas = CanvasView(session: session)
            canvas.frame = page
            let window = NSWindow(contentRect: canvas.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = canvas
            canvas.synchronizeDisplay()
            let shot: CGImage
            if drawn == .gpu {
                let renderer = try #require(GPUCanvasRenderer.shared), frame = try #require(canvas.gpuFrame(size: page.size))
                let upright = frame.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: page.height))
                shot = try #require(renderer.context.createCGImage(upright, from: page, format: .RGBA8, colorSpace: renderer.space))
            } else {
                canvas.allowsGPU = false
                canvas.subviews.forEach { $0.isHidden = true }
                let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: document.width, pixelsHigh: document.height,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)?
                    .retagging(with: .sRGB))
                canvas.cacheDisplay(in: canvas.bounds, to: rep)
                shot = try #require(rep.cgImage)
            }
            BrushRaster.draw(shot, in: page, mask: false, context: context)
        }
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: document.width * document.height * 4))
    }

    /// A photo reaching past the canvas, warped up to its edges: moved inward, no line shows where they were, nor with a mask
    /// that lets all of the canvas through.
    @Test(arguments: [(Move.nudge, true), (.drag, false), (.turn, true), (.mirrored, false), (.perspective, true)]) func aWarpAtTheEdgeGoesOnPastIt(_ move: Move, _ masked: Bool) async throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let session = EditorSession(), side = Self.side, far = 1600
        let context = try BrushRaster.context(width: far, height: far, mask: false)
        let colors = [CGColor(srgbRed: 1, green: 0.1, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.1, green: 0.9, blue: 1, alpha: 1)] as CFArray
        context.drawLinearGradient(try #require(CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: nil)),
                                   start: .zero, end: CGPoint(x: far, y: far), options: [])
        let image = try #require(context.makeImage())
        session.createDocument(width: side, height: side)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.document?.layers[0].transform.origin = CGPoint(x: -400, y: -400)
        let photo = try #require(session.activeLayerID)
        session.addAdjustment(.liquify)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment), settings = try #require(adjustment.liquifySettings)
        var values = [Float](repeating: 0, count: side * side * 2)
        for (x, y, dx, dy) in [(0.0, 300.0, 40.0, 8.0), (800, 350, 36, -18), (300, 0, 24, 28), (450, 800, -20, 32), (0, 0, 20, 30), (800, 800, 25, 25)] {
            for row in 0..<side { for column in 0..<side {
                let away = hypot(Double(column) - x, Double(row) - y) / 150, share = away < 1 ? (1 - away * away) * (1 - away * away) : 0
                values[(row * side + column) * 2] += Float(dx * share); values[(row * side + column) * 2 + 1] += Float(dy * share)
            } }
        }
        settings.setBrush(LiquifyField(columns: side, rows: side, values: values))
        adjustment.liquifySettings = settings
        session.updateAdjustment(id, value: adjustment)
        if masked {
            session.selectLayer(id)
            session.addLayerMask(revealing: true)
            let white = try BrushRaster.context(width: side, height: side, mask: true)
            white.setFillColor(gray: 1, alpha: 1); white.fill(CGRect(x: 0, y: 0, width: side, height: side))
            session.document?.layers[1].mask = LayerMask(asset: try LayerMask.asset(from: try #require(white.makeImage())))
        }
        let before = session.document
        session.selectLayers([id, photo], primary: photo)
        /// The most two neighbors are apart, along every fifth row and column: the photo's own is one level.
        func step(_ bytes: [UInt8]) -> Int {
            var most = 0
            for y in 3..<side - 3 { for x in stride(from: 3, to: side - 3, by: y % 5 == 0 ? 1 : 5) { for c in 0..<3 {
                let here = Int(bytes[(y * side + x) * 4 + c])
                most = max(most, abs(here - Int(bytes[(y * side + x - 1) * 4 + c])), abs(here - Int(bytes[((y - 1) * side + x) * 4 + c])))
            } } }
            return most
        }
        if move == .nudge { session.nudgeLayer(dx: -90, dy: -70) } else {
            session.beginTransform()
            var draft = try #require(session.transformEdit?.draft)
            switch move {
            case .drag: draft.origin.x += 90; draft.origin.y += 60
            case .turn: draft = draft.scaled(width: 0.8, height: 0.8, about: CGPoint(x: 0.5, y: 0.5)); draft.rotation = 25
            case .mirrored: draft = draft.scaled(width: 0.7, height: 1, about: CGPoint(x: 0.5, y: 0.5)); draft.flipX = true
            default: break
            }
            session.previewTransform(draft)
            if move == .perspective { session.beginDistort(); session.previewCorners([(-250, -300), (1000, -200), (1100, 1050), (-150, 950)].map { CGPoint(x: $0.0, y: $0.1) }) }
            let shown = try picture(session, .gpu)
            #expect(step(shown) <= 4, "shown: \(step(shown))")
            session.commitTransform()
            #expect(Self.apart(shown, try picture(session, .gpu)).most <= 1)
        }
        let after = try picture(session, .gpu)
        #expect(step(after) <= 4, "applied: \(step(after))")
        let warp = try #require(session.document?.layers.first { $0.id == id })
        #expect(move == .perspective || warp.transform.size != before?.layers[1].transform.size)
        if masked { #expect(LayerMask.covers(CGSize(width: side, height: side), at: warp.maskTransform) && warp.mask?.isLinked == true) }
        #expect(Self.apart(after, Array(try FaceLiquifyTests.bytes(try await LiquifyLayerTests.export(session)))).mean < 0.6)
        session.undo()
        #expect(session.document?.layers == before?.layers)
    }

    /// Over two photos of which one is moved it stays, as any adjustment does; and one that moves nothing stays too.
    @Test func itStaysWithTheOthers() throws {
        let session = try Self.session(), id = try #require(session.document?.layers.last?.id), before = session.document?.layers.last
        let image = try FaceLiquifyTests.photo(width: 200, height: 240)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Other"))
        let other = try #require(session.activeLayerID)
        session.nudgeLayer(dx: 20, dy: 0)
        #expect(session.document?.layers.first { $0.id == id } == before)
        // Aligned each on its own, there's no telling which of the two it goes with.
        session.selectLayers([id, other, try #require(session.document?.layers.first?.id)], primary: other)
        session.alignLayers(.left)
        session.distributeLayers(.horizontalCenters)
        #expect(session.document?.layers.first { $0.id == id } == before)
        let still = try Self.session(warped: false), photo = try #require(still.activeLayerID)
        still.addAdjustment(.liquify)
        let empty = try #require(still.document?.layers.last)
        still.selectLayers([empty.id, photo], primary: photo)
        still.nudgeLayer(dx: 20, dy: 0)
        #expect(still.document?.layers.last == empty)
    }
}
