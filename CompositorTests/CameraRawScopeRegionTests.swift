import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// Camera Raw's scope: another one chosen without grading the photo again, kept to the skin, the selection or the mask, and
/// never counting what the panel paints over its preview.
@MainActor struct CameraRawScopeRegionTests {
    /// The background is this gray everywhere, and nothing else is.
    private static let gray = Int((0.45 * 255).rounded(.toNearestOrAwayFromZero))
    private func session() throws -> EditorSession {
        let session = EditorSession(), image = try CameraRawSkinToneTests.picture()
        session.createDocument(width: image.width, height: image.height)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }
    private func filter(_ prepare: (EditorSession) -> Void = { _ in }) async throws -> (EditorSession, FilterEdit) {
        let session = try session()
        prepare(session)
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        edit.photo.findParts = { _ in CameraRawSkinToneTests.parts() }
        await settle(edit)
        return (session, edit)
    }
    private func settle(_ edit: FilterEdit) async {
        for _ in 0..<4000 where edit.previewTask != nil || edit.pending != nil || edit.scopeTask != nil || edit.findsScopeSkin { try? await Task.sleep(for: .milliseconds(2)) }
    }
    private func change(_ session: EditorSession, _ body: (inout CameraRawSettings) -> Void) async throws {
        let edit = try #require(session.filterEdit)
        var settings = edit.settings
        body(&settings.cameraRaw)
        session.updateFilter(settings, preview: true)
        await settle(edit)
    }
    private func total(_ scope: CameraRawScope?) -> Double { scope?.green.reduce(0, +) ?? 0 }

    @Test func anotherScopeCountsThePictureThatIsThere() async throws {
        let (session, edit) = try await filter(), shown = try #require(edit.preparedPreview)
        #expect(edit.cameraRawScope?.waves == nil && edit.cameraRawScope?.colors == nil, "only the histogram, while it's all that shows")
        for (mode, zoom) in [(CameraRawScopeMode.waveform, 1), (.vectorscope, 1), (.vectorscope, 4), (.parade, 4), (.histogram, 4)] {
            session.setCameraRawScope(mode)
            session.setCameraRawScopeZoom(zoom)
            await settle(edit)
            #expect(edit.cameraRawScope?.has([mode]) == true && edit.preparedPreview === shown, "\(mode)")
            #expect(try edit.cameraRawScope == CameraRawScope.make(shown, for: ScopeRequest(modes: [mode], zoom: zoom)))
        }
        // The next preview brings what is chosen by then.
        session.setCameraRawScope(.parade)
        try await change(session) { $0.exposure = 0.7 }
        #expect(try edit.preparedPreview !== shown && edit.cameraRawScope == CameraRawScope.make(#require(edit.preparedPreview), for: ScopeRequest(modes: [.parade], zoom: 4)))
        session.cancelFilter()
    }

    /// Chosen while a preview is being made for the scope before: that one's count is made again.
    @Test func aScopeChosenDuringAPreviewIsCountedToo() async throws {
        let (session, edit) = try await filter()
        var settings = edit.settings
        settings.cameraRaw.exposure = 1
        session.updateFilter(settings, preview: true)
        #expect(edit.previewTask != nil)
        session.setCameraRawScope(.vectorscope)
        await settle(edit)
        #expect(try edit.cameraRawScope == CameraRawScope.make(#require(edit.preparedPreview), for: ScopeRequest(modes: [.vectorscope])))
        session.cancelFilter()
    }

    @Test func keptToSkinItCountsNothingElse() async throws {
        let (session, edit) = try await filter(), all = total(edit.cameraRawScope), skin = CameraRawSkinToneTests.parts().skin.data.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }
        #expect((edit.cameraRawScope?.green[Self.gray] ?? 0) > all / 3)
        session.setCameraRawScopeRegion(.skin)
        #expect(edit.scopeTask != nil)
        await settle(edit)
        let kept = try #require(edit.cameraRawScope)
        #expect(edit.scopeSkinMessage == nil && kept.green[Self.gray] < 1, "\(kept.green[Self.gray])")
        // Every fourth pixel each way.
        #expect(abs(total(kept) - Double(skin)) < Double(skin) * 0.05, "\(total(kept)) of \(skin)")
        // The next preview's count is kept to it as well.
        try await change(session) { $0.saturation = 20 }
        #expect(edit.cameraRawScope?.green[Self.gray] ?? 1 < 1 && total(edit.cameraRawScope) == total(kept))
        session.setCameraRawScopeRegion(.whole)
        await settle(edit)
        #expect(total(edit.cameraRawScope) == all)
        session.cancelFilter()
    }

    /// Geometry and a lens's correction move the photo; the skin found in it goes along.
    @Test(arguments: [0, 1, 2]) func theSkinGoesWhereItsPixelsGo(which: Int) async throws {
        let (session, edit) = try await filter()
        session.setCameraRawScopeRegion(.skin)
        await settle(edit)
        let before = total(edit.cameraRawScope), found = try #require(edit.scopeCoverage?.made)
        try await change(session) { raw in
            switch which {
            case 0: raw.geometry.rotate = 12
            case 1: raw.geometry.offsetX = 60
            default: raw.optics.distortion = -60
            }
        }
        #expect(edit.scopeCoverage?.made === found, "it isn't looked for again")
        let moved = try #require(edit.cameraRawScope), left = CameraRawScope.make(try #require(edit.preparedPreview), for: ScopeRequest(coverage: found))
        // Its rim is a pixel or two soft.
        #expect(moved.green[Self.gray] < total(moved) * 0.06, "\(moved.green[Self.gray]) of \(total(moved))")
        #expect(moved.green[Self.gray] * 3 < left?.green[Self.gray] ?? 0, "left where it was, it takes in \(left?.green[Self.gray] ?? 0)")
        #expect(total(moved) > before * 0.6)
        session.cancelFilter()
    }

    @Test func withoutSkinItSaysSoAndCountsAll() async throws {
        let (session, edit) = try await filter()
        let all = total(edit.cameraRawScope)
        edit.photo.findParts = { _ in nil }
        session.setCameraRawScopeRegion(.skin)
        await settle(edit)
        #expect(edit.scopeSkinMessage == PeopleParts.Failure.nobody.localizedDescription && total(edit.cameraRawScope) == all)
        // It isn't looked for again with every preview, but is once it's chosen again.
        edit.photo.findParts = { _ in CameraRawSkinToneTests.parts() }
        try await change(session) { $0.exposure = 0.1 }
        #expect(edit.scopeSkinMessage != nil && total(edit.cameraRawScope) == all)
        session.setCameraRawScopeRegion(.skin)
        await settle(edit)
        #expect(edit.scopeSkinMessage == nil && total(edit.cameraRawScope) < all * 0.7)
        session.cancelFilter()
    }

    @Test func keptToTheSelectionAndTheLayersMask() async throws {
        let box = CGRect(x: 100, y: 0, width: 40, height: 60)
        let (session, edit) = try await filter { $0.document?.selection = DocumentSelection(path: CGPath(rect: box, transform: nil), antialiased: false) }
        #expect(session.hasCameraRawScopeRegion(.selection) && !session.hasCameraRawScopeRegion(.mask))
        session.setCameraRawScopeRegion(.selection)
        await settle(edit)
        #expect(abs(total(edit.cameraRawScope) - 2400) < 200, "\(total(edit.cameraRawScope))")
        // There's no mask: all of it counts.
        session.setCameraRawScopeRegion(.mask)
        await settle(edit)
        #expect(total(edit.cameraRawScope) == 240 * 160)
        session.cancelFilter()

        // A Camera Raw layer's own mask, followed as it's changed.
        let other = try self.session()
        other.addAdjustment(.cameraRaw, opensEditor: false)
        try await CameraRawMaskPanelTests.open(other)
        let layer = try #require(other.filterEdit)
        await settle(layer)
        await other.makeCameraRawMask(.linear)
        await other.settleCameraRawMask()
        other.setCameraRawScopeRegion(.mask)
        await settle(layer)
        let first = total(layer.cameraRawScope), was = other.cameraRawScopeMask
        #expect(other.hasCameraRawScopeRegion(.mask) && first > 0 && first < 240 * 160 * 0.9)
        var shape = try #require(other.cameraRawMaskEdit?.recipe.shape)
        shape.isInverted.toggle()
        other.changeCameraRawMask { $0 = shape }
        await other.settleCameraRawMask()
        #expect(other.cameraRawScopeMask != was)
        other.recountCameraRawScope()
        await settle(layer)
        #expect(abs(first + total(layer.cameraRawScope) - 240 * 160) < 640, "the other side of it")
        other.cancelFilter()
    }

    /// The blue and red over what is clipped, a mask in the photo's place, a point color's range: neither the scope, nor the
    /// pointer's readout, nor the View menu's scopes take them for the photo.
    @Test func whatThePanelPaintsIsNotCounted() async throws {
        let (session, edit) = try await filter()
        try await change(session) { $0.exposure = 3 }
        let plain = try #require(edit.cameraRawScope), picture = try #require(session.scopePicture(side: 240)), point = CGPoint(x: 60, y: 40)
        session.updateCameraRawReadout(at: point)
        let read = try #require(edit.cameraRawReadout), bright = try #require(edit.preparedPreview)
        #expect(plain.highlightClipping > 0.1 && edit.unpaintedPreview == nil)
        func same(_ a: CGImage, _ b: CGImage) throws -> Bool { try CameraRawLayerRenderingTests.bytes(a) == CameraRawLayerRenderingTests.bytes(b) }
        for view in 0..<4 {
            edit.showsHighlightClipping = view == 0
            edit.cameraRawClipping = view == 1 ? .highlights : nil
            edit.cameraRawSharpenMask = view == 2
            if view == 3 {
                var point = CameraRawPointColor(hue: 20, saturation: 50, luminance: 60)
                point.visualize = true
                try await change(session) { $0.mixer.points = [point] }
            } else { try await change(session) { _ in } }
            let shown = try #require(edit.preparedPreview)
            #expect(try !same(shown, bright), "view \(view) shows")
            #expect(edit.cameraRawScope == plain && edit.unpaintedPreview != nil, "view \(view)")
            session.updateCameraRawReadout(at: point)
            #expect(edit.cameraRawReadout.map { [$0.red, $0.green, $0.blue] } == [read.red, read.green, read.blue], "view \(view)")
            #expect(try same(#require(session.scopePicture(side: 240)), picture) && !edit.drawsUnpainted, "view \(view)")
        }
        edit.settings.cameraRaw.mixer.points[0].visualize = false
        try await change(session) { _ in }
        #expect(edit.unpaintedPreview == nil)
        session.cancelFilter()
    }

    /// Visualize Range shows the photo where its Geometry has it, with what is clipped in the photo itself painted over; not with
    /// the Color Mixer's eye closed; and never in the grade that is remembered.
    @Test func aPointColorsRangeLiesWhereThePhotoDoes() async throws {
        let (session, edit) = try await filter()
        var point = CameraRawPointColor(hue: 20, saturation: 50, luminance: 60)
        point.visualize = true
        try await change(session) { $0.geometry.rotate = 12; $0.exposure = 2.5; $0.mixer.points = [point] }
        let graded = try CameraRawLayerRenderingTests.bytes(#require(edit.unpaintedPreview)), shown = try CameraRawLayerRenderingTests.bytes(#require(edit.preparedPreview))
        #expect(stride(from: 3, to: graded.count, by: 4).allSatisfy { graded[$0] == shown[$0] }, "turned alike")
        #expect(stride(from: 0, to: graded.count, by: 4).contains { graded[$0] > shown[$0] + 60 }, "and dimmed")
        edit.showsHighlightClipping = true
        try await change(session) { _ in }
        let painted = try CameraRawLayerRenderingTests.bytes(#require(edit.preparedPreview))
        for at in stride(from: 0, to: graded.count, by: 4) where graded[at + 3] == 255 {
            let isClipped = graded[at..<at + 3].contains(255), isPainted = painted[at..<at + 4] != shown[at..<at + 4]
            if isClipped != isPainted { Issue.record("\(at / 4): \(graded[at..<at + 3]) \(painted[at..<at + 3])"); break }
        }
        edit.showsHighlightClipping = false
        edit.showsCameraRawMixer = false
        try await change(session) { _ in }
        #expect(edit.pointColorVisualizeIndex == -1 && edit.unpaintedPreview == nil)
        edit.showsCameraRawMixer = true
        await session.commitFilter()
        #expect(session.lastCameraRaw?.mixer.points.first?.visualize == false && session.filterMemory.lastSettings?.cameraRaw.mixer.points.first?.visualize == false)
        session.undo()
        session.beginFilter(.cameraRaw)
        let again = try #require(session.filterEdit)
        #expect(again.settings.cameraRaw.mixer.points.count == 1 && again.pointColorVisualizeIndex == -1)
        session.cancelFilter()
    }

    /// With Preview off the canvas shows the photo as it was, and so does the scope, at once.
    @Test func withoutPreviewThePhotoAsItWasIsCounted() async throws {
        let (session, edit) = try await filter(), original = try #require(edit.cameraRawScope)
        try await change(session) { $0.exposure = 2 }
        let graded = try #require(edit.cameraRawScope)
        #expect(graded != original)
        session.updateFilter(edit.settings, preview: false)
        await settle(edit)
        #expect(edit.cameraRawScope == original)
        session.setCameraRawScope(.waveform)
        await settle(edit)
        #expect(edit.cameraRawScope?.red == original.red)
        session.updateFilter(edit.settings, preview: true)
        await settle(edit)
        #expect(edit.cameraRawScope?.red == graded.red && edit.cameraRawScope?.waves != nil)
        session.cancelFilter()
    }

    /// An HDR photo is counted as it's shown, not as an 8-bit copy of it comes out; and its readout stays what it shows with the
    /// clipping indicators on.
    @Test func anHDRPhotoIsCountedAsItsShown() async throws {
        let context = try DeepLayer.context(width: 480, height: 360, hdr: true), pixels = try #require(context.data).assumingMemoryBound(to: Float16.self)
        // Up to three times as bright as white.
        for y in 0..<360 { for x in 0..<480 {
            let at = y * context.bytesPerRow / 2 + x * 4
            pixels[at] = Float16(Float(x) / 160); pixels[at + 1] = Float16(Float(y) / 160); pixels[at + 2] = 0.3; pixels[at + 3] = 1
        } }
        let (session, edit) = try await CameraRawCompareTests.opened(asset: DeepLayer.asset(#require(context.makeImage()), name: "HDR"))
        try await change(session) { $0 = CameraRawSettings(); $0.exposure = -1.5; $0.contrast = 20 }
        #expect(edit.hdrPreviewSource != nil)
        let brought = try #require(edit.cameraRawScope), shown = try #require(edit.preparedPreview)
        #expect(brought == CameraRawScope.make(shown) && brought.red[240..<256].reduce(0, +) > 0)
        session.recountCameraRawScope()
        await settle(edit)
        #expect(edit.cameraRawScope == brought)
        edit.showsHighlightClipping = true
        try await change(session) { _ in }
        #expect(edit.unpaintedPreview == nil && edit.cameraRawScope == brought)
        session.cancelFilter()
    }

    /// Constrain Crop goes by the outline of a cut-out photo: so does the skin that follows it.
    @Test func theSkinIsCroppedWithACutOut() async throws {
        let session = EditorSession(), photo = try CameraRawSkinToneTests.picture(), context = try BrushRaster.copy(photo), data = try #require(context.data)
        // Only the person at the left is there, with clear margins round them.
        for y in 0..<160 { for x in 0..<240 where !(x >= 10 && x < 110 && y >= 10 && y < 155) { data.storeBytes(of: 0, toByteOffset: y * context.bytesPerRow + x * 4, as: UInt32.self) } }
        let image = try #require(context.makeImage())
        session.createDocument(width: 240, height: 160)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit)
        edit.photo.findParts = { _ in CameraRawSkinToneTests.parts(without: 1) }
        await settle(edit)
        session.setCameraRawScopeRegion(.skin)
        await settle(edit)
        try await change(session) { $0.geometry.rotate = 3; $0.geometry.constrainCrop = true }
        let scope = try #require(edit.cameraRawScope)
        #expect(total(scope) > 2000 && scope.green[Self.gray] < total(scope) * 0.08, "\(scope.green[Self.gray]) of \(total(scope))")
        // Counted again with nothing changed, as another scope has it.
        session.recountCameraRawScope()
        await settle(edit)
        #expect(edit.cameraRawScope == scope)
        session.cancelFilter()
    }

    /// The mark's place, and that it's read again under a pointer that rests while the photo changes.
    @Test func theReadoutFollowsThePhoto() async throws {
        let (session, edit) = try await filter()
        session.updateCameraRawReadout(at: CGPoint(x: 60.5, y: 40.5))
        let before = try #require(edit.cameraRawReadout)
        #expect(abs((edit.cameraRawReadoutColumn ?? 0) - 60.5 / 240) < 1e-9)
        try await change(session) { $0.exposure = -1 }
        let after = try #require(edit.cameraRawReadout)
        #expect(after.red < before.red - 20, "\(before) \(after)")
        session.updateCameraRawReadout(at: CGPoint(x: -4, y: 10))
        #expect(edit.cameraRawReadout == nil && edit.cameraRawReadoutColumn == nil)
        session.updateCameraRawReadout(at: CGPoint(x: 60.5, y: 40.5))
        session.clearCameraRawReadout()
        try await change(session) { $0.exposure = 0 }
        #expect(edit.cameraRawReadout == nil, "off the canvas, nothing is read")
        session.cancelFilter()
    }

    /// The panel opens with what was chosen last, and each scope is drawn.
    @Test func thePanelShowsWhatWasChosenLast() async throws {
        let (session, edit) = try await filter(), store = HeldDefaults()
        store.set(CameraRawScopeMode.vectorscope.rawValue, forKey: "cameraRaw.scope")
        store.set(ScopeRegion.skin.rawValue, forKey: "cameraRaw.scopeRegion")
        store.set(2, forKey: "cameraRaw.scopeZoom")
        let host = NSHostingView(rootView: CameraRawControls(session: session).defaultAppStorage(store))
        host.sizingOptions = []
        host.frame = CGRect(x: 0, y: 0, width: 420, height: 700)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<400 where edit.cameraRawScopeZoom != 2 { try await Task.sleep(for: .milliseconds(5)) }
        await settle(edit)
        #expect(edit.cameraRawScopeMode == .vectorscope && edit.cameraRawScopeRegion == .skin && edit.cameraRawScopeZoom == 2)
        #expect(edit.cameraRawScope?.colors?.zoom == 2 && total(edit.cameraRawScope) < 240 * 160 * 0.7)
        session.cancelFilter()
    }

    /// A quick picture, made on the GPU while a slider is held, counts the same scope.
    @Test func aHeldSliderKeepsTheScope() async throws {
        guard MetalCameraRawChain.shared != nil, GPUCanvasRenderer.shared != nil else { return }
        let session = try CameraRawLayerRenderingTests.session(.eight, CameraRawLayerRenderingTests.picture(1600, 1000))
        session.beginFilter(.cameraRaw)
        let edit = try #require(session.filterEdit), raw = CameraRawLayerRenderingTests.grades[0].raw
        edit.restsAfter = .seconds(600)
        for _ in 0..<2000 where !edit.quick.handles(raw, width: 100, height: 100) { try await Task.sleep(for: .milliseconds(5)) }
        await settle(edit)
        session.setCameraRawScope(.waveform)
        await settle(edit)
        edit.curveEditor.startsNumber(); edit.curveEditor.isTyping(true)
        try await change(session) { $0 = raw; $0.exposure = 0.4 }
        #expect(edit.showsQuick && edit.cameraRawScope?.waves != nil)
        let held = edit.cameraRawScope
        session.setCameraRawScope(.vectorscope)
        await settle(edit)
        #expect(edit.showsQuick && edit.cameraRawScope?.colors != nil && edit.cameraRawScope?.red == held?.red, "counted from the quick picture that is there")
        edit.curveEditor.isTyping(false)
        for _ in 0..<2000 where edit.previewTask != nil || edit.preparedIsQuick { try await Task.sleep(for: .milliseconds(2)) }
        #expect(try edit.cameraRawScope == CameraRawScope.make(#require(edit.wholePreview), for: ScopeRequest(modes: [.vectorscope])))
        session.cancelFilter()
    }
}
