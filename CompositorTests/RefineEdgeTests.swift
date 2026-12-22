import AppKit
import Testing
@testable import Compositor

/// Select › Select and Mask: the edge worked out from the picture's colors, the sliders, and where the result goes.
@MainActor struct RefineEdgeTests {
    /// Drawn hair whose coverage and colors are known: a dark disc with strands standing out of it, over a backdrop.
    private struct Hair {
        let side: Int
        var picture: CGImage, back: [UInt8], fore: [UInt8]
        /// The coverage, that of the disc alone, and of the strands alone.
        var truth: [UInt8], disc: [UInt8], strands: [UInt8]
        /// The disc, roughly: what a hand-drawn mask or a model gives.
        var rough: CGImage
    }

    private func random(_ seed: inout UInt64) -> Double {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Double((seed >> 33) & 0x7fffffff) / Double(0x7fffffff)
    }

    private func hair(side: Int = 320) throws -> Hair {
        var seed: UInt64 = 11
        let k = CGFloat(side) / 320, center = CGPoint(x: CGFloat(side) / 2, y: CGFloat(side) / 2), radius = 80 * k
        func gray(_ draw: (CGContext) -> Void) throws -> CGContext {
            let context = try BrushRaster.context(width: side, height: side, mask: true)
            context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(gray: 1, alpha: 1); context.setStrokeColor(gray: 1, alpha: 1)
            draw(context)
            return context
        }
        var paths: [(CGPath, CGFloat)] = []
        for _ in 0..<150 {
            let angle = random(&seed) * 2 * .pi, lean = angle + random(&seed) * 1.4 - 0.7, length = (18 + random(&seed) * 14) * k
            let from = CGPoint(x: center.x + cos(angle) * (radius - 3 * k), y: center.y + sin(angle) * (radius - 3 * k))
            let path = CGMutablePath()
            path.move(to: from)
            path.addLine(to: CGPoint(x: from.x + cos(lean) * length, y: from.y + sin(lean) * length))
            paths.append((path, (0.8 + random(&seed) * 1.2) * k))
        }
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        func stroke(_ context: CGContext) { for (path, width) in paths { context.setLineWidth(width); context.addPath(path); context.strokePath() } }
        let disc = try gray { $0.fillEllipse(in: circle) }, strands = try gray(stroke), truth = try gray { $0.fillEllipse(in: circle); stroke($0) }
        // Off by a few pixels, and flattened at one side.
        let rough = try gray { $0.fillEllipse(in: circle.offsetBy(dx: 3 * k, dy: -2 * k).insetBy(dx: 2 * k, dy: 0)) }
        func bytes(_ context: CGContext) throws -> [UInt8] {
            Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: side * side))
        }
        let cover = try bytes(truth)
        let picture = try BrushRaster.context(width: side, height: side, mask: false)
        let data = try #require(picture.data).assumingMemoryBound(to: UInt8.self)
        var fore = [UInt8](repeating: 0, count: side * side * 3), back = fore
        for y in 0..<side {
            for x in 0..<side {
                let i = y * side + x, shade = 0.8 + 0.4 * sin(Double(x) / 5) * cos(Double(y) / 7), across = Double(x) / Double(side)
                let hair = [44 * shade, 30 * shade, 26 * shade], wall = [120 + 50 * across, 165 - 20 * across, 90 + 60 * across]
                let a = Double(cover[i]) / 255
                for c in 0..<3 {
                    fore[i * 3 + c] = UInt8(hair[c]); back[i * 3 + c] = UInt8(wall[c])
                    data[i * 4 + c] = UInt8(min(255, max(0, a * hair[c] + (1 - a) * wall[c] + random(&seed) * 4 - 2)))
                }
                data[i * 4 + 3] = 255
            }
        }
        return Hair(side: side, picture: try #require(picture.makeImage()), back: back, fore: fore, truth: cover, disc: try bytes(disc),
                    strands: try bytes(strands), rough: try #require(rough.makeImage()))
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

    /// The share of the strands outside the disc that a mask shows, and how far it is off on average over the pixels where `counts`.
    private func found(_ mask: [UInt8], in hair: Hair) -> Double {
        var got = 0.0, all = 0.0
        for i in mask.indices where hair.disc[i] == 0 && hair.strands[i] > 25 {
            got += Double(min(mask[i], hair.truth[i])); all += Double(hair.truth[i])
        }
        return got / all
    }
    private func error(_ mask: [UInt8], _ hair: Hair, where counts: (Int) -> Bool) -> Double {
        var sum = 0.0, count = 0.0
        for i in mask.indices where counts(i) { sum += abs(Double(mask[i]) - Double(hair.truth[i])); count += 1 }
        return sum / max(1, count) / 255
    }

    @Test func strandsAreFoundFromARoughMask() throws {
        let hair = try hair()
        let matte = try grays(RefineEdge.matte(image: hair.picture, mask: hair.rough, radius: 40))
        let guided = try grays(GuidedMatte.refine(mask: hair.rough, guide: hair.picture, radius: 20, limit: .greatestFiniteMagnitude))
        #expect(found(matte, in: hair) > 0.85, "\(found(matte, in: hair))")
        #expect(found(guided, in: hair) < 0.5)
        // The solid stays solid and the empty empty.
        #expect(error(matte, hair) { hair.disc[$0] == 255 } < 0.02)
        #expect(error(matte, hair) { hair.truth[$0] == 0 } < 0.01)
    }

    @Test func theOldBackdropsColorIsTakenOut() throws {
        let hair = try hair()
        let matte = try RefineEdge.matte(image: hair.picture, mask: hair.rough, radius: 40)
        let clean = try colors(RefineEdge.decontaminated(hair.picture, matte: matte, settings: RefineEdgeSettings())), before = try colors(hair.picture)
        func off(_ pixels: [UInt8]) -> Double {
            var sum = 0.0, count = 0.0
            for i in hair.truth.indices where hair.truth[i] > 25 && hair.truth[i] < 230 {
                let a = Double(hair.truth[i]) / 255
                for c in 0..<3 { sum += a * abs(Double(pixels[i * 4 + c]) - Double(hair.fore[i * 3 + c])) }
                count += 3 * a
            }
            return sum / count
        }
        #expect(off(clean) < off(before) * 0.35, "\(off(before)) → \(off(clean))")
        // What was wholly shown keeps its own pixels.
        let shown = try grays(matte)
        for i in shown.indices where shown[i] == 255 { for c in 0..<4 { #expect(clean[i * 4 + c] == before[i * 4 + c]) } }
        // Half the amount goes half the way.
        var half = RefineEdgeSettings()
        half.decontaminateAmount = 50
        let partly = try colors(RefineEdge.decontaminated(hair.picture, matte: matte, settings: half))
        #expect(partly.indices.allSatisfy { abs(Int(partly[$0]) * 2 - Int(clean[$0]) - Int(before[$0])) <= 2 })
    }

    @Test func noRadiusLeavesTheEdgeAndMeantGraysStay() throws {
        let hair = try hair(), side = hair.side
        let still = try grays(RefineEdge.matte(image: hair.picture, mask: hair.rough, radius: 0)), rough = try grays(hair.rough)
        #expect(still == rough)
        // A corner painted half transparent, far from the edge, isn't one.
        let mask = try BrushRaster.context(width: side, height: side, mask: true)
        BrushRaster.draw(hair.rough, in: CGRect(x: 0, y: 0, width: side, height: side), mask: true, context: mask)
        mask.setFillColor(gray: 0.5, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let gray = try #require(mask.makeImage())
        let matte = try grays(RefineEdge.matte(image: hair.picture, mask: gray, radius: 20)), before = try grays(gray)
        #expect(matte[10 * side + 10] == before[10 * side + 10] && before[10 * side + 10] > 120)
    }

    @Test func theSlidersShapeTheEdge() throws {
        let side = 200
        let context = try BrushRaster.context(width: side, height: side, mask: true)
        context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 100, height: side))
        let mask = try #require(context.makeImage())
        func row(_ set: (inout RefineEdgeSettings) -> Void) throws -> [Int] {
            var settings = RefineEdgeSettings()
            set(&settings)
            return Array(try grays(RefineEdge.adjusted(mask, settings: settings, width: side, height: side))[(100 * side)..<(101 * side)]).map(Int.init)
        }
        let plain = try row { _ in }
        #expect(plain == Array(try grays(mask)[(100 * side)..<(101 * side)]).map(Int.init))
        let soft = try row { $0.feather = 20 }
        #expect(soft[90] < 250 && soft[90] > 128 && soft[110] > 5 && soft[110] < 128)
        let crisp = try row { $0.feather = 20; $0.contrast = 80 }
        #expect(crisp[90] > soft[90] && crisp[110] < soft[110])
        func shown(_ row: [Int]) -> Int { row.reduce(0, +) / 255 }
        let within = try row { $0.shiftEdge = -100 }, out = try row { $0.shiftEdge = 100 }
        #expect(shown(within) < 98 && shown(out) > 102, "\(shown(within)) \(shown(out))")
        #expect(within[60] == 255 && out[140] == 0)
        // At half size, drawn back up: the same slopes, near enough.
        var settings = RefineEdgeSettings()
        settings.feather = 20
        let small = try RefineEdge.reduced(mask, limit: 100, isMask: true)
        let quick = try grays(RefineEdge.adjusted(small, settings: settings, scale: 0.5, width: side, height: side))
        for x in stride(from: 60, to: 140, by: 5) { #expect(abs(Int(quick[100 * side + x]) - soft[x]) < 12, "\(x)") }
    }

    // MARK: In a document

    private func asset(_ image: CGImage, _ name: String) -> ImportedImage { ImportedImage(image: image, thumbnail: image, name: name) }

    /// A white layer under the hair, which has the rough mask, and is active.
    private func scene(_ hair: Hair, masked: Bool = true) throws -> (session: EditorSession, hair: UUID) {
        let session = EditorSession()
        session.createDocument(width: hair.side, height: hair.side)
        let white = try BrushRaster.context(width: hair.side, height: hair.side, mask: false)
        white.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        white.fill(CGRect(x: 0, y: 0, width: hair.side, height: hair.side))
        session.insert(asset(try #require(white.makeImage()), "White"))
        session.insert(asset(hair.picture, "Hair"))
        let id = try #require(session.activeLayerID)
        if masked, let index = session.document?.layers.firstIndex(where: { $0.id == id }) {
            session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: hair.rough))
        }
        return (session, id)
    }

    private func opened(_ session: EditorSession) async throws -> RefineEdgeEdit {
        session.beginRefineEdge()
        guard case .refineEdge(let edit) = session.panelEdit else { throw ExportError.render }
        await edit.settle()
        return edit
    }

    private func layer(_ session: EditorSession, _ id: UUID) throws -> ImageLayer { try #require(session.document?.layers.first { $0.id == id }) }

    private func pixels(_ session: EditorSession) throws -> [UInt8] {
        let snapshot = try #require(session.shownSnapshot())
        return try colors(SnapshotCompositor.composite(snapshot))
    }

    @Test func theResultGoesToTheMaskInOneStep() async throws {
        let hair = try hair(), (session, id) = try scene(hair)
        let steps = session.history.undoCount, before = session.document
        let edit = try await opened(session)
        edit.settings.radius = 40
        session.updateRefineEdge()
        await edit.settle()
        // Live, and nothing else can edit meanwhile.
        #expect(found(try grays(try #require(try layer(session, id).mask?.asset.image)), in: hair) > 0.85)
        #expect(!session.canEditLayers && !session.canUndo && !session.canStartProjectOperation)
        edit.settings.feather = 1
        await session.commitRefineEdge()
        #expect(session.panelEdit == nil && session.canEditLayers && session.history.undoCount == steps + 1)
        #expect(session.document?.layers.count == 2 && session.activeLayerID == id)
        let made = try layer(session, id)
        #expect(made.mask?.isEnabled == true && made.asset?.image === hair.picture)
        #expect(found(try grays(try #require(made.mask?.asset.image)), in: hair) > 0.75)
        session.undo()
        #expect(session.document == before)
    }

    @Test func cancelPutsEverythingBack() async throws {
        let hair = try hair(), (session, id) = try scene(hair)
        let rect = CGRect(x: 40, y: 40, width: 200, height: 200)
        session.document?.selection = DocumentSelection(path: CGPath(rect: rect, transform: nil))
        let steps = session.history.undoCount, before = session.document
        let edit = try await opened(session)
        edit.view = .black
        edit.settings.decontaminates = true
        session.updateRefineEdge()
        await edit.settle()
        session.cancelPanelEdit()
        #expect(session.document == before && session.activeLayerID == id && session.history.undoCount == steps)
    }

    @Test func decontaminatedItIsANewLayerAndTheOldOneIsHidden() async throws {
        let hair = try hair(), (session, id) = try scene(hair)
        session.addAdjustment(.invert, opensEditor: false)
        let clipped = try #require(session.activeLayerID)
        #expect(session.linkMask(source: id, target: clipped))
        session.activeLayerID = id
        let old = try layer(session, id)
        let edit = try await opened(session)
        edit.settings.radius = 40
        edit.settings.decontaminates = true
        await session.commitRefineEdge()
        let layers = try #require(session.document?.layers)
        #expect(layers.count == 4)
        let index = try #require(layers.firstIndex { $0.id == id }), new = layers[index + 1]
        #expect(layers[index].isVisible == false && layers[index].mask == old.mask && layers[index].asset?.image === hair.picture)
        #expect(new.name == "Hair copy" && new.isVisible && new.id == session.activeLayerID && new.mask != nil)
        let follower = try layer(session, clipped)
        #expect(follower.maskSourceID == new.id)
        #expect((try? LiveMaskGraph.validate(layers.map(\.hierarchyRecord))) != nil)
        // Inverted, white is black around the strands; so the clipped layer off, the strands on white show no green.
        session.toggleLayerVisibility(clipped)
        let shown = try pixels(session)
        var green = 0.0, count = 0.0
        for i in hair.truth.indices where hair.truth[i] > 60 && hair.truth[i] < 200 && hair.disc[i] == 0 {
            green += Double(shown[i * 4 + 1]) - (Double(shown[i * 4]) + Double(shown[i * 4 + 2])) / 2; count += 1
        }
        #expect(abs(green / count) < 4, "\(green / count)")
    }

    /// The views that show the layer alone, in layers of the panel's own.
    @Test func theViewsShowTheLayerAloneAndLeaveNoTrace() async throws {
        let hair = try hair(), (session, id) = try scene(hair)
        let edit = try await opened(session), listed = session.layerRows.map(\.layer.id)
        let corner = 5 * hair.side + 5, middle = (hair.side / 2) * hair.side + hair.side / 2
        let green = Int(try colors(hair.picture)[corner * 4 + 1])
        for (view, wanted) in [(RefineEdgeView.black, [0, 0, 0, 255]), (.white, [255, 255, 255, 255]), (.checkerboard, [0, 0, 0, 0])] {
            edit.view = view
            session.updateRefineEdge()
            await edit.settle()
            let shown = try pixels(session)
            #expect((0..<4).map { Int(shown[corner * 4 + $0]) } == wanted, "\(view)")
            #expect(shown[middle * 4] < 80 && shown[middle * 4 + 3] == 255, "\(view)")
            #expect(session.layerRows.map(\.layer.id) == listed && session.filteredLayerRows.map(\.layer.id) == listed)
        }
        edit.view = .overlay
        session.updateRefineEdge()
        await edit.settle()
        let shown = try pixels(session)
        #expect(abs(Int(shown[corner * 4 + 1]) - green / 2) < 4 && shown[corner * 4] > 170)
        edit.view = .black
        await session.commitRefineEdge()
        #expect(session.document?.layers.count == 2 && session.document?.compareHidden.isEmpty == true)
        let made = try layer(session, id)
        #expect(made.mask != nil)
    }

    @Test func aSelectionIsWhatItWouldCutOut() async throws {
        let hair = try hair(), (session, id) = try scene(hair, masked: false)
        session.beginRefineEdge()
        #expect(session.panelEdit == nil && session.brushError != nil)
        session.brushError = nil
        session.document?.selection = DocumentSelection(path: CGPath(ellipseIn: CGRect(x: 82, y: 82, width: 156, height: 156), transform: nil))
        let edit = try await opened(session)
        edit.settings.radius = 40
        await session.commitRefineEdge()
        #expect(session.selection == nil)
        let share = found(try grays(try #require(try layer(session, id).mask?.asset.image)), in: hair)
        #expect(share > 0.85, "\(share)")
        session.undo()
        let undone = try layer(session, id)
        #expect(session.selection != nil && undone.mask == nil)
    }

    /// A layer turned and scaled in a folder, its mask placed apart from it: the result lies over the layer's own pixels.
    @Test func placedMasksAndFoldersWork() async throws {
        let hair = try hair(), (session, id) = try scene(hair, masked: false)
        var layers = try #require(session.document?.layers)
        var folder = ImageLayer(name: "Folder", blankSize: CGSize(width: hair.side, height: hair.side))
        folder.isGroup = true
        let index = try #require(layers.firstIndex { $0.id == id })
        layers[index].parentID = folder.id
        layers[index].transform = LayerTransform(origin: CGPoint(x: 20, y: 10), size: CGSize(width: 240, height: 240), rotation: 30)
        // The same place on the document as the layer's own grid, but as a mask twice the size around the same center.
        let wide = try BrushRaster.context(width: hair.side * 2, height: hair.side * 2, mask: true)
        wide.setFillColor(gray: 0, alpha: 1); wide.fill(CGRect(x: 0, y: 0, width: hair.side * 2, height: hair.side * 2))
        BrushRaster.draw(hair.rough, in: CGRect(x: hair.side / 2, y: hair.side / 2, width: hair.side, height: hair.side), mask: true, context: wide)
        var mask = LayerMask(asset: try LayerMask.asset(from: try #require(wide.makeImage())))
        mask.placement = LayerTransform(origin: CGPoint(x: 20 - 120, y: 10 - 120), size: CGSize(width: 480, height: 480), rotation: 30)
        layers[index].mask = mask
        layers.append(folder)
        session.document?.layers = layers
        session.activeLayerID = id
        let edit = try await opened(session)
        edit.settings.radius = 40
        await session.commitRefineEdge()
        let made = try #require(try layer(session, id).mask)
        #expect(made.placement == nil && made.asset.image.width == hair.side)
        #expect(found(try grays(made.asset.image), in: hair) > 0.8)
    }

    /// An adjustment layer's mask is refined by the picture it lies on.
    @Test func anAdjustmentsMaskFollowsThePicture() async throws {
        let hair = try hair(), (session, _) = try scene(hair, masked: false)
        session.addAdjustment(.invert, opensEditor: false)
        let id = try #require(session.activeLayerID), index = try #require(session.document?.layers.firstIndex { $0.id == id })
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: hair.rough))
        let edit = try await opened(session)
        #expect(!edit.canDecontaminate)
        edit.settings.radius = 40
        await session.commitRefineEdge()
        #expect(found(try grays(try #require(try layer(session, id).mask?.asset.image)), in: hair) > 0.85)
    }

    @Test func sixteenBitLayersKeepTheirDepth() async throws {
        let hair = try hair(), (session, id) = try scene(hair)
        let index = try #require(session.document?.layers.firstIndex { $0.id == id })
        // Values between two 8-bit ones, so a round trip through 8 bits shows.
        let deep = try DeepLayer.canonical(hair.picture)
        let data = try #require(deep.data).assumingMemoryBound(to: UInt16.self)
        for i in 0..<(hair.side * hair.side) { for c in 0..<3 { data[i * 4 + c] = min(65535, data[i * 4 + c] + 90) } }
        let wide = try DeepLayer.asset(try #require(deep.makeImage()), name: "Hair")
        session.document?.layers[index].asset = wide
        let edit = try await opened(session)
        edit.settings.radius = 40
        edit.settings.decontaminates = true
        await session.commitRefineEdge()
        let new = try #require(session.activeLayer), made = try #require(new.asset?.deep), source = try #require(wide.deep)
        #expect(new.id != id && made.bitsPerComponent == 16)
        let a = try DeepLayer.canonical(source), b = try DeepLayer.canonical(made)
        let from = try #require(a.data).assumingMemoryBound(to: UInt16.self), to = try #require(b.data).assumingMemoryBound(to: UInt16.self)
        let center = ((hair.side / 2) * hair.side + hair.side / 2) * 4
        #expect((0..<200).allSatisfy { from[center + $0] == to[center + $0] })
        withExtendedLifetime((a, b)) {}
    }

    /// Large layers show a smaller working first; what OK leaves is the full size's.
    @Test func aLargeLayerEndsUpWorkedOutInFull() async throws {
        let hair = try hair(side: 2600), (session, id) = try scene(hair)
        session.beginRefineEdge()
        guard case .refineEdge(let edit) = session.panelEdit else { throw ExportError.render }
        edit.settings.radius = 200
        await session.commitRefineEdge()
        let made = try grays(try #require(try layer(session, id).mask?.asset.image))
        let wanted = try grays(RefineEdge.adjusted(RefineEdge.matte(image: hair.picture, mask: hair.rough, radius: 200), settings: RefineEdgeSettings(),
                                                   width: hair.side, height: hair.side))
        #expect(made == wanted)
    }
}
