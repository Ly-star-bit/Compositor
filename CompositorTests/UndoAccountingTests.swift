import AppKit
import Testing
@testable import Compositor

/// What undo keeps is added up as steps come and go (`HeldPieces`). It has to be the number that looking through every layer
/// of every step gives, which is how it was worked out before: that way of counting is kept here, to check against.
@MainActor @Suite(.serialized)
struct UndoAccountingTests {
    /// The history as it was, for the same edits: which steps stay is decided by the sum over all of them.
    struct Plain {
        typealias Step = (before: CanvasDocument?, after: CanvasDocument?)
        var past: [Step] = [], future: [Step] = []
        let entries: Int, bytes: Int, floor: Int
        var dropped = 0

        private static func retained(of asset: ImportedImage) -> [(id: ObjectIdentifier, bytes: Int)] {
            var result: [(ObjectIdentifier, Int)] = []
            func add(_ image: CGImage) { result.append((ObjectIdentifier(image), image.bytesPerRow * image.height)) }
            add(asset.thumbnail)
            if let deep = asset.deep { add(deep) }
            guard let raster = asset.raster else { add(asset.image); return result }
            let bytesPerPixel = raster.isMask ? 1 : 4
            if let base = raster.base { add(base) }
            for patch in raster.patches where patch.rect.width > 0 && patch.rect.height > 0 {
                result.append((ObjectIdentifier(patch.image), Int(patch.rect.width) * Int(patch.rect.height) * bytesPerPixel))
            }
            if raster.hasMaterializedPixels { result.append((ObjectIdentifier(raster), raster.width * raster.height * bytesPerPixel)) }
            return result
        }
        private static func assets(of layer: ImageLayer) -> [ImportedImage] {
            [layer.asset, layer.mask?.asset].compactMap { $0 } + Array(layer.gifAnimation?.framePixels.values ?? [:].values)
        }
        private static func fields(of layer: ImageLayer) -> [LiquifyField] {
            [layer.adjustment?.liquifySettings?.brush, layer.adjustment?.liquifySettings?.drawn].compactMap { $0 }
        }

        static func retained(by documents: [CanvasDocument?], current: CanvasDocument?) -> Int {
            var seen = Set<ObjectIdentifier>(), seenSources = Set<ObjectIdentifier>()
            for layer in current?.layers ?? [] {
                for asset in assets(of: layer) { for piece in retained(of: asset) { seen.insert(piece.id) } }
                if let source = layer.gifAnimation?.source {
                    seenSources.insert(ObjectIdentifier(source))
                    for frame in source.frames { seen.insert(ObjectIdentifier(frame.thumbnail)) }
                }
            }
            var fields = Set((current?.layers ?? []).flatMap(Self.fields).map { ObjectIdentifier($0) })
            var bytes = 0
            for layer in documents.flatMap({ $0?.layers ?? [] }) {
                for field in Self.fields(of: layer) where fields.insert(ObjectIdentifier(field)).inserted { bytes += field.bytes }
                for asset in assets(of: layer) {
                    for piece in retained(of: asset) where seen.insert(piece.id).inserted { bytes += piece.bytes }
                }
                if let source = layer.gifAnimation?.source {
                    if seenSources.insert(ObjectIdentifier(source)).inserted { bytes += source.data.count }
                    for frame in source.frames where seen.insert(ObjectIdentifier(frame.thumbnail)).inserted {
                        bytes += frame.thumbnail.bytesPerRow * frame.thumbnail.height
                    }
                }
            }
            return bytes
        }

        mutating func end(_ before: CanvasDocument?, _ after: CanvasDocument?) {
            guard before != after else { return }
            past.append((before, after))
            future.removeAll()
            trim(after)
        }
        mutating func undo() { if let step = past.popLast() { future.append(step); trim(step.before) } }
        mutating func redo() { if let step = future.popLast() { past.append(step); trim(step.after) } }
        private mutating func trim(_ current: CanvasDocument?) {
            while true {
                let count = past.count + future.count, over = count > entries
                let overBytes = count > floor && Self.retained(by: (past + future).flatMap { [$0.before, $0.after] }, current: current) > bytes
                guard over || overBytes else { return }
                if !past.isEmpty { past.removeFirst() } else if !future.isEmpty { future.removeFirst() } else { return }
                if overBytes && !over { dropped += 1 }
            }
        }
    }

    private static func picture(_ width: Int, _ height: Int, _ random: inout SavedWorkFuzzTests.Seeded) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        for _ in 0..<6 {
            context.setFillColor(red: .random(in: 0...1, using: &random), green: .random(in: 0...1, using: &random),
                                 blue: .random(in: 0...1, using: &random), alpha: random.chance(0.8) ? 1 : 0.4)
            context.fill(CGRect(x: .random(in: 0..<width / 2, using: &random), y: .random(in: 0..<height / 2, using: &random),
                                width: width / 2, height: height / 2))
        }
        return try #require(context.makeImage())
    }

    /// A few hundred edits of every kind that leaves something behind, with undo and redo among them and steps read whole as
    /// an export or a filter does. After each one the sum is the plain one, and in a history short of memory so are the steps.
    @Test(arguments: [1, 2, 3]) func theSumIsThePlainOneWhateverIsDone(seed: UInt64) async throws {
        var random = SavedWorkFuzzTests.Seeded(state: seed)
        let session = EditorSession(), width = 320, height = 240
        session.createDocument(width: width, height: height)
        func insert(_ random: inout SavedWorkFuzzTests.Seeded) throws {
            let image = try Self.picture(width, height, &random)
            session.insert(ImportedImage(image: image, thumbnail: try PixelAdjust.thumbnail(of: image), name: "Photo"))
        }
        try insert(&random)
        let gif = try GIFLayerTests().fixture()
        defer { try? FileManager.default.removeItem(at: gif) }
        let tight = DocumentHistory(entryLimit: 24, retainedByteLimit: 3 * width * height * 4, retainedEntryFloor: 2)
        var plain = Plain(entries: 24, bytes: 3 * width * height * 4, floor: 2), done: [String: Int] = [:]
        func point(_ random: inout SavedWorkFuzzTests.Seeded) -> CGPoint {
            CGPoint(x: CGFloat.random(in: 20..<CGFloat(width - 20), using: &random), y: .random(in: 20..<CGFloat(height - 20), using: &random))
        }
        for step in 0..<220 {
            let before = session.document, layers = before?.layers ?? []
            if let layer = random.chance(0.4) ? layers.randomElement(using: &random) : nil { session.selectLayer(layer.id) }
            let edit = random.pick(["paint", "paint", "erase", "clone", "clone", "heal", "blur", "smudge", "liquify", "mask", "paint mask", "unlink", "opacity", "rename",
                                    "delete", "duplicate", "insert", "group", "depth", "invert", "flip", "liquify layer", "camera raw", "gif", "merge",
                                    "undo", "undo", "redo", "read"])
            switch edit {
            case "paint", "erase", "clone", "heal", "blur", "smudge", "liquify", "paint mask":
                session.selectTool(edit == "clone" ? .cloneStamp : edit == "heal" ? .spotHealing : ["blur", "smudge", "liquify"].contains(edit) ? .blur : .brush)
                session.blurMode = edit == "smudge" ? .smudge : edit == "liquify" ? .liquify : .blur
                session.brushMode = edit == "erase" ? .erase : .paint
                session.brushSettings.diameter = .random(in: 8...40, using: &random)
                if edit == "clone" { session.setCloneSource(point(&random)) }
                if edit == "paint mask", session.activeLayer?.mask != nil { session.isMaskSelected = true }
                session.beginBrush(at: point(&random))
                session.continueBrush(at: point(&random))
                await session.finishBrush()
                session.brushError = nil
                session.isMaskSelected = false
            case "mask": session.activeLayer?.mask == nil ? session.addLayerMask() : session.deleteLayerMask()
            case "unlink": if let id = session.activeLayerID { session.toggleMaskLink(id) }
            case "opacity": session.setLayerOpacity(.random(in: 0.2...1, using: &random)); session.finishOpacityEdit()
            case "rename": if let id = session.activeLayerID { session.renameLayer(id, to: "Layer \(step)") }
            case "delete": if layers.count > 2 { session.deleteActiveLayer() }
            case "duplicate": if layers.count < 12, let id = session.activeLayerID { session.duplicateLayers([id]) }
            case "insert": if layers.count < 12 { try insert(&random) }
            case "group": layers.count < 12 ? session.groupSelectedLayers() : session.ungroupLayers()
            case "depth": session.convertLayers(toSixteenBit: session.activeLayer?.asset?.deep == nil)
            case "invert": await session.invertPixels()
            case "flip": session.flipLayers(horizontally: random.chance(0.5))
            case "liquify layer", "camera raw":
                if layers.count < 12 { session.addAdjustment(edit == "camera raw" ? .cameraRaw : .liquify, opensEditor: false) }
            case "gif": if layers.count < 12 { await session.importImages([gif]) }
            case "merge": if layers.count > 3 { await session.mergeLayers() }
            case "undo": session.undo()
            case "redo": session.redo()
            default:
                // As an export does, or a filter opened on it: what is under the live document's layer or a step's is laid out whole.
                let kept = (session.history.keptDocuments + [before]).compactMap { $0?.layers }.flatMap { $0 }.compactMap { $0.asset ?? $0.mask?.asset }
                if let asset = kept.randomElement(using: &random) { _ = try BrushRaster.copy(asset.image) }
            }
            // An edit refused as the layer or its mask couldn't take it: nothing to add up, but nothing left open either.
            session.importError = nil
            #expect(!session.history.isEditing, "case \(step), \(edit)")
            let now = session.document
            if now != before { done[edit, default: 0] += 1 }
            #expect(session.history.retainedBytes(current: now) == Plain.retained(by: session.history.keptDocuments, current: now), "case \(step), \(edit)")

            // The same documents through a history with little room, with its own undo and redo.
            if random.chance(0.12), tight.undoCount > 0 { _ = tight.undo(); plain.undo() }
            else if random.chance(0.1), tight.canRedo { _ = tight.redo(); plain.redo() }
            else { tight.begin(edit, document: before, selection: nil); tight.end(document: now, selection: nil); plain.end(before, now) }
            #expect(tight.keptDocuments.count == (plain.past.count + plain.future.count) * 2 && tight.undoCount == plain.past.count
                && tight.trimmedForMemory == plain.dropped, "case \(step), \(edit)")
            #expect(tight.retainedBytes(current: now) == Plain.retained(by: tight.keptDocuments, current: now), "case \(step), \(edit)")
        }
        print("UNDO SUM seed \(seed): \(done.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")); \(tight.trimmedForMemory) dropped for memory")
        #expect(done.values.reduce(0, +) > 90 && tight.trimmedForMemory > 0)
        // Emptied, it holds nothing.
        session.history.reset()
        #expect(session.history.retainedBytes(current: nil) == 0)
    }

    /// Pictures that are one image but differ in what else they hold: a 16-bit layer turned to 8 bits keeps its 8-bit copy,
    /// and only the steps still have its 16-bit pixels.
    @Test func layersThatShareOnlyTheirPictureAreEachLookedInto() throws {
        var random = SavedWorkFuzzTests.Seeded(state: 9)
        let deep = try DeepLayer.image(try Self.picture(200, 100, &random)), wide = try DeepLayer.asset(deep, name: "Photo")
        var document = CanvasDocument(width: 200, height: 100)
        document.layers = [ImageLayer(asset: wide, origin: .zero)]
        let history = DocumentHistory()
        let first = document
        document.layers[0].asset = ImportedImage(image: wide.image, thumbnail: wide.thumbnail, name: "Photo")
        history.begin("Convert to 8-Bit", document: first, selection: nil)
        history.end(document: document, selection: nil)
        #expect(history.retainedBytes(current: document) == 200 * 100 * 8)
        _ = history.undo()
        #expect(history.retainedBytes(current: first) == 0)
        #expect(history.retainedBytes(current: nil) == Plain.retained(by: history.keptDocuments, current: nil))
    }

    /// One edit looks at its own documents' layers, however many steps there are: with 330 layers it once looked at some 60,000.
    @Test func anEditDoesNotLookThroughEveryStep() throws {
        var random = SavedWorkFuzzTests.Seeded(state: 4)
        let image = try Self.picture(40, 30, &random)
        var document = CanvasDocument(width: 40, height: 30)
        document.layers = (0..<330).map { _ in ImageLayer(asset: ImportedImage(image: image, thumbnail: image, name: "L"), origin: .zero) }
        let history = DocumentHistory()
        for step in 0..<130 {
            let before = document, looked = history.layersCounted
            document.layers[step % 330].opacity = 0.5
            history.begin("Layer Opacity", document: before, selection: nil)
            history.end(document: document, selection: nil)
            // The step coming in, and past the limit the one going out.
            #expect(history.layersCounted - looked <= 4 * 330)
        }
        #expect(history.undoCount == 100)
    }
}
