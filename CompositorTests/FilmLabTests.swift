import CoreGraphics
import Foundation
import Testing
@testable import Compositor

/// A renderer that records what it's asked, and can hold a render until the test lets it go.
private actor FakeFilm: FilmRendering {
    struct Render {
        let settings: FilmSettings
        let tier: FilmTier
    }

    private(set) var renders: [Render] = []
    private(set) var opened: [CGSize] = []
    private(set) var closes = 0
    private var holds = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var failure: String?
    private var size = CGSize.zero

    func catalog() async throws -> [FilmStock] { Self.stocks }

    func parameters() async throws -> [FilmParameter] {
        func parameter(_ name: String, _ value: FilmValue, _ range: ClosedRange<Double>? = nil, integer: Bool = false) -> FilmParameter {
            FilmParameter(name: name, defaultValue: value, range: range, isInteger: integer, isPrintSide: false)
        }
        return [
            parameter("film_stock", .text("kodak_portra_400")), parameter("print_stock", .text("kodak_portra_endura")),
            parameter("scan_film", .bool(false)), parameter("grain_amount", .number(1), 0...2),
            parameter("overscan_frame_number", .number(0), 0...99, integer: true),
            parameter("overscan_active", .bool(false)), parameter("overscan_format", .text("135")),
            parameter("overscan_pair", .bool(false)), parameter("overscan_perforation", .text("none")),
            parameter("extended_dynamic_range", .bool(false)),
            parameter("date_imprint_active", .bool(false)), parameter("date_imprint_text", .text("")),
        ]
    }

    func filmEdgeFormats() async throws -> [FilmEdgeFormat] {
        [FilmEdgeFormat(name: "135", filmMM: 35, acrossMM: 24.3, alongMM: 36.25),
         FilmEdgeFormat(name: "135_half", filmMM: 35, acrossMM: 24, alongMM: 18),
         FilmEdgeFormat(name: "120_6x6", filmMM: 61, acrossMM: 56, alongMM: 56)]
    }

    func open(_ source: FilmSource) async throws -> CGSize {
        if case .picture(let image) = source { size = CGSize(width: image.width, height: image.height) }
        else { size = CGSize(width: 6000, height: 4000) }
        opened.append(size)
        return size
    }

    func render(_ settings: FilmSettings, tier: FilmTier) async throws -> CGImage {
        renders.append(Render(settings: settings, tier: tier))
        // What it was asked when it started, as a render reads its settings then.
        let failure = failure, width = renders.count
        if holds { await withCheckedContinuation { waiting.append($0) } }
        if let failure { throw FilmError(message: failure) }
        return Self.picture(width: width, height: 2)
    }

    func close() async { closes += 1 }

    func hold(_ on: Bool) {
        holds = on
        if !on { for continuation in waiting { continuation.resume() }; waiting.removeAll() }
    }
    func releaseOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
    var held: Int { waiting.count }
    func fail(_ message: String?) { failure = message }

    static func picture(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return context.makeImage()!
    }

    static let stocks: [FilmStock] = [
        FilmStock(id: "kodak_portra_400", name: "Kodak Portra 400", group: .colorNegative, isBlackAndWhite: false,
                  targetPrint: "kodak_portra_endura"),
        FilmStock(id: "untargeted", name: "Untargeted", group: .colorNegative, isBlackAndWhite: false, targetPrint: nil),
        FilmStock(id: "velvia", name: "Fujifilm Velvia 50", group: .slide, isBlackAndWhite: false, targetPrint: nil),
        FilmStock(id: "hp5", name: "Ilford HP5", group: .blackAndWhite, isBlackAndWhite: true, targetPrint: nil),
        FilmStock(id: "vision3", name: "Kodak Vision3", group: .cineNegative, isBlackAndWhite: false, targetPrint: nil),
        FilmStock(id: "kodak_portra_endura", name: "Portra Endura", group: .paper, isBlackAndWhite: false, targetPrint: nil),
        FilmStock(id: "ilford_multigrade_iv_rc", name: "Multigrade", group: .paper, isBlackAndWhite: true, targetPrint: nil),
        FilmStock(id: "kodak_2383", name: "Kodak 2383", group: .printFilm, isBlackAndWhite: false, targetPrint: nil),
    ]
}

/// A project as the window sees it.
@MainActor private final class FakeProject {
    var layers: [UUID: (name: String, pixels: CGImage)] = [:]
    var active: UUID?
    private(set) var added: [(image: CGImage, name: String, source: UUID?)] = []
    var refusal: String?

    @discardableResult
    func layer(_ name: String, width: Int = 60, height: Int = 40) -> UUID {
        let id = UUID()
        layers[id] = (name, FakeFilm.picture(width: width, height: height))
        active = id
        return id
    }

    var document: FilmLabDocument {
        FilmLabDocument(
            layerSource: { [self] in
                guard let active, let layer = layers[active] else { return nil }
                return FilmLayerSource(layerID: active, name: layer.name, image: layer.pixels)
            },
            activeLayerID: { [self] in active },
            pixels: { [self] in layers[$0]?.pixels },
            add: { [self] image, name, source in
                if let refusal { throw FilmError(message: refusal) }
                added.append((image, name, source?.layerID))
                layer(name, width: image.width, height: image.height)
            })
    }
}

@MainActor struct FilmLabTests {
    private func eventually(_ what: Comment, _ condition: () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record(what)
    }

    private func settled(_ model: FilmLabModel) async throws {
        try await eventually("the window never came to rest") { !model.isBusy }
    }

    /// A window on a fresh project with one layer, its first preview rendered.
    private func open(width: Int = 60, height: Int = 40) async throws -> (FilmLabModel, FakeFilm, FakeProject) {
        let film = FakeFilm(), project = FakeProject()
        project.layer("Photo", width: width, height: height)
        let model = FilmLabModel(renderer: film, document: project.document)
        model.refresh()
        try await settled(model)
        return (model, film, project)
    }

    private func stock(_ id: String) -> FilmStock { FakeFilm.stocks.first { $0.id == id }! }

    @Test func opensOnTheActiveLayerAndPreviews() async throws {
        let (model, film, _) = try await open()
        #expect(model.sourceName == "Photo")
        #expect(model.preview != nil && model.canAdd)
        #expect(await film.renders.map(\.tier) == [.preview])
        #expect(await film.opened == [CGSize(width: 60, height: 40)])
    }

    @Test func nothingToWorkOnRendersNothing() async throws {
        let film = FakeFilm()
        let model = FilmLabModel(renderer: film, document: FakeProject().document)
        model.refresh()
        model.set("grain_amount", to: .number(2))
        try await settled(model)
        #expect(model.source == nil && !model.canAdd)
        #expect(await film.renders.isEmpty)
    }

    /// Changes made while a render runs become one more render, of the last of them.
    @Test func oneRenderAtATimeAndTheNewestSettingsWin() async throws {
        let (model, film, _) = try await open()
        await film.hold(true)
        model.set("grain_amount", to: .number(0.2))
        try await eventually("no render started") { await film.held == 1 }
        for amount in [0.4, 0.6, 0.8, 1.4] { model.set("grain_amount", to: .number(amount)) }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await film.renders.count == 2)
        await film.hold(false)
        try await settled(model)
        let renders = await film.renders
        #expect(renders.count == 3)
        #expect(renders.last?.settings.number("grain_amount") == 1.4)
        #expect(model.preview?.width == 3)
    }

    @Test func quickTierWhileDraggingThenPreview() async throws {
        let (model, film, _) = try await open()
        model.beginDrag()
        model.set("grain_amount", to: .number(0.5))
        try await settled(model)
        model.endDrag()
        try await settled(model)
        #expect(await film.renders.map(\.tier) == [.preview, .live, .preview])
        // A press that moves nothing costs nothing.
        model.beginDrag()
        model.endDrag()
        try await settled(model)
        #expect(await film.renders.count == 3)
    }

    @Test func closingMidRenderDropsItAndClosesOnce() async throws {
        let (model, film, project) = try await open()
        let before = model.preview
        await film.hold(true)
        model.set("grain_amount", to: .number(0.5))
        try await eventually("no render started") { await film.held == 1 }
        model.close()
        model.close()
        model.set("grain_amount", to: .number(1.5))
        #expect(await film.closes == 0)
        await film.hold(false)
        try await eventually("the renderer was never closed") { await film.closes == 1 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await film.closes == 1)
        #expect(await film.renders.count == 2)
        #expect(model.preview === before)
        #expect(project.added.isEmpty)
    }

    @Test func closingWhileIdleClosesTheRenderer() async throws {
        let (model, film, _) = try await open()
        model.close()
        try await eventually("the renderer was never closed") { await film.closes == 1 }
    }

    @Test func closingWhileAddingAddsNothing() async throws {
        let (model, film, project) = try await open()
        await film.hold(true)
        model.addToDocument()
        try await eventually("no full render started") { await film.held == 1 }
        model.close()
        await film.hold(false)
        try await eventually("the renderer was never closed") { await film.closes == 1 }
        #expect(project.added.isEmpty)
    }

    @Test func aRenderOfAnEarlierSourceIsDropped() async throws {
        let (model, film, project) = try await open()
        await film.hold(true)
        model.set("grain_amount", to: .number(0.5))
        try await eventually("no render started") { await film.held == 1 }
        project.layer("Other", width: 80, height: 50)
        model.useActiveLayer()
        #expect(model.preview == nil && !model.canAdd)
        await film.releaseOne()
        try await eventually("the new source was never rendered") { await film.held == 1 }
        #expect(model.preview == nil)
        await film.hold(false)
        try await settled(model)
        #expect(await film.opened.last == CGSize(width: 80, height: 50))
        #expect(model.preview != nil && model.sourceName == "Other")
    }

    @Test func errorsShowAndTheWindowCarriesOn() async throws {
        let (model, film, _) = try await open()
        await film.fail("The film would not develop.")
        model.set("grain_amount", to: .number(0.5))
        try await settled(model)
        #expect(model.error == "The film would not develop.")
        await film.fail(nil)
        model.set("grain_amount", to: .number(0.6))
        try await settled(model)
        #expect(model.error == nil && model.preview != nil)
    }

    @Test func aFilmBringsItsPrintMaterial() async throws {
        let (model, _, _) = try await open()
        model.select(stock("hp5"))
        #expect(model.context.paperID == "ilford_multigrade_iv_rc" && !model.context.scansFilm)
        #expect(model.printMaterials(for: stock("hp5")).map(\.id) == ["ilford_multigrade_iv_rc"])
        model.select(stock("velvia"))
        #expect(model.context.scansFilm && model.settings.values["print_stock"] == nil)
        model.select(stock("vision3"))
        #expect(model.context.paperID == "kodak_2383" && !model.context.scansFilm)
        model.select(stock("untargeted"))
        #expect(model.context.paperID == FilmSettings.defaultPaper)
        model.select(stock("kodak_portra_400"))
        #expect(model.settings == FilmSettings())
    }

    /// Some defaults follow the film and the source, not the schema; a choice against one of them has to be said.
    @Test func aChoiceAgainstWhatFollowsFromTheFilmIsKept() async throws {
        let (model, _, _) = try await open()
        model.select(stock("velvia"))
        model.set("scan_film", to: .bool(false))
        #expect(model.settings.bool("scan_film") == false && !model.context.scansFilm)
        model.set("scan_film", to: .bool(true))
        #expect(model.settings.values["scan_film"] == nil)

        model.select(stock("hp5"))
        model.set("grain_sublayers_active", to: .bool(true))
        #expect(model.settings.bool("grain_sublayers_active") == true)

        // Kodak 2383 isn't what Portra names, so it's said; the paper it does name isn't.
        model.select(stock("kodak_portra_400"))
        model.set("print_stock", to: .text("kodak_2383"))
        #expect(model.settings.text("print_stock") == "kodak_2383")
        model.set("print_stock", to: .text("kodak_portra_endura"))
        #expect(model.settings.values["print_stock"] == nil)

        #expect(!model.context.on("auto_exposure"))
        model.openRAW(URL(fileURLWithPath: "/tmp/frame.nef"))
        #expect(model.context.on("auto_exposure"))
        model.set("auto_exposure", to: .bool(false))
        #expect(model.settings.bool("auto_exposure") == false)
        try await settled(model)
    }

    @Test func defaultsStayOutAndValuesStayInRange() async throws {
        let (model, _, _) = try await open()
        model.set("grain_amount", to: .number(7))
        #expect(model.settings.number("grain_amount") == 2)
        model.set("overscan_frame_number", to: .number(12.6))
        #expect(model.settings.number("overscan_frame_number") == 13)
        model.set("grain_amount", to: .number(1))
        model.set("overscan_frame_number", to: .number(0))
        #expect(model.settings.values.isEmpty)
        model.set("grain_amount", to: .number(0.5))
        model.select(stock("hp5"))
        model.reset()
        #expect(model.settings.values.isEmpty)
        try await settled(model)
    }

    @Test func whatTheGaugeCannotUseIsNotSent() async throws {
        let (model, film, _) = try await open()
        model.set("overscan_active", to: .bool(true))
        model.set("overscan_pair", to: .bool(true))
        model.set("overscan_perforation", to: .text("ks65"))
        try await settled(model)
        var sent = try #require(await film.renders.last?.settings)
        #expect(sent.values["overscan_pair"] == nil && sent.values["overscan_perforation"] == nil)
        // Still the person's: on the right gauge they count again.
        model.set("overscan_format", to: .text("135_half"))
        try await settled(model)
        sent = try #require(await film.renders.last?.settings)
        #expect(sent.bool("overscan_pair") == true && sent.values["overscan_perforation"] == nil)
        #expect(sent.number("grain_seed") == 1)
        model.set("overscan_format", to: .text("120_6x6"))
        try await settled(model)
        sent = try #require(await film.renders.last?.settings)
        #expect(sent.values["overscan_pair"] == nil && sent.text("overscan_perforation") == "ks65")
    }

    @Test func aDateBackStartsWithToday() async throws {
        let (model, _, _) = try await open()
        model.set("date_imprint_active", to: .bool(true))
        #expect(model.settings.text("date_imprint_text")?.hasPrefix("'") == true)
        let date = try #require(Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 3, day: 7)))
        #expect(FilmLabModel.dateText(for: date) == "'26  3  7")
        try await settled(model)
    }

    @Test func addingRendersEveryPixelAsOneLayer() async throws {
        let (model, film, project) = try await open()
        let original = try #require(project.active)
        model.addToDocument()
        #expect(model.isAdding && !model.canAdd)
        try await settled(model)
        #expect(await film.renders.last?.tier == .full)
        #expect(project.added.count == 1)
        #expect(project.added.first?.name == "Photo – Kodak Portra 400")
        #expect(project.added.first?.source == original)
        // The new layer is selected now: it isn't put forward to run through the film again.
        #expect(!model.offersActiveLayer && model.sourceName == "Photo")
        #expect(model.notice != nil && !model.isAdding && model.canAdd)
        model.show(project.document)
        #expect(model.sourceName == "Photo")
    }

    @Test func anAdditionTheProjectRefusesSaysSo() async throws {
        let (model, _, project) = try await open()
        project.refusal = "Finish the current edit."
        model.addToDocument()
        try await settled(model)
        #expect(model.error == "Finish the current edit." && !model.isAdding && project.added.isEmpty)
    }

    @Test func followsTheSourceLayerNotTheSelection() async throws {
        let (model, film, project) = try await open()
        let first = try #require(project.active)
        let second = project.layer("Other", width: 30, height: 20)
        model.refresh()
        #expect(model.sourceName == "Photo" && model.offersActiveLayer)
        // Painted on while selected: read again, the preview staying up meanwhile.
        project.active = first
        project.layers[first]?.pixels = FakeFilm.picture(width: 70, height: 40)
        model.refresh()
        #expect(model.preview != nil)
        try await settled(model)
        #expect(await film.opened.last == CGSize(width: 70, height: 40))
        // Deleted: the window moves to what is selected.
        project.layers[first] = nil
        project.active = second
        model.refresh()
        try await settled(model)
        #expect(model.sourceName == "Other")
        // The project closed: nothing to work on.
        project.layers = [:]
        project.active = nil
        model.refresh()
        #expect(model.source == nil && model.preview == nil && !model.canAdd)
    }

    @Test func aRawFileStaysUntilAnotherSourceIsChosen() async throws {
        let (model, film, project) = try await open()
        model.openRAW(URL(fileURLWithPath: "/tmp/frame.nef"))
        try await settled(model)
        #expect(model.sourceName == "frame.nef" && model.original == nil && model.offersActiveLayer)
        model.refresh()
        model.show(project.document)
        #expect(model.sourceName == "frame.nef")
        model.addToDocument()
        try await settled(model)
        #expect(project.added.first?.name == "frame – Kodak Portra 400" && project.added.first?.source == nil)
        #expect(await film.opened.last == CGSize(width: 6000, height: 4000))
    }

    @Test func sliderTracksRoundTrip() {
        let linear = FilmSlider(), log = FilmSlider(decimals: 1, logarithmic: true), curved = FilmSlider(curve: 2)
        #expect(linear.value(at: 0.5, in: -1...1) == 0)
        #expect(abs(log.value(at: log.fraction(of: 35, in: 3...300), in: 3...300) - 35) < 0.05)
        #expect(abs(curved.value(at: curved.fraction(of: 1, in: 0...30), in: 0...30) - 1) < 0.01)
        #expect(linear.value(at: 2, in: 0...4) == 4 && linear.value(at: -1, in: 0...4) == 0)
    }

    /// The window's view of a real project: its active layer, that layer's pixels, and nothing once the project's gone.
    @Test func readsAnEditorSession() throws {
        var session: EditorSession? = EditorSession()
        session?.createDocument(width: 4, height: 4)
        let picture = FakeFilm.picture(width: 4, height: 4)
        session?.insert(ImportedImage(image: picture, thumbnail: picture, name: "Photo"))
        let document = FilmLab.document(for: try #require(session))
        let id = try #require(document.activeLayerID())
        #expect(document.pixels(id) === picture)
        #expect(document.pixels(UUID()) == nil)
        session = nil
        #expect(document.activeLayerID() == nil && document.pixels(id) == nil && document.layerSource() == nil)
    }
}
