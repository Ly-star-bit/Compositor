import AppKit
import Testing
@testable import Compositor

/// What the histogram panel watches for a change, what it measures, and what it prints under its graph.
@MainActor
struct HistogramPanelTests {
    /// The panel refreshes on the history's revision, which has to move for the edits that leave no stroke behind:
    /// an opacity, a blend mode, Undo and Redo. A blend mode only being tried leaves it where it is.
    @Test func appearanceEditsAndUndoMoveTheRevisionThePanelWatches() throws {
        let session = EditorSession()
        session.createDocument(width: 4, height: 4)
        session.insert(try asset(0.8))
        let id = try #require(session.activeLayerID)
        let start = session.history.currentRevision
        session.setLayerOpacity(0.5)
        let afterOpacity = session.history.currentRevision
        #expect(afterOpacity != start)
        session.setLayerBlendMode(.multiply)
        let afterBlend = session.history.currentRevision
        #expect(afterBlend != afterOpacity)
        session.undo()
        #expect(session.history.currentRevision == afterOpacity, "Undo goes back to the revision the step started from")
        session.redo()
        #expect(session.history.currentRevision == afterBlend)
        session.previewBlendMode(.screen, for: id)
        #expect(session.history.currentRevision == afterBlend, "a preview is not an edit")
    }

    /// The status bar's color line: sRGB over no background of its own; then what the canvas is showing through, both
    /// when both are on, and neither without a profile to convert through. The words are the app's own, so the test
    /// compares them as the app makes them.
    @Test func statusBarColorLineFollowsTheDocument() throws {
        let session = EditorSession()
        session.createDocument(width: 4, height: 4)
        let plain = session.colorSpaceSummary
        #expect(plain.hasPrefix("sRGB"))
        #expect(plain.hasSuffix(String(localized: "Transparent")))
        let chosen = CMYK.chosen
        defer { CMYK.chosen = chosen }
        session.showsGamutWarning = true
        session.proofProfile = nil
        #expect(session.colorSpaceSummary == plain, "no profile, nothing to show through")
        let profile = try #require(CMYK.installed().first, "macOS ships a CMYK profile of its own")
        session.proofProfile = profile
        #expect(session.colorSpaceSummary == plain + " · " + String(localized: "Gamut Warning"))
        session.proofsColors = true
        #expect(session.colorSpaceSummary == plain + " · " + String(localized: "Proofing \(profile.name)") + " · "
                + String(localized: "Gamut Warning"))
    }

    /// The shares under the graph: each end of the range against everything counted, the highest channel's.
    @Test func clippingSharesCountTheEndsOfTheRange() {
        let empty = Array(repeating: 0.0, count: CameraRawScope.scopeSide * CameraRawScope.scopeSide)
        var red = Array(repeating: 0.0, count: CameraRawScope.binCount)
        red[0] = 25; red[128] = 70; red[255] = 5
        var blue = Array(repeating: 0.0, count: CameraRawScope.binCount)
        blue[0] = 10; blue[128] = 90
        let scope = CameraRawScope(red: red, green: red, blue: blue, vectorscope: empty)
        #expect(scope.shadowClipping == 0.25)
        #expect(scope.highlightClipping == 0.05)
        let none = CameraRawScope(red: Array(repeating: 0, count: CameraRawScope.binCount),
                                  green: Array(repeating: 0, count: CameraRawScope.binCount),
                                  blue: Array(repeating: 0, count: CameraRawScope.binCount), vectorscope: empty)
        #expect(none.shadowClipping == 0 && none.highlightClipping == 0, "nothing counted, nothing clipped")
    }

    /// A step that samples nothing measures nothing, rather than reading on forever.
    @Test func aStepOfNoughtMeasuresNothing() throws {
        #expect(CameraRawScope.make(try asset(0.5).image, step: 0) == nil)
    }

    /// The panel measures a copy smaller than the document, and everything along the way is drawn at that size: a
    /// clipping stack in a picture too big for a full-size surface is clipped as it should be, rather than dropped
    /// for want of a surface to draw it on.
    @Test func aSmallCopyOfABigPictureKeepsItsClippingStacks() throws {
        let side = 30_000
        let base = ImageLayer(id: UUID(), asset: try asset(0), name: "Base", isVisible: true,
                              transform: LayerTransform(origin: .zero, size: CGSize(width: side / 2, height: side)))
        var child = ImageLayer(id: UUID(), asset: try asset(1), name: "Child", isVisible: true,
                               transform: LayerTransform(origin: .zero, size: CGSize(width: side, height: side)))
        child.maskSourceID = base.id
        let session = EditorSession()
        session.document = CanvasDocument(width: side, height: side, layers: [base, child])
        let scope = try #require(session.documentScope(side: 128))
        // The child shows over the base's half and nowhere else: all that was counted is white.
        #expect(scope.highlightClipping == 1)
        #expect(scope.shadowClipping == 0)
    }

    /// A layer's effects for a small copy are made from a copy that size, so a big layer's shadow costs a
    /// thumbnail's worth of work instead of the whole layer's.
    @Test func effectsForASmallCopyAreMadeAtItsSize() throws {
        let side = 400
        let context = try BrushRaster.context(width: side, height: side, mask: false)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        var effects = LayerEffects()
        effects.shadow = ShadowEffect()
        let full = try #require(LayerEffectsRenderer.cached(image, mask: nil, effects: effects))
        let small = try #require(LayerEffectsRenderer.reduced(image, mask: nil, effects: effects, scale: 0.25))
        #expect(small.image.width <= full.image.width / 3)
        #expect(small.inset < full.inset)
    }

    private func asset(_ gray: CGFloat) throws -> ImportedImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8,
            bytesPerRow: 16, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(colorSpace: space, components: [gray, gray, gray, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Gray")
    }
}
