import AppKit

/// File › Export As… and Export Again: the files written once what to export is known.
extension ProjectController {
    /// One file goes where the save panel says; several to a folder, asked for only when none was chosen.
    func write(_ request: ExportRequest, from rasters: ExportRasters, snapshot: ProjectSnapshot) async throws {
        guard let first = request.outputs.first else { return }
        guard request.outputs.count > 1 else {
            guard let url = await savePanel(for: first.settings.format, suffix: first.settings.suffix) else { return }
            let data = try await data(for: first, from: rasters, snapshot: snapshot).data
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            try await ImageExporter.shared.write(data, to: url)
            let stem = url.deletingPathExtension().lastPathComponent
            exportedStem = stem == ExportName.cleaned(exportStem + first.settings.suffix) ? nil : stem
            // The panel gave leave for this file only, so the folder is a name to start the next panel at, unless it's one
            // several files were let into.
            let folder = url.deletingLastPathComponent()
            if exportChoices.last?.folder?.url?.standardizedFileURL != folder.standardizedFileURL {
                exportChoices.last?.folder = ExportFolder(path: folder.path)
            }
            return
        }
        var folder = request.folder
        if folder?.isWritable != true {
            guard let chosen = await askForFolder(startingAt: folder) else { return }
            folder = chosen
        }
        guard let folder, let url = folder.url else { return }
        exportChoices.last?.folder = folder
        // Files already there are only written over once asked.
        let names = ExportName.files(request.outputs.map(\.settings), stem: exportStem)
        let existing = folder.reading { url in names.filter { FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path) } }
        var replaces = false
        if !existing.isEmpty {
            switch await askAboutExisting(existing, in: url) {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn: replaces = true
            default: return
            }
        }
        try await write(request.outputs, named: exportStem, to: folder, replacing: replaces ? existing : [], from: rasters, snapshot: snapshot)
    }

    /// File › Export Again: what was exported last, with the same choices, under this document's name beside whatever is
    /// there. The dialog, or the folder, is asked for only when that can't be done.
    func exportAgain() async {
        guard let last = exportChoices.last else { await exportAs(); return }
        let outputs = exportChoices.outputs(of: last)
        guard session.document != nil, begin() else { return }
        guard let snapshot = session.projectSnapshot(), !outputs.isEmpty, outputs.allSatisfy({ canRepeat($0, for: snapshot) }) else {
            session.isProjectBusy = false
            await exportAs()
            return
        }
        defer { session.isProjectBusy = false }
        do {
            var folder = last.folder
            if folder?.isWritable != true {
                guard let chosen = await askForFolder(startingAt: folder) else { return }
                folder = chosen
                exportChoices.last?.folder = chosen
            }
            guard let folder else { return }
            let rasters = try await ImageExporter.shared.rasters(snapshot, for: outputs)
            // A name typed for this document's only file last time has its suffix in it already.
            var repeated = outputs.map { ExportRequest.Output(settings: $0) }
            var stem = exportStem
            if repeated.count == 1, let exportedStem {
                stem = exportedStem
                var settings = outputs[0]
                settings.suffix = ""
                repeated = [.init(settings: settings)]
            }
            do { try await write(repeated, named: stem, to: folder, replacing: [], from: rasters, snapshot: snapshot) }
            catch CocoaError.fileWriteNoPermission {
                guard let chosen = await askForFolder(startingAt: folder) else { return }
                exportChoices.last?.folder = chosen
                try await write(repeated, named: stem, to: chosen, replacing: [], from: rasters, snapshot: snapshot)
            }
        } catch { await showError(String(localized: "Couldn’t export"), error: error) }
    }

    /// Whether these settings can be used on this document without the dialog: some formats need something it holds, and
    /// Channel Pack is set up for each document.
    func canRepeat(_ settings: ExportSettings, for snapshot: ProjectSnapshot) -> Bool {
        if settings.cmyk, settings.format.takesCMYK, cmykProfile == nil { return false }
        return switch settings.format {
        case .channelPack: false
        case .exr: snapshot.images.values.contains { $0.isHDR }
        default: true
        }
    }
    private var cmykProfile: CMYKProfile? { session.proofProfile ?? CMYK.chosen }

    /// Writes the files into `folder` one after another. A name that is there already gets a number, unless it is one of
    /// those `replacing` was agreed for.
    func write(_ outputs: [ExportRequest.Output], named stem: String, to folder: ExportFolder, replacing: [String],
               from rasters: ExportRasters, snapshot: ProjectSnapshot) async throws {
        guard let url = folder.url else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: folder.path]) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var written: [String] = [], overLimit = 0
        for output in outputs {
            let (data, isOverLimit) = try await data(for: output, from: rasters, snapshot: snapshot)
            // Looked for only now: making the files takes a while, and something else may have come in.
            let name = ExportName.files([output.settings], stem: stem) { name in
                written.contains { $0.lowercased() == name.lowercased() }
                    || !replacing.contains(name) && FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
            }[0]
            try await ImageExporter.shared.write(data, to: url.appendingPathComponent(name))
            written.append(name)
            if isOverLimit { overLimit += 1 }
        }
        var text = written.count == 1 ? String(localized: "Exported “\(written[0])” to “\(url.lastPathComponent)”.")
            : String(localized: "Exported \(written.count) files to “\(url.lastPathComponent)”.")
        if overLimit > 0 {
            text += " " + (written.count == 1 ? String(localized: "It is over its size limit even at the lowest quality.")
                           : String(localized: "Over their size limit even at the lowest quality: \(overLimit)."))
        }
        session.notice = EditorNotice(text: text)
    }

    /// One output's file: the one the dialog already made, or a new one. And whether it's larger than its limit all the same.
    private func data(for output: ExportRequest.Output, from rasters: ExportRasters, snapshot: ProjectSnapshot) async throws -> (data: Data, isOverLimit: Bool) {
        if let data = output.data { return (data, output.isOverLimit) }
        let settings = output.settings
        switch settings.format {
        case .gif:
            let size = settings.size.pixels(width: rasters.raster.image.width, height: rasters.raster.image.height)
            return (try await GIFExporter.shared.encode(snapshot, width: size.width, height: size.height, options: settings.gif,
                                                       watermark: settings.watermark).data, false)
        case .psd: return (try await ImageExporter.shared.psdData(snapshot, keepsAdjustments: settings.keepsAdjustments).data, false)
        default:
            let file = try await ImageExporter.shared.file(settings, from: rasters, cmyk: settings.cmyk && settings.format.takesCMYK ? cmykProfile : nil)
            return (file.data, file.isOverLimit)
        }
    }

    private func askForFolder(startingAt folder: ExportFolder?) async -> ExportFolder? {
        let panel = ExportFolder.panel(startingAt: folder)
        panel.prompt = String(localized: "Export")
        guard await run(panel), let url = panel.url else { return nil }
        return ExportFolder(url)
    }

    private func askAboutExisting(_ names: [String], in folder: URL) async -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = names.count == 1 ? String(localized: "“\(names[0])” already exists. Replace it?")
            : String(localized: "\(names.count) of these files already exist in “\(folder.lastPathComponent)”. Replace them?")
        if names.count > 1 { alert.informativeText = names.joined(separator: "\n") }
        alert.addButton(withTitle: String(localized: "Keep Both"))
        alert.addButton(withTitle: String(localized: "Replace"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return await show(alert)
    }
}

extension ExportFolder {
    /// `body` with the folder's permission held.
    func reading<Result>(_ body: (URL) -> [Result]) -> [Result] {
        guard let url else { return [] }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return body(url)
    }
    /// Whether files can be put in it now, without asking: it's there, and the app may write to it.
    var isWritable: Bool { reading { [FileManager.default.isWritableFile(atPath: $0.path)] }.first == true }
}
