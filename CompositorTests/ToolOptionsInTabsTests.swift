import CoreGraphics
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Compositor

/// A new tab starts with the tools' options and colors of the tab in use, and with nothing of its document.
@MainActor
struct ToolOptionsInTabsTests {
    private func tip(_ session: EditorSession, _ tool: NavigationTool) -> [CGFloat] {
        session.selectTool(tool)
        return [session.brushSettings.diameter, session.brushSettings.hardness, session.brushSettings.opacity]
    }
    /// A tab with the options of several tools changed, left on `tool`.
    private func workspace(on tool: NavigationTool) -> (ProjectWorkspace, EditorSession) {
        let workspace = ProjectWorkspace(), session = workspace.current.session
        session.createDocument(width: 200, height: 100)
        session.addBlankLayer()
        for (tool, diameter, hardness, opacity) in [(NavigationTool.brush, 90, 0.25, 0.75), (.cloneStamp, 200, 0.5, 0.25), (.blur, 60, 0.125, 0.5)] {
            session.selectTool(tool)
            session.brushSettings.diameter = CGFloat(diameter)
            session.brushSettings.hardness = CGFloat(hardness)
            session.brushSettings.opacity = CGFloat(opacity)
        }
        session.blurMode = .smudge
        session.cloneSettings = CloneSettings(aligned: false, sampleAllLayers: true)
        session.wandSettings.tolerance = 12
        session.spotHealingSamplesAllLayers = true
        session.brushSettings.smoothing = 30
        session.foregroundColor = PaletteColor(red: 0.5, green: 0.25, blue: 0)
        session.backgroundColor = PaletteColor(red: 0, green: 0, blue: 1)
        session.shapeCornerRadius = 8
        session.textDefaults.fontName = "Helvetica-Bold"
        session.textDefaults.content = "Private"
        session.selectTool(.cloneStamp)
        session.setCloneSource(CGPoint(x: 20, y: 30))
        session.selectTool(tool)
        return (workspace, session)
    }
    private func expectOptions(_ session: EditorSession, _ comment: Comment) {
        #expect(session.foregroundColor == PaletteColor(red: 0.5, green: 0.25, blue: 0), comment)
        #expect(session.backgroundColor == PaletteColor(red: 0, green: 0, blue: 1), comment)
        #expect(session.cloneSettings == CloneSettings(aligned: false, sampleAllLayers: true) && session.wandSettings.tolerance == 12, comment)
        #expect(session.spotHealingSamplesAllLayers && session.brushSettings.smoothing == 30 && session.blurMode == .smudge, comment)
        #expect(session.shapeCornerRadius == 8 && session.textDefaults.fontName == "Helvetica-Bold", comment)
        #expect(session.textDefaults.content == LayerTextStyle().content && session.cloneSource == nil && session.document?.selection == nil, comment)
        #expect(tip(session, .cloneStamp) == [200, 0.5, 0.25], comment)
        #expect(tip(session, .brush) == [90, 0.25, 0.75], comment)
        #expect(tip(session, .blur) == [60, 0.125, 0.5], comment)
        #expect(tip(session, .spotHealing) == [90, 0.25, 0.75], comment)
    }

    /// Whichever tool is in hand, each brush's tip goes to that brush.
    @Test(arguments: [NavigationTool.move, .brush, .cloneStamp, .blur]) func aNewCanvasStartsWithTheOptionsInUse(tool: NavigationTool) {
        let (workspace, _) = workspace(on: tool)
        workspace.newCanvas()
        #expect(workspace.tabs.count == 2)
        expectOptions(workspace.current.session, "\(tool.rawValue)")
    }

    @Test func eachPenAndPencilKeepsItsSize() {
        let (workspace, session) = workspace(on: .brush)
        session.brushKind = .pencil
        session.brushSettings.diameter = 9
        workspace.newCanvas()
        let new = workspace.current.session
        new.selectTool(.brush)
        #expect(new.brushKind == .pencil && new.brushSettings.diameter == 9)
        new.brushKind = .pen
        #expect(new.brushSettings.diameter == 6)
        new.brushKind = .airbrush
        #expect(new.brushSettings.diameter == 90)
    }

    @Test func openedPhotosAndProjectsDoToo() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ToolOptionsInTabs-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (workspace, session) = workspace(on: .cloneStamp)
        let project = folder.appendingPathComponent("Saved.comp"), photo = folder.appendingPathComponent("Photo.png")
        try await ProjectStore.shared.save(try #require(session.projectSnapshot()), to: project)
        try FileManager.default.moveItem(at: ImageImportTests().fixture(.png), to: photo)
        await workspace.receive([photo, project])
        #expect(workspace.tabs.map(\.title).suffix(2) == ["Photo", "Saved"])
        for tab in workspace.tabs.dropFirst() { expectOptions(tab.session, "\(tab.title)") }
        // A tab that was open keeps its own.
        workspace.tabs[1].session.wandSettings.tolerance = 77
        #expect(workspace.tabs[0].session.wandSettings.tolerance == 12 && workspace.tabs[2].session.wandSettings.tolerance == 12)
    }

    @Test func closingTheLastTabKeepsThem() {
        let (workspace, _) = workspace(on: .cloneStamp)
        workspace.removeTab(workspace.selectedID)
        #expect(workspace.tabs.count == 1 && workspace.current.session.document == nil)
        expectOptions(workspace.current.session, "the blank tab after it")
    }
}
