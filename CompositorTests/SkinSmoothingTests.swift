import AppKit
import Testing
@testable import Compositor

/// The Set Up page's skin smoothing: where the brush is once it's made, and its sliders, which go on working on it.
@MainActor struct SkinSmoothingTests {
    /// The photo with the everyday layers on it, as Create leaves them.
    private func created(_ options: PortraitRetouchOptions = .daily) async throws -> EditorSession {
        let session = try RetouchPlacementTests.session()
        await session.buildPortraitRetouch(options)
        #expect(session.brushError == nil)
        return session
    }

    private func bytes(_ image: CGImage?) throws -> [UInt8] {
        let context = try BrushRaster.copy(try #require(image)), data = try #require(context.data)
        return withExtendedLifetime(context) { Array(UnsafeRawBufferPointer(start: data, count: context.bytesPerRow * context.height)) }
    }

    // MARK: The brush

    /// White on the smoothing's mask smooths; on the neutral gray, where the brush used to be left, it whitened the skin.
    @Test func createLeavesTheBrushOnTheSmoothingsMask() async throws {
        var all = PortraitRetouchOptions.daily
        all.dualCurves = true
        for options in [PortraitRetouchOptions.daily, all] {
            let session = try await created(options)
            #expect(session.activeLayerID == session.skinSmoothingLayer?.id && session.isMaskSelected && session.maskPaintWhite)
            #expect(session.tool == .brush && session.brushSettings.opacity == 0.3 && session.brushSettings.hardness == 0)
            #expect(session.retouchBrush?.brush == .smoothing && session.retouchBrush?.isReady == true)
        }
        #expect(try await created(.studio).retouchBrush?.brush == .gray, "nothing smoothed: the neutral gray, as before")
        let curves = try await created(PortraitRetouchOptions(skinSmoothing: false, neutralGray: false, dualCurves: true, inspection: false))
        #expect(curves.retouchBrush?.brush == .lighten && curves.isMaskSelected)
    }

    /// What the Tools page says the brush is on, and that it's on the wrong part once the layer itself is the target.
    @Test func theToolsPageKnowsWhatIsPainted() async throws {
        let session = try await created()
        let smoothing = try #require(session.skinSmoothingLayer?.id), gray = try #require(session.retouchLayer(marked: PortraitRetouchNames.grayMark)?.id)
        session.selectLayerTarget(smoothing, mask: false)
        #expect(session.retouchBrush?.brush == .smoothing && session.retouchBrush?.isReady == false, "white would paint white")
        session.setUpRetouchBrush(on: gray, mask: false)
        #expect(session.retouchBrush?.brush == .gray && session.retouchBrush?.isReady == true && session.foregroundColor == .white)
        session.selectTool(.hand)
        #expect(session.retouchBrush == nil)
        session.setUpRetouchBrush(on: smoothing, mask: true)
        #expect(session.retouchBrush?.isReady == true)
        session.selectLayer(try #require(session.retouchPhotoLayer?.id))
        #expect(session.retouchBrush == nil, "the photo is no part of the retouch")
    }

    @Test func creatingWhatIsThereSaysSo() async throws {
        let session = try await created()
        let layers = session.document?.layers.map(\.id), revision = session.history.currentRevision
        session.notice = nil
        await session.buildPortraitRetouch(.daily)
        #expect(session.notice != nil && session.brushError == nil)
        #expect(session.document?.layers.map(\.id) == layers && session.history.currentRevision == revision)
    }

    // MARK: Edges

    /// More Edges keeps more of them: a soft edge keeps more of its steepness the higher the slider, and the middle is what
    /// smoothing always came with.
    @Test func moreEdgesKeepsMoreOfThem() throws {
        var settings = SkinSmoothingSettings()
        #expect(settings.edges == 50 && settings.threshold == 24 && settings.amount == 70)
        let width = 120, height = 24
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height { for x in 0..<width {
            let level = UInt8((130 + 24 * tanh(Double(x - 60) / 3)).rounded())
            for c in 0..<3 { data[y * context.bytesPerRow + x * 4 + c] = level }
            data[y * context.bytesPerRow + x * 4 + 3] = 255
        } }
        let image = try #require(context.makeImage())
        var steps: [Int] = [], threshold = Double.infinity
        for edges in stride(from: 0.0, through: 100, by: 25) {
            settings.edges = edges
            #expect(abs(settings.edges - edges) < 1e-9 && settings.threshold < threshold)
            threshold = settings.threshold
            let smooth = try bytes(PortraitPixels.evened(image, deep: nil, radius: 12, settings: [settings])[0]), row = 12 * width * 4
            steps.append(Int(smooth[row + 64 * 4]) - Int(smooth[row + 56 * 4]))
        }
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 <= $1 } && steps[4] >= steps[0] + 5, "\(steps)")
    }

    /// Strength is how far a spot goes: none of it at nothing, most of it at the end, and more the higher it is.
    @Test func strengthTakesMoreOfASpot() throws {
        let side = 300
        let context = try BrushRaster.context(width: side, height: side, mask: false)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<side { for x in 0..<side {
            // Red, and 2% of the face across, on even skin.
            let spot = exp(-(pow(Double(x - 150), 2) + pow(Double(y - 150), 2)) / 18), i = y * context.bytesPerRow + x * 4
            data[i] = UInt8(205 - 6 * spot); data[i + 1] = UInt8(160 - 34 * spot); data[i + 2] = UInt8(140 - 30 * spot); data[i + 3] = 255
        } }
        let image = try #require(context.makeImage()), at = (150 * side + 150) * 4 + 1
        var settings = SkinSmoothingSettings(), left: [Int] = []
        for amount in stride(from: 0.0, through: 100, by: 25) {
            settings.amount = amount
            left.append(160 - Int(try bytes(PortraitPixels.evened(image, deep: nil, radius: 5, settings: [settings])[0])[at]))
        }
        #expect(left[0] == 34 && zip(left, left.dropFirst()).allSatisfy { $0 > $1 } && left[4] <= 17, "\(left)")
    }

    /// Each face at its own size, as each would be alone.
    @Test(arguments: [false, true]) func aSmallerFaceIsEvenedAtItsOwnSize(deep: Bool) throws {
        let eight = try FaceSizesTests.grained(width: 640, height: 320), photo = deep ? try DeepLayer.image(eight) : nil
        let faces = [FaceSizesTests.place(160, 160, 240), FaceSizesTests.place(500, 160, 90)], settings = SkinSmoothingSettings()
        let both = try PortraitPixels.evened(eight, deep: photo, faces: faces, settings: settings)
        #expect(both.bitsPerComponent == (deep ? 16 : 8))
        func alone(_ radius: Double) throws -> CGImage { try PortraitPixels.evened(eight, deep: photo, radius: radius, settings: [settings])[0] }
        #expect(try FaceSizesTests.difference(both, alone(4), in: CGRect(x: 60, y: 60, width: 200, height: 200)) == 0)
        #expect(try FaceSizesTests.difference(both, alone(1.5), in: CGRect(x: 470, y: 130, width: 60, height: 60)) <= 1)
    }

    /// A small face in a large photo is evened in parts, which meet without a seam and come out as the face cut out does.
    @Test(arguments: [false, true]) func aLargePhotoIsEvenedInParts(deep: Bool) throws {
        let width = 3400, height = 2100, eight = try FaceSizesTests.grained(width: width, height: height)
        let photo = deep ? try DeepLayer.image(eight) : nil, settings = SkinSmoothingSettings()
        let parts = PortraitPixels.eveningParts(width: width, height: height, faceWidth: 240)
        #expect(parts.count == 2 && parts.reduce(0) { $0 + $1.part.width * $1.part.height } == CGFloat(width * height))
        let seam = parts[0].part.maxX, middle = CGRect(x: seam - 60, y: 900, width: 120, height: 120)
        let whole = try PortraitPixels.evened(eight, deep: photo, radius: 4, settings: [settings])[0]
        #expect(whole.width == width && whole.height == height && whole.bitsPerComponent == (deep ? 16 : 8))
        let around = middle.insetBy(dx: -72, dy: -72)
        let alone = try PortraitPixels.evened(PortraitPixels.part(eight, around), deep: deep ? PortraitPixels.part(#require(photo), around) : nil,
                                              radius: 4, settings: [settings])[0]
        #expect(try FaceSizesTests.difference(PortraitPixels.part(whole, middle),
                                              PortraitPixels.part(alone, middle.offsetBy(dx: -around.minX, dy: -around.minY)),
                                              in: CGRect(x: 0, y: 0, width: 120, height: 120)) <= 1)
        // One that fills the photo, or a photo small enough, is done in one go.
        for whole in [PortraitPixels.eveningParts(width: 6000, height: 4000, faceWidth: 900), PortraitPixels.eveningParts(width: 3000, height: 2000, faceWidth: 40)] {
            #expect(whole.count == 1)
        }
    }

    // MARK: The sliders on a smoothing already made

    @Test func aSliderSmoothsAgainInPlace() async throws {
        let session = try await created(), id = try #require(session.skinSmoothingLayer?.id)
        let index = try #require(session.document?.layers.firstIndex { $0.id == id })
        session.beginEdit("By hand")
        session.document?.layers[index].opacity = 0.7
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: try RetouchPlacementTests.masks().skin.image(width: 160, height: 106)))
        session.endEdit()
        let state = PortraitPanelState(reading: session), before = try #require(session.document?.layers), revision = session.history.currentRevision
        #expect(state.smoothing == SkinSmoothingSettings())
        state.smoothing.texture = 20
        state.smoothing.edges = 20
        state.smoothing.radius = 9
        await state.redoSmoothing(in: session)
        let after = try #require(session.document?.layers), made = after[index]
        #expect(try bytes(made.asset?.image) != bytes(before[index].asset?.image))
        #expect(made.id == id && made.opacity == 0.7 && made.mask?.asset.image === before[index].mask?.asset.image)
        #expect(made.transform == before[index].transform && made.parentID == before[index].parentID && made.name == before[index].name)
        #expect(after.map(\.id) == before.map(\.id) && session.activeLayerID == id && session.isMaskSelected, "the brush is where it was")
        #expect(session.skinSmoothingSettings == state.smoothing)
        // As one made with those settings from the start.
        var options = PortraitRetouchOptions.daily
        options.smoothing = state.smoothing
        #expect(try await bytes(created(options).skinSmoothingLayer?.asset?.image) == bytes(made.asset?.image))
        // One step back, and the sliders go back with it.
        session.undo()
        #expect(session.history.currentRevision == revision && session.skinSmoothingSettings == SkinSmoothingSettings())
        state.read(session)
        #expect(state.smoothing == SkinSmoothingSettings())
        session.redo()
        state.read(session)
        #expect(state.smoothing.radius == 9)
    }

    /// Nothing painted on the copy by hand, and nothing in a project opened again, is lost to a slider; the button does it.
    @Test func whatWasPaintedOnTheCopyWaitsForTheButton() async throws {
        let session = try await created(), index = try #require(session.document?.layers.firstIndex { $0.id == session.skinSmoothingLayer?.id })
        let painted = try RetouchPlacementTests.photo()
        session.document?.layers[index].asset = ImportedImage(image: painted, thumbnail: painted, name: "Painted")
        #expect(session.skinSmoothingSettings == nil)
        let state = PortraitPanelState(reading: session)
        state.smoothing.texture = 30
        state.read(session)
        await state.redoSmoothing(in: session)
        #expect(session.document?.layers[index].asset?.image === painted && state.smoothing.texture == 30)
        await state.redoSmoothing(in: session, anyway: true)
        #expect(session.document?.layers[index].asset?.image !== painted && session.skinSmoothingSettings?.texture == 30)
    }

    /// Moved again while the last move is still being worked out, the slider isn't pulled back, and the layer ends as it is left.
    @Test func theLastPlaceOfASliderCounts() async throws {
        let session = try await created(), state = PortraitPanelState(reading: session)
        state.smoothing.texture = 60
        async let first: Void = state.redoSmoothing(in: session)
        await Task.yield()
        state.smoothing.texture = 10
        await state.redoSmoothing(in: session)
        await first
        state.read(session)
        #expect(state.smoothing.texture == 10 && session.skinSmoothingSettings?.texture == 10)
    }

    /// The photo healed since: smoothed again, the copy is of the photo as it is now.
    @Test func smoothingAgainTakesThePhotoAsItIs() async throws {
        let session = try await created(), photo = try #require(session.retouchPhotoLayer)
        let index = try #require(session.document?.layers.firstIndex { $0.id == photo.id })
        let lighter = try BrushRaster.copy(try RetouchPlacementTests.photo())
        lighter.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        lighter.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
        let white = try #require(lighter.makeImage())
        session.document?.layers[index].asset = ImportedImage(image: white, thumbnail: white, name: "Photo")
        let state = PortraitPanelState(reading: session)
        await state.redoSmoothing(in: session, anyway: true)
        #expect(try bytes(session.skinSmoothingLayer?.asset?.image).allSatisfy { $0 == 255 })
    }

    /// Whatever else holds pixels, under the photo or over it, and whichever is active: it is the photo that is smoothed again,
    /// also in a project opened again, where nothing but the layers tells which it is.
    @Test(arguments: [false, true]) func smoothingAgainIsOfThePhotoItWasMadeFrom(reopened: Bool) async throws {
        let session = EditorSession(), photo = try RetouchPlacementTests.photo()
        session.viewport.resize(to: CGSize(width: 700, height: 500), backingScale: 1, documentSize: nil)
        session.createDocument(width: 480, height: 320)
        func filled(_ color: CGColor, _ rect: CGRect) throws -> ImportedImage {
            let context = try BrushRaster.context(width: 480, height: 320, mask: false)
            context.setFillColor(color)
            context.fill(rect)
            let image = try #require(context.makeImage())
            return ImportedImage(image: image, thumbnail: image, name: "Filled")
        }
        session.insert(try filled(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), CGRect(x: 0, y: 0, width: 480, height: 320)))
        session.insert(ImportedImage(image: photo, thumbnail: photo, name: "Photo"))
        let id = try #require(session.activeLayerID)
        await session.buildPortraitRetouch(.daily)
        let made = try #require(session.skinSmoothingLayer)
        if reopened {
            let image = try #require(made.asset?.image), index = try #require(session.document?.layers.firstIndex { $0.id == made.id })
            let same = try #require(try BrushRaster.copy(image).makeImage())
            session.document?.layers[index].asset = ImportedImage(image: same, thumbnail: same, name: made.name)
            #expect(session.skinSmoothingSettings == nil)
        }
        for healing in [false, true] {
            if healing {
                // A spot healed on a layer of its own over the photo, and that layer still active.
                session.selectLayer(id)
                session.insert(try filled(CGColor(srgbRed: 0.8, green: 0.5, blue: 0.4, alpha: 1), CGRect(x: 100, y: 100, width: 20, height: 20)))
            }
            let state = PortraitPanelState(reading: session)
            state.smoothing.texture = healing ? 80 : 90
            await state.redoSmoothing(in: session, anyway: true)
            let again = try #require(session.skinSmoothingLayer)
            #expect(session.brushError == nil && session.skinSmoothingSettings?.texture == (healing ? 80 : 90) && again.transform == made.transform)
            #expect(try RetouchPlacementTests.difference(try #require(again.asset?.image), try #require(made.asset?.image)).mean < 3)
        }
    }

    /// Sliders moved for a project without a smoothing aren't taken for those of the one that has it, back in front or redone.
    @Test func theSlidersAreAlwaysTheLayersOwn() async throws {
        let session = try await created(), other = try RetouchPlacementTests.session(), state = PortraitPanelState(reading: session)
        state.read(other)
        state.smoothing.amount = 10
        state.read(session)
        #expect(state.smoothing == SkinSmoothingSettings())
        session.undo()
        state.read(session)
        state.smoothing.amount = 10
        state.read(session)
        #expect(state.smoothing.amount == 10, "the next one's, while there is none")
        session.redo()
        state.read(session)
        #expect(state.smoothing == SkinSmoothingSettings())
    }

    /// Auto Portrait's smoothing has the same mark, and is its own pages' to change.
    @Test func autoPortraitsSmoothingIsLeftAlone() async throws {
        let session = try RetouchReadbackTests.project(RetouchReadbackTests.everything())
        #expect(session.retouchLayer(marked: PortraitRetouchNames.smoothingMark) != nil && session.skinSmoothingLayer == nil)
        let layers = session.document?.layers, state = PortraitPanelState(reading: session)
        await state.redoSmoothing(in: session, anyway: true)
        #expect(session.document?.layers == layers)
    }

    /// After Auto Portrait, Create makes a smoothing of its own to brush in, and the brush goes to that one.
    @Test func afterAutoPortraitThereIsStillOneToBrush() async throws {
        let session = try RetouchReadbackTests.project(RetouchReadbackTests.everything())
        let auto = try #require(session.autoPortraitLayer(.smoothing)?.id)
        #expect(session.retouchLayer(for: .smoothing)?.id == auto)
        session.selectLayer(try #require(session.retouchPhotoLayer?.id))
        await session.buildPortraitRetouch(.daily)
        let made = try #require(session.skinSmoothingLayer?.id)
        #expect(made != auto && session.activeLayerID == made && session.isMaskSelected && session.retouchLayer(for: .smoothing)?.id == made)
        #expect(session.retouchBrush?.brush == .smoothing && session.autoPortraitLayer(.smoothing)?.id == auto)
    }

    @Test func aSixteenBitPhotoKeepsItsDepth() async throws {
        let session = try RetouchPlacementTests.session(), index = try #require(session.document?.layers.firstIndex { $0.id == session.activeLayerID })
        session.document?.layers[index].asset = try DeepLayer.asset(try #require(DeepLayer.canonical(try RetouchPlacementTests.photo()).makeImage()), name: "Photo")
        await session.buildPortraitRetouch(.daily)
        let state = PortraitPanelState(reading: session)
        state.smoothing.texture = 40
        await state.redoSmoothing(in: session)
        #expect(session.skinSmoothingSettings?.texture == 40)
        #expect(try DeepLayer.flattened(try #require(session.skinSmoothingLayer?.asset))?.bitsPerComponent == 16)
    }

    // MARK: Defaults

    /// No second catch light beside the photo's own, and no glow over a portrait, unless asked for.
    @Test func lightAndGlowAreAskedFor() {
        #expect(RelightSettings().catchLights == 0)
        for preset in RelightSettings.Preset.allCases {
            var settings = RelightSettings()
            settings.catchLights = 70
            #expect(settings.applying(preset).catchLights == 0)
        }
        #expect(CameraRawPreset.builtIn.allSatisfy { $0.settings.glow == 0 && $0.settings.glowWarmth == CameraRawSettings().glowWarmth })
    }
}
