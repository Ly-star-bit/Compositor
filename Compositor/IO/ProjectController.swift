import AppKit
import UniformTypeIdentifiers
import SwiftUI

@MainActor
final class ProjectController {
    let session: EditorSession
    weak var window: NSWindow?
    weak var workspace: ProjectWorkspace?
    private var saveGeneration = 0
    private lazy var gridPanel = FloatingPanelController(name: "gridSettings")
    /// Keeps the document in step with its package when something else writes it. See ProjectController+ExternalChanges.
    let externalChanges = ExternalChangeState()
    /// The project file a recovered document belongs to, until it's first saved. See ProjectController+Recovery.
    var recoveredOriginal: URL?
    /// Tests assign this to answer without an alert.
    var confirmsReplacing: ((URL) async -> ReplacingOriginal)?
    /// Likewise for the question whether to save.
    var answersSaving: (() async -> NSApplication.ModalResponse)?
    var canStart: Bool {
        session.canStartProjectOperation && workspace?.isManaging != true
    }
    init(session: EditorSession) {
        self.session = session
        session.exportsLayers = { [weak self] in await self?.exportLayers() }
    }

    func begin() -> Bool {
        guard session.canStartProjectOperation else { return false }
        session.cancelCrop()
        session.commitTransform()
        session.isProjectBusy = true
        return true
    }

    @discardableResult
    func save(asNew: Bool = false) async -> Bool {
        guard session.document != nil else { return false }
        // Another save still writing finishes first; then this one saves whatever has changed since.
        await finishWriting()
        // So does a stroke still being healed.
        await session.healingLanded()
        guard begin() else { return false }
        if let direct = await prepareDirectImageSave(asNew: asNew) {
            session.isProjectBusy = false
            return await writeDirectImage(direct)
        }
        let prepared = await prepareSave(asNew: asNew)
        // Only the snapshot (and the Save panel) holds the tools. The document is captured, so editing can go on
        // while the package is written in the background, as in Photoshop.
        session.isProjectBusy = false
        guard let prepared else { return false }
        return await write(prepared.snapshot, to: prepared.destination, revision: prepared.revision)
    }

    /// The save still writing, if any. Close, quit and replacing the document wait for it.
    private var writing: Task<Bool, Never>?
    func finishWriting() async { if let writing { _ = await writing.value } }
    var isWriting: Bool { writing != nil }

    /// File › Export PNG…: the flattened canvas, lossless, straight to a save panel.
    func exportPNG() async {
        guard session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        guard let snapshot = session.projectSnapshot() else { return }
        guard let url = await savePanel(for: .png) else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            try await ImageExporter.shared.exportPNG(snapshot, to: url)
            // Export As then starts on PNG too.
            exportedFormat = .png
            Self.lastExportFormat = .png
        } catch { await showError(String(localized: "Couldn’t export PNG"), error: error) }
    }

    /// The layer list's Export Layers as PNGs…: each selected layer on its own, trimmed to its pixels and named after it.
    /// One layer goes to a save panel; several to a folder, replacing files of the same names there once asked.
    func exportLayers() async {
        guard session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        guard let snapshot = session.projectSnapshot() else { return }
        let selected = session.selectedLayerIDs.isEmpty ? Set(session.activeLayerID.map { [$0] } ?? []) : session.selectedLayerIDs
        // Top first, as the panel lists them, so the upper of two layers of the same name keeps it.
        let layers = snapshot.manifest.layers.reversed().filter { selected.contains($0.id) }
        guard !layers.isEmpty else { return }
        var used: Set<String> = []
        let names = layers.map { layer in
            let base = Self.fileName(layer.name)
            var name = base, number = 2
            while !used.insert(name.lowercased()).inserted { name = "\(base) \(number)"; number += 1 }
            return name + ".png"
        }
        let urls: [URL]
        let folder: URL
        if layers.count == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            panel.title = String(localized: "Export Layer as PNG")
            panel.nameFieldStringValue = names[0]
            guard await run(panel), let url = panel.url else { return }
            urls = [url]
            folder = url
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.title = String(localized: "Export \(layers.count) Layers as PNGs")
            panel.message = String(localized: "Choose a folder for the layers’ PNGs.")
            panel.prompt = String(localized: "Export")
            guard await run(panel), let url = panel.url else { return }
            urls = names.map { url.appendingPathComponent($0) }
            folder = url
            let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty {
                let alert = NSAlert()
                alert.messageText = existing.count == 1 ? String(localized: "“\(existing[0].lastPathComponent)” already exists. Replace it?")
                    : String(localized: "\(existing.count) of these files already exist in “\(url.lastPathComponent)”. Replace them?")
                alert.addButton(withTitle: String(localized: "Replace"))
                alert.addButton(withTitle: String(localized: "Cancel"))
                guard await show(alert) == .alertFirstButtonReturn else { return }
            }
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        var empty: [String] = []
        do {
            for (layer, url) in zip(layers, urls) {
                guard let data = try await ImageExporter.shared.layerPNGData(snapshot, layer: layer.id) else {
                    empty.append(layer.name); continue
                }
                try await ImageExporter.shared.write(data, to: url)
            }
        } catch { await showError(String(localized: "Couldn’t export layers"), error: error); return }
        if !empty.isEmpty {
            let alert = NSAlert()
            alert.messageText = empty.count == 1 ? String(localized: "“\(empty[0])” has nothing to export")
                : String(localized: "\(empty.count) layers have nothing to export")
            alert.informativeText = String(localized: "A layer with no visible pixels, such as an adjustment layer, isn’t saved as a PNG.")
            alert.addButton(withTitle: String(localized: "OK"))
            _ = await show(alert)
        }
    }

    /// A layer's name as a file's: without the characters Finder can't take, and never empty.
    static func fileName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty || cleaned.hasPrefix(".") ? String(localized: "Layer") + cleaned : cleaned
    }

    func run(_ panel: NSSavePanel) async -> Bool {
        if let window { return await panel.beginSheetModal(for: window) == .OK }
        return await panel.begin() == .OK
    }

    /// File › Export As…: still images or animation timelines, sized and previewed first, on the format last used.
    func exportAs() async {
        guard let window, session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        guard let snapshot = session.projectSnapshot() else { return }
        do {
            let raster = try await ImageExporter.shared.render(snapshot)
            // With a 16-bit layer in it, a PNG or TIFF can be written at 16 bits a channel too.
            let deepRaster = snapshot.images.values.contains { $0.deep != nil }
                ? try await ImageExporter.shared.render(snapshot, sixteenBit: true) : nil
            // With an HDR layer in it, it can go out as an EXR, light brighter than white kept.
            let hdrRaster = snapshot.images.values.contains { $0.isHDR }
                ? try await ImageExporter.shared.render(snapshot, sixteenBit: true, hdr: true) : nil
            let request: ExportRequest? = await withCheckedContinuation { continuation in
                let sheet = NSWindow()
                sheet.styleMask = [.titled, .fullSizeContentView]
                sheet.title = String(localized: "Export As")
                sheet.titleVisibility = .hidden
                sheet.contentViewController = NSHostingController(rootView: ExportAsSheet(
                    raster: raster, deepRaster: deepRaster, hdrRaster: hdrRaster, snapshot: snapshot, session: session, choices: exportChoices,
                    format: exportedFormat ?? Self.startingFormat(source: session.sourceImageURL, projectURL: session.projectURL),
                    stem: exportStem) { request in
                    window.endSheet(sheet)
                    sheet.orderOut(nil)
                    // Release the hosted view and its closure after dismissal.
                    sheet.contentViewController = nil
                    continuation.resume(returning: request)
                })
                window.beginSheet(sheet)
            }
            guard let request, let last = exportChoices.last else { return }
            exportedFormat = last.settings.format
            Self.lastExportFormat = last.settings.format
            try await write(request, from: ExportRasters(raster: raster, deepRaster: deepRaster, hdrRaster: hdrRaster), snapshot: snapshot)
        } catch { await showError(String(localized: "Couldn’t export"), error: error) }
    }

    /// The person's presets and last choices; a test's own in a test.
    var exportChoices = ExportChoices.shared
    /// The name this document was last exported under, when it was given one other than its own.
    var exportedStem: String?
    /// The format this document was last exported in, offered first next time.
    private var exportedFormat: ExportFormat?
    /// The format Export As last used in any document, remembered between launches.
    private static var lastExportFormat: ExportFormat {
        get { UserDefaults.standard.string(forKey: "lastExportFormat").flatMap(ExportFormat.init(rawValue:)) ?? .png }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "lastExportFormat") }
    }

    /// What Export As starts on for a document not yet exported: the format of the image it began as, so a PNG goes
    /// back out as a PNG, otherwise the format last used.
    static func startingFormat(source: URL?, projectURL: URL?) -> ExportFormat {
        guard projectURL == nil, let source, let type = UTType(filenameExtension: source.pathExtension) else { return lastExportFormat }
        return [ExportFormat.png, .jpeg, .tiff, .gif, .exr, .psd].first { type.conforms(to: $0.type) } ?? lastExportFormat
    }

    /// The name an export starts with: the project's, or the image the document began as, or Untitled.
    static func exportName(projectURL: URL?, source: URL?, format: ExportFormat) -> String {
        exportStem(projectURL: projectURL, source: source) + "." + format.fileExtension
    }
    private static func exportStem(projectURL: URL?, source: URL?) -> String {
        (projectURL ?? source)?.deletingPathExtension().lastPathComponent ?? DefaultName.untitled
    }
    var exportStem: String { Self.exportStem(projectURL: session.projectURL, source: session.sourceImageURL) }

    /// Where an export goes: named after the project or the image it began as, and in the folder exported to last, or
    /// for an image not exported to one yet, in its own.
    func savePanel(for format: ExportFormat, suffix: String = "") async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = String(localized: "Export \(format.title)")
        panel.nameFieldStringValue = ExportName.cleaned(exportStem + suffix) + "." + format.fileExtension
        if let folder = exportChoices.last?.folder {
            panel.directoryURL = folder.url ?? URL(fileURLWithPath: folder.path, isDirectory: true)
        } else if session.projectURL == nil, let source = session.sourceImageURL {
            panel.directoryURL = source.deletingLastPathComponent()
        }
        let response: NSApplication.ModalResponse
        if let window { response = await panel.beginSheetModal(for: window) }
        else { response = await panel.begin() }
        return response == .OK ? panel.url : nil
    }
    func canvasSize() async {
        guard let window, let document = session.document, begin() else { return }
        defer { session.isProjectBusy = false }
        let options: CanvasSizeOptions? = await withCheckedContinuation { continuation in
            let sheet = NSWindow()
            sheet.styleMask = [.titled, .fullSizeContentView]
            sheet.title = String(localized: "Canvas Size")
            sheet.titleVisibility = .hidden
            sheet.contentViewController = NSHostingController(rootView: CanvasSizeSheet(document: document, session: session) { options in
                window.endSheet(sheet)
                sheet.orderOut(nil)
                sheet.contentViewController = nil
                continuation.resume(returning: options)
            })
            window.beginSheet(sheet)
        }
        guard let options, let snapshot = session.projectSnapshot() else { return }
        do {
            let resized = try await CanvasResizer.shared.resize(snapshot, to: options)
            session.applyDocumentSize(resized, actionName: "Canvas Size", keepingZoom: true)
        } catch { await showError(String(localized: "Couldn’t change canvas size"), error: error) }
    }

    func imageSize() async {
        guard let window, let document = session.document, begin() else { return }
        defer { session.isProjectBusy = false }
        let options: ImageSizeOptions? = await withCheckedContinuation { continuation in
            let sheet = NSWindow()
            sheet.styleMask = [.titled, .fullSizeContentView]
            sheet.title = String(localized: "Image Size")
            sheet.titleVisibility = .hidden
            sheet.contentViewController = NSHostingController(rootView: ImageSizeSheet(document: document) { options in
                window.endSheet(sheet)
                sheet.orderOut(nil)
                sheet.contentViewController = nil
                continuation.resume(returning: options)
            })
            window.beginSheet(sheet)
        }
        guard let options, let snapshot = session.projectSnapshot() else { return }
        do {
            let resized = try await ImageResizer.shared.resize(snapshot, to: options)
            session.applyImageSize(resized)
        } catch { await showError(String(localized: "Couldn’t resize the image"), error: error) }
    }

    func trim() async {
        guard let window, session.document != nil, begin() else { return }
        defer { session.isProjectBusy = false }
        let options: TrimOptions? = await withCheckedContinuation { continuation in
            let sheet = NSWindow()
            sheet.styleMask = [.titled, .fullSizeContentView]
            sheet.title = String(localized: "Trim")
            sheet.titleVisibility = .hidden
            sheet.contentViewController = NSHostingController(rootView: TrimSheet { options in
                window.endSheet(sheet)
                sheet.orderOut(nil)
                sheet.contentViewController = nil
                continuation.resume(returning: options)
            })
            window.beginSheet(sheet)
        }
        guard let options, let snapshot = session.projectSnapshot() else { return }
        do {
            guard let resized = try await ImageTrim.trim(snapshot, options: options) else {
                return
            }
            session.applyDocumentSize(resized, actionName: "Trim")
        } catch { await showError(String(localized: "Couldn’t trim image"), error: error) }
    }

    /// View > Grid Settings…: changes only how the grid is drawn and snapped to, so nothing is saved or undone. The
    /// grid shows while the sheet is open, changing as it's edited, and goes back to how it was on Cancel.
    func gridSettings() {
        guard let window, window.attachedSheet == nil, session.document != nil else { return }
        if session.gridPreview != nil {
            gridPanel.bringToFront()
            return
        }
        guard canStart else { return }
        session.gridPreview = (session.layoutGrid, session.gridAppearance)
        gridPanel.onClose = { [weak self] in self?.cancelGridSettings() }
        gridPanel.show(title: String(localized: "Grid Settings"), content: GridSettingsSheet(
            session: session, grid: session.layoutGrid, appearance: session.gridAppearance,
            preview: { [session] grid, appearance in
                guard session.gridPreview != nil else { return }
                session.gridPreview = (grid, appearance)
            }, finish: { [weak self] settings in
                guard let self, self.session.gridPreview != nil else { return }
                if let (grid, appearance) = settings {
                    self.session.layoutGrid = grid
                    self.session.gridAppearance = appearance
                }
                self.cancelGridSettings()
            }))
    }

    func cancelGridSettings() {
        guard session.gridPreview != nil else { return }
        if session.colorPicker?.target == .dialog(title: GridSettingsSheet.colorPickerTitle) {
            session.closeColorPicker(commit: false)
        }
        session.gridPreview = nil
        gridPanel.close()
    }

    private struct ImageSave {
        let original: DirectImageSave.Original
        let snapshot: ProjectSnapshot
        let revision: UUID
    }

    /// Check eligibility once, before showing the close prompt. The prompt and Save must agree on the destination.
    private func prepareDirectImageSave(asNew: Bool = false) async -> ImageSave? {
        guard !asNew, session.projectURL == nil, DirectImageSave.isEnabled, let original = session.originalImage,
              session.sourceImageURL == original.source.target.url, session.document?.layers.count == 1,
              let snapshot = session.projectSnapshot() else { return nil }
        let source = original.source
        let revision = session.history.currentRevision
        let compatible = await Task.detached(priority: .userInitiated) {
            DirectImageSave.target(for: snapshot, source: source.target.url, projectURL: nil) == source.target
                && (source.depth == 16) == (snapshot.images.values.first?.deep != nil)
        }.value
        return compatible ? ImageSave(original: original, snapshot: snapshot, revision: revision) : nil
    }

    private func writeDirectImage(_ save: ImageSave) async -> Bool {
        if save.original.matches(save.snapshot) {
            session.history.markSaved(save.revision)
            workspace?.autosave?.saveFinished(session)
            return true
        }
        workspace?.autosave?.saveBegan(session)
        let task = Task { @MainActor [self] () -> Bool in
            let source = save.original.source
            let destination = source.target.url
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            do {
                let m = save.snapshot.manifest
                guard let layer = m.layers.first, let image = save.snapshot.images[layer.id]?.image else { return false }
                let written = try await ImageExporter.shared.exportDirect(save.snapshot, source: source)
                session.originalImage = DirectImageSave.Original(source: written, image: image, transform: layer.transform,
                    size: CGSize(width: m.width, height: m.height), resolution: m.resolution ?? 72)
                session.history.markSaved(save.revision)
                workspace?.autosave?.saveFinished(session)
                saveGeneration += 1
                return true
            } catch {
                await showError(String(localized: "Couldn’t overwrite “\(destination.lastPathComponent)”"), error: error)
                return false
            }
        }
        writing = task
        let saved = await task.value
        if writing == task { writing = nil }
        return saved
    }

    /// The document as it is now, and where it goes: asks with the Save panel when it has no file yet (or Save As).
    private func prepareSave(asNew: Bool) async -> (snapshot: ProjectSnapshot, destination: URL, revision: UUID)? {
        let revision = session.history.currentRevision
        guard let snapshot = session.projectSnapshot() else { return nil }
        var destination = asNew ? nil : session.projectURL
        if destination == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.compositorProject]
            panel.canCreateDirectories = true
            panel.isExtensionHidden = false
            // A document that began as an image is saved, by default, beside it and under its name.
            let source = session.projectURL == nil ? session.sourceImageURL : nil
            panel.nameFieldStringValue = session.projectURL?.lastPathComponent
                ?? source.map { $0.deletingPathExtension().lastPathComponent + ".comp" } ?? DefaultName.untitled + ".comp"
            if let source { panel.directoryURL = source.deletingLastPathComponent() }
            panel.title = asNew ? String(localized: "Save Project As") : String(localized: "Save Project")
            let response: NSApplication.ModalResponse
            if let window { response = await panel.beginSheetModal(for: window) }
            else { response = await panel.begin() }
            guard response == .OK, let url = panel.url else { return nil }
            destination = url
        }
        guard let destination else { return nil }
        if !asNew, destination == recoveredOriginal, await hasChangedSinceCopy(destination) {
            switch await confirmReplacingOriginal(destination) {
            case .replace: break
            case .saveAs: return await prepareSave(asNew: true)
            case .cancel: return nil
            }
        }
        return (snapshot, destination, revision)
    }

    /// Writes a captured document in the background. Only that captured version counts as saved.
    private func write(_ snapshot: ProjectSnapshot, to destination: URL, revision: UUID) async -> Bool {
        workspace?.autosave?.saveBegan(session)
        let task = Task { @MainActor [self] () -> Bool in
            let scoped = destination.startAccessingSecurityScopedResource()
            defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
            // Our own save changes the package too; the watch ignores events until the saved bytes are remembered.
            externalChanges.saving = true
            defer { externalChanges.saving = false }
            do {
                let quickLook = await ImageExporter.shared.quickLookImages(snapshot)
                try await ProjectStore.shared.save(snapshot, to: destination, quickLook: quickLook)
                session.projectURL = destination
                session.history.markSaved(revision)
                workspace?.autosave?.saveFinished(session)
                recoveredOriginal = nil
                saveGeneration += 1
                RecentProjects.shared.note(destination)
                await rememberProjectDigest(for: destination)
                watchProject(at: destination)
                return true
            } catch {
                await showError(String(localized: "Couldn’t save the project"), error: error)
                return false
            }
        }
        writing = task
        let saved = await task.value
        if writing == task { writing = nil }
        return saved
    }

    @discardableResult
    func open(_ suppliedURL: URL? = nil) async -> Bool {
        if let workspace { return await workspace.open(suppliedURL) }
        guard begin() else { return false }
        defer { session.isProjectBusy = false }
        var source = suppliedURL
        if source == nil {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.compositorProject]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.treatsFilePackagesAsDirectories = false
            panel.title = String(localized: "Open Project")
            let response: NSApplication.ModalResponse
            if let window { response = await panel.beginSheetModal(for: window) }
            else { response = await panel.begin() }
            guard response == .OK, let url = panel.url else { return false }
            source = url
        }
        guard let source else { return false }
        // A recent project deleted in Finder: name the project, not the manifest inside it the load would miss.
        guard FileManager.default.fileExists(atPath: source.path) else {
            RecentProjects.shared.refresh()
            await showError(String(localized: "Couldn’t open the project"), error: CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: source.path]))
            return false
        }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            // Validate first. A corrupt project never discards the live document.
            var snapshot = try await ProjectStore.shared.load(from: source)
            let previousSave = saveGeneration
            guard await confirmReplacement() else { return false }
            // Saving in the confirmation can replace the very file being opened.
            if saveGeneration != previousSave,
               session.projectURL?.resolvingSymlinksInPath() == source.resolvingSymlinksInPath() {
                snapshot = try await ProjectStore.shared.load(from: source)
            }
            session.installProject(snapshot, from: source)
            RecentProjects.shared.note(source)
            await rememberProjectDigest(for: source)
            watchProject(at: source)
            return true
        } catch {
            await showError(String(localized: "Couldn’t open the project"), error: error)
            return false
        }
    }

    func newCanvas() async {
        if let workspace { workspace.newCanvas(); return }
        guard begin() else { return }
        let proceed = await confirmReplacement()
        session.isProjectBusy = false
        if proceed { session.clearProject(); stopWatchingProject() }
    }

    func close(_ window: NSWindow) async {
        if let workspace, let tab = workspace.tabs.first(where: { $0.controller === self }) {
            await workspace.close(tab.id); return
        }
        guard begin() else { return }
        let proceed = await confirmReplacement()
        session.isProjectBusy = false
        if proceed {
            session.clearProject()
            stopWatchingProject()
            window.close()
        }
    }

    func confirmQuit() async -> Bool {
        var answer: NSApplication.ModalResponse?
        // What a layer's Camera Raw panel holds is unsaved work, asked about while the panel is open: Cancel leaves it as it
        // was. Either other answer is its OK too, so nothing is gone should another project's question call the quit off.
        if session.holdsCameraRawWork {
            await finishWriting()
            let panel = session.filterEdit
            answer = await askToSave()
            guard answer != .alertSecondButtonReturn else { return false }
            // The panel can be closed, and another filter opened, under the question.
            if session.filterEdit === panel { await session.commitFilter() }
        }
        guard begin() else { return false }
        defer { session.isProjectBusy = false }
        return await confirmReplacement(answer)
    }

    /// What the close prompt calls the document: the saved project, or before that the name its tab shows (the image
    /// it was opened from, an artboard's, or Untitled), so it never asks about an Untitled the tab doesn't show.
    var savePromptName: String {
        session.projectURL?.lastPathComponent
            ?? workspace?.tabs.first { $0.controller === self }?.defaultName ?? DefaultName.untitled
    }

    /// `answer`: what was already answered, when the question has been asked.
    private func confirmReplacement(_ answer: NSApplication.ModalResponse? = nil) async -> Bool {
        // A save still writing finishes before the project can be closed or replaced, so its file is never cut short.
        await finishWriting()
        guard session.isModified || session.holdsEffectsWork, session.document != nil else { return true }
        // What the effects panel holds makes it a project: an image file can't keep it.
        let direct = session.holdsEffectsWork ? nil : await prepareDirectImageSave()
        if let direct, direct.original.matches(direct.snapshot) { return await writeDirectImage(direct) }
        // A Save answered before the panel's work was in the document didn't say it would replace the original: asked again.
        let response = if let answer, direct == nil || answer != .alertFirstButtonReturn { answer }
            else { await askToSave(replacing: direct?.original.source.target.url) }
        // Asked about while the effects panel is open, as Camera Raw's is: Cancel leaves it as it was, and either other
        // answer is its OK too.
        if response != .alertSecondButtonReturn { session.finishEffectsEditing(commit: true) }
        if response == .alertFirstButtonReturn {
            if let direct { return await writeDirectImage(direct) }
            guard let prepared = await prepareSave(asNew: false) else { return false }
            return await write(prepared.snapshot, to: prepared.destination, revision: prepared.revision)
        }
        return response == .alertThirdButtonReturn
    }

    /// `original`: the image file Save would write over, which the question then names.
    private func askToSave(replacing original: URL? = nil) async -> NSApplication.ModalResponse {
        if let answersSaving { return await answersSaving() }
        let alert = NSAlert()
        if let original {
            alert.messageText = String(localized: "Overwrite “\(original.lastPathComponent)”?")
            alert.informativeText = String(localized: "Saving will replace the original image. To keep both, cancel and choose File › Save As.")
            alert.addButton(withTitle: String(localized: "Overwrite"))
        } else {
            alert.messageText = String(localized: "Save changes to \(savePromptName)?")
            alert.informativeText = String(localized: "Your changes will be lost if you don’t save them.")
            alert.addButton(withTitle: String(localized: "Save"))
        }
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Don’t Save"))
        return await show(alert)
    }

    func showError(_ title: String, error: Error) async {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK"))
        _ = await show(alert)
    }

    func show(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window { return await alert.beginSheetModal(for: window) }
        return alert.runModal()
    }

    private struct Incoming {
        let files: [(URL, Bool)]
        let point: CGPoint?
        let allowDirectSave: Bool
        let completion: CheckedContinuation<Void, Never>
    }
    private var incoming: [Incoming] = []
    private var processing = false

    func receive(_ urls: [URL], at point: CGPoint? = nil, allowDirectSave: Bool = true) async {
        if let workspace, let tab = workspace.tabs.first(where: { $0.controller === self }) {
            await workspace.receive(urls, into: tab.id, at: point, allowDirectSave: allowDirectSave); return
        }
        guard !urls.isEmpty else { return }
        let files = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        await withCheckedContinuation { completion in
            incoming.append(Incoming(files: files, point: point, allowDirectSave: allowDirectSave, completion: completion))
            if !processing {
                processing = true
                Task { await drainIncoming() }
            }
        }
    }

    private func drainIncoming() async {
        while !incoming.isEmpty {
            let request = incoming.removeFirst()
            await session.waitForFileRequest()
            let urls = request.files.map(\.0)
            let projects = urls.filter { $0.pathExtension.lowercased() == "comp" }
            if projects.count > 1 {
                await showError(String(localized: "Open one project at a time"), error: ProjectError.invalid)
            } else {
                var proceed = true
                if let project = projects.first { proceed = await open(project) }
                if proceed {
                    await session.importImages(urls.filter { $0.pathExtension.lowercased() != "comp" },
                                               at: projects.isEmpty ? request.point : nil, allowDirectSave: request.allowDirectSave)
                }
            }
            for (url, scoped) in request.files where scoped { url.stopAccessingSecurityScopedResource() }
            request.completion.resume()
        }
        processing = false
    }
}

/// What File › Export As… writes.
nonisolated enum ExportFormat: String, CaseIterable, Codable, Sendable {
    // In the order Export As lists them: GIF after PDF, as fewer need it.
    case png = "PNG", jpeg = "JPEG", webp = "WebP", heic = "HEIC", tiff = "TIFF", pdf = "PDF", gif = "GIF", exr = "EXR"
    /// Layers packed into a PNG's red, green, blue and alpha, for game textures (see `ChannelPack`).
    case channelPack = "Channel Pack"
    /// The layers, for Photoshop and After Effects (see `PSDWriter`). Last, as an interchange format.
    case psd = "PSD"
    var type: UTType {
        switch self {
        case .png, .channelPack: .png
        case .jpeg: .jpeg
        case .webp: .webP
        case .heic: .heic
        case .gif: .gif
        case .tiff: .tiff
        case .pdf: .pdf
        case .exr: .openEXR
        case .psd: .photoshopImage
        }
    }
    /// The format's name as Export As shows it.
    var title: String { rawValue.localized }
}
