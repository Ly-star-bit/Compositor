import AppKit

/// File › Export All Open Photos…: one folder and one format for every open photo, each written there as a new file.
extension ProjectWorkspace {
    /// What an export of them all did.
    struct ExportedAll: Equatable {
        /// The files' names, in the order of the tabs.
        var files: [String] = []
        /// Photos left out, with a dialog or something else in progress.
        var busy: [String] = []
        /// Photos that didn't come out, each with why.
        var failed: [String] = []
        /// Files larger than their size limit even at the lowest quality.
        var overLimit = 0
    }

    /// The formats offered: Batch's two, then the person's export presets.
    static func openPhotosFormats(_ presets: [ExportPreset]) -> [(title: String, settings: ExportSettings)] {
        [("JPEG", PortraitBatch.Format.jpeg.settings), ("PNG", PortraitBatch.Format.png.settings)] + presets.map { ($0.title, $0.settings) }
    }

    var canExportOpenPhotos: Bool { canSwitch && tabs.contains { $0.session.document != nil } }

    /// Writes each open photo into `folder`, one at a time, so only one is being flattened at once. A name that is taken
    /// gets a number: nothing is written over.
    @discardableResult func exportOpenPhotos(to folder: URL, as settings: ExportSettings) async -> ExportedAll {
        var exported = ExportedAll()
        guard canSwitch else { return exported }
        // No tab closes or changes places meanwhile.
        isManaging = true
        defer { isManaging = false }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let photos = tabs.filter { $0.session.document != nil }
        for (index, tab) in photos.enumerated() {
            let session = tab.session
            await session.healingLanded()
            // A photo never shown has nothing read for its lighting layers yet.
            await session.readLightingLayers()
            guard Self.isAtRest(session), let snapshot = session.projectSnapshot() else {
                exported.busy.append(tab.title)
                continue
            }
            guard tab.controller.canRepeat(settings, for: snapshot) else {
                exported.failed.append("\(tab.title): " + String(localized: "The chosen format can’t be used for it."))
                continue
            }
            current.session.say(String(localized: "Exporting \(index + 1) of \(photos.count)…"))
            session.isProjectBusy = true
            defer { session.isProjectBusy = false }
            do {
                let rasters = try await ImageExporter.shared.rasters(snapshot, for: [settings])
                let file = try await tab.controller.data(for: .init(settings: settings), from: rasters, snapshot: snapshot)
                // A canvas neither saved nor begun from an image goes by its tab's name.
                let stem = session.projectURL == nil && session.sourceImageURL == nil ? tab.title : tab.controller.exportStem
                let name = ExportName.files([settings], stem: stem) {
                    FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
                }[0]
                try await ImageExporter.shared.write(file.data, to: folder.appendingPathComponent(name))
                exported.files.append(name)
                if file.isOverLimit { exported.overLimit += 1 }
            } catch {
                exported.failed.append("\(tab.title): \(error.localizedDescription)")
            }
        }
        return exported
    }

    /// The menu item: asks for the folder and format once, exports, and says what came of it.
    func chooseAndExportOpenPhotos() async {
        guard canSwitchNow() else { return }
        current.session.commitTransform()
        let controller = current.controller
        let formats = Self.openPhotosFormats(controller.exportChoices.presets)
        let popup = NSPopUpButton()
        // As menu items: a preset may have the name of one of the two above it, and a pop-up's titles would merge them.
        for format in formats { popup.menu?.addItem(NSMenuItem(title: format.title, action: nil, keyEquivalent: "")) }
        popup.selectItem(at: 0)
        let row = NSStackView(views: [NSTextField(labelWithString: String(localized: "Format:")), popup])
        row.edgeInsets = NSEdgeInsets(top: 10, left: 20, bottom: 10, right: 20)
        row.frame.size = row.fittingSize
        let panel = ExportFolder.panel(startingAt: controller.exportChoices.last?.folder)
        panel.message = String(localized: "Choose a folder for all the open photos. Nothing there is written over.")
        panel.prompt = String(localized: "Export")
        panel.accessoryView = row
        panel.isAccessoryViewDisclosed = true
        controller.window = window
        isManaging = true
        let chosen = await controller.run(panel)
        isManaging = false
        guard chosen, let folder = panel.url else { return }
        report(await exportOpenPhotos(to: folder, as: formats[max(0, popup.indexOfSelectedItem)].settings), to: folder)
    }

    /// Success in the status bar; anything that didn't come out in an alert, which stays until it's read.
    func report(_ exported: ExportedAll, to folder: URL) {
        var lines: [String] = []
        if exported.files.count == 1 { lines.append(String(localized: "Exported “\(exported.files[0])” to “\(folder.lastPathComponent)”.")) }
        else if exported.files.count > 1 { lines.append(String(localized: "Exported \(exported.files.count) files to “\(folder.lastPathComponent)”.")) }
        if exported.overLimit > 0 { lines.append(String(localized: "Over their size limit even at the lowest quality: \(exported.overLimit).")) }
        if !exported.busy.isEmpty { lines.append(String(localized: "Skipped, with something in progress: \(exported.busy.formatted(.list(type: .and))).")) }
        if exported.failed.isEmpty {
            if !lines.isEmpty { current.session.say(lines.joined(separator: " ")) }
        } else {
            current.session.importError = (lines + exported.failed).joined(separator: "\n\n")
        }
    }
}
