import AppKit
import Testing
@testable import Compositor

/// The size a project can have is said when an edit passes it, once, and never stops the edit (`warnOfSize`).
@MainActor
struct DocumentSizeWarningTests {
    /// An image whose pixels are never touched, so many large ones cost nothing.
    private func blank(_ width: Int, _ height: Int) throws -> ImportedImage {
        let provider = try #require(CGDataProvider(data: Data(count: width * height * 4) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return ImportedImage(image: image, thumbnail: image, name: "\(width)")
    }

    private func picture(_ width: Int, _ height: Int) throws -> ImportedImage {
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.setFillColor(CGColor(srgbRed: 0.8, green: 0.5, blue: 0.4, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        return ImportedImage(image: image, thumbnail: image, name: "Picture")
    }

    /// A 300 × 200 canvas with a small picture on top and, below it, hidden layers that leave `room` pixels of the limit.
    private func session(room: Int) throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        var left = DocumentLimits.documentPixelBudget - room - 200 * 100
        let large = try blank(10_000, 2_000)
        var layers: [ImageLayer] = []
        while left > 0 {
            let rows = min(2_000, left / 10_000)
            guard rows > 0 else { break }
            layers.append(ImageLayer(asset: rows == 2_000 ? large : try blank(10_000, rows), origin: .zero))
            layers[layers.count - 1].isVisible = false
            left -= rows * 10_000
        }
        session.document?.layers = layers
        session.insert(try picture(200, 100))
        session.history.reset()
        session.notice = nil
        #expect(session.sizeWarning == nil)
        return session
    }

    @Test(arguments: ["duplicate", "layer via copy", "paste", "stamp visible", "retouch"])
    func anEditPastTheLimitSaysSoOnce(_ what: String) async throws {
        let session = try session(room: 10_000)
        let count = try #require(session.document?.layers.count)
        func edit() async {
            switch what {
            case "duplicate": session.duplicateActiveLayer()
            case "layer via copy":
                session.setSelection(DocumentSelection(path: CGPath(rect: CGRect(x: 50, y: 50, width: 200, height: 100), transform: nil)), name: "Select")
                session.layerViaCopy()
            case "paste":
                session.setSelection(DocumentSelection(path: CGPath(rect: CGRect(x: 50, y: 50, width: 200, height: 100), transform: nil)), name: "Select")
                session.copySelection()
                session.paste()
            case "stamp visible": await session.stampVisible()
            default: await session.buildPortraitRetouch(.daily)
            }
        }
        await edit()
        #expect(try #require(session.document?.layers.count) > count, "the edit stands")
        let text = try #require(session.sizeWarning)
        #expect(text.contains("801") && text.contains("800") || DocumentLimits.documentBudgetMegapixels != 800, "\(text)")
        #expect(session.canEditLayers && session.canStartProjectOperation && session.canUndo, "nothing is held up")
        // Not at every edit after it, and not by Undo or Redo.
        session.sizeWarning = nil
        session.duplicateActiveLayer()
        #expect(session.sizeWarning == nil)
        while session.canUndo { session.undo() }
        while session.canRedo { session.redo() }
        #expect(session.sizeWarning == nil)
        // Back under the limit and past it again, it's said again.
        while session.canUndo { session.undo() }
        await edit()
        #expect(session.sizeWarning != nil)
    }

    /// Over the limit, layers can still be merged, which is how it's brought down again.
    @Test func mergingWorksPastTheLimit() async throws {
        let session = try session(room: 10_000)
        session.duplicateActiveLayer()
        #expect(session.sizeWarning != nil)
        session.sizeWarning = nil
        let over = try #require(session.document?.savedPixels.layers)
        #expect(over > DocumentLimits.documentPixelBudget)
        session.selectedLayerIDs = Set(try #require(session.document?.layers.suffix(2).map(\.id)))
        await session.mergeLayers()
        #expect(session.brushError == nil && session.sizeWarning == nil)
        #expect(try #require(session.document?.savedPixels.layers) <= DocumentLimits.documentPixelBudget)
        _ = try await ProjectStore().package(try #require(session.projectSnapshot()))
    }

    /// The warning and the save count alike: right at the limit both are content, one pixel row past it neither is.
    @Test func theWarningAndTheSaveAgree() async throws {
        let session = try session(room: 20_000)
        session.duplicateActiveLayer()
        #expect(session.document?.savedPixels.layers == DocumentLimits.documentPixelBudget && session.sizeWarning == nil)
        _ = try await ProjectStore().package(try #require(session.projectSnapshot()))
        session.insert(try picture(1, 1))
        #expect(session.sizeWarning != nil)
        await #expect(throws: ProjectError.self) { _ = try await ProjectStore().package(try #require(session.projectSnapshot())) }
    }

    /// Masks have as much to themselves, as a save counts them.
    @Test func masksCountOnTheirOwn() throws {
        let session = EditorSession()
        session.createDocument(width: 300, height: 200)
        session.insert(try picture(200, 100))
        let side = 20_000
        let provider = try #require(CGDataProvider(data: Data(count: side * 10_000) as CFData))
        let gray = try #require(CGImage(width: side, height: 10_000, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                        bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let mask = LayerMask(asset: ImportedImage(image: gray, thumbnail: gray, name: "Mask"))
        let fitting = DocumentLimits.documentPixelBudget / (side * 10_000)
        session.beginEdit("Masks")
        for _ in 0..<fitting {
            var layer = ImageLayer(name: "Masked", blankSize: CGSize(width: 300, height: 200))
            layer.mask = mask
            session.document?.layers.append(layer)
            session.activeLayerID = layer.id
        }
        session.endEdit()
        #expect(session.sizeWarning == nil && session.notice != nil, "at the limit, which is near it")
        session.duplicateActiveLayer()
        #expect(session.sizeWarning?.contains("masks") == true)
    }

    /// Coming near it is only a line in the status bar, once.
    @Test func comingNearIsQuieter() throws {
        let session = try session(room: DocumentLimits.documentPixelBudget / 10 + 10_000)
        session.duplicateActiveLayer()
        #expect(session.sizeWarning == nil && session.notice != nil)
        session.notice = nil
        session.duplicateActiveLayer()
        #expect(session.notice == nil)
    }
}
