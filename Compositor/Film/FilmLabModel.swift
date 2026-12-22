import CoreGraphics
import Foundation
import Observation

/// What the Film Simulation window needs of a document: an `EditorSession` in the app, a stand-in in tests.
struct FilmLabDocument {
    /// The active layer as a render reads it.
    var layerSource: () -> FilmLayerSource? = { nil }
    var activeLayerID: () -> UUID? = { nil }
    /// A layer's stored pixels, another object once they're painted or replaced; nil once the layer is gone.
    var pixels: (UUID) -> CGImage? = { _ in nil }
    var add: (CGImage, String, FilmLayerSource?) throws -> Void = { _, _, _ in }
}

/// The Film Simulation window's state: what it renders from, the settings, and the one render at a time.
@MainActor @Observable
final class FilmLabModel {
    enum Source {
        case layer(FilmLayerSource)
        case raw(URL)

        var layer: FilmLayerSource? { if case .layer(let layer) = self { layer } else { nil } }
        var name: String {
            switch self {
            case .layer(let layer): layer.name
            case .raw(let url): url.lastPathComponent
            }
        }
        var baseName: String {
            switch self {
            case .layer(let layer): layer.name
            case .raw(let url): url.deletingPathExtension().lastPathComponent
            }
        }
        var filmSource: FilmSource {
            switch self {
            case .layer(let layer): .picture(layer.image)
            case .raw(let url): .raw(url)
            }
        }
    }

    private(set) var settings: FilmSettings
    private(set) var stocks: [FilmStock] = []
    private(set) var parameters: [String: FilmParameter] = [:]
    private(set) var edgeFormats: [FilmEdgeFormat] = []
    private(set) var source: Source?
    private(set) var preview: CGImage?
    /// Reading, rendering or adding.
    private(set) var isBusy = false
    private(set) var isAdding = false
    private(set) var error: String?
    /// The film data couldn't be read, so there's nothing to pick from.
    private(set) var loadError: String?
    /// What was last added, until the settings move on.
    private(set) var notice: String?

    private var document: FilmLabDocument
    /// Layers this window added: it doesn't offer to run them through the film again.
    private var ownLayers: Set<UUID> = []
    /// The source layer's pixels as they were read.
    @ObservationIgnored private var sourcePixels: CGImage?

    @ObservationIgnored private let renderer: any FilmRendering
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var pump: Task<Void, Never>?
    /// The tier still owed a render; the settings are read when it starts, so the newest win.
    @ObservationIgnored private var pending: FilmTier?
    @ObservationIgnored private var addition: Addition?
    /// Counts the sources; `opened` is the one the renderer holds.
    private var generation = 0
    private var opened = -1
    @ObservationIgnored private var isDragging = false
    @ObservationIgnored private var changedWhileDragging = false
    private(set) var isClosed = false

    private struct Addition {
        let settings: FilmSettings
        let layer: FilmLayerSource?
        let name: String
        let generation: Int
    }

    init(renderer: any FilmRendering, document: FilmLabDocument, settings: FilmSettings = FilmSettings()) {
        self.renderer = renderer
        self.document = document
        self.settings = settings
        loading = Task { [weak self] in await self?.load() }
    }

    private func load() async {
        do {
            stocks = try await renderer.catalog()
            parameters = Dictionary(try await renderer.parameters().map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            edgeFormats = try await renderer.filmEdgeFormats()
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: - The source

    var sourceName: String? { source?.name }
    /// The layer as it was, for comparing; a RAW file has no developed original to show.
    var original: CGImage? { source?.layer?.image }
    /// Whether another layer is selected than the one being worked on.
    var offersActiveLayer: Bool {
        guard let id = document.activeLayerID(), !ownLayers.contains(id) else { return false }
        return source?.layer?.layerID != id
    }
    var activeLayerID: UUID? { document.activeLayerID() }
    var canAdd: Bool { !isClosed && !isAdding && source != nil && preview != nil && opened == generation }

    /// The window shown again from the menu, perhaps over another document: the selected layer is what's wanted.
    func show(_ document: FilmLabDocument) {
        self.document = document
        if case .raw = source { return }
        if let active = document.activeLayerID(), !ownLayers.contains(active), let layer = document.layerSource() {
            if source?.layer?.layerID != layer.layerID || document.pixels(layer.layerID) !== sourcePixels {
                use(.layer(layer))
            }
        } else {
            refresh()
        }
    }

    /// Catches up with the document: the layer painted on since it was read, or gone. Selecting another layer doesn't
    /// move the window off the one it has; `useActiveLayer` does.
    func refresh() {
        guard !isClosed else { return }
        switch source {
        case .raw:
            return
        case .layer(let layer):
            guard let now = document.pixels(layer.layerID) else {
                use(document.layerSource().map(Source.layer))
                return
            }
            if now !== sourcePixels, document.activeLayerID() == layer.layerID, let fresh = document.layerSource() {
                use(.layer(fresh), keepingPreview: true)
            }
        case nil:
            if let layer = document.layerSource() { use(.layer(layer)) }
        }
    }

    func useActiveLayer() {
        guard let layer = document.layerSource() else {
            error = String(localized: "The selected layer has no still picture to put on film.")
            return
        }
        use(.layer(layer))
    }

    func openRAW(_ url: URL) { use(.raw(url)) }

    private func use(_ new: Source?, keepingPreview: Bool = false) {
        guard !isClosed else { return }
        generation += 1
        source = new
        sourcePixels = new?.layer.flatMap { document.pixels($0.layerID) }
        if !keepingPreview { preview = nil }
        error = nil
        notice = nil
        pending = nil
        if new != nil { schedule(.preview) }
    }

    // MARK: - The settings

    var context: FilmContext { context(for: settings) }

    private func context(for settings: FilmSettings) -> FilmContext {
        var context = FilmContext(settings: settings, parameters: parameters,
                                  film: stocks.first { $0.id == settings.film })
        if case .raw = source { context.isRAW = true }
        context.paper = stocks.first { $0.id == context.paperID }
        return context
    }

    /// Sets one parameter; nil, or the engine's own default, takes it out of the settings.
    func set(_ name: String, to value: FilmValue?) {
        var next = settings
        write(name, value, into: &next)
        // A date back with nothing to print prints nothing: start with today's.
        if name == "date_imprint_active", value == .bool(true), next.text("date_imprint_text") == nil {
            next.values["date_imprint_text"] = .text(Self.dateText(for: .now))
        }
        commit(next)
    }

    /// Picks a film, and with it the print material it's meant for; a slide is scanned as it is.
    func select(_ stock: FilmStock) {
        var next = settings
        write("film_stock", .text(stock.id), into: &next)
        write("print_stock", matchingPaper(for: stock).map { .text($0) }, into: &next)
        write("scan_film", nil, into: &next)
        commit(next)
    }

    /// The print materials `film` can be printed on: black and white on black-and-white paper.
    func printMaterials(for film: FilmStock?) -> [FilmStock] {
        stocks.filter { $0.isPrintMaterial && $0.isBlackAndWhite == (film?.isBlackAndWhite ?? false) }
    }

    private func matchingPaper(for stock: FilmStock) -> String? {
        guard stock.group != .slide else { return nil }
        let papers = printMaterials(for: stock).map(\.id)
        if let target = stock.targetPrint, papers.contains(target) { return target }
        let usual = stock.isBlackAndWhite ? "ilford_multigrade_iv_rc"
            : stock.group == .cineNegative ? "kodak_2383" : FilmSettings.defaultPaper
        return papers.contains(usual) ? usual : papers.first
    }

    /// Takes the named parameters back to the engine's defaults.
    func reset(_ names: [String]) {
        var next = settings
        for name in names { next.values[name] = nil }
        commit(next)
    }

    func reset() { commit(FilmSettings()) }

    /// A slider held: renders are the quick tier until it's let go.
    func beginDrag() {
        isDragging = true
        changedWhileDragging = false
    }

    func endDrag() {
        isDragging = false
        if changedWhileDragging { schedule(.preview) }
        changedWhileDragging = false
    }

    private func write(_ name: String, _ value: FilmValue?, into settings: inout FilmSettings) {
        guard var value else {
            settings.values[name] = nil
            return
        }
        if let parameter = parameters[name], case .number(var number) = value {
            if parameter.isInteger { number.round() }
            if let range = parameter.range { number = min(range.upperBound, max(range.lowerBound, number)) }
            value = .number(number)
        }
        settings.values[name] = value == context(for: settings).defaultValue(name) ? nil : value
    }

    private func commit(_ next: FilmSettings) {
        guard next != settings else { return }
        settings = next
        notice = nil
        if isDragging { changedWhileDragging = true }
        schedule(isDragging ? .live : .preview)
    }

    /// The settings as the renderer gets them: with one draw of the grain, so the print added is the print looked at,
    /// and without what the engine refuses on the current gauge (which stays in `settings` for when it applies again).
    var renderSettings: FilmSettings {
        var result = settings
        if result.values["grain_seed"] == nil { result.values["grain_seed"] = .number(1) }
        let context = context
        if !context.isPair { result.values["overscan_pair"] = nil }
        if !context.is120 { result.values["overscan_perforation"] = nil }
        return result
    }

    /// The date as a camera's date back prints it: '26 12 21.
    nonisolated static func dateText(for date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "'%02d %2d %2d", (parts.year ?? 0) % 100, parts.month ?? 1, parts.day ?? 1)
    }

    // MARK: - Rendering

    /// Renders every pixel with the settings as they are now, and puts the result in the document.
    func addToDocument() {
        guard canAdd, let source else { return }
        let film = context.film?.name ?? settings.film
        addition = Addition(settings: renderSettings, layer: source.layer, name: "\(source.baseName) – \(film)",
                            generation: generation)
        isAdding = true
        notice = nil
        startPump()
    }

    private func schedule(_ tier: FilmTier) {
        guard !isClosed, source != nil else { return }
        pending = tier
        startPump()
    }

    private func startPump() {
        guard pump == nil, !isClosed else { return }
        isBusy = true
        pump = Task { await run() }
    }

    /// One thing at a time: the addition asked for, the source to read, the newest settings to show.
    private func run() async {
        await loading?.value
        while !isClosed {
            if let request = addition {
                addition = nil
                // The renderer may have moved on to another source before it could start.
                if request.generation == opened { await add(request) } else { isAdding = false }
            } else if pending == nil {
                break
            } else if opened != generation {
                await openSource()
            } else if let tier = pending {
                pending = nil
                await render(tier)
            }
        }
        pump = nil
        isBusy = false
        if isClosed { await renderer.close() }
    }

    private func openSource() async {
        guard let source else {
            pending = nil
            return
        }
        let generation = generation
        do {
            _ = try await renderer.open(source.filmSource)
            guard generation == self.generation else { return }
            opened = generation
        } catch {
            guard generation == self.generation else { return }
            pending = nil
            preview = nil
            self.error = error.localizedDescription
        }
    }

    private func render(_ tier: FilmTier) async {
        let generation = generation
        do {
            let image = try await renderer.render(renderSettings, tier: tier)
            guard generation == self.generation, !isClosed else { return }
            preview = image
            error = nil
        } catch {
            guard generation == self.generation, !isClosed else { return }
            self.error = error.localizedDescription
        }
    }

    private func add(_ request: Addition) async {
        defer { isAdding = false }
        do {
            let image = try await renderer.render(request.settings, tier: .full)
            guard !isClosed else { return }
            try document.add(image, request.name, request.layer)
            if let id = document.activeLayerID() { ownLayers.insert(id) }
            notice = String(localized: "Added the layer “\(request.name)”.")
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Lets the renderer go, at once or when what it's doing is done. Nothing is added after this.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        pending = nil
        addition = nil
        if pump == nil { pump = Task { await renderer.close() } }
    }
}
