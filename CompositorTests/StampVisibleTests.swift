import AppKit
import Testing
@testable import Compositor

/// Stamp Visible (⌥⇧⌘E): the picture as it shows, as a new layer above what made it, everything else kept.
@MainActor
struct StampVisibleTests {
    /// The photo's pixels held back (`HeldImage`), so a stamp is still being made for as long as a test looks.
    private func hold(_ session: EditorSession) throws -> HeldImage {
        let layer = try #require(session.document?.layers.first), asset = try #require(layer.asset)
        let held = try HeldImage(try BrushRaster.copy(asset.image))
        session.document?.layers[0].asset = ImportedImage(image: held.image, thumbnail: asset.thumbnail, name: asset.name)
        return held
    }

    private func solid(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, name: String) throws -> ImportedImage {
        let context = try BrushRaster.context(width: 100, height: 60, mask: false)
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: name)
    }

    /// A red photo filling a 100 × 60 canvas, the active layer.
    private func photoSession() throws -> (EditorSession, UUID) {
        let session = EditorSession()
        session.createDocument(width: 100, height: 60)
        session.insert(try solid(1, 0, 0, name: "Photo"))
        return (session, try #require(session.activeLayerID))
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [Int] {
        let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let index = (y * image.width + x) * 4
        return (0..<4).map { Int(bytes[index + $0]) }
    }

    private func shown(_ session: EditorSession) async throws -> [Int] {
        try pixel(try await ImageExporter.shared.render(try #require(session.projectSnapshot())).image, x: 50, y: 30)
    }

    /// With the photo active under an adjustment that shows, the stamp holds the adjusted picture and goes above the
    /// adjustment: left under it, the picture would be adjusted twice.
    @Test func theStampIsThePictureAndLeavesItLookingTheSame() async throws {
        let (session, photo) = try photoSession()
        session.addAdjustment(.invert, opensEditor: false)
        let invert = try #require(session.activeLayerID)
        session.selectLayer(photo)
        let before = try await shown(session), count = session.history.undoCount
        #expect(before == [0, 255, 255, 255], "red, inverted")
        #expect(session.canStampVisible)
        await session.stampVisible()
        let layers = try #require(session.document?.layers)
        #expect(layers.map(\.id).prefix(2) == [photo, invert] && layers.count == 3, "the layers it came from are kept")
        let stamp = try #require(layers.last)
        #expect(session.activeLayerID == stamp.id && stamp.parentID == nil && stamp.adjustment == nil)
        #expect(stamp.name == PortraitRetouchNames.stamp && EditorSession.isStamp(stamp))
        #expect(stamp.transform == LayerTransform(origin: .zero, size: CGSize(width: 100, height: 60)))
        #expect(try pixel(try #require(stamp.asset?.image), x: 50, y: 30) == [0, 255, 255, 255])
        #expect(try await shown(session) == before, "the picture looks as it did")
        #expect(try stamp.asset?.image.bitmapInfo == BrushRaster.context(width: 1, height: 1, mask: false).bitmapInfo,
                "in the layout layers are painted in, for a stroke to copy byte for byte")
        #expect(session.history.undoCount == count + 1 && session.history.undoName == "Stamp Visible")
        session.undo()
        #expect(session.document?.layers.map(\.id) == [photo, invert])
    }

    /// What is hidden stays out of the stamp, and above it: shown again, it works on the stamp as it did on the layers
    /// under it, as in Photoshop.
    @Test func hiddenLayersStayOutAndAbove() async throws {
        let (session, photo) = try photoSession()
        session.insert(try solid(0, 0, 1, name: "Blue"))
        let blue = try #require(session.activeLayerID)
        let index = try #require(session.document?.layers.firstIndex { $0.id == blue })
        session.document?.layers[index].isVisible = false
        session.selectLayer(photo)
        await session.stampVisible()
        let layers = try #require(session.document?.layers)
        #expect(layers.count == 3 && layers[0].id == photo && layers[2].id == blue, "\(layers.map(\.name))")
        #expect(try pixel(try #require(layers[1].asset?.image), x: 50, y: 30) == [255, 0, 0, 255])
        #expect(session.activeLayerID == layers[1].id)
    }

    /// From inside a folder the stamp still goes outside it, on top: a folder's mask or opacity would change it.
    @Test func theStampGoesOutsideFolders() async throws {
        let (session, photo) = try photoSession()
        session.groupSelectedLayers()
        let folder = try #require(session.document?.layers.first { $0.isGroup }?.id)
        session.selectLayer(photo)
        #expect(session.activeLayer?.parentID == folder)
        await session.stampVisible()
        let layers = try #require(session.document?.layers)
        let stamp = try #require(layers.last)
        #expect(layers.count == 3 && stamp.id == session.activeLayerID && stamp.parentID == nil && !stamp.isGroup)
        #expect(layers.first { $0.id == photo }?.parentID == folder)
    }

    /// A hidden layer clipped to the top one stays with it: the stamp goes above the clipping stack, not into it.
    @Test func theStampGoesAboveAClippingStack() async throws {
        let (session, photo) = try photoSession()
        session.insert(try solid(0, 1, 0, name: "Clipped"))
        let clipped = try #require(session.activeLayerID)
        session.toggleClippingMask(clipped)
        #expect(session.document?.layers.first { $0.id == clipped }?.maskSourceID == photo)
        let index = try #require(session.document?.layers.firstIndex { $0.id == clipped })
        session.document?.layers[index].isVisible = false
        session.selectLayer(photo)
        await session.stampVisible()
        let layers = try #require(session.document?.layers)
        #expect(layers.map(\.id).prefix(2) == [photo, clipped] && layers.count == 3)
        #expect(layers[1].maskSourceID == photo && layers[2].maskSourceID == nil)
    }

    /// Nothing showing: nothing to stamp.
    @Test func nothingShowingStampsNothing() async throws {
        let (session, photo) = try photoSession()
        let index = try #require(session.document?.layers.firstIndex { $0.id == photo })
        session.document?.layers[index].isVisible = false
        let count = session.history.undoCount
        #expect(!session.canStampVisible)
        await session.stampVisible()
        #expect(session.document?.layers.count == 1 && session.history.undoCount == count)
    }

    /// The picture is put together off the main thread: the window keeps answering, nothing else edits meanwhile, and a
    /// second press adds no second stamp.
    @Test func theWindowAnswersWhileStamping() async throws {
        let (session, _) = try photoSession()
        let count = session.history.undoCount, layers = try #require(session.document?.layers.count), held = try hold(session)
        let stamping = Task { await session.stampVisible() }
        while !session.isProjectBusy { await Task.yield() }
        #expect(!session.canStampVisible && !session.canEditLayers && !session.canUndo)
        #expect(session.document?.layers.count == layers, "nothing is added until the picture is ready")
        await session.stampVisible()
        held.letGo()
        await stamping.value
        #expect(!session.isProjectBusy && session.canEditLayers && session.brushError == nil)
        #expect(session.document?.layers.count == layers + 1 && session.history.undoCount == count + 1)
    }

    /// Layers that changed under it all the same are left as they are now, and it says so.
    @Test func layersChangedMeanwhileAreLeftAlone() async throws {
        let (session, photo) = try photoSession()
        let count = session.history.undoCount, held = try hold(session)
        let stamping = Task { await session.stampVisible() }
        while !session.isProjectBusy { await Task.yield() }
        session.document?.layers[0].opacity = 0.5
        held.letGo()
        await stamping.value
        #expect(session.document?.layers.map(\.id) == [photo] && session.document?.layers.first?.opacity == 0.5)
        #expect(session.history.undoCount == count && !session.isProjectBusy && session.brushError != nil)
    }

    // MARK: A stamp and the retouch panels

    /// A retouch folder as the panels make them, by its mark, with one adjustment in it, put in at `index`.
    private func retouch(_ session: EditorSession, at index: Int) -> (folder: UUID, part: UUID) {
        let size = CGSize(width: 100, height: 60)
        var folder = ImageLayer(name: PortraitRetouchNames.autoFolder, blankSize: size)
        folder.isGroup = true
        var part = ImageLayer(name: PortraitRetouchNames.skinToneMark + " Skin Tone", blankSize: size)
        part.adjustment = LayerAdjustment(kind: .curves)
        part.parentID = folder.id
        session.document?.layers.insert(contentsOf: [folder, part], at: index)
        return (folder.id, part.id)
    }

    /// Taking one retouch away with another folder in the project: its layers go, the other folder's stay. (Finding
    /// what to take out read the layers while they were being taken out, which stopped the app.)
    @Test func removingARetouchLeavesOtherFoldersAlone() throws {
        let (session, photo) = try photoSession()
        let auto = retouch(session, at: 1)
        let size = CGSize(width: 100, height: 60)
        var makeup = ImageLayer(name: PortraitRetouchNames.makeupFolder, blankSize: size)
        makeup.isGroup = true
        var blush = ImageLayer(name: MakeupPart.blush.mark + " Blush", blankSize: size)
        blush.adjustment = LayerAdjustment(kind: .curves)
        blush.parentID = makeup.id
        session.document?.layers.append(contentsOf: [makeup, blush])
        session.selectLayer(photo)
        #expect(session.autoPortraitFolder?.id == auto.folder && session.makeupFolder?.id == makeup.id)
        session.removeAutoPortrait()
        #expect(session.document?.layers.map(\.id) == [photo, makeup.id, blush.id])
        session.undo()
        #expect(session.document?.layers.count == 5)
        session.removeMakeup()
        #expect(session.document?.layers.map(\.id) == [photo, auto.folder, auto.part])
        session.removeAutoPortrait()
        #expect(session.document?.layers.map(\.id) == [photo])
    }

    /// A stamp is a photo of its own and divides the retouches: the one it was stamped from lies under it and is the
    /// photo's, one made for the stamp lies above it. With a retouch's layer active, the photo is the one it lies on.
    @Test func aStampDividesTheRetouches() async throws {
        let (session, photo) = try photoSession()
        let lower = retouch(session, at: 1)
        session.selectLayer(photo)
        #expect(session.retouchPhotoLayer?.id == photo && session.autoPortraitFolder?.id == lower.folder)
        await session.stampVisible()
        let stamp = try #require(session.activeLayerID)
        #expect(session.document?.layers.map(\.id) == [photo, lower.folder, lower.part, stamp])
        #expect(session.retouchPhotoLayer?.id == stamp)
        #expect(session.autoPortraitFolder == nil && !session.hasAutoPortrait, "the one under the stamp isn't the stamp's")

        let upper = retouch(session, at: 4)
        let layers = try #require(session.document?.layers)
        func own(_ layer: Int, of photo: Int) -> Bool { EditorSession.retouch(layers[layer], isOf: layers[photo], in: layers) }
        #expect(own(1, of: 0) && own(2, of: 0) && !own(4, of: 0) && !own(5, of: 0), "the photo's: under the stamp")
        #expect(!own(1, of: 3) && !own(2, of: 3) && own(4, of: 3) && own(5, of: 3), "the stamp's: over it")
        #expect(session.autoPortraitFolder?.id == upper.folder)
        session.selectLayer(upper.part)
        #expect(session.retouchPhotoLayer?.id == stamp && session.autoPortraitFolder?.id == upper.folder)
        session.selectLayer(lower.part)
        #expect(session.retouchPhotoLayer?.id == photo && session.autoPortraitFolder?.id == lower.folder)
        session.selectLayer(photo)
        #expect(session.retouchPhotoLayer?.id == photo && session.autoPortraitFolder?.id == lower.folder)
        // Taking the photo's away leaves the stamp's.
        session.removeAutoPortrait()
        #expect(session.document?.layers.map(\.id) == [photo, stamp, upper.folder, upper.part])
    }

    /// Without a stamp nothing divides them: a layer of pixels added over a retouch — to clone or paint on — leaves that
    /// retouch the panels', as it was before there were stamps, and the compare view leaves the layer in.
    @Test func aPlainLayerOverARetouchIsNoStamp() throws {
        let (session, photo) = try photoSession()
        let made = retouch(session, at: 1)
        let layer = ImageLayer(asset: try solid(0, 0, 1, name: "Blue"), origin: .zero)
        session.document?.layers.append(layer)
        session.selectLayer(layer.id)
        let blue = layer.id
        #expect(session.retouchPhotoLayer?.id == blue, "the active layer of pixels, as ever")
        #expect(session.autoPortraitFolder?.id == made.folder && session.hasAutoPortrait)
        session.beginCompare()
        #expect(session.document?.compareHidden == [made.folder, made.part])
        #expect(session.document?.renderLayers.map(\.id) == [photo, blue])
        session.endCompare()
    }

    /// From what the panels' brush buttons leave — a retouch layer's mask the target, the Brush the tool — the stamp is
    /// the one layer selected, its pixels the target: a selection on it transforms as it would on a photo.
    @Test func theStampIsReadyToTransformWhateverWasTargeted() async throws {
        let (session, _) = try photoSession()
        session.insert(try solid(0, 1, 0, name: PortraitRetouchNames.backgroundBlurMark + " Part"))
        let part = try #require(session.activeLayerID)
        let index = try #require(session.document?.layers.firstIndex { $0.id == part })
        let mask = try BrushRaster.context(width: 100, height: 60, mask: true)
        mask.setFillColor(gray: 1, alpha: 1)
        mask.fill(CGRect(x: 0, y: 0, width: 100, height: 60))
        let placement = try #require(session.document?.layers[index].transform)
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try #require(mask.makeImage())),
                                                         placement: placement, isLinked: false)
        session.setUpRetouchBrush(on: part, mask: true)
        #expect(session.isMaskSelected && session.tool == .brush && session.activeLayerID == part)
        await session.stampVisible()
        let stamp = try #require(session.activeLayerID)
        #expect(stamp != part && !session.isMaskSelected && session.selectedLayerIDs == [stamp] && session.canPaint)
        session.applySelection(CGPath(rect: CGRect(x: 20, y: 10, width: 30, height: 20), transform: nil), mode: .replace, name: "Select")
        #expect(session.canTransformSelection)
        session.transformCommand()
        for _ in 0..<400 where session.transformEdit == nil { try await Task.sleep(for: .milliseconds(5)) }
        let edit = try #require(session.transformEdit)
        #expect(edit.floating?.sourceID == stamp && edit.draft.size == CGSize(width: 30, height: 20))
        session.cancelTransform()
    }

    /// Hold to Compare leaves a stamp out with the retouch it covers: what shows is the photo.
    @Test func comparingLeavesTheStampOutToo() async throws {
        let (session, photo) = try photoSession()
        _ = retouch(session, at: 1)
        session.selectLayer(photo)
        await session.stampVisible()
        let stamp = try #require(session.activeLayerID)
        #expect(session.canCompare)
        session.beginCompare()
        #expect(session.document?.compareHidden.contains(stamp) == true)
        #expect(session.document?.renderLayers.map(\.id) == [photo])
        session.endCompare()
        #expect(session.document?.renderLayers.last?.id == stamp)
    }
}
