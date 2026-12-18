import AppKit
import Combine
import CoreGraphics

/// A portrait retouch written down: the Auto Portrait's settings, the makeup and the body reshape, each optional, so the
/// same look can be put on another photo, by hand, in a batch or from an AI app. Every field but the name may be missing:
/// what's missing keeps its default, so a recipe stays readable and short.
nonisolated struct PortraitRecipe: Codable, Equatable, Sendable {
    var version = 1
    var name: String
    var auto: AutoRecipe?
    var makeup: MakeupRecipe?
    var body: BodyRecipe?

    init(name: String, auto: AutoRecipe? = nil, makeup: MakeupRecipe? = nil, body: BodyRecipe? = nil) {
        self.name = name
        self.auto = auto
        self.makeup = makeup
        self.body = body
    }

    /// A recipe written by hand needn't carry a version, or anything but its name.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        name = try container.decode(String.self, forKey: .name)
        auto = try container.decodeIfPresent(AutoRecipe.self, forKey: .auto)
        makeup = try container.decodeIfPresent(MakeupRecipe.self, forKey: .makeup)
        body = try container.decodeIfPresent(BodyRecipe.self, forKey: .body)
    }

    var isEmpty: Bool { auto == nil && makeup == nil && (body?.adjustments.isNeutral ?? true) }

    /// What the recipe does, in a few words, for a list.
    var summary: String {
        var parts: [String] = []
        if body.map({ !$0.adjustments.isNeutral }) == true { parts.append(String(localized: "Body")) }
        if auto != nil { parts.append(String(localized: "Auto Portrait")) }
        if makeup != nil { parts.append(String(localized: "Makeup")) }
        return parts.joined(separator: " · ")
    }
}

nonisolated struct AutoRecipe: Codable, Equatable, Sendable {
    var strength: Double?
    var style: String?
    /// smoothing, tone, glow, eyes, teeth, lips, blemishes, brows, dimension.
    var parts: [String: Bool]?
    /// Each part's own amount, 0–100, by the part's name (`AutoPortraitPart`, as it is spelled in code).
    var amounts: [String: Double]?
    /// The curves' own settings, by name (see `AutoRecipe.tuningKeys`).
    var tuning: [String: Double]?

    static let partKeys: [(String, WritableKeyPath<AutoPortraitOptions, Bool>)] = [
        ("smoothing", \.smoothing), ("tone", \.tone), ("glow", \.glow), ("eyes", \.eyes), ("teeth", \.teeth), ("lips", \.lips),
        ("blemishes", \.blemishes), ("brows", \.brows), ("dimension", \.dimension), ("catchLight", \.catchLight), ("relight", \.relight),
        ("deShine", \.deShine), ("pores", \.pores), ("wrinkles", \.wrinkles), ("skinTone", \.skinTone)]
    /// Each setting's range, by name: the curves' levels run ±60, the relight's warmth ±100 and its direction 0–360 degrees.
    static func range(of key: String) -> ClosedRange<Double> {
        switch key {
        case "relightWarmth", "skinFair", "skinWarmth": -100...100
        case "relightAngle": 0...360
        case "catchLightLift": 0...100
        default: -60...60
        }
    }
    static let tuningKeys: [(String, WritableKeyPath<AutoPortraitOptions, Double>)] = [
        ("eyeWhitesLift", \.eyeWhitesLift), ("irisContrast", \.irisContrast), ("underEyeLift", \.underEyeLift),
        ("teethLift", \.teethLift), ("teethYellow", \.teethYellow), ("lipsContrast", \.lipsContrast), ("lipsRed", \.lipsRed),
        ("lipsDepth", \.lipsDepth), ("glowLift", \.glowLift), ("browDepth", \.browDepth), ("highlightLift", \.highlightLift),
        ("contourDepth", \.contourDepth), ("eyeVeins", \.eyeVeins), ("catchLightLift", \.catchLightLift), ("relightLift", \.relightLift),
        ("relightWarmth", \.relightWarmth), ("relightAngle", \.relightAngle), ("deShineDepth", \.deShineDepth), ("wrinkleLift", \.wrinkleLift),
        ("skinFair", \.skinFair), ("skinWarmth", \.skinWarmth)]

    init(strength: Double? = nil, style: String? = nil, parts: [String: Bool]? = nil, amounts: [String: Double]? = nil,
         tuning: [String: Double]? = nil) {
        self.strength = strength; self.style = style; self.parts = parts; self.amounts = amounts; self.tuning = tuning
    }

    /// Every setting of `options`, written out.
    init(_ options: AutoPortraitOptions) {
        strength = options.strength
        style = options.style.rawValue
        parts = Dictionary(uniqueKeysWithValues: Self.partKeys.map { ($0.0, options[keyPath: $0.1]) })
        amounts = Dictionary(uniqueKeysWithValues: options.amounts.map { ("\($0.key)", $0.value) })
        tuning = Dictionary(uniqueKeysWithValues: Self.tuningKeys.map { ($0.0, options[keyPath: $0.1]) })
    }

    /// The options this recipe describes: `base` with what it names changed, kept to each setting's range.
    func options(over base: AutoPortraitOptions = AutoPortraitOptions()) -> AutoPortraitOptions {
        var result = base
        if let strength, strength.isFinite { result.strength = min(100, max(0, strength)) }
        if let style, let value = AutoPortraitStyle(rawValue: style) { result.style = value }
        for (key, path) in Self.partKeys { if let value = parts?[key] { result[keyPath: path] = value } }
        for (key, value) in amounts ?? [:] where value.isFinite {
            if let part = AutoPortraitPart.allCases.first(where: { "\($0)" == key }) { result.amounts[part] = min(100, max(0, value)) }
        }
        for (key, path) in Self.tuningKeys { if let value = tuning?[key], value.isFinite {
            let range = Self.range(of: key)
            result[keyPath: path] = min(range.upperBound, max(range.lowerBound, value))
        } }
        return result
    }
}

nonisolated struct MakeupItemRecipe: Codable, Equatable, Sendable {
    var on: Bool?
    /// "#RRGGBB".
    var color: String?
    var amount: Double?
}

nonisolated struct MakeupRecipe: Codable, Equatable, Sendable {
    /// A look to start from (`MakeupLook`), by name; the items below change it.
    var look: String?
    var finish: String?
    var hairLift: Double?
    /// lipstick, blush, shadow, liner, brows, lenses, hair, aegyo.
    var items: [String: MakeupItemRecipe]?

    static let itemKeys: [(String, WritableKeyPath<MakeupOptions, MakeupItem>)] = [
        ("lipstick", \.lipstick), ("blush", \.blush), ("shadow", \.shadow), ("liner", \.liner), ("brows", \.brows),
        ("lenses", \.lenses), ("hair", \.hair), ("aegyo", \.aegyo)]

    init(look: String? = nil, finish: String? = nil, hairLift: Double? = nil, items: [String: MakeupItemRecipe]? = nil) {
        self.look = look; self.finish = finish; self.hairLift = hairLift; self.items = items
    }

    init(_ options: MakeupOptions) {
        finish = options.finish.rawValue
        hairLift = options.hairLift
        items = Dictionary(uniqueKeysWithValues: Self.itemKeys.map { key, path in
            let item = options[keyPath: path]
            return (key, MakeupItemRecipe(on: item.isOn, color: item.color.hex, amount: item.amount))
        })
    }

    func options() -> MakeupOptions {
        var result = look.flatMap(MakeupLook.init(rawValue:))?.options ?? MakeupOptions()
        if let finish, let value = LipFinish(rawValue: finish) { result.finish = value }
        if let hairLift, hairLift.isFinite { result.hairLift = min(60, max(0, hairLift)) }
        for (key, path) in Self.itemKeys {
            guard let given = items?[key] else { continue }
            if let on = given.on { result[keyPath: path].isOn = on }
            if let hex = given.color, let color = MakeupColor(hex: hex) { result[keyPath: path].color = color }
            if let amount = given.amount, amount.isFinite { result[keyPath: path].amount = min(100, max(0, amount)) }
        }
        return result
    }
}

nonisolated struct BodyRecipe: Codable, Equatable, Sendable {
    var waist: Double?, shoulders: Double?, arms: Double?, legs: Double?, legLength: Double?, headSize: Double?

    init(waist: Double? = nil, shoulders: Double? = nil, arms: Double? = nil, legs: Double? = nil, legLength: Double? = nil,
         headSize: Double? = nil) {
        self.waist = waist; self.shoulders = shoulders; self.arms = arms; self.legs = legs
        self.legLength = legLength; self.headSize = headSize
    }

    init(_ adjustments: BodyAdjustments) {
        self.init(waist: adjustments.waist, shoulders: adjustments.shoulders, arms: adjustments.arms, legs: adjustments.legs,
                  legLength: adjustments.legLength, headSize: adjustments.headSize)
    }

    var adjustments: BodyAdjustments {
        BodyAdjustments(waist: waist ?? 0, shoulders: shoulders ?? 0, arms: arms ?? 0, legs: legs ?? 0,
                        legLength: legLength ?? 0, headSize: headSize ?? 0).normalized
    }
}

extension MakeupColor {
    var hex: String {
        let c = clamped
        return String(format: "#%02X%02X%02X", Int((c.red * 255).rounded()), Int((c.green * 255).rounded()), Int((c.blue * 255).rounded()))
    }

    /// From "#RRGGBB" or "RRGGBB".
    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(Double((value >> 16) & 0xFF) / 255, Double((value >> 8) & 0xFF) / 255, Double(value & 0xFF) / 255)
    }
}

/// The recipes that come with the app.
nonisolated enum BuiltInRecipes {
    static var all: [PortraitRecipe] {
        [
            PortraitRecipe(name: String(localized: "Daily Natural"),
                           auto: AutoRecipe(strength: 55, style: AutoPortraitStyle.natural.rawValue)),
            PortraitRecipe(name: String(localized: "Fresh & Clean"),
                           auto: AutoRecipe(strength: 70, style: AutoPortraitStyle.refined.rawValue,
                                            parts: ["blemishes": true, "tone": true]),
                           makeup: MakeupRecipe(look: MakeupLook.nude.rawValue)),
            PortraitRecipe(name: String(localized: "Sweet Peach"),
                           auto: AutoRecipe(strength: 60, style: AutoPortraitStyle.natural.rawValue),
                           makeup: MakeupRecipe(look: MakeupLook.peach.rawValue)),
            PortraitRecipe(name: String(localized: "Studio Glam"),
                           auto: AutoRecipe(strength: 80, style: AutoPortraitStyle.glam.rawValue, parts: ["dimension": true, "brows": true]),
                           makeup: MakeupRecipe(look: MakeupLook.rose.rawValue)),
            PortraitRecipe(name: String(localized: "Slim & Tall"),
                           auto: AutoRecipe(strength: 55, style: AutoPortraitStyle.natural.rawValue),
                           body: BodyRecipe(waist: 30, arms: 20, legs: 20, legLength: 30, headSize: 20)),
        ]
    }
}

/// Recipes the person keeps, one JSON file each in the app's Application Support folder, so they can be read, shared and
/// sent to an AI app as they are.
@MainActor final class PortraitRecipeStore: ObservableObject {
    static let shared = PortraitRecipeStore()
    @Published private(set) var saved: [PortraitRecipe] = []

    private let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PortraitRecipes", isDirectory: true)
        reload()
    }

    /// The built-in ones, then the saved.
    var all: [PortraitRecipe] { BuiltInRecipes.all + saved }

    /// What a name is known by: without the space round it and in lower case, so "Wedding " and "wedding" are one recipe,
    /// wherever a name is looked up, refused or replaced.
    nonisolated static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// The saved recipes' files as last read. A name's file isn't always the one its letters spell: two names can spell the
    /// same file ("Look (A)" and "Look [A]"), and the second is numbered.
    private var files: [(url: URL, recipe: PortraitRecipe)] = []

    func recipe(named name: String) -> PortraitRecipe? {
        let wanted = Self.key(name)
        return all.first { Self.key($0.name) == wanted }
    }

    func isBuiltIn(_ recipe: PortraitRecipe) -> Bool { BuiltInRecipes.all.contains { Self.key($0.name) == Self.key(recipe.name) } }

    func reload() {
        let found = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        files = found.compactMap { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(PortraitRecipe.self, from: $0) }.map { (url, $0) }
        }
        // One recipe to a name: the first file that holds it.
        var seen = Set<String>()
        saved = files.filter { seen.insert(Self.key($0.recipe.name)).inserted }.map(\.recipe)
    }

    enum StoreError: LocalizedError {
        case emptyName, builtInName, emptyRecipe, unreadable
        var errorDescription: String? {
            switch self {
            case .emptyName: String(localized: "Give the recipe a name.")
            case .builtInName: String(localized: "That name belongs to a built-in recipe. Choose another.")
            case .emptyRecipe: String(localized: "The recipe does nothing: turn something on first.")
            case .unreadable: String(localized: "That file isn’t a portrait recipe.")
            }
        }
    }

    /// A file name for `name`: its letters and digits, the rest dashes.
    nonisolated static func fileName(_ name: String) -> String {
        let cleaned = name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == " " ? Character($0) : "-" }
        let text = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        return (text.isEmpty ? "recipe" : String(text.prefix(80))) + ".json"
    }

    /// Keeps `recipe`, replacing a saved one of the same name.
    func save(_ recipe: PortraitRecipe) throws {
        var recipe = recipe
        recipe.name = recipe.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recipe.name.isEmpty else { throw StoreError.emptyName }
        guard !isBuiltIn(recipe) else { throw StoreError.builtInName }
        guard !recipe.isEmpty else { throw StoreError.emptyRecipe }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        reload()
        // The file this name already has, or a new one that nothing is in: another name's recipe is never written over.
        var url = files.first { Self.key($0.recipe.name) == Self.key(recipe.name) }?.url
        if url == nil {
            let stem = String(Self.fileName(recipe.name).dropLast(5))
            var candidate = folder.appendingPathComponent(stem + ".json"), number = 2
            while FileManager.default.fileExists(atPath: candidate.path) {
                candidate = folder.appendingPathComponent("\(stem)-\(number).json")
                number += 1
            }
            url = candidate
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let url { try encoder.encode(recipe).write(to: url, options: .atomic) }
        reload()
    }

    func delete(_ recipe: PortraitRecipe) {
        for file in files where Self.key(file.recipe.name) == Self.key(recipe.name) { try? FileManager.default.removeItem(at: file.url) }
        reload()
    }

    /// Writes `recipe` to `url`, anywhere the person chose.
    func export(_ recipe: PortraitRecipe, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(recipe).write(to: url, options: .atomic)
    }

    /// Reads a recipe from `url` and keeps it.
    @discardableResult
    func importRecipe(from url: URL) throws -> PortraitRecipe {
        guard let data = try? Data(contentsOf: url), data.count < 256 * 1024,
              let recipe = try? JSONDecoder().decode(PortraitRecipe.self, from: data) else { throw StoreError.unreadable }
        try save(recipe)
        // As it was kept: its name without the space round it.
        return self.recipe(named: recipe.name) ?? recipe
    }
}

extension EditorSession {
    /// Body Liquify with `adjustments` on the photo's layer, with no panel: as the filter's OK would, one undo step.
    /// False, with `brushError` set, when there's no photo or no body.
    @discardableResult
    func applyBodyLiquify(_ adjustments: BodyAdjustments) async -> Bool {
        guard canBuildPortraitRetouch, let photo = retouchPhotoLayer else {
            brushError = String(localized: "Body Liquify works from the photo’s layer. Select it and try again.")
            return false
        }
        if activeLayerID != photo.id { selectLayers([photo.id], primary: photo.id) }
        isMaskSelected = false
        brushError = nil
        beginFilter(.bodyLiquify)
        guard let edit = filterEdit, edit.kind == .bodyLiquify else {
            if brushError == nil { brushError = String(localized: "Body Liquify couldn’t start. Finish what’s in progress and try again.") }
            return false
        }
        var settings = edit.settings
        settings.bodyLiquify = adjustments
        updateFilter(settings, preview: false)
        await commitFilter()
        return brushError == nil
    }

    /// A recipe on the photo: the body reshaped first (it moves pixels, which would leave the masks behind), then the Auto
    /// Portrait, then the makeup. Stops at the first part that can't be done, with `brushError` saying why.
    ///
    /// A recipe that can't be finished leaves the photo as it found it: what it had done is undone. And the body isn't
    /// reshaped twice: applied again to the pixels its reshape made (Apply clicked twice, a recipe tried again), that part is
    /// skipped, as the Auto Portrait and the makeup replace their own folders rather than stack.
    @discardableResult
    func applyPortraitRecipe(_ recipe: PortraitRecipe) async -> Bool {
        brushError = nil
        let body = recipe.body?.adjustments ?? BodyAdjustments()
        var steps = 0
        /// One more undo step, when the part just done made one.
        func count(since revision: UUID) { if history.currentRevision != revision { steps += 1 } }
        func fail() -> Bool {
            let problem = brushError
            for _ in 0..<steps where history.canUndo { undo() }
            brushError = problem
            return false
        }
        if !body.isNeutral {
            let current = retouchPhotoLayer?.asset?.image
            let alreadyDone = current != nil && BodyReshapeMemory.result === current && BodyReshapeMemory.adjustments == body
            if !alreadyDone {
                // The rest needs a face: looked for before the body is moved, not found out after.
                if recipe.auto != nil || recipe.makeup != nil, let image = current {
                    isProjectBusy = true
                    let found = await Task.detached(priority: .userInitiated) { !((try? FaceDetection.faces(in: image)) ?? []).isEmpty }.value
                    isProjectBusy = false
                    guard found else {
                        brushError = String(localized: "No face found in the photo. This recipe retouches a face, so nothing was changed.")
                        return false
                    }
                }
                let revision = history.currentRevision
                guard await applyBodyLiquify(body) else { return fail() }
                count(since: revision)
                BodyReshapeMemory.result = retouchPhotoLayer?.asset?.image
                BodyReshapeMemory.adjustments = body
            }
        }
        if let auto = recipe.auto {
            let revision = history.currentRevision
            guard await buildAutoPortrait(auto.options()) else { return fail() }
            count(since: revision)
        }
        if let makeup = recipe.makeup {
            let revision = history.currentRevision
            guard await buildMakeup(makeup.options()) else { return fail() }
            count(since: revision)
        }
        return true
    }
}

/// A recipe's body reshape as last applied: the pixels it made and the settings it made them with, so applying the same
/// recipe to those pixels again doesn't reshape the body a second time. Held weakly: once the photo's pixels change (an
/// undo, another edit), there is nothing to remember.
@MainActor private enum BodyReshapeMemory {
    static weak var result: CGImage?
    static var adjustments: BodyAdjustments?
}

/// A recipe on a lot of photos: each opened in a tab of its own, retouched, written to a folder as a new file and closed.
/// The originals are never touched.
@MainActor final class PortraitBatch: ObservableObject {
    enum Format: String, CaseIterable { case jpeg = "JPEG", png = "PNG" }

    @Published private(set) var isRunning = false
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var current = ""
    /// Files that didn't come out, each with why.
    @Published private(set) var failures: [String] = []
    /// What looking at the photos found that the person may want to know (shut eyes, soft focus, blown light), photo by photo.
    /// Only said: every photo is still retouched.
    @Published private(set) var notes: [String] = []
    private var cancelled = false

    func cancel() { cancelled = true }

    /// A name in `folder` for `base`'s retouched copy that nothing has yet.
    nonisolated static func destination(for base: String, in folder: URL, format: Format, taken: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        let suffix = format == .jpeg ? "jpg" : "png"
        var url = folder.appendingPathComponent("\(base)-retouched.\(suffix)")
        var number = 2
        while taken(url) {
            url = folder.appendingPathComponent("\(base)-retouched-\(number).\(suffix)")
            number += 1
        }
        return url
    }

    func run(files: [URL], recipe: PortraitRecipe, into folder: URL, format: Format, quality: Double = 0.92,
             workspace: ProjectWorkspace) async {
        guard !isRunning, workspace.canSwitch, !files.isEmpty else { return }
        isRunning = true; cancelled = false
        done = 0; total = files.count; failures = []; notes = []
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() }; isRunning = false; current = "" }
        let returnTo = workspace.selectedID
        for file in files {
            if cancelled { break }
            current = file.lastPathComponent
            do { try await retouch(file, recipe: recipe, into: folder, format: format, quality: quality, workspace: workspace) }
            catch { failures.append("\(file.lastPathComponent): \(error.localizedDescription)") }
            done += 1
        }
        if workspace.tabs.contains(where: { $0.id == returnTo }) { workspace.select(returnTo) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private func retouch(_ file: URL, recipe: PortraitRecipe, into folder: URL, format: Format, quality: Double,
                         workspace: ProjectWorkspace) async throws {
        let tab = workspace.addTab(reuseEmpty: false)
        defer { workspace.removeTab(tab.id) }
        let session = tab.session
        // A RAW file is developed as shot, with no Develop sheet to wait on; a Photoshop file's conversion sheet can't be
        // answered in a batch, so it isn't opened.
        if RawImporter.matches(file) {
            if let problem = await session.importRaw(file, overrides: { $0 }) { throw Failure(problem) }
        } else if PSDReader.matches(file) {
            throw Failure(String(localized: "Photoshop files can’t be retouched in a batch. Open it and use the panel instead."))
        } else {
            await session.importImages([file])
        }
        guard session.document != nil else { throw Failure(session.importError ?? String(localized: "Couldn’t open the picture.")) }
        if let image = session.retouchPhotoLayer?.asset?.image {
            let report = await Task.detached(priority: .utility) {
                PhotoCheck.inspect(image, faces: (try? FaceDetection.faces(in: image)) ?? [])
            }.value
            if !report.notes.isEmpty { notes.append("\(file.lastPathComponent): " + report.notes.joined(separator: " ")) }
        }
        guard await session.applyPortraitRecipe(recipe) else { throw Failure(session.brushError ?? String(localized: "The recipe couldn’t be applied.")) }
        guard let snapshot = session.projectSnapshot() else { throw Failure(String(localized: "Couldn’t read the retouched picture.")) }
        let target = Self.destination(for: file.deletingPathExtension().lastPathComponent, in: folder, format: format)
        switch format {
        case .png:
            try await ImageExporter.shared.exportPNG(snapshot, to: target)
        case .jpeg:
            let raster = try await ImageExporter.shared.render(snapshot)
            let result = try await ImageExporter.shared.jpeg(raster, options: JPEGOptions(quality: quality))
            try result.data.write(to: target, options: .withoutOverwriting)
        }
    }
}
