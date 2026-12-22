import AppKit
import Testing
@testable import Compositor

/// Film simulation's side of the document: the layer a render reads, and the render put back over it as a new layer.
/// Renders are stand-ins here (flat colors, ramps): what matters is where they land and what becomes of their pixels.
@MainActor
struct FilmApplyTests {
    typealias Color = (Int, Int, Int)
    private let red: Color = (255, 0, 0), white: Color = (255, 255, 255), blue: Color = (0, 0, 255)
    private let green: Color = (0, 255, 0), yellow: Color = (255, 255, 0)

    private func rgb(_ color: Color) -> CGColor {
        CGColor(srgbRed: CGFloat(color.0) / 255, green: CGFloat(color.1) / 255, blue: CGFloat(color.2) / 255, alpha: 1)
    }

    /// An 8-bit layer's pixels, left half and right half.
    private func photo(_ width: Int, _ height: Int, _ left: Color, _ right: Color, name: String = "Photo") throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(rgb(left))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(rgb(right))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: name)
    }

    /// A stand-in render: 16-bit in a layout unlike the app's own (straight alpha, big-endian, padded rows), so it has
    /// to be read properly. `value` gives each pixel's channels, 0...65535.
    private func render(_ width: Int, _ height: Int, _ value: (Int, Int) -> (Int, Int, Int)) throws -> CGImage {
        let stride = width * 8 + 24
        var bytes = [UInt8](repeating: 0, count: stride * height)
        for y in 0..<height {
            for x in 0..<width {
                let color = value(x, y)
                for (channel, sample) in [color.0, color.1, color.2, 65535].enumerated() {
                    bytes[y * stride + x * 8 + channel * 2] = UInt8(sample >> 8)
                    bytes[y * stride + x * 8 + channel * 2 + 1] = UInt8(sample & 255)
                }
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        return try #require(CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: stride,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private func render(_ width: Int, _ height: Int, _ left: Color, _ right: Color) throws -> CGImage {
        try render(width, height) { x, _ in
            let color = x < width / 2 ? left : right
            return (color.0 * 257, color.1 * 257, color.2 * 257)
        }
    }

    /// A blue 200 × 120 canvas under a 100 × 60 photo, red on the left and white on the right, which is active.
    private func scene() throws -> (session: EditorSession, back: UUID, photo: UUID) {
        let session = EditorSession()
        session.createDocument(width: 200, height: 120)
        session.insert(try photo(200, 120, blue, blue, name: "Back"))
        let back = try #require(session.activeLayerID)
        session.insert(try photo(100, 60, red, white))
        return (session, back, try #require(session.activeLayerID))
    }

    private func index(_ session: EditorSession, _ id: UUID) throws -> Int {
        try #require(session.document?.layers.firstIndex { $0.id == id })
    }

    private func layer(_ session: EditorSession, _ id: UUID) throws -> ImageLayer {
        try #require(session.document?.layers.first { $0.id == id })
    }

    /// Changes a layer in place, its index read first: reading the document inside its own assignment traps.
    private func edit(_ session: EditorSession, _ id: UUID, _ change: (inout ImageLayer) throws -> Void) throws {
        var layer = try layer(session, id)
        try change(&layer)
        let found = try index(session, id)
        session.document?.layers[found] = layer
    }

    private func place(_ session: EditorSession, _ id: UUID, _ transform: LayerTransform) throws {
        try edit(session, id) { $0.transform = transform }
    }

    /// A mask in a layer's own 100 × 60 grid, hiding its top third.
    private func topHidingMask() throws -> LayerMask {
        let context = try BrushRaster.context(width: 100, height: 60, mask: true)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 20))
        return LayerMask(asset: try LayerMask.asset(from: try #require(context.makeImage())))
    }

    private struct Pixels {
        let width: Int, height: Int
        let bytes: [UInt8]
        subscript(x: Int, y: Int) -> Color {
            let i = (y * width + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }
    }

    private func pixels(_ image: CGImage) throws -> Pixels {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return Pixels(width: image.width, height: image.height,
                      bytes: Array(UnsafeBufferPointer(start: data, count: image.width * image.height * 4)))
    }

    private func composite(_ session: EditorSession) async throws -> Pixels {
        try pixels(try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image)
    }

    private func near(_ a: Color, _ b: Color, _ tolerance: Int = 2) -> Bool {
        abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
    }

    /// Every pixel of 16-bit RGBA `image`, row by row.
    private func samples(_ image: CGImage) throws -> [UInt16] {
        let context = try DeepLayer.canonical(image)
        let data = try #require(context.data).assumingMemoryBound(to: UInt16.self)
        return Array(UnsafeBufferPointer(start: data, count: image.width * image.height * 4))
    }

    // MARK: Reading

    @Test func theSourceIsTheActivePixelLayer() throws {
        let session = EditorSession()
        #expect(session.filmLayerSource() == nil, "no document")
        session.createDocument(width: 200, height: 120, emptyLayer: true)
        #expect(session.filmLayerSource() == nil, "a blank layer has no pixels")
        session.insert(try photo(100, 60, red, white))
        let id = try #require(session.activeLayerID)
        try place(session, id, LayerTransform(origin: CGPoint(x: 5, y: 5), size: CGSize(width: 30, height: 90), rotation: 40, flipX: true))
        try edit(session, id) { $0.mask = try topHidingMask() }
        let source = try #require(session.filmLayerSource())
        #expect(source.layerID == id && source.name == "Photo")
        #expect(source.image.width == 100 && source.image.height == 60 && source.image.bitsPerComponent == 8)
        let read = try pixels(source.image)
        #expect(near(read[10, 5], red) && near(read[90, 55], white), "its own pixels: not placed, not masked")

        session.toggleLayerVisibility(id)
        #expect(session.filmLayerSource() == nil, "hidden")
        session.toggleLayerVisibility(id)
        session.addAdjustment(.invert, opensEditor: false)
        #expect(session.filmLayerSource() == nil, "an adjustment")
        session.addGroup()
        #expect(session.activeLayer?.isGroup == true && session.filmLayerSource() == nil, "a folder")
        session.selectLayer(id)
        #expect(session.filmLayerSource() != nil)
    }

    @Test func aPaintedSixteenBitLayerIsReadWholeAtSixteenBits() async throws {
        let (session, _, id) = try scene()
        session.convertLayers(toSixteenBit: true)
        session.selectTool(.brush)
        session.brushSettings = BrushSettings(diameter: 10, hardness: 1, red: 0, green: 1, blue: 0)
        // The photo sits at (50, 30) on the canvas.
        session.beginBrush(at: CGPoint(x: 62, y: 60))
        session.continueBrush(at: CGPoint(x: 80, y: 60))
        await session.finishBrush()
        #expect(try layer(session, id).asset?.raster != nil)
        let source = try #require(session.filmLayerSource())
        #expect(source.image.bitsPerComponent == 16 && source.image.width == 100 && source.image.height == 60)
        let read = try pixels(source.image)
        #expect(near(read[20, 30], green), "the paint is in")
        #expect(near(read[20, 5], red) && near(read[90, 30], white))
    }

    @Test func anHDRLayerIsReadClippedToWhiteAtSixteenBits() throws {
        let session = EditorSession()
        let context = try DeepLayer.context(width: 8, height: 8, hdr: true)
        context.setFillColor(try #require(CGColor(colorSpace: DeepLayer.hdrSpace, components: [3, 0.5, 0.5, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let asset = try DeepLayer.wideAsset(try #require(context.makeImage()), name: "HDR")
        #expect(asset.isHDR)
        session.insert(asset)
        let image = try #require(session.filmLayerSource()?.image)
        #expect(image.bitsPerComponent == 16 && !DeepLayer.isHDR(image))
        #expect(try samples(image)[0] == 65535)
    }

    // MARK: Adding

    @Test func theFilmLayerCoversAScaledTurnedFlippedSourceExactly() async throws {
        let (session, back, id) = try scene()
        let transform = LayerTransform(origin: CGPoint(x: 37, y: 19), size: CGSize(width: 130, height: 66), rotation: 25, flipX: true)
        try place(session, id, transform)
        let before = try await composite(session)
        session.history.markSaved()
        let count = session.history.undoCount
        let source = try #require(session.filmLayerSource())
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Photo (Portra)", from: source)

        let layers = try #require(session.document?.layers)
        let film = try #require(layers.last)
        #expect(layers.map(\.id) == [back, id, film.id])
        #expect(session.activeLayerID == film.id && film.name == "Photo (Portra)" && film.parentID == nil)
        #expect(film.transform == transform && film.mask == nil && film.opacity == 1 && film.blendMode == .normal)
        let asset = try #require(film.asset)
        #expect(asset.deep == nil && asset.image.width == 100 && asset.image.height == 60)
        #expect(try asset.image.bitmapInfo == BrushRaster.context(width: 1, height: 1, mask: false).bitmapInfo,
                "in the layout layers are painted in")
        #expect(try layer(session, id).asset?.image === source.image, "the source is left as it was")
        #expect(session.history.undoCount == count + 1 && session.history.undoName == "Film Simulation" && session.isModified)

        let after = try await composite(session)
        var outside = 0, turnedGreen = 0, turnedYellow = 0, wrong = 0
        for y in 0..<120 {
            for x in 0..<200 {
                let was = before[x, y], now = after[x, y]
                if was == blue { outside += 1; if now != blue { wrong += 1 } }
                else if was == red { turnedGreen += 1; if !near(now, green) { wrong += 1 } }
                else if was == white { turnedYellow += 1; if !near(now, yellow) { wrong += 1 } }
            }
        }
        #expect(wrong == 0, "film where the photo was, half for half, and nowhere else")
        #expect(outside > 10_000 && turnedGreen > 3_000 && turnedYellow > 3_000)

        session.undo()
        #expect(session.document?.layers.map(\.id) == [back, id] && !session.isModified)
        #expect(try await composite(session).bytes == before.bytes)
        session.redo()
        #expect(session.document?.layers.map(\.id) == [back, id, film.id] && session.isModified)
        #expect(try await composite(session).bytes == after.bytes)
    }

    @Test func theFilmLayerTakesTheSourcesMaskOpacityAndBlendMode() async throws {
        let (session, back, id) = try scene()
        try edit(session, id) {
            $0.mask = try topHidingMask()
            $0.opacity = 0.5
            $0.blendMode = .screen
            $0.effects = LayerEffects(shadow: ShadowEffect())
        }
        let original = try layer(session, id)
        let before = try await composite(session)
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: session.filmLayerSource())
        let film = try #require(session.activeLayer)
        #expect(film.mask == original.mask && film.opacity == 0.5 && film.blendMode == .screen && film.effects == nil)
        let after = try await composite(session)
        #expect(after[60, 35] == before[60, 35] && after[60, 35] == blue, "still hidden where the mask hides")
        #expect(!near(after[60, 70], before[60, 70]))

        // Alone over the background, the film shows as the photo did: half screened.
        session.toggleLayerVisibility(id)
        let alone = try await composite(session)
        #expect(near(alone[60, 70], (0, 128, 255), 3), "green screened on blue at half strength")
        #expect(try layer(session, back).asset != nil)
    }

    @Test func aClippedSourcesFilmIsClippedToTheSameLayer() throws {
        let (session, back, id) = try scene()
        session.toggleClippingMask(id)
        #expect(try layer(session, id).maskSourceID == back)
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: session.filmLayerSource())
        let film = try #require(session.activeLayer)
        #expect(film.maskSourceID == back)
        #expect(session.document?.layers.map(\.id) == [back, id, film.id])
    }

    @Test func theFilmOfAClippingBaseJoinsItsGroup() async throws {
        let (session, back, id) = try scene()
        session.insert(try photo(20, 20, yellow, yellow, name: "Clipped"))
        let clipped = try #require(session.activeLayerID)
        session.toggleClippingMask(clipped)
        #expect(try layer(session, clipped).maskSourceID == id)
        try edit(session, id) {
            $0.mask = try topHidingMask()
            $0.opacity = 0.5
        }
        session.selectLayer(id)
        try session.addFilmLayer(try render(100, 60, green, green), named: "Film", from: session.filmLayerSource())
        let film = try #require(session.activeLayer)
        #expect(session.document?.layers.map(\.id) == [back, id, film.id, clipped])
        let above = try layer(session, clipped)
        #expect(film.maskSourceID == id && above.maskSourceID == id, "the group stays whole")
        #expect(film.opacity == 1 && film.blendMode == .normal && film.mask == nil, "the stack already gives them")
        let after = try await composite(session)
        #expect(near(after[60, 70], (0, 128, 128), 3), "the film alone at the base's half strength: \(after[60, 70])")
        #expect(after[60, 35] == blue, "hidden where the base's mask hides")
    }

    @Test func theFilmLayerStaysInItsSourcesFolder() throws {
        let (session, _, id) = try scene()
        session.groupSelectedLayers()
        let folder = try #require(session.activeLayerID)
        session.selectLayer(id)
        session.collapsedGroupIDs = [folder]
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: session.filmLayerSource())
        let film = try #require(session.activeLayer)
        #expect(film.parentID == folder && !session.collapsedGroupIDs.contains(folder))
        #expect(try index(session, film.id) == index(session, id) + 1)
    }

    @Test func aRenderOfAnotherShapeIsFittedInsideTheLayersFrame() async throws {
        let (session, _, id) = try scene()
        var transform = LayerTransform(origin: CGPoint(x: 60, y: 30), size: CGSize(width: 80, height: 48), rotation: 90, flipY: true)
        try place(session, id, transform)
        try edit(session, id) { $0.mask = try topHidingMask() }
        let source = try #require(session.filmLayerSource())

        // The film edge: larger than the frame and squarer.
        try session.addFilmLayer(try render(120, 100, green, green), named: "Edge", from: source)
        var film = try #require(session.activeLayer)
        #expect(film.asset?.image.width == 120 && film.asset?.image.height == 100, "every pixel of it kept")
        #expect(abs(film.transform.size.width - 57.6) < 0.001 && abs(film.transform.size.height - 48) < 0.001)
        #expect(abs(film.transform.center.x - transform.center.x) < 0.001 && abs(film.transform.center.y - transform.center.y) < 0.001)
        #expect(film.transform.rotation == 90 && film.transform.flipY && !film.transform.flipX)
        #expect(film.mask?.placement == transform, "the mask stays where it was on the document")
        _ = try await composite(session)
        session.undo()

        // A layer stretched out of proportion: the picture inside the edge is stretched the same.
        transform = LayerTransform(origin: CGPoint(x: 20, y: 40), size: CGSize(width: 100, height: 30))
        try place(session, id, transform)
        session.selectLayer(id)
        try session.addFilmLayer(try render(120, 100, green, green), named: "Edge", from: source)
        film = try #require(session.activeLayer)
        #expect(abs(film.transform.size.width - 72) < 0.001 && abs(film.transform.size.height - 30) < 0.001)
        #expect(film.transform.center == transform.center)
        session.undo()

        // The same shape at another size covers the layer's frame exactly, its mask moved to the new pixel grid.
        session.selectLayer(id)
        try session.addFilmLayer(try render(50, 30, green, green), named: "Preview", from: source)
        #expect(session.activeLayer?.transform == transform && session.activeLayer?.mask?.placement == nil)
        #expect(session.activeLayer?.mask?.asset.image.width == 50 && session.activeLayer?.mask?.asset.image.height == 30)
        // The layer spans x 20..<120, y 40..<70, its top third hidden.
        let after = try await composite(session)
        #expect(after[40, 45] == blue && near(after[40, 60], green) && near(after[100, 60], green))
    }

    @Test func aSelectionLimitsTheFilmAsItLimitsAFilter() async throws {
        let (session, _, id) = try scene()
        try edit(session, id) { $0.mask = try topHidingMask() }
        // The photo covers x 50..<150, y 30..<90, its top 20 rows hidden.
        session.applySelection(CGPath(rect: CGRect(x: 0, y: 0, width: 80, height: 120), transform: nil), mode: .replace, name: "Select")
        let selection = try #require(session.selection)
        let before = try await composite(session)
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: session.filmLayerSource())
        #expect(session.selection == selection, "kept, as a filter keeps it")
        let film = try #require(session.activeLayer)
        #expect(film.mask != nil && film.mask?.placement == nil && film.mask?.asset.image.width == 100)
        #expect(try film.asset?.image.width == 100 && near(pixels(try #require(film.asset?.image))[90, 5], yellow),
                "the whole render is kept")
        let after = try await composite(session)
        #expect(near(after[60, 70], green) && near(after[79, 70], green), "inside")
        #expect(near(after[81, 70], red) && near(after[140, 70], white), "outside")
        #expect(after[60, 40] == blue && before[60, 40] == blue, "and still hidden by the source's mask")

        session.undo()
        session.selectLayer(id)
        session.document?.selection = DocumentSelection(path: CGMutablePath())
        let count = session.document?.layers.count
        #expect(throws: FilmError.self) {
            try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: session.filmLayerSource())
        }
        #expect(session.document?.layers.count == count)
    }

    @Test func aSoftSelectionOverATurnedSourceMasksTheFilmWhereItLies() async throws {
        let (session, _, id) = try scene()
        try place(session, id, LayerTransform(origin: CGPoint(x: 50, y: 30), size: CGSize(width: 100, height: 60), rotation: 180))
        session.applySelection(CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 120), transform: nil), mode: .replace, name: "Select")
        session.document?.selection?.feather = 8
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: session.filmLayerSource())
        let after = try await composite(session)
        // Turned half way round, the white side is on the left, and selected.
        #expect(near(after[60, 60], yellow) && near(after[140, 60], red))
        let edge = after[100, 60]
        #expect(!near(edge, yellow, 20) && !near(edge, red, 20), "faded at the edge: \(edge)")
    }

    // MARK: Depth

    @Test func aSixteenBitSourceKeepsTheRendersPrecision() throws {
        let (session, _, id) = try scene()
        session.convertLayers(toSixteenBit: true)
        let source = try #require(session.filmLayerSource())
        #expect(source.image.bitsPerComponent == 16 && source.layerID == id)
        // Two 8-bit steps spread over the width.
        let ramp = try render(100, 60) { x, _ in (30_000 + x * 5, 20_000, 10_000) }
        try session.addFilmLayer(ramp, named: "Film", from: source)
        let deep = try #require(session.activeLayer?.asset?.deep)
        let values = try samples(deep)
        for x in 0..<100 { #expect(abs(Int(values[x * 4]) - (30_000 + x * 5)) <= 2) }
        #expect(session.activeLayer?.asset?.image.bitsPerComponent == 8)
    }

    @Test func anEightBitSourceInADocumentWithASixteenBitLayerGivesASixteenBitLayer() throws {
        let (session, back, id) = try scene()
        session.selectLayer(back)
        session.convertLayers(toSixteenBit: true)
        session.selectLayer(id)
        let source = try #require(session.filmLayerSource())
        #expect(source.image.bitsPerComponent == 8)
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: source)
        #expect(session.activeLayer?.asset?.deep != nil)
    }

    // MARK: No source

    @Test func withNoDocumentTheRenderMakesOne() throws {
        let session = EditorSession()
        session.showsNewDocument = true
        try session.addFilmLayer(try render(300, 200, green, yellow), named: "DSC_0001", from: nil)
        let document = try #require(session.document)
        #expect(document.width == 300 && document.height == 200 && document.layers.count == 1)
        let film = try #require(session.activeLayer)
        #expect(film.name == "DSC_0001" && film.transform == LayerTransform(origin: .zero, size: CGSize(width: 300, height: 200)))
        #expect(film.asset?.deep != nil, "a RAW stays 16-bit, as imported ones do")
        #expect(session.isModified && !session.showsNewDocument)
    }

    @Test func withNoSourceItGoesIntoTheOpenDocument() throws {
        let (session, back, id) = try scene()
        session.selectLayer(back)
        let count = session.history.undoCount
        try session.addFilmLayer(try render(100, 40, green, yellow), named: "Film", from: nil)
        let film = try #require(session.activeLayer)
        #expect(session.document?.layers.map(\.id) == [back, film.id, id], "above the active layer")
        #expect(film.transform == LayerTransform(origin: CGPoint(x: 50, y: 40), size: CGSize(width: 100, height: 40)))
        #expect(session.document?.width == 200 && session.history.undoCount == count + 1)
        session.undo()
        #expect(session.document?.layers.map(\.id) == [back, id])
    }

    @Test func aDeletedSourceOrAnotherDocumentTakesTheRenderAsNew() throws {
        let (session, back, id) = try scene()
        let source = try #require(session.filmLayerSource())
        session.deleteLayer(id)
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: source)
        #expect(session.document?.layers.map(\.id) == [back, try #require(session.activeLayerID)])
        #expect(session.activeLayer?.transform.origin == CGPoint(x: 50, y: 30))

        session.clearProject()
        session.createDocument(width: 60, height: 40)
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: source)
        #expect(session.document?.width == 60 && session.document?.layers.count == 1)
        #expect(session.activeLayer?.transform.origin == CGPoint(x: -20, y: -10), "centered, as an import is")

        session.clearProject()
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: source)
        #expect(session.document?.width == 100 && session.document?.height == 60)
        #expect(session.activeLayer?.asset?.deep == nil, "its source was 8-bit")
    }

    @Test func aSourceMovedSinceItWasReadIsCoveredWhereItIsNow() throws {
        let (session, _, id) = try scene()
        let source = try #require(session.filmLayerSource())
        let moved = LayerTransform(origin: CGPoint(x: 3, y: 4), size: CGSize(width: 50, height: 30))
        try place(session, id, moved)
        try session.addFilmLayer(try render(100, 60, green, yellow), named: "Film", from: source)
        #expect(session.activeLayer?.transform == moved)
    }

    // MARK: Other edits

    @Test func anOpenFilterRefusesTheRenderAndAPendingCropIsDropped() async throws {
        let (session, _, _) = try scene()
        let source = try #require(session.filmLayerSource())
        let image = try render(100, 60, green, yellow)
        session.beginFilter(.gaussianBlur)
        #expect(session.filterEdit != nil)
        let count = session.history.undoCount
        #expect(throws: FilmError.self) { try session.addFilmLayer(image, named: "Film", from: source) }
        #expect(session.document?.layers.count == 2 && session.history.undoCount == count && session.filterEdit != nil)
        session.cancelFilter()

        session.cropRect = CGRect(x: 0, y: 0, width: 50, height: 50)
        try session.addFilmLayer(image, named: "Film", from: source)
        #expect(session.cropRect == nil && session.document?.layers.count == 3)
    }

    // MARK: Saving

    @Test func savingAndReopeningKeepsTheFilmLayer() async throws {
        let (session, back, id) = try scene()
        session.convertLayers(toSixteenBit: true)
        session.toggleClippingMask(id)
        try place(session, id, LayerTransform(origin: CGPoint(x: 37, y: 19), size: CGSize(width: 130, height: 66), rotation: 25))
        try edit(session, id) { $0.mask = try topHidingMask() }
        session.applySelection(CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 120), transform: nil), mode: .replace, name: "Select")
        let ramp = try render(100, 60) { x, y in (30_000 + x * 5, y * 700, 10_000) }
        try session.addFilmLayer(ramp, named: "Film", from: session.filmLayerSource())
        let film = try #require(session.activeLayer)
        let before = try await composite(session)

        let project = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".comp")
        defer { try? FileManager.default.removeItem(at: project) }
        let snapshot = try #require(session.projectSnapshot())
        #expect(snapshot.manifest.version == ProjectManifest.current)
        try await ProjectStore.shared.save(snapshot, to: project)
        let reopened = EditorSession()
        reopened.installProject(try await ProjectStore.shared.load(from: project), from: project)
        let loaded = try layer(reopened, film.id)
        #expect(loaded.name == "Film" && loaded.transform == film.transform && loaded.maskSourceID == back && loaded.mask != nil)
        #expect(try samples(try #require(loaded.asset?.deep)) == samples(try #require(film.asset?.deep)))
        #expect(try pixels(try #require(loaded.asset?.image)).bytes == pixels(try #require(film.asset?.image)).bytes)
        // Within a level: a layer that was converted to 16 bits keeps its 8-bit picture until it is opened again.
        let after = try await composite(reopened).bytes
        #expect(zip(after, before.bytes).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        // Without it, the film is byte for byte what it was.
        reopened.toggleLayerVisibility(id)
        session.toggleLayerVisibility(id)
        #expect(try await composite(reopened).bytes == composite(session).bytes)
    }
}
