import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// The View menu's scopes: fed by the canvas's own frames, drawn otherwise, kept to a part of the picture, matched by a reference.
@MainActor struct DocumentScopesTests {
    private func session(_ image: CGImage? = nil) throws -> EditorSession {
        let session = EditorSession(), image = try image ?? CameraRawSkinToneTests.picture()
        session.createDocument(width: image.width, height: image.height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }
    private func scopes(on session: EditorSession) async -> DocumentScopes {
        let scopes = DocumentScopes()
        scopes.findSkin = { image in try CameraRawSkinToneTests.parts().skin.image(width: image.width, height: image.height) }
        scopes.restsAfter = .milliseconds(20)
        scopes.follow(session)
        for _ in 0..<2000 where scopes.picture == nil { try? await Task.sleep(for: .milliseconds(2)) }
        await settle(scopes)
        return scopes
    }
    private func settle(_ scopes: DocumentScopes) async {
        for _ in 0..<4000 where scopes.counting != nil || scopes.findsSkin || scopes.referenceSearch != nil { try? await Task.sleep(for: .milliseconds(2)) }
    }
    private func total(_ scope: CameraRawScope?) -> Double { scope?.green.reduce(0, +) ?? 0 }
    private func canvas(_ session: EditorSession) throws -> (CanvasView, NSWindow) {
        let canvas = CanvasView(session: session), size = try #require(session.document?.size)
        canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        let window = CanvasWindow(canvas)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: size)
        canvas.synchronizeDisplay()
        return (canvas, window)
    }

    @Test func itCountsTheWholePictureAndOnlyWhatIsShown() async throws {
        let session = try session(), scopes = await scopes(on: session)
        #expect(session.scopes === scopes && scopes.picture?.width == 240 && total(scopes.scope) == 240 * 160 && scopes.scope?.waves == nil)
        scopes.show([.parade, .vectorscope], zoom: 2, region: .whole)
        await settle(scopes)
        #expect(scopes.scope?.has([.parade, .vectorscope]) == true && scopes.scope?.colors?.zoom == 2)
        // Another document takes its place; a closed panel counts nothing.
        let other = try self.session(ScopeCountTests.image(60, 40) { _, _ in (9, 9, 9, 255) })
        scopes.follow(other)
        #expect(session.scopes == nil && other.scopes === scopes && scopes.scope == nil)
        for _ in 0..<2000 where scopes.scope == nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(scopes.scope?.red[9] == 2400)
        scopes.stop()
        #expect(other.scopes == nil && scopes.session == nil && !scopes.isOpen)
    }

    /// What the canvas has just drawn is what's counted, the right way up; and only when that is all of the picture as it is.
    @Test func theCanvasFeedsThem() async throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        // Red at the top left, green at the top right, blue below.
        let image = try ScopeCountTests.image(300, 200) { x, y in y >= 100 ? (0, 0, 255, 255) : x < 150 ? (255, 0, 0, 255) : (0, 255, 0, 255) }
        let session = try session(image), scopes = await scopes(on: session), (canvas, window) = try canvas(session), size = canvas.bounds.size
        defer { withExtendedLifetime(window) {} }
        scopes.spacing = .zero
        func fed() async throws -> CGImage? {
            let before = scopes.picture
            canvas.feedScopes(size: size)
            for _ in 0..<150 where scopes.picture === before { try await Task.sleep(for: .milliseconds(2)) }
            await settle(scopes)
            try await Task.sleep(for: .milliseconds(5))
            return scopes.picture === before ? nil : scopes.picture
        }
        func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
            let context = try BrushRaster.copy(image), data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            return (0..<4).map { data[y * context.bytesPerRow + x * 4 + $0] }
        }
        let made = try #require(await fed())
        #expect(made.width == 300 && made.height == 200)
        #expect(try pixel(made, 30, 30) == [255, 0, 0, 255] && pixel(made, 270, 30) == [0, 255, 0, 255] && pixel(made, 150, 170) == [0, 0, 255, 255])
        #expect(abs((scopes.scope?.blue[255] ?? 0) - 300 * 100) < 700, "\(scopes.scope?.blue[255] ?? 0)")
        // A change to the picture comes with the next frame, without waiting for it to be drawn apart.
        session.setLayerOpacity(0.5)
        let half = try #require(await fed())
        #expect(abs(Int(try pixel(half, 30, 30)[3]) - 128) <= 1)
        // A part of the picture, half of it as it was and what the panel paints over it aren't the picture.
        session.zoom(to: 4)
        canvas.synchronizeDisplay()
        #expect(try await fed() == nil, "only part of it is on screen")
        session.zoom(to: 1)
        canvas.synchronizeDisplay()
        #expect(try await fed() != nil)
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        for _ in 0..<2000 where edit.previewTask != nil { try await Task.sleep(for: .milliseconds(2)) }
        #expect(try await fed() != nil)
        func previewed() async throws {
            session.updateFilter(edit.settings, preview: true)
            for _ in 0..<2000 where edit.previewTask != nil { try await Task.sleep(for: .milliseconds(2)) }
        }
        edit.showsHighlightClipping = true
        #expect(try await fed() != nil, "not painted yet")
        try await previewed()
        #expect(try await fed() == nil, "clipping is painted over it")
        edit.showsHighlightClipping = false
        #expect(try await fed() == nil, "and still is, until the next preview")
        try await previewed()
        #expect(try await fed() != nil)
        edit.compare.split = .vertical
        #expect(session.cameraRawCompare != nil)
        #expect(try await fed() == nil, "half of it is as it was")
        session.cancelFilter()
        #expect(try await fed() != nil)
        session.selectTool(.spotHealing)
        session.brushSettings.diameter = 60
        session.beginBrush(at: CGPoint(x: 100, y: 60))
        session.continueBrush(at: CGPoint(x: 200, y: 60))
        #expect(session.brushStroke != nil)
        #expect(try await fed() == nil, "what's to be healed is darkened")
        session.cancelBrush()
        #expect(try await fed() != nil)
    }

    /// A layer's effects are made apart from its pixels: while those of the painted preview stand in, the frame isn't counted.
    /// Nor while a Camera Raw layer's painted preview stays until the next is on the GPU, as a large one's does.
    @Test(arguments: [false, true]) func effectsOfAPaintedPreviewArentCounted(layer: Bool) async throws {
        guard GPUCanvasRenderer.shared != nil else { return }
        let session = try session(ScopeCountTests.image(300, 200) { x, _ in x < 150 ? (255, 255, 255, 255) : (90, 90, 90, 255) }), scopes = await scopes(on: session)
        let (canvas, window) = try canvas(session), size = canvas.bounds.size
        defer { withExtendedLifetime(window) {} }
        scopes.spacing = .zero
        scopes.rests = .seconds(60)
        if layer {
            session.addAdjustment(.cameraRaw, opensEditor: false)
            try await CameraRawMaskPanelTests.open(session)
            session.cameraRawPictures.largeAbove = 0
        } else {
            session.document?.layers[0].effects = LayerEffects(stroke: StrokeEffect())
            session.beginFilter(.cameraRaw)
        }
        let edit = try #require(session.filterEdit)
        func previewed() async throws {
            var settings = edit.settings
            settings.cameraRaw.contrast += 1
            session.updateFilter(settings, preview: true)
            for _ in 0..<2000 where edit.previewTask != nil { try await Task.sleep(for: .milliseconds(2)) }
        }
        /// Whether a frame is taken; the first that is has nothing painted in it.
        func fed() async throws -> Bool {
            let before = scopes.picture
            canvas.feedScopes(size: size)
            for _ in 0..<60 where scopes.picture === before { try await Task.sleep(for: .milliseconds(2)) }
            guard let made = scopes.picture, made !== before else { return false }
            #expect(try CameraRawLayerRenderingTests.bytes(made)[(30 * made.width + 30) * 4 + 1] > 250)
            await settle(scopes)
            return true
        }
        func comes() async throws -> Bool {
            for _ in 0..<40 { if try await fed() { return true } }
            return false
        }
        try await previewed()
        #expect(try await comes())
        edit.showsHighlightClipping = true
        try await previewed()
        #expect(try await !fed())
        #expect(try await !fed(), "its effects are there by now")
        edit.showsHighlightClipping = false
        try await previewed()
        #expect(try await comes())
        session.cancelFilter()
    }

    /// Nor are they while those of what Spot Healing darkened stand in for the healed layer's.
    @Test func effectsOfWhatIsBeingHealedArentCounted() async throws {
        // In no window, so it draws only when it's told to.
        let session = try session(ScopeCountTests.image(300, 200) { _, _ in (200, 200, 200, 255) }), canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: CGSize(width: 300, height: 200))
        canvas.synchronizeDisplay()
        session.document?.layers[0].effects = LayerEffects(stroke: StrokeEffect())
        let id = try #require(session.document?.layers[0].id), size = canvas.bounds.size
        guard GPUCanvasRenderer.shared != nil else { return }
        let scopes = await scopes(on: session)
        scopes.spacing = .zero
        scopes.rests = .seconds(60)
        /// The green of a pixel painted over, in the next frame that is taken.
        func fed() async throws -> UInt8? {
            for _ in 0..<200 {
                let before = scopes.picture
                canvas.feedScopes(size: size)
                for _ in 0..<40 where scopes.picture === before { try await Task.sleep(for: .milliseconds(1)) }
                guard let made = scopes.picture, made !== before else { continue }
                await settle(scopes)
                return try CameraRawLayerRenderingTests.bytes(made)[(made.height * 3 / 10 * made.width + made.width / 2) * 4 + 1]
            }
            return nil
        }
        #expect(try await fed() == 200)
        session.selectTool(.spotHealing)
        session.brushSettings.diameter = 60
        session.beginBrush(at: CGPoint(x: 100, y: 60))
        session.continueBrush(at: CGPoint(x: 200, y: 60))
        canvas.feedScopes(size: size)
        #expect(session.finishBrushImmediately())
        await session.healingLanded()
        canvas.synchronizeDisplay()
        #expect(session.effectsPreviews.isPainted(id), "what was darkened is still shown")
        let healed = try #require(await fed())
        #expect(healed > 190, "\(healed)")
        #expect(!session.effectsPreviews.isPainted(id))
    }

    /// Select and Mask shows its result over red, black or white: the picture is counted, as it is with that result.
    @Test func whatAPanelShowsItsResultOverIsntCounted() async throws {
        let session = try session(ScopeCountTests.image(300, 200) { x, _ in x < 150 ? (0, 0, 0, 0) : (90, 120, 150, 255) })
        let (canvas, window) = try canvas(session), size = canvas.bounds.size
        defer { withExtendedLifetime(window) {} }
        let half = try ScopeCountTests.image(300, 200) { _, y in y < 100 ? (255, 255, 255, 255) : (0, 0, 0, 255) }
        session.document?.layers[0].mask = LayerMask(asset: try LayerMask.asset(from: PixelAdjust.render(CIImage(cgImage: half), width: 300, height: 200, isMask: true)), isEnabled: true, isLinked: true)
        session.beginRefineEdge()
        guard case .refineEdge(let edit) = session.panelEdit else { throw ExportError.render }
        await edit.settle()
        let scopes = await scopes(on: session), alone = try CameraRawLayerRenderingTests.bytes(#require(session.scopePicture()))
        scopes.spacing = .zero
        scopes.rests = .seconds(60)
        for view in RefineEdgeView.allCases {
            edit.view = view
            session.updateRefineEdge()
            await edit.settle()
            canvas.synchronizeDisplay()
            #expect((session.viewLayerIDs.isEmpty) == (view == .layers), "\(view)")
            #expect(try CameraRawLayerRenderingTests.bytes(#require(session.scopePicture())) == alone, "\(view)")
            guard GPUCanvasRenderer.shared != nil else { continue }
            let before = scopes.picture
            canvas.feedScopes(size: size)
            for _ in 0..<60 where scopes.picture === before { try await Task.sleep(for: .milliseconds(2)) }
            #expect((scopes.picture === before) == (view != .layers), "\(view)")
        }
        session.cancelRefineEdge()
        #expect(session.viewLayerIDs.isEmpty)
    }

    /// An adjustment over a 16-bit or HDR layer works on its full depth on the canvas: what is drawn to be counted does too, so
    /// the scopes don't jump between the two.
    @Test(arguments: [false, true], [1, 3]) func deepLayersAreCountedAtTheirDepth(hdr: Bool, larger: Int) async throws {
        // A ramp from black to four times white, or up to a dark gray.
        let width = 300 * larger, height = 200 * larger, context = try DeepLayer.context(width: width, height: height, hdr: hdr)
        let data = try #require(context.data)
        for y in 0..<height {
            for x in 0..<width {
                let value = Double(x) / Double(width - 1) * (hdr ? 1.82 : 0.12), row = data + y * context.bytesPerRow + x * 8
                for channel in 0..<4 {
                    let v = channel == 3 ? 1 : value
                    if hdr { row.assumingMemoryBound(to: Float16.self)[channel] = Float16(v) } else { row.assumingMemoryBound(to: UInt16.self)[channel] = UInt16(v * 65535) }
                }
            }
        }
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        session.insert(try DeepLayer.wideAsset(try #require(context.makeImage()), name: "Photo"))
        session.document?.layers[0].transform = LayerTransform(origin: .zero, size: CGSize(width: 300, height: 200))
        session.addAdjustment(.exposure, opensEditor: false)
        let index = try #require(session.document?.layers.firstIndex { $0.adjustment != nil })
        session.document?.layers[index].adjustment?.exposure.exposure = hdr ? -2 : 3
        let drawn = try #require(session.scopePicture().flatMap { CameraRawScope.make($0, step: 1) })
        #expect(drawn.green.reduce(0, +) == 300 * 200)
        // Smooth, with no value many share that few should.
        let used = try #require(drawn.green.lastIndex { $0 > 0 }), tallest = drawn.green[4..<used - 4].max() ?? 0
        #expect(tallest < 1500 && !drawn.green[4..<used - 4].contains(0), "\(tallest)")
        // Made once.
        let copy = session.scopeCopies.values.first?.image
        #expect((copy == nil) == (larger == 1) && copy.map { $0.width == 300 && DeepLayer.isHDR($0) == hdr } != false)
        _ = session.scopePicture()
        #expect(session.scopeCopies.values.first?.image === copy)
        guard GPUCanvasRenderer.shared != nil else { return }
        let scopes = await scopes(on: session), (canvas, window) = try canvas(session), before = scopes.picture
        defer { withExtendedLifetime(window) {} }
        scopes.spacing = .zero
        scopes.rests = .seconds(60)
        canvas.feedScopes(size: canvas.bounds.size)
        for _ in 0..<500 where scopes.picture === before { try await Task.sleep(for: .milliseconds(2)) }
        #expect(scopes.picture !== before)
        await settle(scopes)
        let onCanvas = try #require(scopes.scope)
        var sums = (0.0, 0.0), apart = 0.0
        for value in 0..<256 {
            sums = (sums.0 + drawn.green[value] / 60_000, sums.1 + onCanvas.green[value] / max(1, onCanvas.green.reduce(0, +)))
            apart += abs(sums.0 - sums.1)
        }
        #expect(apart < 1.5, "\(apart) levels apart")
    }

    /// While a frame is being read others go by; the canvas is asked for one more, so the last one isn't missed.
    @Test func theLastFrameIsNotMissed() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try session(), scopes = await scopes(on: session), size = CGSize(width: 240, height: 160)
        scopes.spacing = .milliseconds(30)
        var again = 0
        func frame(_ gray: CGFloat) { scopes.take(CIImage(color: CIColor(red: gray, green: gray, blue: gray)), in: CGRect(origin: .zero, size: size), of: size, renderer) { again += 1 } }
        frame(0.2); frame(0.4); frame(0.6)
        for _ in 0..<500 where again == 0 { try await Task.sleep(for: .milliseconds(2)) }
        await settle(scopes)
        #expect(again == 1 && scopes.scope?.red[51] == 240 * 160)
        frame(0.6)
        for _ in 0..<500 where scopes.scope?.red[153] != 240 * 160 { try await Task.sleep(for: .milliseconds(2)) }
        try await Task.sleep(for: .milliseconds(60))
        #expect(again == 1 && scopes.scope?.red[153] == 240 * 160)
        // A frame has come with the change: it isn't drawn once more for it.
        frame(0.8)
        scopes.measure(after: .milliseconds(10))
        for _ in 0..<500 where scopes.scope?.red[204] != 240 * 160 { try await Task.sleep(for: .milliseconds(2)) }
        let picture = scopes.picture
        try await Task.sleep(for: .milliseconds(80))
        #expect(scopes.picture === picture && scopes.scope?.red[204] == 240 * 160)
        try await Task.sleep(for: .milliseconds(100))
        scopes.measure(after: .zero)
        for _ in 0..<500 where scopes.picture === picture { try await Task.sleep(for: .milliseconds(2)) }
        #expect(scopes.picture !== picture, "without a frame it is")
    }

    /// Zoomed far out a frame has too few pixels to go by, and a little out it's only what there is until the picture rests.
    @Test func aSmallFrameIsNotTheLastWord() async throws {
        guard let renderer = GPUCanvasRenderer.shared else { return }
        let session = try session(), scopes = await scopes(on: session), size = CGSize(width: 240, height: 160), exact = try #require(scopes.scope)
        scopes.spacing = .zero
        scopes.rests = .seconds(60)
        let gray = CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2))
        scopes.take(gray, in: CGRect(x: 0, y: 0, width: 96, height: 64), of: size, renderer) {}
        try await Task.sleep(for: .milliseconds(60))
        await settle(scopes)
        #expect(scopes.scope == exact)
        func small() { scopes.take(gray, in: CGRect(x: 0, y: 0, width: 180, height: 120), of: size, renderer) { small() } }
        func isGray() -> Bool { scopes.scope?.red[51] ?? 0 == 240 * 160 }
        small()
        for _ in 0..<1000 where !isGray() { try await Task.sleep(for: .milliseconds(2)) }
        #expect(isGray())
        // Long enough for the frame to be there before the picture is drawn.
        scopes.rests = .milliseconds(500)
        small()
        for _ in 0..<2000 where scopes.scope != exact { try await Task.sleep(for: .milliseconds(2)) }
        #expect(scopes.scope == exact)
        // What only the canvas can draw would be gone from it: then the frame stands, until the edit is over.
        session.textDraft = TextDraft(documentID: try #require(session.document?.id), layerID: nil, origin: .zero, style: LayerTextStyle())
        small()
        for _ in 0..<1000 where !isGray() { try await Task.sleep(for: .milliseconds(2)) }
        small()
        scopes.measure(after: .milliseconds(20))
        try await Task.sleep(for: .milliseconds(150))
        await settle(scopes)
        #expect(isGray())
        session.textDraft = nil
        small()
        for _ in 0..<2000 where scopes.scope != exact { try await Task.sleep(for: .milliseconds(2)) }
        #expect(scopes.scope == exact)
    }

    @Test func keptToAPartOfThePicture() async throws {
        let session = try session(), scopes = await scopes(on: session), skin = CameraRawSkinToneTests.parts().skin.data.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }
        #expect(scopes.has(.skin) && !scopes.has(.selection) && !scopes.has(.mask))
        scopes.show([.histogram], zoom: 1, region: .skin)
        await settle(scopes)
        #expect(abs(total(scopes.scope) - Double(skin)) < 2 && scopes.skinMessage == nil)

        session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 10, y: 20, width: 50, height: 30), transform: nil), antialiased: false)
        scopes.show([.histogram], zoom: 1, region: .selection)
        await settle(scopes)
        #expect(scopes.has(.selection) && total(scopes.scope) == 1500)
        let kept = scopes.keptTo
        session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil), antialiased: false)
        #expect(scopes.keptTo != kept)
        scopes.count()
        await settle(scopes)
        #expect(total(scopes.scope) == 100)
        session.document?.selection = nil
        scopes.count()
        await settle(scopes)
        #expect(total(scopes.scope) == 240 * 160, "none: all of it")

        // The layer's mask, no farther than the layer reaches.
        let id = try #require(session.activeLayerID), index = try #require(session.document?.layers.firstIndex { $0.id == id })
        let mask = try ScopeCountTests.image(240, 160) { x, _ in x < 120 ? (255, 255, 255, 255) : (0, 0, 0, 255) }
        session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: PixelAdjust.render(CIImage(cgImage: mask), width: 240, height: 160, isMask: true)), isEnabled: true, isLinked: true)
        session.document?.layers[index].transform.size = CGSize(width: 120, height: 80)
        scopes.measure(after: .zero)
        scopes.show([.histogram], zoom: 1, region: .mask)
        try await Task.sleep(for: .milliseconds(100))
        await settle(scopes)
        #expect(scopes.has(.mask) && abs(total(scopes.scope) - 60 * 80) < 120, "\(total(scopes.scope))")
        session.document?.layers[index].mask?.isEnabled = false
        #expect(!scopes.has(.mask), "turned off")
    }

    /// A large canvas cropped from its top left corner, in the same proportions: the copy that is counted stays as large, with
    /// another part of the picture under the mask.
    @Test func aCropTakesTheMaskElsewhere() async throws {
        let session = EditorSession(), image = try CameraRawSkinToneTests.picture()
        session.createDocument(width: 3000, height: 2000)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        let half = try ScopeCountTests.image(240, 160) { x, _ in x < 120 ? (255, 255, 255, 255) : (0, 0, 0, 255) }
        session.document?.layers[0].mask = LayerMask(asset: try LayerMask.asset(from: PixelAdjust.render(CIImage(cgImage: half), width: 240, height: 160, isMask: true)), isEnabled: true, isLinked: true)
        session.document?.layers[0].transform = LayerTransform(origin: .zero, size: CGSize(width: 3000, height: 2000))
        let scopes = await scopes(on: session)
        scopes.show([.histogram], zoom: 1, region: .mask)
        await settle(scopes)
        let all = Double(1024 * 683)
        #expect(scopes.picture?.width == 1024 && abs(total(scopes.scope) / all - 0.5) < 0.01, "\(total(scopes.scope) / all)")
        session.document = session.document.map { CanvasDocument(id: $0.id, width: 1500, height: 1000, layers: $0.layers) }
        let before = scopes.picture
        scopes.measure(after: .zero)
        for _ in 0..<1000 where scopes.picture === before { try await Task.sleep(for: .milliseconds(2)) }
        await settle(scopes)
        #expect(scopes.picture?.width == 1024 && total(scopes.scope) / all > 0.99, "\(total(scopes.scope) / all)")
    }

    /// Skin is found once for a color change of any kind, and again only after a photo has moved and come to rest.
    @Test func skinIsLookedForAgainWhenAPhotoMoves() async throws {
        let session = try session(), scopes = await scopes(on: session), searches = Searches()
        scopes.findSkin = { image in searches.add(); return try CameraRawSkinToneTests.parts().skin.image(width: image.width, height: image.height) }
        scopes.show([.histogram], zoom: 1, region: .skin)
        await settle(scopes)
        #expect(searches.count == 1)
        session.addAdjustment(.exposure, opensEditor: false)
        scopes.measure(after: .zero)
        try await Task.sleep(for: .milliseconds(80))
        await settle(scopes)
        #expect(searches.count == 1)
        var begun: [Task<Void, Never>] = []
        for step in 1...4 {
            scopes.restsAfter = step < 4 ? .seconds(60) : .milliseconds(20)
            session.document?.layers[0].transform.origin.x = CGFloat(step * 5)
            scopes.count()
            for _ in 0..<2000 where scopes.counting != nil { try await Task.sleep(for: .milliseconds(2)) }
            if step < 4 { begun.append(try #require(scopes.skinSearch)) }
        }
        await settle(scopes)
        #expect(searches.count == 2 && begun.allSatisfy(\.isCancelled), "\(searches.count)")
        // So does another photo showing where it was: its mask, its opacity, its pixels. And a Liquify layer over it, new or
        // with another move, a mask or less opacity.
        for change in 0..<8 {
            let before = searches.count
            switch change {
            case 0: session.document?.layers[0].mask = LayerMask(asset: try LayerMask.asset(from: PixelAdjust.render(CIImage(cgImage: ScopeCountTests.image(8, 8) { _, _ in (255, 255, 255, 255) }), width: 8, height: 8, isMask: true)), isEnabled: true, isLinked: true)
            case 1: session.document?.layers[0].mask?.isEnabled = false
            case 2: session.document?.layers[0].opacity = 0
            case 4, 5:
                if change == 4 { session.addAdjustment(.liquify, opensEditor: false) }
                let index = try #require(session.document?.layers.firstIndex { $0.isLiquifyLayer })
                var settings = LiquifyLayerSettings(canvas: CGSize(width: 240, height: 160))
                settings.setBrush(LiquifyField(columns: settings.columns, rows: settings.rows, values: [Float](repeating: Float(change), count: settings.columns * settings.rows * 2)))
                session.document?.layers[index].adjustment?.liquifySettings = settings
            case 6, 7:
                let index = try #require(session.document?.layers.firstIndex { $0.isLiquifyLayer })
                if change == 7 { session.document?.layers[index].opacity = 0; break }
                let half = try ScopeCountTests.image(240, 160) { x, _ in x < 120 ? (255, 255, 255, 255) : (0, 0, 0, 255) }
                session.document?.layers[index].mask = LayerMask(asset: try LayerMask.asset(from: PixelAdjust.render(CIImage(cgImage: half), width: 240, height: 160, isMask: true)), isEnabled: true, isLinked: true)
            default:
                let other = try CameraRawSkinToneTests.picture()
                session.document?.layers[0].asset = ImportedImage(image: other, thumbnail: other, name: "Other")
            }
            scopes.count()
            try await Task.sleep(for: .milliseconds(60))
            await settle(scopes)
            #expect(searches.count == before + 1, "\(change)")
        }
        session.document?.layers[0].opacity = 1
        searches.reset(to: 2)
        // None: it says so, counts all, and looks again once asked again.
        scopes.findSkin = { image in searches.add(); return try MaskPlane(width: 8, height: 8).image(width: image.width, height: image.height) }
        scopes.show([.histogram], zoom: 1, region: .whole)
        scopes.show([.histogram], zoom: 1, region: .skin)
        await settle(scopes)
        #expect(scopes.skinMessage != nil && total(scopes.scope) > 30_000 && searches.count == 3)
        scopes.count()
        await settle(scopes)
        #expect(searches.count == 3)
        // Another scope or a closer look is no such asking.
        scopes.show([.vectorscope], zoom: 1, region: .skin)
        scopes.show([.vectorscope], zoom: 2, region: .skin)
        await settle(scopes)
        #expect(searches.count == 3 && scopes.skinMessage != nil && scopes.scope?.colors?.zoom == 2)
        scopes.show([.vectorscope], zoom: 2, region: .skin)
        await settle(scopes)
        #expect(searches.count == 4)
    }

    /// Closed, or given another document, while skin is looked for: what was found for the first isn't used, and it's looked
    /// for again.
    @Test func aSearchForSkinEndsWithItsDocument() async throws {
        let session = try session(), other = try self.session(), scopes = await scopes(on: session), searches = Searches()
        scopes.findSkin = { image in
            searches.add()
            Thread.sleep(forTimeInterval: 0.05)
            return try CameraRawSkinToneTests.parts().skin.image(width: image.width, height: image.height)
        }
        for (next, before) in [(session, 0), (other, 2)] {
            scopes.show([.histogram], zoom: 1, region: .whole)
            scopes.show([.histogram], zoom: 1, region: .skin)
            for _ in 0..<1000 where searches.count == before { try await Task.sleep(for: .milliseconds(1)) }
            if next === session { scopes.stop() }
            scopes.follow(next)
            #expect(!scopes.findsSkin)
            for _ in 0..<2000 where scopes.picture == nil { try await Task.sleep(for: .milliseconds(2)) }
            await settle(scopes)
            #expect(total(scopes.scope) > 1000 && total(scopes.scope) < 30_000 && scopes.skinMessage == nil)
        }
        #expect(searches.count == 4)
    }
    nonisolated private final class Searches: @unchecked Sendable {
        private let lock = NSLock()
        private var made = 0
        var count: Int { lock.withLock { made } }
        func add() { lock.withLock { made += 1 } }
        func reset(to count: Int) { lock.withLock { made = count } }
    }

    @Test func thePointerIsMarkedInTheScopes() async throws {
        let session = try session(ScopeCountTests.image(300, 200) { x, _ in x < 150 ? (200, 100, 50, 255) : (0, 0, 0, 0) }), scopes = await scopes(on: session)
        scopes.point(at: CGPoint(x: 75, y: 60))
        #expect(scopes.mark == ScopeMark(red: 200, green: 100, blue: 50, column: 0.25))
        scopes.point(at: CGPoint(x: 200, y: 60))
        #expect(scopes.mark == nil, "nothing is there")
        scopes.point(at: CGPoint(x: 10, y: 10))
        scopes.point(at: CGPoint(x: 10, y: 500))
        #expect(scopes.mark == nil)
        scopes.point(at: CGPoint(x: 10, y: 10))
        scopes.point(at: nil)
        #expect(scopes.mark == nil)
    }

    /// Whatever the tool, and while a button is held.
    @Test func theCanvasTellsWhereThePointerIs() async throws {
        let session = try session(ScopeCountTests.image(300, 200) { x, _ in x < 150 ? (200, 100, 50, 255) : (10, 20, 30, 255) }), scopes = await scopes(on: session)
        let (canvas, window) = try canvas(session)
        canvas.updateTrackingAreas()
        canvas.updateTrackingAreas()
        #expect(canvas.trackingAreas.filter { $0.owner === canvas.scopePointer }.count == 1)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            let place = session.viewport.viewPoint(from: CGPoint(x: x, y: y), documentSize: CGSize(width: 300, height: 200))
            return try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(place, to: nil), modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        session.tool = .hand
        canvas.scopePointer.mouseMoved(with: try event(.mouseMoved, 60, 50))
        #expect(scopes.mark?.red == 200)
        canvas.mouseDragged(with: try event(.leftMouseDragged, 200, 50))
        #expect(scopes.mark?.red == 10)
        canvas.scopePointer.mouseExited(with: try event(.mouseMoved, 200, 50))
        #expect(scopes.mark == nil)
        // Camera Raw's own scope marks it too, with the window's closed.
        scopes.stop()
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        canvas.scopePointer.mouseMoved(with: try event(.mouseMoved, 60, 50))
        #expect(edit.cameraRawReadout?.red == 200)
        canvas.mouseDragged(with: try event(.leftMouseDragged, 200, 50))
        #expect(edit.cameraRawReadout?.red == 10)
        canvas.scopePointer.mouseExited(with: try event(.mouseMoved, 200, 50))
        #expect(edit.cameraRawReadout == nil && edit.cameraRawReadoutPoint == nil)
        // The window's counts the picture as it comes out, so where it shows as it was there is nothing to mark.
        scopes.follow(session)
        for _ in 0..<2000 where scopes.picture == nil { try await Task.sleep(for: .milliseconds(2)) }
        edit.compare.split = .vertical
        canvas.scopePointer.mouseMoved(with: try event(.mouseMoved, 60, 50))
        #expect(session.showsCameraRawBefore(at: CGPoint(x: 60, y: 50)) && scopes.mark == nil && edit.cameraRawReadout?.red == 200)
        canvas.scopePointer.mouseMoved(with: try event(.mouseMoved, 200, 50))
        #expect(scopes.mark?.red == 10)
        session.cancelFilter()
        // Straightened under the Crop tool's frame, the picture is counted upright.
        session.tool = .crop
        session.turnCrop(to: 40)
        let turned = CGPoint(x: 140, y: 20).applying(try #require(session.cropTurn).map)
        #expect(turned.x > 160, "the other half's, were it not turned back")
        canvas.scopePointer.mouseMoved(with: try event(.mouseMoved, turned.x, turned.y))
        #expect(scopes.mark?.red == 200)
        withExtendedLifetime(window) {}
    }

    /// The scopes go on following the picture while skin is looked for in the reference.
    @Test func theReferencesSkinIsLookedForApart() async throws {
        let session = try session(), scopes = await scopes(on: session)
        // Held until the picture has been counted anew.
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        scopes.findSkin = { image in
            if image.width == 60 { gate.wait() }
            return try CameraRawSkinToneTests.parts().skin.image(width: image.width, height: image.height)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: folder) }
        try #require(NSBitmapImageRep(cgImage: ScopeCountTests.image(60, 40) { _, _ in (9, 9, 9, 255) }).representation(using: .png, properties: [:])).write(to: folder)
        await scopes.chooseReference(folder)
        scopes.show([.histogram], zoom: 1, region: .skin)
        for _ in 0..<1000 where scopes.referenceSearch == nil || scopes.findsSkin || scopes.counting != nil { try await Task.sleep(for: .milliseconds(1)) }
        let before = scopes.scope
        session.setLayerOpacity(0.5)
        scopes.measure(after: .zero)
        for _ in 0..<2000 where scopes.scope == before { try await Task.sleep(for: .milliseconds(1)) }
        #expect(scopes.scope != before && scopes.referenceSearch != nil)
        gate.signal()
        await settle(scopes)
        #expect(scopes.reference?.isSearched == true && total(scopes.referenceScope) < 60 * 40 && total(scopes.referenceScope) > 0)
    }

    @Test func aReferenceIsCountedInTheSameWay() async throws {
        let session = try session(), scopes = await scopes(on: session)
        session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 10, y: 20, width: 50, height: 30), transform: nil), antialiased: false)
        scopes.show([.waveform], zoom: 1, region: .selection)
        await settle(scopes)
        scopes.keepAsReference(named: "This")
        await settle(scopes)
        #expect(scopes.reference?.name == "This" && scopes.referenceScope == scopes.scope && total(scopes.referenceScope) == 1500)
        #expect(!scopes.referenceIsWhole && !scopes.referenceAloneIsKept)
        // The picture changes; the reference stays as it was, also with another scope, and in another document.
        session.document?.selection = nil
        session.setLayerOpacity(0.3)
        scopes.measure(after: .zero)
        scopes.show([.vectorscope], zoom: 2, region: .selection)
        try await Task.sleep(for: .milliseconds(60))
        await settle(scopes)
        #expect(total(scopes.referenceScope) == 1500 && scopes.referenceScope?.colors?.zoom == 2 && scopes.referenceScope?.waves == nil)
        #expect(!scopes.referenceIsWhole && scopes.referenceAloneIsKept)
        let other = try self.session(ScopeCountTests.image(60, 40) { _, _ in (9, 9, 9, 255) })
        scopes.follow(other)
        for _ in 0..<2000 where scopes.scope == nil { try await Task.sleep(for: .milliseconds(2)) }
        await settle(scopes)
        #expect(total(scopes.scope) == 2400 && total(scopes.referenceScope) == 1500)
        scopes.show([.vectorscope], zoom: 2, region: .whole)
        await settle(scopes)
        #expect(total(scopes.referenceScope) == 240 * 160 && !scopes.referenceIsWhole && !scopes.referenceAloneIsKept)
        scopes.keepAsReference(named: "Whole")
        other.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil), antialiased: false)
        scopes.show([.vectorscope], zoom: 2, region: .selection)
        await settle(scopes)
        #expect(total(scopes.scope) == 100 && total(scopes.referenceScope) == 2400 && scopes.referenceIsWhole)
        scopes.removeReference()
        #expect(scopes.reference == nil && scopes.referenceScope == nil && !scopes.referenceIsWhole)

        // A photo from a file, read small, with its own skin.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), file = folder.appendingPathComponent("Warm Light.png")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let large = NSBitmapImageRep(cgImage: try ScopeCountTests.image(2000, 1000) { x, _ in x < 1000 ? (200, 150, 120, 255) : (40, 40, 40, 255) })
        try #require(large.representation(using: .png, properties: [:])).write(to: file)
        await scopes.chooseReference(file)
        await settle(scopes)
        #expect(scopes.reference?.name == "Warm Light" && scopes.reference?.image.width == 1024 && scopes.reference?.image.height == 512)
        #expect(total(scopes.referenceScope) == 1024 * 512 && scopes.referenceScope?.red[200] ?? 0 > 500 * 512)
        scopes.findSkin = { image in
            var left = MaskPlane(width: 64, height: 32)
            for y in 0..<32 { for x in 0..<32 { left.data[y * 64 + x] = 255 } }
            return try left.image(width: image.width, height: image.height)
        }
        scopes.show([.histogram], zoom: 1, region: .skin)
        await settle(scopes)
        #expect(!scopes.referenceHasNoSkin && abs(total(scopes.referenceScope) - 512 * 512) < 6000 && scopes.referenceScope?.red[40] ?? 0 < 1000)
        await scopes.chooseReference(folder.appendingPathComponent("missing.jpg"))
        #expect(scopes.referenceMessage != nil && scopes.reference?.name == "Warm Light")
        scopes.stop()
        #expect(scopes.referenceMessage == nil && scopes.reference != nil)
    }

    /// Closed, the panel lets go of what it was kept to, which can be as large as the photo.
    @Test func closedItKeepsNoMask() async throws {
        let session = try session(), scopes = await scopes(on: session)
        session.document?.layers[0].mask = LayerMask(asset: try LayerMask.asset(from: PixelAdjust.render(CIImage(cgImage: ScopeCountTests.image(8, 8) { x, _ in x < 4 ? (255, 255, 255, 255) : (0, 0, 0, 255) }), width: 8, height: 8, isMask: true)), isEnabled: true, isLinked: true)
        scopes.show([.histogram], zoom: 1, region: .mask)
        await settle(scopes)
        #expect(scopes.coverage?.of.mask != nil)
        scopes.stop()
        await settle(scopes)
        #expect(scopes.coverage == nil)
    }

    // MARK: The panel

    /// The keyboard goes back to the window that had it: not to one that is closed by now, nor to the panel itself.
    @Test func theKeyboardGoesBack() {
        final class Shown: NSWindow { override var isVisible: Bool { title != "closed" } }
        func window(_ title: String, _ name: String = "") -> NSWindow {
            let made = Shown(contentRect: CGRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: true)
            made.isReleasedWhenClosed = false
            made.title = title
            made.identifier = NSUserInterfaceItemIdentifier(name)
            return made
        }
        let workspace = ProjectWorkspace(), project = window("project"), dialog = window("dialog"), panel = window("scopes", "Histogram")
        workspace.window = project
        HistogramPanels.gaveUpKeys(dialog)
        HistogramPanels.gaveUpKeys(panel)
        #expect(HistogramPanels.keyboardOwner(of: workspace) === dialog)
        dialog.title = "closed"
        #expect(HistogramPanels.keyboardOwner(of: workspace) === project)
        HistogramPanels.gaveUpKeys(project)
        #expect(HistogramPanels.keyboardOwner(of: workspace) === project)
    }

    @Test func thePanelRemembersItsScopes() {
        #expect(HistogramPanelView.modes("", before: "") == [.histogram])
        #expect(HistogramPanelView.modes("", before: "Vectorscope") == [.vectorscope], "as versions that showed one kept it")
        #expect(HistogramPanelView.modes("Vectorscope,Waveform", before: "Histogram") == [.waveform, .vectorscope])
        #expect(HistogramPanelView.modes("Something", before: "Nothing") == [.histogram])
    }
    @Test func scopesFillThePanel() {
        #expect(HistogramPanelView.columns(1, in: CGSize(width: 900, height: 100)) == 1)
        #expect(HistogramPanelView.columns(2, in: CGSize(width: 330, height: 420)) == 1 && HistogramPanelView.columns(2, in: CGSize(width: 900, height: 300)) == 2)
        #expect(HistogramPanelView.columns(4, in: CGSize(width: 600, height: 440)) == 2 && HistogramPanelView.columns(4, in: CGSize(width: 300, height: 900)) == 1)
        #expect(HistogramPanelView.columns(4, in: CGSize(width: 1600, height: 240)) == 4 && HistogramPanelView.columns(3, in: .zero) >= 1)
        for modes in [[CameraRawScopeMode.histogram], [.waveform, .vectorscope], CameraRawScopeMode.allCases] {
            let size = HistogramPanelView.size(for: modes)
            #expect(size.width >= HistogramPanelView.least.width && size.height >= HistogramPanelView.least.height)
        }
    }
    @Test func thePanelOpensAtTheSizeItWasLeft() {
        let sizing = FloatingPanelController.Sizing(least: NSSize(width: 300, height: 190), opening: NSSize(width: 340, height: 210), key: "")
        #expect(FloatingPanelController.Sizing.size(sizing, stored: nil, in: nil) == NSSize(width: 340, height: 210))
        #expect(FloatingPanelController.Sizing.size(sizing, stored: NSStringFromSize(NSSize(width: 800, height: 600)), in: NSSize(width: 1500, height: 900)) == NSSize(width: 800, height: 600))
        #expect(FloatingPanelController.Sizing.size(sizing, stored: "{20, 700}", in: nil) == NSSize(width: 300, height: 700))
        #expect(FloatingPanelController.Sizing.size(sizing, stored: "nonsense", in: nil) == NSSize(width: 340, height: 210))
        // Left on a larger screen than there is now.
        #expect(FloatingPanelController.Sizing.size(sizing, stored: "{2000, 1200}", in: NSSize(width: 1500, height: 900)) == NSSize(width: 1500, height: 900))
        #expect(FloatingPanelController.Sizing.size(sizing, stored: "{2000, 1200}", in: NSSize(width: 100, height: 100)) == NSSize(width: 300, height: 190))
    }

    /// Each scope by itself: what was counted shows, and so do a reference's and where the pointer's color lies.
    @Test func everyScopeShowsWhatWasCounted() throws {
        func drawn(_ view: some View) throws -> Data {
            let host = NSHostingView(rootView: view)
            host.sizingOptions = []
            host.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try #require(rep.tiffRepresentation)
        }
        let request = ScopeRequest(modes: Set(CameraRawScopeMode.allCases), zoom: 1), photo = CameraRawScope.make(try CameraRawSkinToneTests.picture(), step: 1, for: request)
        let other = CameraRawScope.make(try ScopeCountTests.image(60, 40) { x, y in (UInt8(x * 4), UInt8(y * 6), 40, 255) }, step: 1, for: request)
        for mode in CameraRawScopeMode.allCases {
            let empty = try drawn(ScopeGraph(mode: mode, scope: nil)), plain = try drawn(ScopeGraph(mode: mode, scope: photo)), again = try drawn(ScopeGraph(mode: mode, scope: photo))
            #expect(plain != empty && plain == again, "\(mode)")
            #expect(try drawn(ScopeGraph(mode: mode, scope: other)) != plain, "\(mode)")
            #expect(try drawn(ScopeGraph(mode: mode, scope: photo, reference: other)) != plain, "\(mode)")
            let mark = try drawn(ScopeMarks(mode: mode, mark: ScopeMark(red: 200, green: 100, blue: 50, column: 0.25)))
            #expect(try drawn(ScopeMarks(mode: mode, mark: ScopeMark(red: 20, green: 60, blue: 190, column: 0.25))) != mark, "\(mode)")
            let farther = try drawn(ScopeMarks(mode: mode, mark: ScopeMark(red: 200, green: 100, blue: 50, column: 0.75)))
            #expect((farther != mark) == (mode == .waveform || mode == .parade), "\(mode)")
        }
    }

    /// Drawn without a window: the panel takes up a document of its own accord, and draws every scope and the reference.
    @Test func thePanelDrawsItsScopes() async throws {
        let workspace = ProjectWorkspace(), session = workspace.current.session, image = try CameraRawSkinToneTests.picture()
        session.createDocument(width: image.width, height: image.height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        let store = HeldDefaults(), scopes = DocumentScopes()
        store.set(CameraRawScopeMode.allCases.map(\.rawValue).joined(separator: ","), forKey: "histogram.scopes")
        let host = NSHostingView(rootView: HistogramPanelView(workspace: workspace, scopes: scopes).defaultAppStorage(store))
        host.sizingOptions = []
        host.frame = CGRect(origin: .zero, size: HistogramPanelView.size(for: CameraRawScopeMode.allCases))
        host.layoutSubtreeIfNeeded()
        for _ in 0..<1000 where scopes.scope?.has(Set(CameraRawScopeMode.allCases)) != true { try await Task.sleep(for: .milliseconds(5)) }
        #expect(scopes.scope?.has(Set(CameraRawScopeMode.allCases)) == true && session.scopes === scopes)
        func drawn() async throws -> Data {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try #require(rep.tiffRepresentation)
        }
        let plain = try await drawn()
        scopes.point(at: CGPoint(x: 60, y: 45))
        let marked = try await drawn()
        #expect(plain != marked)
        scopes.keepAsReference(named: "This")
        await settle(scopes)
        #expect(try await drawn() != marked)
    }
}
