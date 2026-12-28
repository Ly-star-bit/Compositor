import AppKit
import Testing
@testable import Compositor

/// What the Liquify window puts into the document. Its window is made and never shown.
@MainActor struct LiquifyWorkspaceTests {
    private func photo() throws -> EditorSession {
        let session = EditorSession()
        session.createDocument(width: 300, height: 360)
        let image = try FaceLiquifyTests.photo(width: 300, height: 360)
        session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        return session
    }

    /// The window's own session, with a stroke on its layer.
    private func work(on source: EditorSession, from held: LayerAdjustment? = nil) throws -> EditorSession {
        let temp = try photo()
        temp.addAdjustment(.liquify)
        if let held, let id = temp.activeLayerID { temp.updateAdjustment(id, value: held) }
        temp.selectTool(.blur)
        temp.blurMode = .liquify
        temp.brushSettings.diameter = 100
        temp.beginBrush(at: CGPoint(x: 120, y: 150))
        temp.continueBrush(at: CGPoint(x: 160, y: 160))
        temp.finishBrushImmediately()
        return temp
    }

    private func controller(_ source: EditorSession, _ temp: EditorSession, editing id: UUID? = nil) -> LiquifyWorkspaceController {
        let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        parent.isReleasedWhenClosed = false
        source.isLiquifyWorkspaceOpen = true
        return LiquifyWorkspaceController(source: source, temp: temp, targetID: id, anchorID: id == nil ? source.activeLayerID : nil, anchorParentID: nil, startingWith: nil, parent: parent)
    }

    @Test func okPutsALayerOverThePhotoAndThenChangesIt() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let source = try photo(), steps = source.history.undoCount
        let window = controller(source, try work(on: source))
        #expect(!source.canEditLayers && source.sayPanelIsOpen(), "the document waits for the window")
        await window.commit()
        #expect(!source.isLiquifyWorkspaceOpen && source.canEditLayers && source.document?.layers.count == 2)
        let layer = try #require(source.activeLayer), first = try #require(layer.adjustment?.liquifySettings?.brush)
        #expect(layer.isLiquifyLayer && source.history.undoCount == steps + 1)

        await controller(source, try work(on: source, from: layer.adjustment), editing: layer.id).commit()
        #expect(source.document?.layers.count == 2 && source.activeLayer?.adjustment?.liquifySettings?.brush !== first)
        #expect(source.history.undoCount == steps + 2)
        source.undo()
        #expect(source.activeLayer?.adjustment?.liquifySettings?.brush === first)
        source.undo()
        #expect(source.document?.layers.count == 1)
    }

    /// Turned with the canvas, a layer no longer covers it: brushed in the window it is laid over it again, and so it is in
    /// the document.
    @Test func aTurnedLayerIsPutWhereItWasBrushed() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let source = try photo()
        await controller(source, try work(on: source)).commit()
        source.rotateCanvas(clockwise: true)
        let turned = try #require(source.activeLayer), size = try #require(source.document?.size)
        #expect(turned.isLiquifyLayer && !LiquifyLayerSettings.covers(turned.transform, canvas: size))

        let temp = EditorSession()
        let picture = try FaceLiquifyTests.photo(width: Int(size.width), height: Int(size.height))
        let base = ImageLayer(asset: ImportedImage(image: picture, thumbnail: picture, name: "Under"), origin: .zero)
        temp.document = CanvasDocument(width: Int(size.width), height: Int(size.height), layers: [base, turned])
        temp.activeLayerID = turned.id
        temp.selectLiquify(.push)
        temp.brushSettings.diameter = 100
        temp.beginBrush(at: CGPoint(x: 120, y: 150))
        temp.continueBrush(at: CGPoint(x: 160, y: 160))
        temp.finishBrushImmediately()
        let brushed = try #require(temp.activeLayer)
        #expect(LiquifyLayerSettings.covers(brushed.transform, canvas: size))
        await controller(source, temp, editing: turned.id).commit()
        #expect(source.activeLayer?.transform == brushed.transform && source.activeLayer?.adjustment?.liquifySettings?.brush === brushed.adjustment?.liquifySettings?.brush)
        source.undo()
        #expect(source.activeLayer?.transform == turned.transform)
    }

    /// Nothing reaches the document, or closes it, while the window is open: not the filters' keys, Invert, F or Command-W.
    @Test func theDocumentWaits() throws {
        let source = try photo()
        func isOpen() -> [Bool] { [source.canStartProjectOperation, source.canAdjustColors, source.canInvert, source.canToggleCanvasOnly, source.canBeginFilter(.gaussianBlur)] }
        #expect(isOpen().allSatisfy { $0 })
        let window = controller(source, try photo())
        #expect(isOpen().allSatisfy { !$0 })
        window.cancel()
        #expect(isOpen().allSatisfy { $0 })
    }

    /// The brush set in the window is the document's Liquify brush, with another tool in hand or not.
    @Test func theBrushStaysAsItWasLeft() throws {
        for tool in [NavigationTool.move, .blur] {
            let source = try photo(), temp = try photo()
            source.selectTool(tool)
            let window = controller(source, temp)
            temp.selectLiquify(.bloat)
            (temp.brushSettings.diameter, temp.brushSettings.hardness, temp.brushSettings.opacity) = (333, 0.4, 0.6)
            window.cancel()
            source.selectTool(.blur)
            #expect(source.brushSettings.diameter == 333 && source.brushSettings.hardness == 0.4 && source.brushSettings.opacity == 0.6)
            #expect(source.brushSettings.liquify == .bloat)
        }
    }

    /// Delete in the window isn't for its layer.
    @Test func deleteLeavesTheLayer() throws {
        let temp = try photo()
        temp.addAdjustment(.liquify)
        let layers = temp.document?.layers.count
        for isWindow in [true, false] {
            let canvas = CanvasView(session: temp, allowsLiquifyLayerBrush: isWindow)
            canvas.keyDown(with: try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                               characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)))
            #expect(temp.document?.layers.count == (isWindow ? layers : layers.map { $0 - 1 }))
        }
    }

    @Test func cancelLeavesTheDocument() async throws {
        guard MetalWarp.pipelines != nil else { return }
        let source = try photo(), layers = source.document?.layers, steps = source.history.undoCount
        controller(source, try work(on: source)).cancel()
        #expect(source.document?.layers == layers && source.history.undoCount == steps && !source.isLiquifyWorkspaceOpen && source.canEditLayers)
    }
}
