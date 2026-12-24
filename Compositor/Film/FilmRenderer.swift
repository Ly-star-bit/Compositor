import CoreGraphics
import Foundation

/// The engine bridge: the vendored engine (`ThirdParty/SpektraEngine`) with `SpektraData.bundle`, loaded when first
/// needed. It holds one source at a time; a session is opened for it on the first render and then only told what
/// changed, so a print-side change prints the same negative again.
actor FilmRenderer: FilmRendering {
    private var engine: FilmEngine?
    private var films: FilmCatalog?
    private var fields: [FilmEngine.Field]?
    private var formats: [FilmEdgeFormat]?
    private var cube: FilmCube?
    private var source: FilmPixels?
    /// The open frame, and the cut of the source it holds.
    private var frame: (session: FilmEngineSession, crop: FilmCrop, alpha: [UInt16]?)?
    /// How many frames have been opened, and changes sent to them: what a render cost, for the tests.
    private(set) var opens = 0
    private(set) var changes = 0

    func catalog() throws -> [FilmStock] {
        try surfacing { try loadedCatalog().stocks }
    }

    /// Every parameter the window may set. The defaults are what a render with no settings uses, for the open source
    /// where that matters (`auto_exposure`); a slide's `scan_film`, a black-and-white film's
    /// `grain_sublayers_active`, the neutral filter packs and the film edge's text follow the film and paper.
    func parameters() throws -> [FilmParameter] {
        try surfacing {
            let own = FilmRenderPlan.ownDefaults(isRAW: source?.isRAW ?? false)
            return try loadedFields().filter { !FilmRenderPlan.fixed.contains($0.name) }.map { field in
                let range = field.range.flatMap { $0.count == 2 ? $0[0] ... $0[1] : nil }
                return FilmParameter(name: field.name, defaultValue: own[field.name] ?? field.default, range: range,
                                     isInteger: field.type == "int", isPrintSide: field.layer == "print")
            }
        }
    }

    func filmEdgeFormats() throws -> [FilmEdgeFormat] {
        try surfacing { try loadedFormats() }
    }

    func open(_ source: FilmSource) throws -> CGSize {
        // The last one goes first: the two needn't be in memory at once.
        frame = nil
        self.source = nil
        return try surfacing {
            let pixels = switch source {
            case .picture(let image): try FilmPixels(picture: image)
            case .raw(let url): try FilmPixels(raw: url)
            }
            self.source = pixels
            return CGSize(width: pixels.width, height: pixels.height)
        }
    }

    func render(_ settings: FilmSettings, tier: FilmTier) throws -> CGImage {
        // Renders queue here; one whose caller has moved on isn't worth making.
        try Task.checkCancellation()
        return try surfacing {
            guard let source else { throw FilmError(message: String(localized: "Open a picture first.")) }
            let catalog = try loadedCatalog()
            let fields = try loadedFields()
            let defaults = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.default) })
            let plan = FilmRenderPlan(settings: settings, isRAW: source.isRAW, width: source.width, height: source.height,
                                      catalog: catalog, formats: try loadedFormats(), defaults: defaults,
                                      integers: Set(fields.filter { $0.type == "int" }.map(\.name)))
            do {
                return try render(plan, tier: tier, source: source, defaults: defaults)
            } catch {
                // A refused change can leave the session half changed; the next render opens a new one.
                frame = nil
                throw error
            }
        }
    }

    func close() {
        frame = nil
        source = nil
        cube = nil
        // Releasing the engine gives back its buffers, kernels and tables; loading it again takes a moment.
        engine?.trim()
        engine = nil
        FilmEngine.forget()
    }

    // MARK: - Rendering

    private func render(_ plan: FilmRenderPlan, tier: FilmTier, source: FilmPixels,
                        defaults: [String: FilmValue]) throws -> CGImage {
        if frame?.crop != plan.crop { frame = nil }
        if frame == nil {
            let engine = try loadedEngine()
            let cut = source.cropped(to: plan.crop)
            // The stocks are always named, and the rest only where it differs from the engine's defaults.
            let delta = plan.params.filter { name, value in
                name == "film_stock" || name == "print_stock" || defaults[name].map { !Self.same($0, value) } ?? true
            }
            let session = try FilmEngineSession(engine: engine, pixels: cut.rgb, width: cut.width, height: cut.height, delta: delta)
            opens += 1
            frame = (session, plan.crop, cut.alpha)
        }
        guard let frame else { throw FilmError(message: String(localized: "The film engine failed.")) }
        let session = frame.session
        // A second pass: opening and changing stocks both set the filter pack over what was asked for.
        for _ in 0 ..< 2 {
            let delta = plan.params.filter { name, value in session.params[name].map { !Self.same($0, value) } ?? true }
            if delta.isEmpty { break }
            try session.set(delta)
            changes += 1
        }

        if plan.isCineon, cube == nil { cube = try FilmCube(data: FilmCatalog.dataDirectory()) }
        // The film edge's canvas is opaque: the film is there where the picture isn't.
        let alpha = plan.hasFilmEdge ? nil : frame.alpha
        return try session.render(tier) { rows, width, height, stride in
            try FilmOutput.image(rows: rows, width: width, height: height, stride: stride,
                                 cube: plan.isCineon ? cube : nil,
                                 source: alpha.map { ($0, frame.crop.width, frame.crop.height) },
                                 geometry: FilmOutput.Geometry(plan.params))
        }
    }

    private static func same(_ a: FilmValue, _ b: FilmValue) -> Bool {
        if case .number(let x) = a, case .number(let y) = b { return abs(x - y) <= 1e-9 * max(1, abs(x), abs(y)) }
        return a == b
    }

    // MARK: - Loading

    private func loadedEngine() throws -> FilmEngine {
        if let engine { return engine }
        let loaded = try FilmEngine.shared()
        engine = loaded
        return loaded
    }

    private func loadedCatalog() throws -> FilmCatalog {
        if let films { return films }
        let loaded = try FilmCatalog(data: FilmCatalog.dataDirectory())
        films = loaded
        return loaded
    }

    private func loadedFields() throws -> [FilmEngine.Field] {
        if let fields { return fields }
        let loaded = try loadedEngine().schema()
        fields = loaded
        return loaded
    }

    private func loadedFormats() throws -> [FilmEdgeFormat] {
        if let formats { return formats }
        let loaded = try FilmEngine.formats()
        formats = loaded
        return loaded
    }

    /// Every failure leaves as a `FilmError`, and each call drains what it autoreleased.
    private func surfacing<T>(_ work: () throws -> T) throws -> T {
        do {
            return try autoreleasepool { try work() }
        } catch let error as FilmError {
            throw error
        } catch {
            throw FilmError(message: error.localizedDescription)
        }
    }
}
