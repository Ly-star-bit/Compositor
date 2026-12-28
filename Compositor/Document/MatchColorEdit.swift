import AppKit
import Observation

/// Image › Match Color's open panel: where the color comes from, and the sliders. The result shows in the document as
/// the Color Lookup layer OK leaves there.
@MainActor @Observable
final class MatchColorEdit {
    /// A project open in another tab, drawn only once it is chosen.
    struct Project: Identifiable {
        let id: UUID
        let title: String
        let snapshot: () -> ProjectSnapshot?
    }
    enum Reference: Hashable {
        case beneath
        case layer(UUID)
        case project(UUID)
        case file(URL)
    }
    nonisolated static let previewSize = CGSize(width: 292, height: 120)

    var reference: Reference?
    var tuning = MatchColor.Tuning()
    /// How far toward the match, 0–100: the Color Lookup layer's own Amount.
    var amount = 100.0
    var showsPreview = true
    /// The reference, small, for the panel.
    var picture: CGImage?
    var isMeasuring = false
    /// Why there is no match to show, for the panel.
    var problem: String?
    /// The last file chosen, kept in the list beside the layers and projects.
    var file: URL?
    /// Whether there is anything beneath the layer to match, and the other layers that can be matched.
    let hasBeneath: Bool
    let layers: [(id: UUID, name: String)]
    let projects: [Project]
    /// The table being shown.
    fileprivate(set) var table: ColorLookTable?

    @ObservationIgnored let layerID: UUID
    /// The Color Lookup layer: one an earlier match made for this layer, or a new one, once there is a match to show.
    @ObservationIgnored fileprivate(set) var matchID: UUID?
    @ObservationIgnored private let earlierID: UUID?
    @ObservationIgnored let start: PanelEditStart
    @ObservationIgnored fileprivate var own: MatchColor.Measure?
    @ObservationIgnored fileprivate var theirs: MatchColor.Measure?
    @ObservationIgnored fileprivate var measuring = 0
    @ObservationIgnored fileprivate var building = 0
    /// What `table` was made with.
    @ObservationIgnored fileprivate var shown: MatchColor.Tuning?

    init(layerID: UUID, matchID: UUID?, start: PanelEditStart, hasBeneath: Bool, layers: [(id: UUID, name: String)], projects: [Project]) {
        self.layerID = layerID
        self.matchID = matchID
        earlierID = matchID
        self.start = start
        self.hasBeneath = hasBeneath
        self.layers = layers
        self.projects = projects
    }

    /// Back to before there was a match to show.
    fileprivate func forgetMatch() { matchID = earlierID }

    var canFinish: Bool { table != nil && !isMeasuring }

    /// What the reference is called, in the layer it leaves.
    func name(of reference: Reference) -> String {
        switch reference {
        case .beneath: String(localized: "Layers Beneath")
        case .layer(let id): layers.first { $0.id == id }?.name ?? ""
        case .project(let id): projects.first { $0.id == id }?.title ?? ""
        case .file(let url): url.lastPathComponent
        }
    }
}

/// What a match measures, handed off the main thread.
nonisolated private struct MatchColorPicture: @unchecked Sendable {
    enum Source {
        case image(CGImage)
        case snapshot(ProjectSnapshot)
        case file(URL)
    }
    let source: Source
    /// The layer's mask, over the whole image.
    var mask: CGImage?
    var selection: SelectionClip?
    var pixelToDocument = CGAffineTransform.identity

    struct Result: @unchecked Sendable {
        var measure: MatchColor.Measure?
        var picture: CGImage?
    }

    func measured() throws -> Result {
        try autoreleasepool {
            let image = try image()
            let hasPerson = PortraitPixels.largestFace(in: image) != nil
            var coverage = mask.map { [$0] } ?? []
            var measure: MatchColor.Measure?
            if let selection {
                let selected = try PixelAdjust.coverage(selection, width: image.width, height: image.height, pixelToDocument: pixelToDocument)
                measure = try MatchColor.measure(image, coverage: coverage + [selected], hasPerson: hasPerson)
            }
            // Nothing of the layer in the selection: the whole of it, then.
            if measure == nil { measure = try MatchColor.measure(image, coverage: coverage, hasPerson: hasPerson) }
            coverage = []
            return Result(measure: measure, picture: try Self.small(image))
        }
    }

    private func image() throws -> CGImage {
        switch source {
        case .image(let image): return image
        case .snapshot(let snapshot): return try SnapshotCompositor.composite(snapshot)
        case .file(let url):
            // The colors don't need every pixel, and this reads any picture the system can, upright.
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: 1024]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ImageImportError.unreadable }
            return image
        }
    }

    /// The panel's picture of the reference, at twice its size for a sharp Retina one.
    private static func small(_ image: CGImage) throws -> CGImage {
        let size = MatchColorEdit.previewSize
        let scale = min(1, min(size.width / CGFloat(image.width), size.height / CGFloat(image.height)) * 2)
        let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
        let context = try BrushRaster.context(width: width, height: height, mask: false)
        context.interpolationQuality = .high
        BrushRaster.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: context)
        guard let small = context.makeImage() else { throw ExportError.render }
        return small
    }
}

extension ProjectWorkspace {
    /// The pictures open in other tabs, for Match Color to take the color of.
    func matchColorProjects(besides session: EditorSession) -> [MatchColorEdit.Project] {
        tabs.filter { $0.session !== session && $0.session.document?.layers.isEmpty == false }.map { tab in
            MatchColorEdit.Project(id: tab.id, title: tab.title) { [weak tab] in tab?.session.projectSnapshot() }
        }
    }
}

extension MatchColor {
    /// Starts the name of a match's table, which tells its layer from other Color Lookup layers, in any language.
    static let mark = "Match Color: "
    /// Whether `layer` is a Color Lookup layer an earlier Match Color left, still clipped to what it was matched for.
    static func made(_ layer: ImageLayer) -> Bool {
        layer.maskSourceID != nil && layer.adjustment?.kind == .colorLookup
            && layer.adjustment?.colorLook.isImported == true && layer.adjustment?.colorLook.importedName?.hasPrefix(mark) == true
    }
}

extension EditorSession {
    private var matchColorEdit: MatchColorEdit? {
        if case .matchColor(let edit) = panelEdit { edit } else { nil }
    }

    var canMatchColor: Bool { canEditLayers && effectsEditing == nil && activeLayer != nil && selectedLayerIDs.count == 1 }

    /// Opens Image › Match Color on the active layer or, with a match's own Color Lookup layer active, on the layer it is for.
    func beginMatchColor(projects: [MatchColorEdit.Project] = []) {
        guard canMatchColor, let document, let start = panelEditStart, var layer = activeLayer else { return }
        if MatchColor.made(layer), let matched = document.layers.first(where: { $0.id == layer.maskSourceID }) { layer = matched }
        guard !layer.isGroup, layer.adjustment == nil, document.effectiveVisibleIDs.contains(layer.id), let asset = displayedAsset(for: layer) else {
            brushError = String(localized: "Match Color works on a visible layer with pixels. Choose one first.")
            return
        }
        guard layer.maskSourceID == nil else {
            brushError = String(localized: "This layer is clipped to the one below it, which a match would color too. Release its clipping mask first.")
            return
        }
        let earlier = document.layers.first { $0.maskSourceID == layer.id && $0.parentID == layer.parentID && MatchColor.made($0) }
        guard earlier != nil || document.layers.count < 10_000 else { return }
        let others = document.layers.reversed().filter { $0.id != layer.id && $0.adjustment == nil && ($0.isGroup || $0.asset != nil) }
        let ancestors = ancestorIDs(of: layer.id, in: document.layers)
        let edit = MatchColorEdit(layerID: layer.id, matchID: earlier?.id, start: start,
                                  hasBeneath: !visiblePixelLayers(beneath: layer.id, in: document).isEmpty,
                                  layers: others.filter { !ancestors.contains($0.id) }.map { (id: $0.id, name: $0.name) }, projects: projects)
        if let earlier { edit.amount = earlier.adjustment?.colorLook.amount ?? 100 }
        beginPanelEdit(.matchColor(edit))
        let picture = MatchColorPicture(source: .image(asset.image),
                                        mask: layer.mask?.clipImage(placement: layer.mask?.placement, over: layer.transform,
                                                                    width: asset.image.width, height: asset.image.height),
                                        selection: selection.flatMap { $0.isEmpty ? nil : try? $0.clip(canvas: document.size) },
                                        pixelToDocument: BrushRaster.pixelToDocument(layer.transform, width: asset.image.width, height: asset.image.height))
        edit.isMeasuring = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try picture.measured() } }.value
            guard matchColorEdit === edit else { return }
            switch result {
            case .success(let result):
                edit.own = result.measure
                if result.measure == nil {
                    edit.isMeasuring = false
                    edit.problem = String(localized: "This layer has nothing visible to match.")
                } else if edit.reference == nil {
                    let first: MatchColorEdit.Reference? = edit.hasBeneath ? .beneath : edit.projects.first.map { .project($0.id) }
                    if let first { chooseMatchColorReference(first) } else {
                        edit.isMeasuring = false
                        edit.problem = String(localized: "Choose a layer, an open project or an image file to take the color of.")
                    }
                } else if edit.theirs != nil {
                    edit.isMeasuring = false
                    updateMatchColor()
                }
            case .failure(let error):
                edit.isMeasuring = false
                edit.problem = error.localizedDescription
            }
        }
    }

    /// Everything under a layer that shows, folders and all.
    func visiblePixelLayers(beneath id: UUID, in document: CanvasDocument) -> Set<UUID> {
        let records = document.layers.map(\.hierarchyRecord)
        let under = Set(LayerHierarchy.entries(records).prefix { $0.layer.id != id }.map { $0.layer.id })
        return document.effectiveVisibleIDs.intersection(under)
            .intersection(document.layers.filter { !$0.isGroup && $0.asset != nil }.map(\.id))
    }

    private func ancestorIDs(of id: UUID, in layers: [ImageLayer]) -> Set<UUID> {
        var found: Set<UUID> = [], current = layers.first { $0.id == id }?.parentID
        while let next = current, found.insert(next).inserted { current = layers.first { $0.id == next }?.parentID }
        return found
    }

    /// Takes the color of `reference`, measured off the main thread.
    func chooseMatchColorReference(_ reference: MatchColorEdit.Reference) {
        guard let edit = matchColorEdit, let source = matchColorSource(reference, for: edit) else { return }
        edit.reference = reference
        if case .file(let url) = reference { edit.file = url }
        edit.measuring += 1
        edit.isMeasuring = true
        edit.problem = nil
        let measuring = edit.measuring
        Task {
            let result = await Task.detached(priority: .userInitiated) { Result { try MatchColorPicture(source: source).measured() } }.value
            guard matchColorEdit === edit, edit.measuring == measuring else { return }
            edit.theirs = nil
            edit.table = nil
            switch result {
            case .success(let result):
                edit.picture = result.picture
                edit.theirs = result.measure
                if result.measure == nil { edit.problem = String(localized: "There is nothing visible there to take the color of.") }
            case .failure(let error):
                edit.picture = nil
                edit.problem = error.localizedDescription
            }
            // The layer itself may still be being measured, which then goes on from here.
            guard edit.own != nil else { return }
            edit.isMeasuring = false
            if edit.theirs == nil { showMatchColor() } else { updateMatchColor() }
        }
    }

    private func matchColorSource(_ reference: MatchColorEdit.Reference, for edit: MatchColorEdit) -> MatchColorPicture.Source? {
        switch reference {
        case .file(let url): return .file(url)
        case .project(let id): return edit.projects.first { $0.id == id }?.snapshot().map { .snapshot($0) }
        case .beneath, .layer:
            // As they were when the panel opened, without the match being tried.
            guard var before = document else { return nil }
            before.layers = edit.start.layers
            var showing: Set<UUID>
            if case .layer(let id) = reference {
                // The layer or folder alone, what is clipped to it with it, whether or not it is showing.
                showing = [id]
                var grew = true
                while grew {
                    grew = false
                    for layer in before.layers where !showing.contains(layer.id) && layer.isVisible {
                        if layer.parentID.map(showing.contains) == true || layer.maskSourceID.map(showing.contains) == true {
                            showing.insert(layer.id)
                            grew = true
                        }
                    }
                }
                let around = ancestorIDs(of: id, in: before.layers)
                for i in before.layers.indices {
                    let layer = before.layers[i]
                    before.layers[i].isVisible = around.contains(layer.id) || showing.contains(layer.id)
                }
            } else {
                showing = Set(LayerHierarchy.entries(before.layers.map(\.hierarchyRecord)).prefix { $0.layer.id != edit.layerID }.map { $0.layer.id })
                let around = ancestorIDs(of: edit.layerID, in: before.layers)
                for i in before.layers.indices where !showing.contains(before.layers[i].id) && !around.contains(before.layers[i].id) {
                    before.layers[i].isVisible = false
                }
            }
            return shownSnapshot(of: before.layers).map { .snapshot($0) }
        }
    }

    /// Makes the table anew with the panel's sliders, off the main thread, and shows it. A newer change supersedes one
    /// still being worked out.
    func updateMatchColor() {
        guard let edit = matchColorEdit, let own = edit.own, let theirs = edit.theirs else { return }
        guard edit.table == nil || edit.shown != edit.tuning else { showMatchColor(); return }
        edit.building += 1
        let building = edit.building, tuning = edit.tuning
        Task {
            let table = await Task.detached(priority: .userInitiated) { MatchColor.table(from: own, to: theirs, tuning: tuning) }.value
            guard matchColorEdit === edit, edit.building == building, edit.theirs == theirs else { return }
            edit.table = table
            edit.shown = tuning
            showMatchColor()
        }
    }

    /// The match as it stands, in its Color Lookup layer: straight above the layer it is for and clipped to it.
    private func showMatchColor() {
        guard let edit = matchColorEdit, var layers = document?.layers else { return }
        let index = layers.firstIndex { $0.id == edit.matchID }
        guard let table = edit.table, let reference = edit.reference else {
            // Nothing to show: the layers as they were.
            document?.layers = edit.start.layers
            activeLayerID = edit.start.activeLayerID
            edit.forgetMatch()
            return
        }
        var look = ColorLookSettings()
        look.look = ColorLook.importedID
        look.importedName = String((MatchColor.mark + edit.name(of: reference)).prefix(200))
        look.table = table
        look.amount = edit.amount
        look.skinProtection = 0
        var adjustment = LayerAdjustment(kind: .colorLookup)
        adjustment.colorLook = look
        if let index {
            layers[index].adjustment = adjustment
            layers[index].isVisible = edit.showsPreview
            document?.layers = layers
        } else if let base = layers.first(where: { $0.id == edit.layerID }), let at = layers.firstIndex(where: { $0.id == edit.layerID }),
                  let size = document?.size {
            var layer = ImageLayer(name: String(localized: "Match Color"), blankSize: size)
            layer.adjustment = adjustment
            layer.parentID = base.parentID
            layer.maskSourceID = base.id
            layer.isVisible = edit.showsPreview
            layers.insert(layer, at: at + 1)
            document?.layers = layers
            activeLayerID = layer.id
            edit.matchID = layer.id
        }
        brushRevision += 1
    }

    /// OK: the layer stays, with the sliders as they are now even if the last move of one is still being worked out.
    func commitMatchColor() {
        guard let edit = matchColorEdit, edit.canFinish, let own = edit.own, let theirs = edit.theirs else { return }
        if edit.shown != edit.tuning { edit.table = MatchColor.table(from: own, to: theirs, tuning: edit.tuning) ?? edit.table }
        edit.showsPreview = true
        showMatchColor()
        finishPanelEdit()
    }

    func cancelMatchColor() {
        guard let edit = matchColorEdit else { return }
        cancelPanelEdit(to: edit.start)
    }
}
