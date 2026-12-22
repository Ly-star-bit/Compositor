import AppKit
import Testing
@testable import Compositor

/// Filter › Remove Stray Hairs: which strands are found, what fills them, and the layer that makes.
@MainActor struct StrayHairsTests {
    private enum Backdrop { case plain, soft, busy }

    /// A drawn head of hair with a fringe of short strands, and flyaways of known place standing out beyond it.
    private struct Portrait {
        let width = 700, height = 600
        var picture: CGImage
        /// The same without the flyaways.
        var clean: [UInt8]
        var head: CGImage, heads: StrayHairs.Heads
        /// Coverages: the head, the fringe outside it, the flyaways outside both, and the earring.
        var solid: [UInt8], fringe: [UInt8], strands: [UInt8], ring: [UInt8]
    }

    private func random(_ seed: inout UInt64) -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double((seed >> 33) & 0x7fffffff) / Double(0x7fffffff)
    }

    /// `guardsEars` as the app does, round the earring at the head's right.
    private func portrait(_ backdrop: Backdrop, guardsEars: Bool = true) throws -> Portrait {
        let width = 700, height = 600, head = CGRect(x: 230, y: 180, width: 240, height: 280)
        let ear = CGRect(x: 462, y: 330, width: 26, height: 26)
        var seed: UInt64 = 21
        func gray(_ draw: (CGContext) -> Void) throws -> CGContext {
            let context = try BrushRaster.context(width: width, height: height, mask: true)
            context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(gray: 1, alpha: 1); context.setStrokeColor(gray: 1, alpha: 1); context.setLineCap(.round)
            draw(context)
            return context
        }
        func bytes(_ context: CGContext) throws -> [UInt8] {
            Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: width * height))
        }
        func strand(_ angle: Double, _ length: Double, lean: Double, bend: Double) -> CGPath {
            let from = CGPoint(x: head.midX + cos(angle) * (head.width / 2 - 4), y: head.midY + sin(angle) * (head.height / 2 - 4)), way = angle + lean
            let middle = CGPoint(x: from.x + cos(way) * length / 2, y: from.y + sin(way) * length / 2), path = CGMutablePath()
            path.move(to: from)
            path.addQuadCurve(to: CGPoint(x: middle.x + cos(way + bend) * length / 2, y: middle.y + sin(way + bend) * length / 2), control: middle)
            return path
        }
        var short: [CGPath] = [], long: [(CGPath, CGFloat)] = []
        for _ in 0..<700 {
            short.append(strand(random(&seed) * 2 * .pi, 8 + random(&seed) * 12, lean: random(&seed) * 2 - 1, bend: random(&seed) - 0.5))
        }
        // Apart from each other, from the top round both sides.
        for i in 0..<22 {
            long.append((strand(-.pi - 0.2 + Double(i) / 21 * (.pi + 0.4), 70 + random(&seed) * 60, lean: random(&seed) * 0.6 - 0.3, bend: random(&seed) * 1.6 - 0.8),
                         1.2 + random(&seed) * 1.6))
        }
        let solid = try gray { $0.fillEllipse(in: head) }
        let fringe = try gray { context in context.setLineWidth(1.6); for path in short { context.addPath(path); context.strokePath() } }
        let flying = try gray { context in for (path, width) in long { context.setLineWidth(width); context.addPath(path); context.strokePath() } }
        let ring = try gray { $0.setLineWidth(3); $0.strokeEllipse(in: ear) }
        let headBytes = try bytes(solid), ringBytes = try bytes(ring)
        var fringeBytes = try bytes(fringe), strandBytes = try bytes(flying)
        // Gradients that turn slowly, or patches of a few pixels, none like its neighbors.
        var patches = [Double]()
        for _ in 0..<(140 * 120) { patches.append(random(&seed)) }
        let picture = try BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(picture.data).assumingMemoryBound(to: UInt8.self)
        var clean = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x, u = Double(x) / Double(width), v = Double(y) / Double(height)
                let wall: [Double] = switch backdrop {
                case .plain: [186 - 20 * v, 196 - 18 * v, 208 - 14 * v]
                case .soft: [150 + 60 * sin(u * 7) * cos(v * 5), 160 + 40 * sin(v * 6 + 1), 150 + 50 * cos(u * 6 + v * 3)]
                case .busy: [40 + 170 * patches[y / 5 * 140 + x / 5], 50 + 150 * patches[y / 5 * 140 + x / 5], 30 + 120 * patches[y / 5 * 140 + x / 5]]
                }
                let shade = 0.8 + 0.4 * sin(Double(x) / 5) * cos(Double(y) / 7), hair = [44 * shade, 30 * shade, 26 * shade], gold = [225.0, 180, 80]
                let full = max(Double(headBytes[i]), Double(fringeBytes[i])) / 255, hoop = Double(ringBytes[i]) / 255, over = Double(strandBytes[i]) / 255
                for c in 0..<3 {
                    let noise = random(&seed) * 4 - 2
                    let base = hoop * gold[c] + (1 - hoop) * (full * hair[c] + (1 - full) * wall[c]), all = max(full, hoop) >= 1 ? base : over * hair[c] + (1 - over) * base
                    clean[i * 4 + c] = UInt8(min(255, max(0, base + noise)))
                    data[i * 4 + c] = UInt8(min(255, max(0, all + noise)))
                }
                data[i * 4 + 3] = 255
                if headBytes[i] > 0 { fringeBytes[i] = 0 }
                if full > 0.02 || hoop > 0 { strandBytes[i] = 0 }
            }
        }
        let ears = try gray { if guardsEars { $0.fillEllipse(in: ear.insetBy(dx: -20, dy: -30)) } }
        let image = try #require(picture.makeImage()), mask = try #require(solid.makeImage())
        return Portrait(picture: image, clean: clean, head: mask,
                        heads: StrayHairs.Heads(image: image, person: mask, hair: mask, ears: try #require(ears.makeImage()), bounds: head, unit: 68),
                        solid: headBytes, fringe: fringeBytes, strands: strandBytes, ring: ringBytes)
    }

    private func grays(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.context(width: image.width, height: image.height, mask: true)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: true, context: context)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: image.width * image.height))
    }
    private func colors(_ image: CGImage) throws -> [UInt8] {
        let context = try BrushRaster.copy(image)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }

    /// The mask over the whole picture, and the picture with what it shows laid over.
    private func removed(_ portrait: Portrait, amount: Double = 50) throws -> (mask: [UInt8], pixels: [UInt8], busy: Double) {
        let lines = try StrayHairs.lines(about: portrait.heads, thickness: 2.5, distance: 80)
        let marks = try #require(try StrayHairs.marks(lines, amount: amount))
        let mask = try grays(StrayHairs.mask(marks, of: lines, in: portrait.heads, selected: nil)), fill = try colors(StrayHairs.cleared(lines, in: portrait.heads))
        var pixels = try colors(portrait.picture)
        for i in mask.indices where mask[i] > 0 {
            #expect(fill[i * 4 + 3] == 255)
            let a = Double(mask[i]) / 255
            for c in 0..<3 { pixels[i * 4 + c] = UInt8((Double(fill[i * 4 + c]) * a + Double(pixels[i * 4 + c]) * (1 - a)).rounded()) }
        }
        return (mask, pixels, lines.busy)
    }

    /// How far off the picture without flyaways `pixels` are, on average where `counts`.
    private func off(_ pixels: [UInt8], _ portrait: Portrait, where counts: (Int) -> Bool) -> Double {
        var sum = 0.0, count = 0.0
        for i in portrait.solid.indices where counts(i) {
            for c in 0..<3 { sum += abs(Double(pixels[i * 4 + c]) - Double(portrait.clean[i * 4 + c])) }
            count += 3
        }
        return sum / max(1, count)
    }
    private func shown(_ mask: [UInt8], where counts: (Int) -> Bool) -> Double {
        var sum = 0.0, count = 0.0
        for i in mask.indices where counts(i) { sum += Double(mask[i]) / 255; count += 1 }
        return sum / max(1, count)
    }

    @Test(arguments: [false, true]) func flyawaysGoAndTheFringeStays(soft: Bool) throws {
        let portrait = try portrait(soft ? .soft : .plain), result = try removed(portrait), before = try colors(portrait.picture)
        func flying(_ i: Int) -> Bool { portrait.strands[i] > 25 }
        let had = off(before, portrait, where: flying), left = off(result.pixels, portrait, where: flying)
        #expect(left < had * 0.25, "\(had) → \(left)")
        let fringe = shown(result.mask) { portrait.fringe[$0] > 60 && portrait.strands[$0] == 0 }
        #expect(fringe < 0.15, "\(fringe)")
        #expect(shown(result.mask) { portrait.solid[$0] > 128 } < 0.001)
        #expect(shown(result.mask) { portrait.ring[$0] > 200 } < 0.02)
        // The filled backdrop has the backdrop's color and grain: no band, no smear.
        let wall = off(result.pixels, portrait) { result.mask[$0] > 200 && portrait.strands[$0] == 0 && portrait.fringe[$0] == 0 }
        #expect(wall < 3, "\(wall)")
        #expect(result.busy < 0.06, "\(result.busy)")
    }

    /// Thick strands are looked for in a smaller copy; what is found has to lie right over the photo's own pixels.
    @Test func largePhotosAreDoneInFull() throws {
        let small = try portrait(.plain), k = 3
        func enlarged(_ image: CGImage, mask: Bool) throws -> CGImage {
            let context = try BrushRaster.context(width: image.width * k, height: image.height * k, mask: mask)
            if mask { LayerMask.drawSmooth(image, in: CGRect(x: 0, y: 0, width: image.width * k, height: image.height * k), context: context) } else {
                context.interpolationQuality = .high
                BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width * k, height: image.height * k), mask: false, context: context)
            }
            return try #require(context.makeImage())
        }
        let clean = try BrushRaster.copy(small.picture), data = try #require(clean.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<small.height { for x in 0..<(small.width * 4) { data[y * clean.bytesPerRow + x] = small.clean[y * small.width * 4 + x] } }
        let picture = try enlarged(small.picture, mask: false), bounds = small.heads.bounds
        let heads = StrayHairs.Heads(image: picture, person: try enlarged(small.head, mask: true), hair: small.head, ears: small.heads.ears,
                                     bounds: bounds.applying(CGAffineTransform(scaleX: CGFloat(k), y: CGFloat(k))), unit: small.heads.unit * Double(k))
        let lines = try StrayHairs.lines(about: heads, thickness: 2.5 * Double(k), distance: 80)
        #expect(lines.scale < 0.6 && lines.busy < 0.06, "\(lines.scale) \(lines.busy)")
        let marks = try #require(try StrayHairs.marks(lines, amount: 50))
        let mask = try grays(StrayHairs.mask(marks, of: lines, in: heads, selected: nil)), fill = try colors(StrayHairs.cleared(lines, in: heads))
        let before = try colors(picture), wanted = try colors(enlarged(try #require(clean.makeImage()), mask: false)), width = small.width * k
        var had = 0.0, left = 0.0
        for i in mask.indices where small.strands[i / width / k * small.width + i % width / k] > 25 {
            let a = Double(mask[i]) / 255
            for c in 0..<3 {
                let was = Double(before[i * 4 + c]), clean = Double(wanted[i * 4 + c])
                had += abs(was - clean); left += abs(a * Double(fill[i * 4 + c]) + (1 - a) * was - clean)
            }
        }
        #expect(left < had * 0.25, "\(had) → \(left)")
        #expect(mask.indices.allSatisfy { mask[$0] < 128 || small.solid[$0 / width / k * small.width + $0 % width / k] < 250 })
    }

    @Test func aBusyBackdropIsMostlyLeftAlone() throws {
        let portrait = try portrait(.busy), result = try removed(portrait)
        #expect(result.busy > 0.15, "\(result.busy)")
        let touched = shown(result.mask) { portrait.solid[$0] == 0 && portrait.fringe[$0] == 0 && portrait.strands[$0] == 0 }
        #expect(touched < 0.02, "\(touched)")
    }

    @Test func whatHangsFromAnEarStays() throws {
        let kept = try portrait(.plain), open = try portrait(.plain, guardsEars: false)
        let with = shown(try removed(kept).mask) { kept.ring[$0] > 200 }, without = shown(try removed(open).mask) { open.ring[$0] > 200 }
        #expect(with < 0.02 && without > with, "\(with) \(without)")
    }

    @Test func theAmountGoesFromNoneToMore() throws {
        let portrait = try portrait(.soft), lines = try StrayHairs.lines(about: portrait.heads, thickness: 2.5, distance: 80)
        #expect(try StrayHairs.marks(lines, amount: 0) == nil)
        var last = 0
        for amount in [15.0, 40, 70, 100] {
            let marks = try StrayHairs.marks(lines, amount: amount) ?? [], count = marks.reduce(0) { $0 + ($1 > 128 ? 1 : 0) }
            #expect(count >= last, "\(amount)")
            last = count
        }
        #expect(last > 1000)
        // Close to the head only, less is found.
        let near = try StrayHairs.lines(about: portrait.heads, thickness: 2.5, distance: 10)
        let close = try StrayHairs.marks(near, amount: 100)?.reduce(0) { $0 + ($1 > 128 ? 1 : 0) } ?? 0
        #expect(close < last / 2, "\(close) of \(last)")
    }

    // MARK: In a document

    private func scene(_ portrait: Portrait) throws -> (session: EditorSession, photo: UUID) {
        let session = EditorSession()
        session.createDocument(width: portrait.width, height: portrait.height)
        session.insert(ImportedImage(image: portrait.picture, thumbnail: portrait.picture, name: "Photo"))
        return (session, try #require(session.activeLayerID))
    }

    private func opened(_ session: EditorSession, _ portrait: Portrait) async throws -> StrayHairsEdit {
        let heads = portrait.heads
        session.beginRemoveStrayHairs { _, _ in heads }
        guard case .strayHairs(let edit) = session.panelEdit else { throw ExportError.render }
        await edit.settle()
        return edit
    }

    private func pixels(_ session: EditorSession) throws -> [UInt8] {
        try colors(SnapshotCompositor.composite(try #require(session.shownSnapshot())))
    }

    @Test func theResultIsANewLayerInOneStep() async throws {
        let portrait = try portrait(.plain), (session, photo) = try scene(portrait), before = session.document, steps = session.history.undoCount
        let edit = try await opened(session, portrait)
        #expect(edit.isReady && edit.problem == nil && edit.note == nil && edit.settings.thickness == StrayHairs.thickness(forUnit: portrait.heads.unit))
        #expect(!session.canEditLayers && !session.canUndo && !session.canStartProjectOperation)
        edit.settings.distance = 80
        session.updateStrayHairs()
        await edit.settle()
        func flying(_ i: Int) -> Bool { portrait.strands[i] > 25 }
        let had = off(try colors(portrait.picture), portrait, where: flying)
        #expect(off(try pixels(session), portrait, where: flying) < had * 0.3)
        // Preview off shows the photo.
        edit.showsPreview = false
        session.showStrayHairs()
        #expect(off(try pixels(session), portrait, where: flying) == had)
        await session.commitRemoveStrayHairs()
        #expect(session.panelEdit == nil && session.canEditLayers && session.history.undoCount == steps + 1)
        let layers = try #require(session.document?.layers)
        #expect(layers.count == 2 && layers[0].id == photo && layers[0].asset?.image === portrait.picture && layers[0].mask == nil)
        #expect(layers[1].maskSourceID == photo && layers[1].mask != nil && (try? LiveMaskGraph.validate(layers.map(\.hierarchyRecord))) != nil && session.activeLayerID == layers[1].id && session.isMaskSelected)
        #expect(off(try pixels(session), portrait, where: flying) < had * 0.3)
        session.undo()
        #expect(session.document == before)
        session.redo()
        #expect(session.document?.layers.count == 2)
    }

    /// The new layer shows only where the photo does.
    @Test func aPhotosOwnMaskHoldsForItToo() async throws {
        let portrait = try portrait(.plain), (session, photo) = try scene(portrait), index = try #require(session.document?.layers.firstIndex { $0.id == photo })
        let half = try BrushRaster.context(width: portrait.width, height: portrait.height, mask: true)
        half.setFillColor(gray: 0, alpha: 1); half.fill(CGRect(x: 0, y: 0, width: portrait.width, height: portrait.height))
        half.setFillColor(gray: 1, alpha: 1); half.fill(CGRect(x: 0, y: 0, width: 350, height: portrait.height))
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try #require(half.makeImage())))
        let before = try pixels(session)
        _ = try await opened(session, portrait)
        await session.commitRemoveStrayHairs()
        let after = try pixels(session)
        #expect(portrait.solid.indices.allSatisfy { after[$0 * 4 + 3] == before[$0 * 4 + 3] })
        #expect(after != before)
    }

    @Test func cancelLeavesNothing() async throws {
        let portrait = try portrait(.plain), (session, photo) = try scene(portrait), before = session.document, steps = session.history.undoCount
        let edit = try await opened(session, portrait)
        #expect(session.document?.layers.count == 2)
        edit.settings.amount = 90
        session.updateStrayHairs()
        session.cancelRemoveStrayHairs()
        await edit.settle()
        #expect(session.document == before && session.activeLayerID == photo && session.history.undoCount == steps && session.panelEdit == nil)
    }

    @Test func onlyTheSelectionIsTouched() async throws {
        let portrait = try portrait(.plain), (session, _) = try scene(portrait)
        session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 350, height: 600), transform: nil))
        _ = try await opened(session, portrait)
        await session.commitRemoveStrayHairs()
        let mask = try grays(try #require(session.activeLayer?.mask?.asset.image))
        #expect(mask.indices.allSatisfy { $0 % portrait.width < 351 || mask[$0] == 0 })
        #expect(mask.reduce(0) { $0 + ($1 > 128 ? 1 : 0) } > 500)
    }

    @Test func sixteenBitPhotosGetASixteenBitLayer() async throws {
        let portrait = try portrait(.plain), (session, photo) = try scene(portrait)
        let deep = try DeepLayer.canonical(portrait.picture), data = try #require(deep.data).assumingMemoryBound(to: UInt16.self)
        for i in 0..<(portrait.width * portrait.height) { for c in 0..<3 { data[i * 4 + c] = min(65535, data[i * 4 + c] + 90) } }
        let wide = try DeepLayer.asset(try #require(deep.makeImage()), name: "Photo"), index = try #require(session.document?.layers.firstIndex { $0.id == photo })
        session.document?.layers[index].asset = wide
        _ = try await opened(session, portrait)
        await session.commitRemoveStrayHairs()
        let layers = try #require(session.document?.layers), made = try #require(layers.last?.asset?.deep)
        #expect(layers.count == 2 && layers[0].asset?.deep === wide.deep && made.bitsPerComponent == 16)
    }

    /// Nobody in the picture: the panel says so, and there is nothing to confirm.
    @Test func withoutAPersonItSaysWhy() async throws {
        let session = EditorSession(), flat = try BrushRaster.context(width: 300, height: 200, mask: false)
        flat.setFillColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 1)
        flat.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        let image = try #require(flat.makeImage())
        session.createDocument(width: 300, height: 200)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Sky"))
        let before = session.document
        session.beginRemoveStrayHairs()
        guard case .strayHairs(let edit) = session.panelEdit else { throw ExportError.render }
        await edit.settle()
        #expect(edit.problem != nil && !edit.canFinish && !edit.isWorking)
        await session.commitRemoveStrayHairs()
        #expect(session.panelEdit != nil && session.document == before)
        session.cancelRemoveStrayHairs()
        #expect(session.panelEdit == nil && session.document == before)
    }
}
