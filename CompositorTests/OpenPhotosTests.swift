import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Compositor

/// Apply to All Open Photos and Export All Open Photos: the grade goes to every other tab, without what belongs to one
/// photo, and each tab is written to a folder as a new file.
@MainActor struct OpenPhotosTests {
    /// Tabs with a photo of each size, one flat gray, the first in front.
    private func workspace(_ sizes: [(Int, Int)]) throws -> ProjectWorkspace {
        let workspace = ProjectWorkspace()
        for (index, size) in sizes.enumerated() {
            let tab = index == 0 ? workspace.current : workspace.addTab(reuseEmpty: false)
            tab.session.createDocument(width: size.0, height: size.1)
            let context = try BrushRaster.context(width: size.0, height: size.1, mask: false)
            context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.0, height: size.1))
            let image = try #require(context.makeImage())
            tab.session.insert(ImportedImage(image: image, thumbnail: image, name: "Photo"))
        }
        workspace.select(workspace.tabs[0].id)
        return workspace
    }
    @discardableResult private func add(_ kind: AdjustmentKind, to session: EditorSession, _ change: (inout LayerAdjustment) -> Void = { _ in }) throws -> UUID {
        session.addAdjustment(kind, opensEditor: false)
        let id = try #require(session.activeLayerID)
        var adjustment = try #require(session.activeLayer?.adjustment)
        change(&adjustment)
        session.updateAdjustment(id, value: adjustment)
        return id
    }
    private func choose(_ ids: [UUID], in session: EditorSession) {
        session.activeLayerID = ids.last
        session.selectedLayerIDs = Set(ids)
    }
    private func adjustments(_ tab: ProjectTab) -> [ImageLayer] { tab.session.document?.layers.filter { $0.adjustment != nil } ?? [] }

    @Test func theChosenLayersGoOnTopOfEveryOtherPhotoAsOneStepInEach() throws {
        let workspace = try workspace([(200, 100), (200, 100), (200, 100)])
        let session = workspace.current.session
        let exposure = try add(.exposure, to: session) { $0.exposure.exposure = 1 }
        let invert = try add(.invert, to: session)
        try add(.curves, to: session)
        choose([exposure, invert], in: session)
        let before = workspace.tabs.map { $0.session.history.undoCount }
        #expect(workspace.canApplyToOpenPhotos)

        let applied = workspace.applyToOpenPhotos()

        #expect(applied.photos == [workspace.tabs[1].title, workspace.tabs[2].title] && applied.busy.isEmpty && applied.kept.isEmpty)
        for (index, tab) in workspace.tabs.enumerated().dropFirst() {
            #expect(adjustments(tab).map { $0.adjustment?.kind } == [.exposure, .invert], "only the chosen ones, in their order")
            #expect(adjustments(tab).first?.adjustment?.exposure.exposure == 1)
            #expect(tab.session.history.undoCount == before[index] + 1)
            tab.session.undo()
            #expect(adjustments(tab).isEmpty)
        }
        #expect(adjustments(workspace.tabs[0]).count == 3 && workspace.tabs[0].session.history.undoCount == before[0], "the photo they came from is as it was")
    }

    @Test func appliedAgainTheCopyTakesTheNewSettings() throws {
        let workspace = try workspace([(100, 100), (100, 100)])
        let session = workspace.current.session
        let id = try add(.exposure, to: session) { $0.exposure.exposure = 1 }
        choose([id], in: session)
        workspace.applyToOpenPhotos()
        var changed = try #require(session.activeLayer?.adjustment)
        changed.exposure.exposure = 2
        session.updateAdjustment(id, value: changed)

        workspace.applyToOpenPhotos()

        #expect(adjustments(workspace.tabs[1]).count == 1)
        #expect(adjustments(workspace.tabs[1]).first?.adjustment?.exposure.exposure == 2)
        // Its copy undone, it comes anew.
        workspace.tabs[1].session.undo(); workspace.tabs[1].session.undo()
        workspace.applyToOpenPhotos()
        #expect(adjustments(workspace.tabs[1]).count == 1)
    }

    @Test func whatBelongsToOnePhotoStays() throws {
        let workspace = try workspace([(120, 80), (120, 80)])
        let session = workspace.current.session
        let masked = try add(.levels, to: session)
        session.document?.selection = DocumentSelection(path: CGPath(rect: CGRect(x: 0, y: 0, width: 60, height: 80), transform: nil), antialiased: false)
        session.addMask()
        session.document?.selection = nil
        let liquify = try add(.liquify, to: session)
        let raw = try add(.cameraRaw, to: session) {
            var settings = CameraRawSettings()
            settings.exposure = 0.5
            settings.skinTone = CameraRawSkinTone(color: AdjustmentColor(red: 0.8, green: 0.6, blue: 0.5))
            settings.optics.distortion = 20
            $0.cameraRaw = settings
        }
        choose([masked, liquify, raw], in: session)
        #expect(session.document?.layers.first { $0.id == masked }?.mask != nil)

        let applied = workspace.applyToOpenPhotos()

        #expect(applied.kept.count == 2)
        let copies = adjustments(workspace.tabs[1])
        #expect(copies.map { $0.adjustment?.kind } == [.cameraRaw] && copies.first?.mask == nil)
        let carried = try #require(copies.first?.adjustment?.cameraRaw)
        #expect(carried.exposure == 0.5 && carried.skinTone == nil && carried.optics == CameraRawOpticsSettings())
    }

    @Test func aCameraRawLayerOfNothingButThoseIsNotCopied() {
        var adjustment = LayerAdjustment(kind: .cameraRaw)
        var settings = CameraRawSettings()
        settings.optics.distortion = 20
        adjustment.cameraRaw = settings
        let size = CGSize(width: 100, height: 100)
        #expect(ProjectWorkspace.carried(adjustment, from: size, to: size) == nil)
        #expect(ProjectWorkspace.carried(LayerAdjustment(kind: .cameraRaw), from: size, to: size) != nil, "one not yet set up is as good as any")
    }

    @Test func placesKeepTheirShareOfAnotherCanvasAndSizesGrowWithIt() throws {
        var adjustment = LayerAdjustment(kind: .progressiveBlur)
        adjustment.filterLayer.progressiveStart = CGPoint(x: 100, y: 50)
        adjustment.filterLayer.progressiveEnd = CGPoint(x: 100, y: 200)
        adjustment.filterLayer.progressiveTo = 10
        // Twice as wide and half as high: the longer side doubles.
        let carried = try #require(ProjectWorkspace.carried(adjustment, from: CGSize(width: 200, height: 200), to: CGSize(width: 400, height: 100)))
        #expect(carried.filterLayer.progressiveStart == CGPoint(x: 200, y: 25) && carried.filterLayer.progressiveEnd == CGPoint(x: 200, y: 100))
        #expect(carried.filterLayer.progressiveTo == 20 && carried.isValid)

        var split = LayerAdjustment(kind: .rgbSplit)
        split.filterLayer.rgbSplitCenter = CGPoint(x: 50, y: 50)
        split.filterLayer.rgbSplitAngle = 30
        let moved = try #require(ProjectWorkspace.carried(split, from: CGSize(width: 100, height: 100), to: CGSize(width: 300, height: 100)))
        #expect(moved.filterLayer.rgbSplitCenter == CGPoint(x: 150, y: 50) && moved.filterLayer.rgbSplitAngle == 30, "the angle isn't bent by the canvas's shape")
    }

    @Test func aPhotoWithADialogOpenIsSkippedAndNamed() throws {
        let workspace = try workspace([(100, 100), (100, 100), (100, 100)])
        let session = workspace.current.session
        let id = try add(.invert, to: session)
        choose([id], in: session)
        let busy = workspace.tabs[1].session
        busy.beginFilter(.gaussianBlur)
        #expect(busy.filterEdit != nil)

        let applied = workspace.applyToOpenPhotos()

        #expect(applied.busy == [workspace.tabs[1].title] && applied.photos == [workspace.tabs[2].title])
        #expect(adjustments(workspace.tabs[1]).isEmpty)
        busy.cancelFilter()
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("OpenPhotos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func size(of url: URL) throws -> CGSize {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return CGSize(width: image.width, height: image.height)
    }

    @Test func everyPhotoIsWrittenAsANewFileOverNothing() async throws {
        let workspace = try workspace([(64, 48), (32, 32)])
        workspace.tabs[0].defaultName = "Beach"
        workspace.tabs[1].defaultName = "Beach"
        // A tab with nothing in it is passed by.
        workspace.addTab(reuseEmpty: false)
        workspace.select(workspace.tabs[0].id)
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = Data("mine".utf8)
        try kept.write(to: folder.appendingPathComponent("Beach.png"))

        let exported = await workspace.exportOpenPhotos(to: folder, as: ExportSettings(format: .png))

        #expect(exported.failed.isEmpty && exported.busy.isEmpty)
        #expect(exported.files == ["Beach 2.png", "Beach 3.png"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("Beach.png")) == kept)
        #expect(try size(of: folder.appendingPathComponent("Beach 2.png")) == CGSize(width: 64, height: 48))
        #expect(try size(of: folder.appendingPathComponent("Beach 3.png")) == CGSize(width: 32, height: 32))
        #expect(!workspace.isManaging && workspace.tabs.allSatisfy { !$0.session.isProjectBusy })
    }

    @Test func aBusyPhotoAndAFormatItCantTakeAreSaid() async throws {
        let workspace = try workspace([(16, 16), (16, 16)])
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        workspace.tabs[1].session.beginFilter(.gaussianBlur)

        let first = await workspace.exportOpenPhotos(to: folder, as: ExportSettings(format: .jpeg))
        #expect(first.files.count == 1 && first.busy == [workspace.tabs[1].title])
        workspace.tabs[1].session.cancelFilter()

        // An EXR is for light brighter than white, which neither has.
        let second = await workspace.exportOpenPhotos(to: folder, as: ExportSettings(format: .exr))
        #expect(second.files.isEmpty && second.failed.count == 2)
        workspace.report(second, to: folder)
        #expect(workspace.current.session.importError?.isEmpty == false)
    }

    @Test func aPresetMayShareTheNameOfAPlainFormat() {
        let titles = ProjectWorkspace.openPhotosFormats(ExportPreset.builtIn).map(\.title)
        #expect(titles.count == 2 + ExportPreset.builtIn.count && titles.filter { $0 == "PNG" }.count == 2)
    }
}
