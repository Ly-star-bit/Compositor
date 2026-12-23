import AppKit
import SwiftUI
import Testing
@testable import Compositor

/// What an open panel, or an empty layer, keeps from happening is said in the status bar.
@MainActor struct BlockedNoticeTests {
    typealias Made = CameraRawLayerRenderingTests

    /// Two tabs, the second with a photo and an adjustment layer over it whose panel is open, its mask the target.
    private func workspace(editing kind: AdjustmentKind) async throws -> (workspace: ProjectWorkspace, session: EditorSession) {
        let workspace = ProjectWorkspace()
        workspace.current.session.createDocument(width: 40, height: 40)
        workspace.newCanvas()
        let session = workspace.current.session
        session.createDocument(width: 200, height: 150)
        session.insert(Made.imported(try Made.picture(200, 150), "Photo"))
        session.addAdjustment(kind, opensEditor: false)
        try Made.change(session) { $0.mask = try Made.mask(200, 150) }
        session.isMaskSelected = true
        let id = try #require(session.activeLayerID)
        session.adjustmentEditingID = id
        await session.beginAdjustmentEditing(id)
        #expect(session.levels != nil || session.hueSaturation != nil || session.filterEdit != nil)
        #expect(session.notice == nil)
        return (workspace, session)
    }

    @Test(arguments: [(AdjustmentKind.curves, "Curves"), (.levels, "Levels"), (.hsv, "Hue/Saturation")])
    func anOpenPanelSaysWhyTheTabStays(kind: AdjustmentKind, title: String) async throws {
        let (workspace, session) = try await workspace(editing: kind)
        let first = workspace.tabs[0].id, second = workspace.selectedID
        #expect(session.openPanelTitle == title.localized)
        workspace.select(first)
        #expect(workspace.selectedID == second && session.notice?.text.contains("“\(title.localized)”") == true)
        for ask in [workspace.newCanvas, { await workspace.close(second) }, { _ = await workspace.open() }] as [() async -> Void] {
            session.notice = nil
            await ask()
            #expect(workspace.tabs.count == 2 && session.notice?.text.contains("“\(title.localized)”") == true)
        }
        // The tab in use, clicked, is no switch and says nothing.
        session.notice = nil
        workspace.select(second)
        #expect(session.notice == nil)
        session.finishAdjustmentEditing(commit: false)
        workspace.select(first)
        #expect(workspace.selectedID == first && session.notice == nil)
    }

    @Test func soDoTheOtherPanels() throws {
        let workspace = ProjectWorkspace(), session = workspace.current.session
        session.createDocument(width: 60, height: 60)
        session.addBlankLayer()
        workspace.newCanvas()
        let other = workspace.selectedID
        workspace.select(workspace.tabs[0].id)
        func expect(_ title: String, _ comment: Comment) {
            workspace.select(other)
            #expect(workspace.selectedID != other && session.notice?.text.contains(title) == true, comment)
            session.notice = nil
        }
        session.openColorPicker(background: false)
        expect(String(localized: "Color Picker (Foreground Color)"), "color picker")
        session.closeColorPicker(commit: false)
        session.applySelection(CGPath(rect: CGRect(x: 5, y: 5, width: 20, height: 20), transform: nil), mode: .replace, name: "Select")
        session.promptSelectionAmount(.expand)
        expect("Expand Selection".localized, "selection amount")
        session.selectionAmountOperation = nil
        // No panel: words being typed, say.
        session.beginText(at: CGPoint(x: 10, y: 30))
        expect(String(localized: "Finish what’s in progress first."), "text")
        session.cancelText()
        workspace.select(other)
        #expect(workspace.selectedID == other)
    }

    /// A press on the canvas with a brush or the gradient, the layer's mask being the target.
    @Test(arguments: [AdjustmentKind.curves, .levels], [NavigationTool.brush, .gradient]) func paintingItsMaskSaysWhyToo(kind: AdjustmentKind, tool: NavigationTool) async throws {
        let (_, session) = try await workspace(editing: kind)
        session.tool = tool
        let canvas = CanvasView(session: session)
        canvas.frame = CGRect(x: 0, y: 0, width: 300, height: 240)
        let window = CanvasWindow(canvas, scale: 1)
        session.viewport.resize(to: canvas.bounds.size, backingScale: 1, documentSize: session.document?.size)
        func press() throws {
            canvas.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 150, y: 120), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
        }
        try press()
        #expect(session.brushStroke == nil && session.gradientEdit == nil && session.brushError == nil)
        #expect(session.notice?.text.contains("“\(kind.title)”") == true)
        // The panel closed, the same press paints.
        session.finishAdjustmentEditing(commit: false)
        session.notice = nil
        session.isMaskSelected = true
        try press()
        #expect((tool == .brush ? session.brushStroke != nil : session.gradientEdit != nil) && session.notice == nil)
        session.cancelBrush()
        session.cancelGradient()
    }

    private func heal(_ session: EditorSession, at point: CGPoint) async {
        session.selectTool(.spotHealing)
        session.spotHealingSamplesAllLayers = false
        session.brushSettings.diameter = 20
        session.beginBrush(at: point)
        session.continueBrush(at: CGPoint(x: point.x + 4, y: point.y))
        await session.finishBrush()
    }

    @Test(arguments: SpotHealingMode.allCases) func healingAnEmptyLayerLeavesNoStepAndSaysWhy(mode: SpotHealingMode) async throws {
        let session = try Made.session(.eight)
        session.spotHealingMode = mode
        session.addBlankLayer()
        let steps = session.history.undoCount, revision = session.history.currentRevision
        await heal(session, at: CGPoint(x: 100, y: 80))
        #expect(session.history.undoCount == steps && session.history.currentRevision == revision)
        #expect(session.activeLayer?.asset == nil && session.brushStroke == nil && session.brushError == nil)
        #expect(session.notice?.text.contains(String(localized: "All Layers")) == true)
        // With the photo to heal from: a step, and nothing to say.
        session.notice = nil
        session.selectLayer(session.document?.layers.first?.id)
        await heal(session, at: CGPoint(x: 100, y: 80))
        #expect(session.history.undoCount == steps + 1 && session.notice == nil)
    }

    /// A stroke hanging over a corner of the layer, which is all the canvas or lies inside it.
    @Test(arguments: [CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 300), CGPoint(x: 100, y: 80), CGPoint(x: 300, y: 220)])
    func acrossACornerToo(corner: CGPoint) async throws {
        for filled in [false, true] {
            let session = EditorSession()
            session.createDocument(width: 400, height: 300)
            if filled {
                session.insert(Made.imported(try Made.picture(400, 300), "Photo"))
                if corner.x == 100 || corner.x == 300 {
                    try Made.change(session) { $0.transform = LayerTransform(origin: CGPoint(x: 100, y: 80), size: CGSize(width: 200, height: 140)) }
                }
            } else { session.addBlankLayer() }
            let steps = session.history.undoCount
            await heal(session, at: corner)
            #expect(session.brushError == nil && session.history.undoCount == steps + (filled ? 1 : 0) && (session.notice == nil) == filled)
        }
    }

    /// Pixels elsewhere on the layer, none by the stroke.
    @Test func neitherDoesHealingAnEmptyPartOfALayer() async throws {
        let session = EditorSession()
        session.createDocument(width: 400, height: 300)
        let context = try BrushRaster.context(width: 400, height: 300, mask: false)
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 300))
        session.insert(Made.imported(try #require(context.makeImage()), "Strip"))
        let steps = session.history.undoCount
        await heal(session, at: CGPoint(x: 340, y: 150))
        #expect(session.history.undoCount == steps && session.notice != nil)
    }
}
