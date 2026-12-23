import AppKit
import Testing
@testable import Compositor

/// A picture whose pixels can't be read until it is let go, so whatever composites it is still at it for as long as a test
/// looks, however busy the Mac is.
nonisolated final class HeldImage: @unchecked Sendable {
    let image: CGImage
    private let gate: Gate

    private final class Gate: @unchecked Sendable {
        let pixels: CGContext
        private let opened = NSCondition()
        private var isOpen = false, waiting = 0
        init(_ pixels: CGContext) { self.pixels = pixels }
        var isAwaited: Bool { opened.withLock { waiting > 0 } }
        func open() { opened.withLock { isOpen = true; opened.broadcast() } }
        func close() { opened.withLock { isOpen = false } }
        func wait() { opened.withLock { waiting += 1; while !isOpen { opened.wait() }; waiting -= 1 } }
    }

    init(_ pixels: CGContext) throws {
        let gate = Gate(pixels)
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: { info in
            guard let info else { return nil }
            let gate = Unmanaged<Gate>.fromOpaque(info).takeUnretainedValue()
            gate.wait()
            return gate.pixels.data.map(UnsafeRawPointer.init)
        }, releaseBytePointer: { _, _ in }, getBytesAtPosition: { info, buffer, position, count in
            guard let info else { return 0 }
            let gate = Unmanaged<Gate>.fromOpaque(info).takeUnretainedValue()
            gate.wait()
            guard let data = gate.pixels.data else { return 0 }
            let length = min(count, gate.pixels.bytesPerRow * gate.pixels.height - Int(position))
            memcpy(buffer, data + Int(position), length)
            return length
        }, releaseInfo: { info in if let info { Unmanaged<Gate>.fromOpaque(info).release() } })
        let provider = try #require(CGDataProvider(directInfo: Unmanaged.passRetained(gate).toOpaque(),
                                                   size: off_t(pixels.bytesPerRow * pixels.height), callbacks: &callbacks))
        let space = try #require(pixels.colorSpace)
        image = try #require(CGImage(width: pixels.width, height: pixels.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: pixels.bytesPerRow, space: space, bitmapInfo: pixels.bitmapInfo, provider: provider,
                                     decode: nil, shouldInterpolate: true, intent: .defaultIntent))
        self.gate = gate
    }

    func letGo() { gate.open() }
    /// Held again, once something that isn't to be caught at it has read the pixels.
    func holdAgain() { gate.close() }
    /// Something has asked for the pixels, and waits for them.
    var isAwaited: Bool { gate.isAwaited }
}

/// Layers composited away from the canvas (`SnapshotCompositor`), in strips drawn at once: the picture drawn whole, the one
/// the canvas shows, and what merging, copying and selecting make of it.
@MainActor
struct SnapshotCompositorTests {
    enum Depth: String, CaseIterable { case eight, sixteen, hdr }
    private static let width = 150, height = 110

    /// Ramps that differ in every channel, with see-through parts when `soft`.
    private static func ramp(_ width: Int, _ height: Int, soft: Bool) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let alpha = soft ? 40 + (x * 215) / width : 255, i = y * context.bytesPerRow + x * 4
            bytes[i] = UInt8((x * 255 / width) * alpha / 255)
            bytes[i + 1] = UInt8((y * 255 / height) * alpha / 255)
            bytes[i + 2] = UInt8(((x * 7 + y * 13) % 256) * alpha / 255)
            bytes[i + 3] = UInt8(alpha)
        } }
        return try #require(context.makeImage())
    }

    private static func mask(_ width: Int, _ height: Int) throws -> LayerMask {
        let context = try BrushRaster.context(width: width, height: height, mask: true)
        for row in 0..<height {
            context.setFillColor(gray: CGFloat(row) / CGFloat(height - 1), alpha: 1)
            context.fill(CGRect(x: 0, y: row, width: width * 4 / 5, height: 1))
        }
        return LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
    }

    private func image(_ picture: CGImage, _ name: String) -> ImportedImage { ImportedImage(image: picture, thumbnail: picture, name: name) }

    private func session(_ depth: Depth) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: Self.width, height: Self.height)
        let photo = try Self.ramp(Self.width, Self.height, soft: false)
        if depth == .hdr {
            let context = try DeepLayer.context(width: Self.width, height: Self.height, hdr: true)
            BrushRaster.draw(photo, in: CGRect(x: 0, y: 0, width: Self.width, height: Self.height), mask: false, context: context)
            context.setFillColor(try #require(CGColor(colorSpace: DeepLayer.hdrSpace, components: [2.5, 1.7, 1.2, 1])))
            context.fill(CGRect(x: 20, y: 15, width: 40, height: 60))
            session.insert(try DeepLayer.wideAsset(try #require(context.makeImage()), name: "Photo"))
            #expect(session.activeLayer?.asset?.isHDR == true)
        } else {
            session.insert(image(photo, "Photo"))
            if depth == .sixteen { session.convertLayers(toSixteenBit: true) }
        }
        return session
    }

    private func change(_ session: EditorSession, _ body: (inout ImageLayer) throws -> Void) throws {
        let index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        var layer = try #require(session.document?.layers[index])
        try body(&layer)
        session.document?.layers[index] = layer
    }

    private func bytes(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data) as Data }

    /// The layers drawn by the canvas's own drawing, at `depth`: 16-bit and HDR ones from their own pixels.
    private func canvas(_ session: EditorSession, _ depth: Depth) throws -> CGImage {
        var document = try #require(session.document)
        let deep = depth != .eight, hdr = depth == .hdr
        if deep {
            document.layers = try document.layers.map { layer in
                guard let asset = layer.asset, let pixels = try DeepLayer.flattened(asset) else { return layer }
                var copy = layer
                copy.asset = ImportedImage(image: pixels, thumbnail: asset.thumbnail, name: asset.name)
                return copy
            }
        }
        let context = deep ? try DeepLayer.context(width: Self.width, height: Self.height, hdr: hdr)
            : try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
        session.drawLiveComposite(document, in: context, sixteenBit: deep, hdr: hdr)
        return try #require(context.makeImage())
    }

    /// Any number of strips, down to a few rows each, against the picture drawn whole; and the document as shown, which a
    /// merge or a selection takes, against what is saved and what the canvas draws.
    private func expectStripsMatch(_ session: EditorSession, _ depth: Depth, _ what: String) throws {
        let snapshot = try #require(session.projectSnapshot())
        func made(_ strips: Int) throws -> Data {
            try bytes(try SnapshotCompositor.composite(snapshot, sixteenBit: depth != .eight, hdr: depth == .hdr, strips: strips))
        }
        let whole = try made(1)
        for strips in [2, 3, 13] { #expect(try made(strips) == whole, "\(depth.rawValue)-bit \(what), \(strips) strips") }
        // Grain and Add Noise are drawn anew each time.
        guard session.document?.layers.contains(where: { $0.adjustment?.kind == .grain || $0.adjustment?.kind == .addNoise }) == false else { return }
        let shown = try #require(session.shownSnapshot())
        #expect(try bytes(try SnapshotCompositor.composite(shown, sixteenBit: depth != .eight, hdr: depth == .hdr)) == whole, "\(depth.rawValue)-bit \(what), as shown")
        let drawn = try bytes(try canvas(session, depth))
        #expect(drawn == whole, "\(depth.rawValue)-bit \(what), as the canvas draws it")
    }

    @Test(arguments: Depth.allCases) func stripsBlendAsTheWholeDoes(_ depth: Depth) throws {
        for mode in LayerBlendMode.allCases {
            let session = try session(depth)
            session.insert(image(try Self.ramp(90, 70, soft: true), "Patch"))
            try change(session) {
                $0.blendMode = mode
                $0.opacity = 0.8
                $0.transform.origin = CGPoint(x: 21.5, y: 13)
                $0.transform.rotation = 9
                $0.mask = try Self.mask(70, 50)
            }
            try expectStripsMatch(session, depth, "blended \(mode.rawValue)")
        }
    }

    /// Scaled, turned and flipped layers, with masks lying apart from them.
    @Test(arguments: Depth.allCases) func stripsScaleAsTheWholeDoes(_ depth: Depth) throws {
        let sizes: [(CGSize, CGFloat, Bool)] = [(CGSize(width: 47, height: 31), 0, false), (CGSize(width: 19, height: 14), 13, true),
                                                (CGSize(width: 301.5, height: 213), 0, true), (CGSize(width: 240, height: 160), -31, false)]
        for sampling in LayerSampling.allCases {
            for (size, rotation, flip) in sizes {
                let session = try session(depth)
                session.insert(image(try Self.ramp(90, 70, soft: true), "Patch"))
                try change(session) {
                    $0.transform = LayerTransform(origin: CGPoint(x: 11.3, y: 7.6), size: size)
                    $0.transform.sampling = sampling
                    $0.transform.rotation = rotation
                    $0.transform.flipX = flip
                    $0.mask = try Self.mask(40, 60)
                    $0.mask?.placement = LayerTransform(origin: CGPoint(x: 14.4, y: 6.2), size: CGSize(width: 83, height: 91))
                    $0.mask?.isLinked = false
                }
                try expectStripsMatch(session, depth, "\(sampling.rawValue) \(size) turned \(rotation)")
            }
        }
    }

    /// Every adjustment layer, half through a mask: the ones that change each color on its own are drawn in strips, the
    /// rest (a blur, a vignette) whole however many are asked for.
    @Test(arguments: Depth.allCases) func stripsAdjustAsTheWholeDoes(_ depth: Depth) throws {
        for kind in AdjustmentKind.allCases {
            let session = try session(depth)
            session.addAdjustment(kind, opensEditor: false)
            try change(session) {
                $0.opacity = 0.7
                $0.mask = try Self.mask(60, 40)
                switch kind {
                case .curves: $0.adjustment?.curves.channels[0].insert(CurvePoint(x: 96, y: 150), at: 1)
                case .levels: $0.adjustment?.levels.ranges[0].gamma = 1.7
                case .hsv: $0.adjustment?.hue = 40
                case .exposure: $0.adjustment?.exposure.exposure = 0.7
                default: break
                }
            }
            try expectStripsMatch(session, depth, "adjusted by \(kind.rawValue)")
        }
    }

    /// Effects, clipped layers and adjustments, a folder with a mask and an opacity, and paint.
    @Test(arguments: Depth.allCases) func stripsStackAsTheWholeDoes(_ depth: Depth) async throws {
        let session = try session(depth)
        session.selectTool(.brush)
        session.brushSettings = BrushSettings(diameter: 14, hardness: 0.4, red: 0.9, green: 0.2, blue: 0.1)
        session.beginBrush(at: CGPoint(x: 10, y: 15))
        session.continueBrush(at: CGPoint(x: 140, y: 95))
        await session.finishBrush()
        try expectStripsMatch(session, depth, "painted")
        session.insert(image(try Self.ramp(90, 70, soft: true), "Base"))
        let base = try #require(session.activeLayerID)
        try change(session) {
            $0.effects = LayerEffects(stroke: StrokeEffect(), shadow: ShadowEffect(), outerGlow: OuterGlowEffect())
            $0.transform.origin = CGPoint(x: 30, y: 20)
        }
        session.insert(image(try Self.ramp(Self.width, Self.height, soft: false), "Clipped"))
        session.toggleClippingMask(try #require(session.activeLayerID))
        try change(session) { $0.blendMode = .multiply }
        session.addAdjustment(.invert, opensEditor: false)
        session.toggleClippingMask(try #require(session.activeLayerID))
        try expectStripsMatch(session, depth, "with effects and clipped layers")
        session.selectLayer(base)
        session.groupSelectedLayers()
        let folder = try #require(session.document?.layers.firstIndex { $0.isGroup })
        session.document?.layers[folder].opacity = 0.6
        session.document?.layers[folder].mask = try Self.mask(50, 30)
        try expectStripsMatch(session, depth, "in a folder")
        session.document?.layers[folder].mask?.isEnabled = false
        let patch = try #require(session.document?.layers.firstIndex { $0.id == base })
        session.document?.layers[patch].mask = try Self.mask(30, 40)
        session.document?.layers[patch].mask?.isEnabled = false
        try expectStripsMatch(session, depth, "with its masks off")
        session.document?.layers[folder].isVisible = false
        try expectStripsMatch(session, depth, "with the folder hidden")
    }

    /// Scaled up, a strip's last rows are made from ones past its end. The strips go first: Core Graphics keeps a layer it
    /// has drawn whole and then draws parts of it from that.
    @Test(arguments: [false, true]) func stripsJoinWithoutASeam(sixteenBit: Bool) throws {
        let session = EditorSession()
        session.createDocument(width: 1200, height: 1700)
        session.insert(image(try Self.ramp(600, 850, soft: false), "Photo"))
        try change(session) { $0.transform = LayerTransform(origin: CGPoint(x: -40, y: -60), size: CGSize(width: 1290, height: 1827)) }
        let snapshot = try #require(session.projectSnapshot())
        let strips = try bytes(try SnapshotCompositor.composite(snapshot, sixteenBit: sixteenBit, strips: 16))
        let whole = try bytes(try SnapshotCompositor.composite(snapshot, sixteenBit: sixteenBit, strips: 1))
        #expect(strips == whole)
    }

    /// What is composited away from the canvas is what the canvas shows: with a blend mode only being tried, and with
    /// layers held back to compare; and any part of it is that part of the whole.
    @Test func theShownPictureIsTheCanvas() throws {
        let session = try session(.eight)
        session.insert(image(try Self.ramp(90, 70, soft: true), "Patch"))
        let patch = try #require(session.activeLayerID)
        try change(session) { $0.transform.origin = CGPoint(x: 30, y: 20) }
        session.addAdjustment(.invert, opensEditor: false)
        let invert = try #require(session.activeLayerID)
        try change(session) { $0.mask = try Self.mask(60, 40) }
        func expectSame(_ what: String) throws {
            let document = try #require(session.document)
            let context = try BrushRaster.context(width: Self.width, height: Self.height, mask: false)
            session.drawLiveComposite(document, in: context)
            let snapshot = try #require(session.shownSnapshot()), canvas = try #require(context.makeImage())
            let shown = try SnapshotCompositor.composite(snapshot)
            #expect(try bytes(shown) == bytes(canvas), "\(what)")
            #expect(shown.bitmapInfo == context.bitmapInfo, "in the layout layers are painted in")
            let region = CGRect(x: 17, y: 23, width: 70, height: 60)
            let part = try SnapshotCompositor.composite(snapshot, region: region, strips: 4)
            let cut = try BrushRaster.copy(try #require(shown.cropping(to: region)))
            let expected = try #require(cut.makeImage())
            #expect(try bytes(part) == bytes(expected), "\(what), part of it")
        }
        try expectSame("as it is")
        session.selectLayer(patch)
        session.previewBlendMode(.difference, for: patch)
        #expect(session.blendPreview != nil)
        try expectSame("a blend mode being tried")
        session.previewBlendMode(nil, for: nil)
        session.document?.compareHidden = [invert]
        try expectSame("a layer held back")
    }

    /// A merge or a stamp with an HDR layer in it is one too, its light still as bright.
    @Test(arguments: [false, true]) func lightBrighterThanWhiteIsKept(stamping: Bool) async throws {
        let session = try session(.hdr)
        session.insert(image(try Self.ramp(90, 70, soft: true), "Patch"))
        try change(session) { $0.transform.origin = CGPoint(x: 60, y: 40) }
        func brightest(_ image: CGImage) throws -> Float {
            try bytes(image).withUnsafeBytes { $0.bindMemory(to: Float16.self).max().map(Float.init) } ?? 0
        }
        let before = try brightest(try #require(session.document?.layers.first?.asset?.deep))
        if stamping { await session.stampVisible() } else { await session.mergeLayers() }
        #expect(session.document?.layers.count == (stamping ? 3 : 1) && session.brushError == nil)
        let made = try #require(session.activeLayer?.asset), deep = try #require(made.deep)
        #expect(made.isHDR && before > 1.5)
        #expect(abs(try brightest(deep) - before) < 0.01, "\(before)")
    }

    /// A folder selected along with a layer inside it merges whole, as one layer where the folder was.
    @Test func aFolderAndALayerInItMergeTogether() async throws {
        let session = try session(.eight)
        let one = try Self.ramp(90, 70, soft: true)
        session.addGroup()
        let folder = try #require(session.activeLayerID)
        session.insert(ImportedImage(image: one, thumbnail: one, name: "Inside"))
        let inside = try #require(session.activeLayerID)
        #expect(session.placeLayer(inside, in: folder))
        session.selectLayers([folder, inside], primary: inside)
        await session.mergeLayers()
        #expect(session.document?.layers.count == 2, "the photo and the merged layer")
        #expect(session.activeLayer?.parentID == nil && session.activeLayer?.isGroup == false && session.brushError == nil)
        #expect(throws: Never.self) { try LayerHierarchy.validate(session.document?.layers.map(\.hierarchyRecord) ?? []) }
    }

    /// Layers clipped to one base are clipped to it still once merged; one that isn't takes the clipping of the other into
    /// its pixels. Either way the picture stays as it was.
    @Test(arguments: ["down", "selected", "unclipped"], [false, true])
    func mergingClippedLayersKeepsThePicture(_ how: String, sixteenBit: Bool) async throws {
        let session = try session(.eight), background = try #require(session.activeLayerID)
        // See-through in places where the result is clipped to it, and solid where the clipping goes into the pixels.
        session.insert(image(try Self.ramp(70, 60, soft: how != "unclipped"), "Base"))
        let base = try #require(session.activeLayerID)
        try change(session) { $0.transform.origin = CGPoint(x: 40, y: 25) }
        var above: [UUID] = []
        for (name, origin) in [("One", CGPoint(x: 10, y: 5)), ("Two", CGPoint(x: 50, y: 40)), ("Three", CGPoint(x: 30, y: 50))] {
            session.insert(image(try Self.ramp(90, 50, soft: true), name))
            try change(session) { $0.transform.origin = origin; $0.opacity = 0.8 }
            if sixteenBit { session.convertLayers(toSixteenBit: true) }
            let id = try #require(session.activeLayerID)
            above.append(id)
            if how != "unclipped" || name == "One" { session.toggleClippingMask(id) }
        }
        #expect(session.document?.layers.filter { $0.maskSourceID == base }.count == (how == "unclipped" ? 1 : 3))
        if how == "selected" { session.selectLayers(Set(above), primary: above[2]) } else { session.selectLayer(above[1]) }
        func shown() throws -> Data { try bytes(try SnapshotCompositor.composite(try #require(session.shownSnapshot()))) }
        let before = try shown(), layers = session.document?.layers, steps = session.history.undoCount
        await session.mergeLayers()
        #expect(session.brushError == nil && session.history.undoCount == steps + 1)
        let merged = try #require(session.activeLayer), after = try #require(session.document?.layers)
        #expect(after.map(\.id) == [background, base, merged.id] + (how == "selected" ? [] : [above[2]]))
        #expect(merged.maskSourceID == (how == "unclipped" ? nil : base) && (merged.asset?.deep != nil) == sixteenBit)
        #expect(throws: Never.self) { try LiveMaskGraph.validate(after.map(\.hierarchyRecord)) }
        let worst = zip(before, try shown()).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 4, "rounded once more, and a 16-bit layer dithered: \(worst)")
        session.undo()
        #expect(session.document?.layers == layers)
    }

    /// Layers clipped to different ones, or with the base between them, take each its own clipping into the pixels.
    @Test(arguments: ["two bases", "base between"]) func mergingLayersClippedApartKeepsThePicture(_ how: String) async throws {
        let session = try session(.eight)
        func add(_ name: String, _ width: Int, _ height: Int, at origin: CGPoint, soft: Bool = false) throws -> UUID {
            session.insert(image(try Self.ramp(width, height, soft: soft), name))
            try change(session) { $0.transform.origin = origin }
            return try #require(session.activeLayerID)
        }
        // Side by side, so it makes no difference which is over which.
        let left = try add("Left", 40, 40, at: CGPoint(x: 5, y: 10))
        var merged = [left]
        if how == "two bases" {
            merged = [try add("On Left", 50, 30, at: CGPoint(x: 0, y: 20))]
            session.toggleClippingMask(merged[0])
        }
        let right = try add("Right", 30, 40, at: CGPoint(x: 70, y: 10))
        merged.append(try add("On Right", 60, 20, at: CGPoint(x: 60, y: 20)))
        session.toggleClippingMask(merged[1])
        #expect(session.activeLayer?.maskSourceID == right)
        session.selectLayers(Set(merged), primary: merged[1])
        func shown() throws -> Data { try bytes(try SnapshotCompositor.composite(try #require(session.shownSnapshot()))) }
        let before = try shown(), count = try #require(session.document?.layers.count), snapshot = try #require(session.shownSnapshot())
        #expect(try bytes(try SnapshotCompositor.composite(snapshot, masking: [left, right], strips: 5))
            == bytes(try SnapshotCompositor.composite(snapshot, masking: [left, right], strips: 1)))
        await session.mergeLayers()
        #expect(session.brushError == nil && session.document?.layers.count == count - 1 && session.activeLayer?.maskSourceID == nil)
        let worst = zip(before, try shown()).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 2, "\(worst)")
    }

    /// ⌘E pressed twice merges down twice: the second waits for the first, which is composited off the main thread.
    @Test func mergingAgainMeanwhileWaitsItsTurn() async throws {
        let session = try session(.eight)
        let one = try Self.ramp(90, 70, soft: true), held = try HeldImage(try BrushRaster.copy(one))
        session.insert(image(one, "One"))
        session.insert(ImportedImage(image: one, thumbnail: one, name: "Two"))
        let snapshot = try #require(session.shownSnapshot()), shown = try bytes(try SnapshotCompositor.composite(snapshot))
        try change(session) { $0.asset = ImportedImage(image: held.image, thumbnail: one, name: "Two") }
        let steps = session.history.undoCount
        let first = Task { await session.mergeLayers() }
        while !session.isProjectBusy { await Task.yield() }
        #expect(!session.canEditLayers && session.canMergeLayers, "the window answers, and another ⌘E is taken")
        let second = Task { await session.mergeLayers() }, waiting = session.merging
        while session.merging == waiting { await Task.yield() }
        #expect(session.document?.layers.count == 3, "nothing is merged yet")
        held.letGo()
        await first.value
        await second.value
        #expect(session.document?.layers.count == 1 && session.document?.layers.first?.name == "Photo")
        #expect(session.history.undoCount == steps + 2 && session.merging == nil && !session.isProjectBusy && session.brushError == nil)
        #expect(!session.canMergeLayers, "nothing is left to merge")
        let merged = try #require(session.document?.layers.first?.asset?.image)
        let worst = zip(shown, try bytes(merged)).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 2, "the picture looks as it did, each merge rounding see-through colors once: \(worst)")
        session.undo()
        session.undo()
        #expect(session.document?.layers.map(\.name) == ["Photo", "One", "Two"])
    }

    /// The Magic Wand reading every layer composites them in its own task, and selects what the canvas shows.
    @Test func selectingFromAllLayersLeavesTheWindowAnswering() async throws {
        let session = EditorSession()
        session.createDocument(width: 100, height: 60)
        var held: HeldImage?
        for (color, rect) in [(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), CGRect(x: 0, y: 0, width: 100, height: 60)),
                              (CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1), CGRect(x: 20, y: 10, width: 30, height: 40))] {
            let context = try BrushRaster.context(width: 100, height: 60, mask: false)
            context.setFillColor(color)
            context.fill(rect)
            let thumbnail = try #require(context.makeImage()), picture = try HeldImage(context)
            session.insert(ImportedImage(image: picture.image, thumbnail: thumbnail, name: "Color"))
            held?.letGo()
            held = picture
        }
        // The active layer alone is clear where it is clicked; the picture is red there.
        session.wandSettings.sampleAllLayers = true
        let selecting = Task { await session.magicWand(at: CGPoint(x: 5, y: 5), mode: .replace) }
        while !session.isProjectBusy { await Task.yield() }
        #expect(session.selection == nil, "the window answers while the layers are put together")
        held?.letGo()
        await selecting.value
        let selection = try #require(session.selection)
        #expect(!session.isProjectBusy && selection.path.contains(CGPoint(x: 5, y: 5), using: .winding))
        #expect(!selection.path.contains(CGPoint(x: 30, y: 30), using: .winding), "not the blue on top")
        // Copy Merged takes the same picture, through the selection.
        let copied = try #require(try session.renderMergedPixels())
        let pixels = try bytes(copied.image)
        #expect(Array(pixels.prefix(4)) == [255, 0, 0, 255])
        #expect(pixels[(30 * copied.image.width + 30) * 4 + 3] == 0, "clear outside it")
    }
}
