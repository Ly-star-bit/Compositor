import AppKit
import Testing
@testable import Compositor

/// The Mask section of the Camera Raw panel open on a layer: each thing it does one step of the panel's undo, all of them
/// one of the document's, and Cancel puts everything back. Then the mask changed in every other way the app has.
@MainActor struct CameraRawMaskPanelTests {
    /// Black on the left to white on the right, a red square in the middle.
    static func picture(_ width: Int = 120, _ height: Int = 90) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let at = y * context.bytesPerRow + x * 4, red = abs(x - width / 2) < 10 && abs(y - height / 2) < 10
            let gray = UInt8(x * 255 / (width - 1))
            pixels[at] = red ? 220 : gray; pixels[at + 1] = red ? 30 : gray; pixels[at + 2] = red ? 30 : gray; pixels[at + 3] = 255
        } }
        return try #require(context.makeImage())
    }
    static func document() throws -> EditorSession {
        let session = EditorSession(), picture = try picture()
        session.createDocument(width: picture.width, height: picture.height)
        session.insert(ImportedImage(image: picture, thumbnail: picture, name: "Photo"))
        session.addAdjustment(.cameraRaw, opensEditor: false)
        return session
    }
    /// The panel open on a new Camera Raw layer over the picture.
    static func panel() async throws -> EditorSession {
        let session = try document()
        try await open(session)
        return session
    }
    static func open(_ session: EditorSession) async throws {
        let id = try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw }?.id)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        #expect(session.editsCameraRawLayer && session.cameraRawMaskEdit != nil)
    }
    private func layer(_ session: EditorSession) throws -> ImageLayer {
        try #require(session.document?.layers.last { $0.adjustment?.kind == .cameraRaw })
    }
    private func expose(_ session: EditorSession, _ stops: Double) throws {
        var settings = try #require(session.filterEdit?.settings)
        settings.cameraRaw.exposure = stops
        session.updateFilter(settings, preview: true)
    }
    private func shown(_ session: EditorSession, _ points: [(Int, Int)]) throws -> [Int] {
        let context = try BrushRaster.copy(SnapshotCompositor.composite(try #require(session.projectSnapshot())))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return points.map { Int(bytes[$0.1 * context.bytesPerRow + $0.0 * 4]) }
    }
    private func grays(_ mask: LayerMask?) throws -> [UInt8] {
        let image = try #require(mask?.asset.image), context = try BrushRaster.context(width: image.width, height: image.height, mask: true)
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height), mask: true, context: context)
        return Array(UnsafeBufferPointer(start: try #require(context.data).assumingMemoryBound(to: UInt8.self), count: image.width * image.height))
    }

    // MARK: The panel

    @Test func aGradientOutlivesTheSlidersAndIsOneStepOfTheDocument() async throws {
        let session = try await Self.panel(), before = try layer(session), steps = session.history.undoCount
        await session.makeCameraRawMask(.linear)
        await session.settleCameraRawMask()
        let source = try #require(try layer(session).adjustment?.cameraRawMask)
        #expect(try source.kind == .linear && (layer(session).mask)?.asset.image.width == 120)
        try expose(session, 2)
        #expect(try layer(session).adjustment?.cameraRawMask == source && (layer(session)).adjustment?.cameraRaw.exposure == 2)
        // Preview off shows the settings as they were, still through the mask.
        session.updateFilter(try #require(session.filterEdit?.settings), preview: false)
        #expect(try layer(session).adjustment?.cameraRaw.exposure == 0 && (layer(session)).adjustment?.cameraRawMask == source)
        session.updateFilter(try #require(session.filterEdit?.settings), preview: true)
        await session.commitFilter()
        #expect(session.filterEdit == nil && session.history.undoCount == steps + 1)
        let made = try layer(session)
        #expect(made.adjustment?.cameraRawMask == source && made.mask != nil && made.adjustment?.cameraRaw.exposure == 2)
        // Brighter at the top, the picture's own at the bottom.
        #expect(try shown(session, [(40, 2), (40, 88)]) == [shown(session, [(40, 2)])[0], 85] && (shown(session, [(40, 2)]))[0] > 130)
        session.undo()
        #expect(try layer(session) == before)
        session.redo()
        #expect(try layer(session) == made)
    }

    @Test func cancelPutsTheMaskItsSourceAndTheSettingsBack() async throws {
        let session = try await Self.panel()
        await session.makeCameraRawMask(.radial)
        await session.commitFilter()
        let kept = try layer(session), steps = session.history.undoCount
        try await Self.open(session)
        #expect(session.cameraRawMaskEdit?.recipe.shape == kept.adjustment?.cameraRawMask)
        session.changeCameraRawMask { $0.feather = 10 }
        try expose(session, 1)
        await session.makeCameraRawMask(.luminance, .subtract)
        await session.settleCameraRawMask()
        #expect(try layer(session).adjustment?.cameraRawMask == nil)
        session.cancelFilter()
        #expect(try layer(session) == kept && session.history.undoCount == steps)
        // Nor does OK with nothing changed, or all of it undone, make a step.
        try await Self.open(session)
        session.changeCameraRawMask { $0.feather = 10 }
        await session.settleCameraRawMask()
        session.undoFilterChange()
        await session.commitFilter()
        #expect(try layer(session) == kept && session.history.undoCount == steps)
    }

    @Test func thePanelsUndoStepsThroughMaskAndSettingsInTurn() async throws {
        let session = try await Self.panel(), masks = try #require(session.cameraRawMaskEdit)
        #expect(!session.canUndoFilterChange)
        await session.makeCameraRawMask(.linear)
        await session.settleCameraRawMask()
        let first = try grays(try layer(session).mask)
        try expose(session, 1)
        session.invertCameraRawMask()
        await session.settleCameraRawMask()
        #expect(session.filterEdit?.settingsPast.count == 3 && masks.past.count == 3)
        #expect(try layer(session).adjustment?.cameraRawMask?.isInverted == true)
        session.undoFilterChange(); await session.settleCameraRawMask()
        #expect(try grays(layer(session).mask) == first && (layer(session)).adjustment?.cameraRawMask?.isInverted == false)
        #expect(try layer(session).adjustment?.cameraRaw.exposure == 1)
        session.undoFilterChange(); await session.settleCameraRawMask()
        #expect(try layer(session).adjustment?.cameraRaw.exposure == 0 && (grays(layer(session).mask)) == first)
        session.undoFilterChange(); await session.settleCameraRawMask()
        #expect(try layer(session).mask == nil && (layer(session)).adjustment?.cameraRawMask == nil && !session.canUndoFilterChange)
        for _ in 0..<3 { session.redoFilterChange() }
        await session.settleCameraRawMask()
        #expect(try !session.canRedoFilterChange && (layer(session)).adjustment?.cameraRaw.exposure == 1)
        #expect(try layer(session).adjustment?.cameraRawMask?.isInverted == true)
        #expect(try zip(grays(layer(session).mask), first).allSatisfy { abs(255 - Int($0) - Int($1)) <= 1 })
        // A change after going back forgets what was undone.
        session.undoFilterChange()
        try expose(session, 0.5)
        #expect(!session.canRedoFilterChange && masks.future.isEmpty)
        session.removeCameraRawMask()
        #expect(try layer(session).mask == nil)
        session.undoFilterChange()
        await session.settleCameraRawMask()
        #expect(try layer(session).mask != nil)
        session.cancelFilter()
    }

    @Test func aShapePutTogetherWithTheMaskIsStillDraggedUntilThePanelCloses() async throws {
        let session = try await Self.panel()
        await session.makeCameraRawMask(.luminance)
        // The brighter half less the bottom of the picture.
        await session.makeCameraRawMask(.linear, .subtract)
        session.changeCameraRawMask { $0.start = CGPoint(x: 60, y: 80); $0.end = CGPoint(x: 60, y: 70) }
        await session.settleCameraRawMask()
        var shown = try grays(try layer(session).mask)
        #expect(shown[20 * 120 + 110] == 255 && shown[20 * 120 + 5] == 0 && shown[85 * 120 + 110] == 0)
        session.changeCameraRawMask { $0.start = CGPoint(x: 60, y: 10); $0.end = CGPoint(x: 60, y: 14) }
        await session.settleCameraRawMask()
        shown = try grays(try layer(session).mask)
        #expect(shown[5 * 120 + 110] == 0 && shown[85 * 120 + 110] == 255)
        #expect(try layer(session).adjustment?.cameraRawMask == nil && session.cameraRawMaskHandles?.kind == .linear)
        session.invertCameraRawMask()
        await session.settleCameraRawMask()
        shown = try grays(try layer(session).mask)
        #expect(shown[5 * 120 + 110] == 255 && shown[85 * 120 + 110] == 0)
        await session.commitFilter()
        // Opened again, it's a mask like any other: nothing to take up again.
        try await Self.open(session)
        #expect(session.cameraRawMaskEdit?.recipe.shape == nil && session.cameraRawMaskEdit?.hasMask == true)
        session.invertCameraRawMask()
        await session.settleCameraRawMask()
        #expect(try grays(layer(session).mask)[85 * 120 + 110] == 255)
        session.cancelFilter()
        #expect(try grays(layer(session).mask)[85 * 120 + 110] == 0)
    }

    @Test func aColorIsPickedFromTheCanvasOrTheSwatch() async throws {
        let session = try await Self.panel(), masks = try #require(session.cameraRawMaskEdit)
        await session.makeCameraRawMask(.color)
        // Nothing yet: it waits for a color.
        #expect(masks.samplesColor && !masks.hasMask && !session.canUndoFilterChange)
        session.sampleCameraRawMaskColor(at: CGPoint(x: 500, y: 5))
        #expect(masks.startsColorRange)
        session.sampleCameraRawMaskColor(at: CGPoint(x: 60, y: 45))
        for _ in 0..<200 where !masks.hasMask { try await Task.sleep(for: .milliseconds(5)) }
        await session.settleCameraRawMask()
        var shown = try grays(try layer(session).mask)
        #expect(shown[45 * 120 + 60] == 255 && shown[45 * 120 + 20] == 0 && shown[45 * 120 + 100] == 0)
        #expect(session.filterEdit?.settingsPast.count == 1)
        // The swatch: every color on the way is one step, and Cancel there leaves none.
        session.openCameraRawMaskColorPicker()
        let picker = try #require(session.colorPicker)
        for gray in [0.2, 0.5, 0.9] { picker.pick(PaletteColor(red: gray, green: gray, blue: gray)); session.previewDialogColor() }
        await session.settleCameraRawMask()
        #expect(session.filterEdit?.settingsPast.count == 2)
        session.closeColorPicker(commit: true)
        await session.settleCameraRawMask()
        shown = try grays(try layer(session).mask)
        #expect(shown[45 * 120 + 60] == 0 && shown[45 * 120 + 107] == 255 && session.filterEdit?.settingsPast.count == 2 && masks.past.count == 2)
        session.openCameraRawMaskColorPicker()
        try #require(session.colorPicker).pick(PaletteColor(red: 0, green: 1, blue: 0)); session.previewDialogColor()
        session.closeColorPicker(commit: false)
        await session.settleCameraRawMask()
        #expect(try session.filterEdit?.settingsPast.count == 2 && (grays(layer(session).mask)) == shown)
        // Left open, it goes with the panel.
        session.openCameraRawMaskColorPicker()
        session.cancelFilter()
        #expect(session.colorPicker == nil && session.filterEdit == nil)
    }

    /// OK straight after a button: what was asked for is on the layer, however long it took.
    @Test func okWaitsForTheMaskAskedFor() async throws {
        let session = try await Self.panel()
        async let asked: Void = session.makeCameraRawMask(.luminance)
        await Task.yield()
        await session.commitFilter()
        await asked
        #expect(try session.filterEdit == nil && (layer(session)).adjustment?.cameraRawMask?.kind == .luminance && (layer(session)).mask != nil)
        // Cancel straight after one: nothing of it.
        let kept = try layer(session)
        try await Self.open(session)
        session.changeCameraRawMask { $0.low = 10 }
        session.cancelFilter()
        try await Task.sleep(for: .milliseconds(60))
        #expect(try layer(session) == kept)
    }

    @Test func nothingFoundSaysSoAndLeavesTheMask() async throws {
        let session = try await Self.panel(), masks = try #require(session.cameraRawMaskEdit)
        await session.makeCameraRawMask(.linear)
        await session.settleCameraRawMask()
        let kept = try layer(session)
        await session.makeCameraRawMask(.person)
        #expect(try masks.message != nil && masks.finding == nil && (layer(session)) == kept)
        // The next thing done clears it.
        await session.makeCameraRawMask(.radial)
        #expect(masks.message == nil)
        session.cancelFilter()
    }

    @Test func updateIsOfferedOnlyOnceThePictureUnderneathHasChanged() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try await Self.panel()
        await session.makeCameraRawMask(.luminance)
        try expose(session, 1)
        await session.commitFilter()
        func outdated() async throws -> Bool {
            try await Self.open(session)
            let masks = try #require(session.cameraRawMaskEdit)
            for _ in 0..<200 where masks.sample == nil { try await Task.sleep(for: .milliseconds(5)) }
            return masks.isOutdated
        }
        // Its own settings aren't underneath it.
        #expect(try await !outdated())
        session.cancelFilter()
        let url = folder.appendingPathComponent("mask.comp")
        _ = try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: url)
        let read = try await ProjectStore.shared.load(from: url)
        #expect(try read.manifest.version == 28 && read.manifest.layers.last?.adjustment == (layer(session)).adjustment)
        // The photo inverted: dark where it was light.
        let photo = try #require(session.document?.layers.first { $0.name == "Photo" }?.id)
        session.selectLayer(photo)
        await session.invertPixels()
        #expect(try layer(session).adjustment?.cameraRawMask != nil)
        #expect(try await outdated())
        let old = try grays(try layer(session).mask)
        #expect(old[5 * 120 + 110] == 255 && old[5 * 120 + 5] == 0)
        await session.updateCameraRawMask()
        await session.settleCameraRawMask()
        let new = try grays(try layer(session).mask)
        #expect(new[5 * 120 + 110] == 0 && new[5 * 120 + 5] == 255 && session.cameraRawMaskEdit?.isOutdated == false)
        session.undoFilterChange()
        #expect(session.cameraRawMaskEdit?.isOutdated == true)
        session.cancelFilter()
    }

    @Test func theRedComesOnUntilThereIsSomethingToSee() async throws {
        let session = try await Self.panel(), masks = try #require(session.cameraRawMaskEdit)
        await session.makeCameraRawMask(.linear)
        #expect(masks.showsMask)
        session.changeCameraRawMask { $0.end.y += 5 }
        #expect(masks.showsMask)
        await session.settleCameraRawMask()
        for _ in 0..<200 where masks.overlay == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try masks.overlay?.mask === (layer(session)).mask?.asset.image)
        try expose(session, 1)
        #expect(!masks.showsMask)
        // Put on by hand it stays.
        session.showCameraRawMask(true)
        try expose(session, 2)
        #expect(masks.showsMask)
        await session.makeCameraRawMask(.radial)
        try expose(session, 1)
        #expect(masks.showsMask)
        session.cancelFilter()
    }

    @Test func theBrushClosesThePanelOnTheMask() async throws {
        let session = try await Self.panel()
        try expose(session, 2)
        await session.paintCameraRawMask()
        // Nothing masked before: hidden all over, to be painted in.
        #expect(session.filterEdit == nil && session.tool == .brush && session.isMaskSelected && session.maskPaintWhite && session.canPaint)
        #expect(try shown(session, [(40, 45)]) == [85])
        session.brushSettings = BrushSettings(diameter: 20, hardness: 1, red: 0, green: 0, blue: 0)
        session.beginBrush(at: CGPoint(x: 40, y: 45)); session.continueBrush(at: CGPoint(x: 42, y: 45))
        #expect(session.finishBrushImmediately() && session.brushError == nil)
        #expect(try shown(session, [(41, 45)])[0] > 130 && (shown(session, [(5, 80), (100, 45)])) == [10, 214])
        // Over a gradient it adds to it, and the gradient can't be taken up again.
        try await Self.open(session)
        await session.makeCameraRawMask(.linear)
        await session.paintCameraRawMask()
        #expect(try layer(session).adjustment?.cameraRawMask?.kind == .linear && session.isMaskSelected)
        session.beginBrush(at: CGPoint(x: 40, y: 85)); session.continueBrush(at: CGPoint(x: 42, y: 85))
        #expect(session.finishBrushImmediately())
        #expect(try layer(session).adjustment?.cameraRawMask == nil && (layer(session)).mask != nil)
        session.undo()
        #expect(try layer(session).adjustment?.cameraRawMask?.kind == .linear)
    }

    // MARK: The mask changed any other way

    private static let gradients: [CameraRawMaskSource] = {
        var linear = CameraRawMaskSource(kind: .linear), radial = CameraRawMaskSource(kind: .radial)
        linear.start = CGPoint(x: 30, y: 20); linear.end = CGPoint(x: 70, y: 60)
        radial.center = CGPoint(x: 50, y: 40); radial.radiusX = 36; radial.radiusY = 20; radial.rotation = 30; radial.feather = 60
        return [linear, radial]
    }()
    /// The panel used and closed again: a layer with `source` and the mask it makes.
    private func made(_ source: CameraRawMaskSource) async throws -> EditorSession {
        let session = try await Self.panel()
        await session.makeCameraRawMask(source.kind)
        session.changeCameraRawMask { let picture = $0.picture; $0 = source; $0.picture = picture }
        try expose(session, 1)
        await session.commitFilter()
        #expect(try layer(session).adjustment?.cameraRawMask?.kind == source.kind)
        return session
    }
    /// How far the layer's mask is from the one its source draws now, over the canvas: what a drag would change besides.
    private func off(_ session: EditorSession) throws -> (worst: Int, mean: Double) {
        let layer = try layer(session), source = try #require(layer.adjustment?.cameraRawMask), size = try #require(session.document?.size)
        let page = LayerTransform(origin: .zero, size: size)
        let drawn = try grays(LayerMask(asset: try LayerMask.asset(from: try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(shape: source), size: size, place: page, picture: nil)))))
        let there = try grays(LayerMask(asset: try LayerMask.asset(from: try #require(try CameraRawMaskRender.mask(CameraRawMaskRecipe(base: layer.mask), size: size, place: layer.transform, picture: nil)))))
        let offs = zip(drawn, there).map { abs(Int($0) - Int($1)) }
        return (offs.max() ?? 0, Double(offs.reduce(0, +)) / Double(offs.count))
    }

    @Test func turningMirroringCroppingAndSizingTheCanvasCarryTheGradientAlong() async throws {
        for source in Self.gradients + Self.gradients.map({ var other = $0; other.isInverted = true; return other }) {
            let changes: [(String, (EditorSession) async throws -> Void)] = [
                ("clockwise", { $0.rotateCanvas(clockwise: true) }), ("counterclockwise", { $0.rotateCanvas(clockwise: false) }),
                ("horizontal", { $0.flipCanvas(horizontally: true) }), ("vertical", { $0.flipCanvas(horizontally: false) }),
                ("crop", { $0.selectTool(.crop); $0.cropRect = CGRect(x: 10, y: 5, width: 80, height: 70); await $0.commitCrop() }),
                ("canvas", { session in
                    let options = CanvasSizeOptions(width: 100, height: 70, anchor: 4)
                    session.applyDocumentSize(try await CanvasResizer.shared.resize(try #require(session.projectSnapshot()), to: options), actionName: "Canvas Size")
                }),
                ("crop outward", { $0.selectTool(.crop); $0.cropRect = CGRect(x: -30, y: -20, width: 180, height: 130); await $0.commitCrop() }),
                ("image", { session in
                    session.applyImageSize(try await ImageResizer.shared.resize(try #require(session.projectSnapshot()), to: ImageSizeOptions(width: 240, height: 180, resolution: 72)))
                }),
            ]
            for (name, change) in changes {
                let session = try await made(source), before = try layer(session)
                #expect(try off(session).worst <= 1, "\(source.kind)")
                try await change(session)
                #expect(try layer(session).adjustment?.cameraRawMask != nil, "\(name) dropped \(source.kind)")
                #expect(try layer(session).adjustment?.cameraRawMask != before.adjustment?.cameraRawMask, "\(name)")
                let (worst, mean) = try off(session)
                #expect(worst <= 8 && mean < 1, "\(source.kind), \(name): at worst \(worst), \(mean)")
                // The panel takes it up again and draws nothing else.
                try await Self.open(session)
                #expect(try session.cameraRawMaskEdit?.recipe.shape == (layer(session)).adjustment?.cameraRawMask)
                session.cancelFilter()
                session.undo()
                #expect(try layer(session) == before, "\(name)")
            }
        }
    }

    /// Seen in perspective, or squeezed one way, a gradient isn't one this could draw: the mask goes on without a source.
    @Test func perspectiveAndSqueezingDropTheGradientButNotARange() async throws {
        let corners = [CGPoint(x: 20, y: 10), CGPoint(x: 100, y: 20), CGPoint(x: 110, y: 85), CGPoint(x: 10, y: 75)]
        for source in Self.gradients + [CameraRawMaskSource.starting(.luminance, on: .zero)] {
            let session = try await made(source), snapshot = try #require(session.projectSnapshot())
            let upright = try PerspectiveCrop.crop(snapshot, corners: corners)
            #expect(upright.manifest.layers.last?.adjustment?.cameraRawMask?.kind == (source.kind == .luminance ? .luminance : nil))
            let squeezed = try await ImageResizer.shared.resize(snapshot, to: ImageSizeOptions(width: 240, height: 90, resolution: 72))
            #expect(squeezed.manifest.layers.last?.adjustment?.cameraRawMask?.kind == (source.kind == .luminance ? .luminance : nil))
            session.applyImageSize(squeezed)
            #expect(try layer(session).mask != nil && (layer(session)).adjustment?.cameraRawMask?.kind == (source.kind == .luminance ? .luminance : nil))
            // A range follows, but whether the picture has changed since can't be told any more.
            #expect(try layer(session).adjustment?.cameraRawMask?.picture == nil)
        }
    }

    @Test func invertingTheWholeMaskTurnsItsSourceRound() async throws {
        for source in Self.gradients {
            let session = try await made(source)
            session.selectLayerTarget(try layer(session).id, mask: true)
            await session.invertPixels()
            #expect(try layer(session).adjustment?.cameraRawMask?.isInverted == true)
            #expect(try off(session).worst <= 1)
            // Only part of it: no gradient any more.
            session.selectTool(.marquee)
            session.beginLasso(at: CGPoint(x: 10, y: 10), mode: .replace); session.dragMarquee(to: CGPoint(x: 60, y: 60), square: false, fromCenter: false); session.finishLasso()
            session.selectLayerTarget(try layer(session).id, mask: true)
            await session.invertPixels()
            #expect(try layer(session).adjustment?.cameraRawMask == nil && (layer(session)).mask != nil)
            session.undo()
            #expect(try layer(session).adjustment?.cameraRawMask?.isInverted == true)
        }
    }

    /// Invert works with the panel open, on the mask chosen in the Layers panel: the section takes up what it left.
    @Test func invertingWithThePanelOpenIsKept() async throws {
        let session = try await made(Self.gradients[0])
        session.selectLayerTarget(try layer(session).id, mask: true)
        try await Self.open(session)
        #expect(session.canInvert)
        await session.invertPixels()
        #expect(session.cameraRawMaskEdit?.recipe.shape?.isInverted == true && session.canUndoFilterChange)
        session.changeCameraRawMask { $0.end.x += 10 }
        await session.commitFilter()
        #expect(try layer(session).adjustment?.cameraRawMask?.isInverted == true && (off(session)).worst <= 1)
    }

    @Test func everyOtherChangeToTheMaskDropsTheSource() async throws {
        func onMask(_ session: EditorSession) throws { session.selectLayerTarget(try layer(session).id, mask: true) }
        let changes: [(String, (EditorSession) async throws -> Void)] = [
            ("paint", { session in
                try onMask(session)
                session.selectTool(.brush)
                session.brushSettings = BrushSettings(diameter: 12, hardness: 1, red: 0, green: 0, blue: 0)
                session.beginBrush(at: CGPoint(x: 60, y: 30)); session.continueBrush(at: CGPoint(x: 80, y: 50))
                #expect(session.finishBrushImmediately())
            }),
            ("fill", { session in try onMask(session); await session.fillSelection(with: .background) }),
            ("gradient", { session in
                try onMask(session)
                session.selectTool(.gradient)
                session.beginGradient(at: CGPoint(x: 5, y: 5)); session.moveGradient(end: CGPoint(x: 90, y: 5))
                await session.commitGradient()
            }),
            ("clear", { session in
                try onMask(session)
                session.selectAll()
                await session.clearSelectedPixels()
            }),
            ("delete", { session in try onMask(session); session.deleteLayerMask() }),
            ("another", { session in
                let id = try layer(session).id
                session.addAdjustment(.curves, opensEditor: false)
                session.addLayerMask(revealing: false)
                session.copyMask(from: try #require(session.activeLayerID), to: id)
            }),
        ]
        for (name, change) in changes {
            let session = try await made(Self.gradients[0]), before = try layer(session)
            try await change(session)
            let after = try layer(session)
            #expect(session.brushError == nil && (after.mask != before.mask), "\(name) did nothing")
            #expect(after.adjustment?.cameraRawMask == nil, "\(name) kept a source that no longer holds")
            #expect(after.adjustment?.cameraRaw == before.adjustment?.cameraRaw && after.adjustment?.isValid == true)
            session.undo()
            #expect(try layer(session) == before, "\(name)")
        }
    }

    /// Turned off and on, unlinked, renamed, faded, or something done to another layer: the mask is the same one.
    @Test func whatLeavesTheMaskAloneKeepsTheSource() async throws {
        let session = try await made(Self.gradients[1]), id = try layer(session).id, source = try layer(session).adjustment?.cameraRawMask
        session.selectLayer(id)
        session.toggleLayerMask(); session.toggleLayerMask(); session.toggleMaskLink(id)
        session.selectLayer(try #require(session.document?.layers.first { $0.name == "Photo" }?.id))
        await session.invertPixels()
        #expect(try layer(session).adjustment?.cameraRawMask == source)
        session.selectLayer(id)
        session.duplicateActiveLayer()
        let copies = try #require(session.document?.layers.filter { $0.adjustment?.kind == .cameraRaw })
        #expect(copies.count == 2 && copies.allSatisfy { $0.adjustment?.cameraRawMask == source })
    }

    /// Moved, sized or mirrored with its folder, a gradient goes along, drawn over all of the canvas as it shows meanwhile, and
    /// is still one to drag. Turned aside, it's left behind and the mask redrawn where it lies.
    @Test func movedWithItsFolderItGoesAlong() async throws {
        for source in Self.gradients {
            for move in ["nudge", "size", "flip", "turn"] {
                let session = try await made(source), before = try layer(session)
                var folder = ImageLayer(name: "Folder", blankSize: try #require(session.document?.size))
                folder.isGroup = true
                session.document?.layers.insert(folder, at: 0)
                for index in try #require(session.document?.layers.indices) where session.document?.layers[index].isGroup == false { session.document?.layers[index].parentID = folder.id }
                session.selectLayers([folder.id], primary: folder.id)
                var shown: LayerMask?
                if move == "nudge" { session.nudgeLayer(dx: 10, dy: 5) } else if move == "flip" { session.flipLayers(horizontally: true) } else {
                    session.beginTransform()
                    var draft = try #require(session.transformEdit?.draft)
                    if move == "turn" { draft.rotation = 20 } else { draft.size.width *= 0.5; draft.size.height *= 0.5; draft.origin.x += 7 }
                    session.previewTransform(draft)
                    shown = session.displayedAdjustmentMask(for: try layer(session))
                    session.commitTransform()
                }
                let after = try layer(session)
                #expect(after.mask != before.mask || !after.maskTransform.samePlacement(as: before.maskTransform))
                if move == "turn" {
                    #expect(after.adjustment?.cameraRawMask == nil)
                } else {
                    #expect(after.adjustment?.cameraRawMask != nil && after.adjustment?.cameraRawMask != source, "\(source.kind), \(move)")
                    let (worst, _) = try off(session)
                    #expect(worst <= 1, "\(source.kind), \(move): \(worst)")
                    if let shown, let mask = after.mask { #expect(try grays(shown) == grays(mask), "\(source.kind), \(move)") }
                }
                session.undo()
                #expect(try layer(session).adjustment?.cameraRawMask == source && (layer(session)).mask == before.mask)
            }
        }
    }

    /// A layer without pixels of its own can't be moved or transformed, nor its mask, linked or not. Selected along with one
    /// that can, its mask stays put or goes along, and only a source that still tells where it lies is kept.
    @Test func movingAndTransformingLeaveTheSourceTrue() async throws {
        for source in Self.gradients {
            let session = try await made(source), id = try layer(session).id, photo = try #require(session.document?.layers.first { $0.asset != nil }?.id)
            for unlink in [false, true] {
                if unlink { session.toggleMaskLink(id) }
                for mask in [false, true] {
                    session.selectLayerTarget(id, mask: mask)
                    let before = try layer(session)
                    #expect(!session.canTransform)
                    session.nudgeLayer(dx: 10, dy: 5)
                    #expect(try layer(session) == before && before.adjustment?.cameraRawMask != nil)
                }
                session.selectLayers([id, photo], primary: photo)
                let place = try #require(session.document?.layers.first { $0.id == photo }).transform
                session.nudgeLayer(dx: 10, dy: 5)
                #expect(session.document?.layers.first { $0.id == photo }?.transform != place)
                if try layer(session).adjustment?.cameraRawMask != nil { #expect(try off(session).worst <= 1, "unlinked: \(unlink)") }
                #expect(try layer(session).mask != nil)
                session.undo()
                #expect(try layer(session).adjustment?.cameraRawMask?.kind == source.kind)
            }
        }
    }
}
