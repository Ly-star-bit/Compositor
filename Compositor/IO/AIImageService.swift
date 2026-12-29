import CoreGraphics
import Foundation
import ImageIO
import Observation
import Security
import UniformTypeIdentifiers

/// One of the panel's jobs.
nonisolated enum AIImageTask: String, CaseIterable, Codable, Sendable {
    case remove = "Remove Objects", fill = "Generative Fill", background = "Replace Background", expand = "Expand"
    /// Expand by the name Photoshop gives it, apart from Select › Expand, which means something else.
    var title: String { self == .expand ? String(localized: "Generative Expand") : rawValue.localized }
}

/// The services the panel can send a job to, each spoken to in its own API (see `AIImageService`).
nonisolated enum AIProviderKind: String, CaseIterable, Codable, Sendable {
    case openAI = "OpenAI-Compatible", gemini = "Google Gemini", comfyUI = "ComfyUI",
         stability = "Stability AI", replicate = "Replicate", fal = "fal"
    var title: String { rawValue.localized }

    var defaultBaseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta"
        case .comfyUI: "http://127.0.0.1:8188"
        case .stability: "https://stability.comfy.org"
        case .replicate: "https://api.replicate.com/v1"
        case .fal: "https://fal.run"
        }
    }

    /// Empty for ComfyUI, whose workflows choose their own models, and Stability, which has an endpoint for each task.
    var defaultModel: String {
        switch self {
        case .openAI: "gpt-image-2.6-sunburst"
        case .gemini: "gemini-2.5-flash-image"
        case .comfyUI, .stability: ""
        case .replicate: "black-forest-labs/flux-fill-pro"
        case .fal: "fal-ai/flux-pro/v1/fill"
        }
    }

    /// Why nothing can be sent to Stability's image editing at `baseURL` with `key`, or nil. Stability retired it at its
    /// own address on December 10, 2026; Comfy serves the same paths at another, with keys of its own, so a Stability key
    /// saved here isn't sent there.
    static func stabilityRefusal(baseURL: String, key: String?) -> String? {
        switch URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host()?.lowercased() {
        case "api.stability.ai":
            String(localized: "Stability AI retired image editing at this address on December 10, 2026. Comfy offers it at stability.comfy.org with a Comfy API key: change the address and the key in Settings › AI.")
        case "stability.comfy.org" where key?.hasPrefix("sk-") == true:
            String(localized: "That is a Stability AI key, and stability.comfy.org takes Comfy’s own. Get one at platform.comfy.org and save it in Settings › AI.")
        default: nil
        }
    }

    /// A ComfyUI server usually takes no key, though one behind an authenticating proxy can be given one.
    var needsAPIKey: Bool { self != .comfyUI }
}

nonisolated struct AIProviderConfig: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var kind: AIProviderKind
    /// Shown in the panel's picker.
    var name: String
    var baseURL: String
    var model: String
    /// ComfyUI only: an API-format workflow JSON per task (key: `AIImageTask.rawValue`), with the placeholders
    /// `ComfyWorkflow` fills in.
    var workflows: [String: String] = [:]

    init(kind: AIProviderKind) {
        self.kind = kind
        name = kind.title
        baseURL = kind.defaultBaseURL
        model = kind.defaultModel
    }
}

/// The largest picture a service is sent, in pixels: its longest side and its area.
nonisolated struct AIImageLimit: Sendable, Equatable {
    var side: CGFloat
    var pixels: CGFloat = .infinity
    /// What every service takes, and what's sent unless larger pictures are asked for.
    static let standard = AIImageLimit(side: 1536)
}

/// The area to work on, already cut out and sized by the app. `image` and `mask` are the same size (within the
/// `AIImageLimit` it was cut for); the mask is 8-bit gray, white where the pixels are to change (remove/fill/background: the selection; expand: the new
/// border). For `.expand`, `expansion` gives the border widths in `image`'s pixels (the image there holds the
/// original in the middle and its edge pixels smeared outward in the border).
nonisolated struct AIImageRequest: Sendable {
    var task: AIImageTask
    var image: CGImage
    var mask: CGImage
    /// The person's text; may be empty for `.remove` and `.expand`.
    var prompt: String
    /// Candidates wanted, 1...4.
    var count: Int
    var expansion: AIEdges?
}

nonisolated struct AIEdges: Sendable, Equatable { var top: Int; var left: Int; var bottom: Int; var right: Int }

nonisolated struct AIImageError: LocalizedError, Sendable { var errorDescription: String? }

nonisolated extension AIImageError {
    init(_ message: String) { self.init(errorDescription: message) }
}

/// API keys live in the login keychain (kSecClassGenericPassword, service "Compositor AI", account = config id), not
/// in the defaults with the rest of a provider's settings.
nonisolated enum AIKeychain {
    private static let service = "Compositor AI"

    static func key(for id: UUID) -> String? {
        var query = item(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }

    /// Nil or "" deletes. A key pasted with a stray space or line break around it is saved without them.
    static func setKey(_ key: String?, for id: UUID) {
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else {
            SecItemDelete(item(id) as CFDictionary)
            return
        }
        let data = Data(key.utf8)
        if SecItemUpdate(item(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var added = item(id)
            added[kSecValueData as String] = data
            added[kSecAttrLabel as String] = service
            SecItemAdd(added as CFDictionary, nil)
        }
    }

    private static func item(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: id.uuidString]
    }
}

/// The configured providers and which one the panel uses, kept in UserDefaults ("ai.providers" JSON, "ai.selected").
@MainActor @Observable final class AIProviderStore {
    static let shared = AIProviderStore()
    private(set) var providers: [AIProviderConfig] = []
    var selectedID: UUID? {
        didSet { defaults.set(selectedID?.uuidString, forKey: Self.selectedKey) }
    }
    /// The chosen provider, or the first when none is chosen (or the chosen one has gone).
    var selected: AIProviderConfig? { providers.first { $0.id == selectedID } ?? providers.first }
    /// Whether a large area goes to a service that makes use of it at its own size, which can cost more: off to start.
    var sendsLargeImages: Bool {
        didSet { defaults.set(sendsLargeImages, forKey: Self.largeKey) }
    }
    /// Whether what's filled or removed is matched to the color and grain around it.
    var matchesResults: Bool {
        didSet { defaults.set(matchesResults, forKey: Self.matchKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults
    private static let providersKey = "ai.providers"
    private static let selectedKey = "ai.selected"
    private static let largeKey = "ai.large"
    private static let matchKey = "ai.match"

    /// `defaults` is the app's own everywhere but tests, which use a throwaway suite.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sendsLargeImages = defaults.bool(forKey: Self.largeKey)
        matchesResults = defaults.object(forKey: Self.matchKey) as? Bool ?? true
        if let data = defaults.data(forKey: Self.providersKey),
           let saved = try? JSONDecoder().decode([AIProviderConfig].self, from: data) { providers = saved }
        // OpenAI shut down the model that was the default. A service at another address may still have it.
        var replaced = false
        for index in providers.indices where providers[index].kind == .openAI && providers[index].model == "gpt-image-1"
            && URL(string: providers[index].baseURL)?.host()?.lowercased() == "api.openai.com" {
            providers[index].model = AIProviderKind.openAI.defaultModel
            replaced = true
        }
        if replaced { save() }
        // A choice that's gone, or none, becomes the first, so the panel's picker shows the one that's used.
        let saved = defaults.string(forKey: Self.selectedKey).flatMap(UUID.init(uuidString:))
        selectedID = providers.contains { $0.id == saved } ? saved : providers.first?.id
    }

    /// A new provider with `kind`'s defaults, chosen so Settings shows it to fill in. A second of a kind is numbered,
    /// so the panel's picker can tell them apart.
    func add(_ kind: AIProviderKind) -> AIProviderConfig {
        var config = AIProviderConfig(kind: kind)
        let names = Set(providers.map(\.name))
        var number = 2
        while names.contains(config.name) {
            config.name = "\(kind.title) \(number)"
            number += 1
        }
        providers.append(config)
        selectedID = config.id
        save()
        return config
    }

    func update(_ config: AIProviderConfig) {
        guard let index = providers.firstIndex(where: { $0.id == config.id }), providers[index] != config else { return }
        providers[index] = config
        save()
    }

    /// Also deletes its key.
    func remove(_ id: UUID) {
        providers.removeAll { $0.id == id }
        AIKeychain.setKey(nil, for: id)
        if selectedID == id { selectedID = providers.first?.id }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(providers) else { return }
        defaults.set(data, forKey: Self.providersKey)
    }
}

nonisolated enum AIImageService {
    /// Candidates for `request`, each exactly `request.image`'s pixel size (the provider's output scaled back to it; 8-bit
    /// sRGB RGBA). `progress` reports short status lines for the panel ("Uploading…", "Queued (3 ahead)…",
    /// "Generating 2 of 4…"), already localized. Throws an `AIImageError` saying what went wrong on any failure.
    /// Honors task cancellation, for the panel's Stop button.
    ///
    /// Runs off the main actor, since it encodes and resamples whole images. A Stop throws `CancellationError`, never
    /// an `AIImageError`, so it needn't be shown as a failure. Candidates made in separate calls come back even when
    /// some of the calls fail; it throws only when none succeed.
    @concurrent static func generate(_ request: AIImageRequest, with config: AIProviderConfig, key given: String? = nil,
                                     progress: @escaping @Sendable (String) -> Void) async throws -> [CGImage] {
        do {
            try Task.checkCancellation()
            // Tests give their own key, to leave the keychain alone.
            let key = given ?? AIKeychain.key(for: config.id)
            if config.kind == .stability, let refusal = AIProviderKind.stabilityRefusal(baseURL: config.baseURL, key: key) {
                throw AIImageError(refusal)
            }
            if config.kind.needsAPIKey, key == nil {
                throw AIImageError(String(localized: "“\(AICall.name(of: config))” has no API key. Add one in Settings › AI."))
            }
            let job = try AICall(request: request, config: config, key: key, progress: progress)
            let images: [CGImage]
            switch config.kind {
            case .openAI: images = try await openAI(job)
            case .gemini: images = try await gemini(job)
            case .comfyUI: images = try await comfyUI(job)
            case .stability: images = try await stability(job)
            case .replicate: images = try await replicate(job)
            case .fal: images = try await fal(job)
            }
            try Task.checkCancellation()
            guard !images.isEmpty else { throw AIImageError(String(localized: "\(job.name) didn't return any images.")) }
            return Array(images.prefix(job.count))
        } catch {
            // Stopped, whatever went wrong on the way is beside the point.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if error is AIImageError { throw error }
            throw AIImageError(error.localizedDescription)
        }
    }

    /// The largest picture `config`'s service makes use of for `task`, sent when larger pictures are asked for: one that
    /// only ever makes about 1K or 1.5K pixels is sent no more than usual.
    static func largestPicture(for config: AIProviderConfig, task: AIImageTask) -> AIImageLimit {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        switch config.kind {
        case .openAI: return model.hasPrefix("gpt-image-2") ? AIImageLimit(side: 3840, pixels: mostOpenAIPixels) : .standard
        case .gemini: return geminiTakesSize(model) ? AIImageLimit(side: 4096) : .standard
        // Outpaint grows no side by more than 2,000 pixels.
        case .stability: return task == .expand ? AIImageLimit(side: 2000) : AIImageLimit(side: 4096, pixels: 9_437_184)
        // A ComfyUI workflow sets its own, and FLUX Fill's makers name no most: a moderate step up.
        case .comfyUI, .replicate, .fal: return AIImageLimit(side: 2048)
        }
    }

    // MARK: OpenAI-compatible

    /// The Images API's edit endpoint. The picture goes in at a size the model makes, and each result is cut back to
    /// where it was put.
    private static func openAI(_ job: AICall) async throws -> [CGImage] {
        let size = openAISize(width: job.width, height: job.height, model: job.model)
        let fitted = job.pixels.fitted(width: size.width, height: size.height)
        let image = try png(fitted.image), mask = try png(fitted.mask)
        let prompt = AIPrompt.instruction(job.task, job.prompt, maskIsImage: false)
        let url = try job.url("images/edits")

        @Sendable func edit(_ count: Int) async throws -> [CGImage] {
            var form = Multipart()
            if !job.model.isEmpty { form.field("model", job.model) }
            form.file("image", filename: "image.png", type: "image/png", data: image)
            form.file("mask", filename: "mask.png", type: "image/png", data: mask)
            form.field("prompt", prompt)
            form.field("n", "\(count)")
            form.field("size", "\(size.width)x\(size.height)")
            form.field("quality", "high")
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            job.authorize(&request)
            request.httpBody = form.finished
            let (data, _) = try await send(request, job: job, uploaded: { job.progress(generating(count)) })
            let response = try object(data, job: job)
            var images: [CGImage] = []
            for entry in response["data"] as? [[String: Any]] ?? [] {
                if let encoded = entry["b64_json"] as? String, let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) {
                    images.append(try finished(bytes, job: job, crop: fitted.crop))
                } else if let link = entry["url"] as? String {
                    images.append(try await download(link, job: job, crop: fitted.crop))
                }
            }
            guard !images.isEmpty else { throw noImage(job, detail: serverMessage(data)) }
            return images
        }

        job.progress(String(localized: "Uploading…"))
        var images = try await edit(job.count)
        // Some compatible services make one image whatever `n` asks for: the rest are asked for one at a time.
        if images.count < job.count {
            images += (try? await concurrently(job.count - images.count, job: job) { _ in try await edit(1) }) ?? []
        }
        return images
    }

    private static let mostOpenAIPixels: CGFloat = 8_294_400

    /// GPT Image 2 and later make any size with sides in multiples of 16 up to 3840, no longer than 3:1 and of 655,360
    /// to 8,294,400 pixels: the picture's own, or the nearest above it (below it, at the most they make). Other models, and the services that stand in for
    /// them, make only a square and 3:2 either way, whichever is nearest the picture's shape.
    static func openAISize(width: Int, height: Int, model: String) -> (width: Int, height: Int) {
        if model.hasPrefix("gpt-image-2") {
            var wide = Double(width), tall = Double(height)
            wide = max(wide, tall / 3); tall = max(tall, wide / 3)
            let grown = max(1, (655_360 / (wide * tall)).squareRoot())
            func side(_ length: Double, _ rule: FloatingPointRoundingRule) -> Int { min(3840, Int((length * grown / 16).rounded(rule)) * 16) }
            let above = (side(wide, .up), side(tall, .up))
            return CGFloat(above.0 * above.1) <= mostOpenAIPixels ? above : (side(wide, .down), side(tall, .down))
        }
        let aspect = Double(width) / Double(height), between = 1.5.squareRoot()
        if aspect > between { return (1536, 1024) }
        if aspect < 1 / between { return (1024, 1536) }
        return (1024, 1024)
    }

    // MARK: Gemini

    /// One image per call, so `count` calls run together. Gemini takes the mask as a second picture, so the prompt says
    /// what it is.
    private static func gemini(_ job: AICall) async throws -> [CGImage] {
        var model = job.model
        if model.hasPrefix("models/") { model.removeFirst("models/".count) }
        guard !model.isEmpty else { throw noModel(job) }
        let url = try job.url("models/\(model):generateContent")
        let picture = try upload(job.pixels.image, opaque: job.pixels.opaque, limit: 10_000_000)
        let parts: [[String: Any]] = [
            ["text": AIPrompt.instruction(job.task, job.prompt, maskIsImage: true)],
            ["inline_data": ["mime_type": picture.type, "data": picture.data.base64EncodedString()]],
            ["inline_data": ["mime_type": "image/png", "data": try png(job.pixels.maskImage).base64EncodedString()]],
        ]
        var generation: [String: Any] = ["responseModalities": ["IMAGE", "TEXT"]]
        // Past its usual 1K, asked for only of the models that make it, and only for a picture sent larger than usual.
        let longest = max(job.width, job.height)
        if CGFloat(longest) > AIImageLimit.standard.side, geminiTakesSize(model) {
            generation["imageConfig"] = ["imageSize": longest > 2048 ? "4K" : "2K"]
        }
        let body = try JSONSerialization.data(withJSONObject: [
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": generation,
        ] as [String: Any])
        job.progress(String(localized: "Uploading…"))
        return try await concurrently(job.count, job: job) { _ in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let key = job.key { request.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
            request.httpBody = body
            let (data, _) = try await send(request, job: job, uploaded: { job.progress(generating(job.count)) })
            return [try geminiImage(in: data, job: job)]
        }
    }

    /// Whether Gemini's `model` makes pictures larger than 1K when asked: the 3 series and later image models, but not
    /// the Lite ones. Asked of another, the request fails.
    private static func geminiTakesSize(_ model: String) -> Bool {
        let model = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
        return (model.hasPrefix("gemini-3") || model.hasPrefix("gemini-nano-banana")) && !model.contains("lite")
    }

    /// The first picture in Gemini's answer; with none, whatever it said instead, or why it stopped.
    private static func geminiImage(in data: Data, job: AICall) throws -> CGImage {
        let response = try object(data, job: job)
        var said: [String] = []
        for candidate in response["candidates"] as? [[String: Any]] ?? [] {
            let content = candidate["content"] as? [String: Any]
            for part in content?["parts"] as? [[String: Any]] ?? [] {
                if let inline = (part["inlineData"] ?? part["inline_data"]) as? [String: Any], let encoded = inline["data"] as? String,
                   let bytes = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) {
                    return try finished(bytes, job: job)
                }
                if let text = part["text"] as? String, part["thought"] as? Bool != true { said.append(text) }
            }
            if said.isEmpty, let reason = candidate["finishReason"] as? String, reason != "STOP" { said.append(reason) }
        }
        if said.isEmpty, let feedback = response["promptFeedback"] as? [String: Any], let reason = feedback["blockReason"] as? String {
            said.append(reason)
        }
        let detail = said.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        throw noImage(job, detail: detail.isEmpty ? nil : detail)
    }

    // MARK: ComfyUI

    /// The person's own workflow for the task, run on their server. The picture goes up see-through where the mask is
    /// white, so a Load Image node's MASK output is the area to change; the gray mask goes up too, for workflows that
    /// load it on its own. A workflow that makes fewer images than asked for runs again with a new seed.
    private static func comfyUI(_ job: AICall) async throws -> [CGImage] {
        let workflow = job.config.workflows[job.task.rawValue] ?? ""
        guard !workflow.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIImageError(String(localized: "“\(job.name)” has no workflow for \(job.task.title). Add one in Settings › AI."))
        }
        // A problem with the workflow itself shows before anything's uploaded.
        _ = try ComfyWorkflow.filled(workflow, with: .init(image: "", mask: "", prompt: "", seed: 0, width: 1, height: 1, count: 1))

        job.progress(String(localized: "Uploading…"))
        let stamp = UUID().uuidString.prefix(8).lowercased()
        let image = try await comfyUpload(try png(job.pixels.cutOut), name: "compositor-\(stamp)-image.png", job: job)
        let mask = try await comfyUpload(try png(job.pixels.maskImage), name: "compositor-\(stamp)-mask.png", job: job)
        let prompt = AIPrompt.description(job.task, job.prompt)
        let client = UUID().uuidString

        var images: [CGImage] = []
        for _ in 0..<job.count where images.count < job.count {
            let status = job.count == 1 ? String(localized: "Generating…")
                : String(localized: "Generating \(images.count + 1) of \(job.count)…")
            job.progress(status)
            let values = ComfyWorkflow.Values(image: image, mask: mask, prompt: prompt, seed: Int.random(in: 0...Int(UInt32.max)),
                                              width: job.width, height: job.height, count: job.count - images.count)
            do {
                let id = try await comfyQueue(try ComfyWorkflow.filled(workflow, with: values), client: client, job: job)
                let files = try await comfyWait(for: id, status: status, job: job)
                guard !files.isEmpty else {
                    throw AIImageError(String(localized: "The ComfyUI workflow for \(job.task.title) finished without an image. It needs a Save Image node."))
                }
                for file in files.prefix(job.count - images.count) {
                    var address = URLComponents(url: try job.url("view"), resolvingAgainstBaseURL: false)
                    address?.queryItems = [URLQueryItem(name: "filename", value: file.filename),
                                           URLQueryItem(name: "subfolder", value: file.subfolder),
                                           URLQueryItem(name: "type", value: file.type)]
                    guard let link = address?.url?.absoluteString else { continue }
                    images.append(try await download(link, job: job, authorized: true))
                }
            } catch {
                // A later run that fails leaves the candidates already made, as a failed call does for the other services.
                if error is CancellationError || images.isEmpty { throw error }
                break
            }
        }
        return images
    }

    /// The name ComfyUI keeps an upload under, with its subfolder if it put it in one.
    private static func comfyUpload(_ data: Data, name: String, job: AICall) async throws -> String {
        var form = Multipart()
        form.file("image", filename: name, type: "image/png", data: data)
        form.field("overwrite", "true")
        var request = URLRequest(url: try job.url("upload/image"))
        request.httpMethod = "POST"
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        job.authorize(&request)
        request.httpBody = form.finished
        let (response, _) = try await send(request, job: job)
        let saved = try object(response, job: job)
        guard let stored = saved["name"] as? String else { throw unreadable(job) }
        let subfolder = saved["subfolder"] as? String ?? ""
        return subfolder.isEmpty ? stored : "\(subfolder)/\(stored)"
    }

    /// Queues `workflow`, returning its prompt id. ComfyUI says which node is wrong when it refuses one.
    private static func comfyQueue(_ workflow: [String: Any], client: String, job: AICall) async throws -> String {
        var request = URLRequest(url: try job.url("prompt"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        job.authorize(&request)
        request.httpBody = try JSONSerialization.data(withJSONObject: ["prompt": workflow, "client_id": client] as [String: Any])
        let (data, _) = try await send(request, job: job, failure: comfyRefusal)
        guard let id = try object(data, job: job)["prompt_id"] as? String else {
            throw comfyRefusal(data).map { AIImageError($0) } ?? unreadable(job)
        }
        return id
    }

    private nonisolated struct ComfyFile: Sendable { var filename: String, subfolder: String, type: String }
    private nonisolated enum ComfyPlace { case unknown, waiting, running }

    /// Polls until the prompt's history shows it done, reporting its place in the queue meanwhile. Stopped, it takes
    /// the prompt out of the queue, or interrupts it once it's running, so the server isn't left working for nothing.
    private static func comfyWait(for id: String, status: String, job: AICall) async throws -> [ComfyFile] {
        var place = ComfyPlace.unknown
        var shown = status
        do {
            while true {
                let (data, _) = try await send(URLRequest(url: try job.url("history/\(id)")).authorized(by: job), job: job)
                if let entry = (try? object(data, job: job))?[id] as? [String: Any] {
                    let state = entry["status"] as? [String: Any]
                    if state?["status_str"] as? String == "error" { throw AIImageError(comfyFailure(state, job: job)) }
                    if state?["completed"] as? Bool != false { return comfyFiles(entry["outputs"]) }
                } else if let queue = try? await send(URLRequest(url: try job.url("queue")).authorized(by: job), job: job).0,
                          let lists = try? object(queue, job: job) {
                    let running = lists["queue_running"] as? [[Any]] ?? [], waiting = lists["queue_pending"] as? [[Any]] ?? []
                    var line = status
                    if running.contains(where: { $0.count > 1 && $0[1] as? String == id }) {
                        place = .running
                    } else if let mine = waiting.first(where: { $0.count > 1 && $0[1] as? String == id }) {
                        place = .waiting
                        let number = (mine.first as? NSNumber)?.doubleValue ?? 0
                        let ahead = running.count + waiting.filter { (($0.first as? NSNumber)?.doubleValue ?? 0) < number }.count
                        line = String(localized: "Queued (\(ahead) ahead)…")
                    }
                    if line != shown {
                        shown = line
                        job.progress(line)
                    }
                }
                try await Task.sleep(for: .milliseconds(700))
            }
        } catch is CancellationError {
            if var forget = try? URLRequest(url: job.url("queue")).authorized(by: job) {
                forget.httpMethod = "POST"
                forget.setValue("application/json", forHTTPHeaderField: "Content-Type")
                forget.httpBody = try? JSONSerialization.data(withJSONObject: ["delete": [id]])
                fire(forget)
            }
            // A server that ignores the prompt id interrupts whatever is running, which could be someone else's.
            if place != .waiting, var interrupt = try? URLRequest(url: job.url("interrupt")).authorized(by: job) {
                interrupt.httpMethod = "POST"
                interrupt.setValue("application/json", forHTTPHeaderField: "Content-Type")
                interrupt.httpBody = try? JSONSerialization.data(withJSONObject: ["prompt_id": id])
                fire(interrupt)
            }
            throw CancellationError()
        }
    }

    /// The images a finished prompt saved, in node order. Previews count only when nothing was saved.
    private static func comfyFiles(_ outputs: Any?) -> [ComfyFile] {
        let nodes = (outputs as? [String: Any] ?? [:]).sorted {
            ($0.key.count, $0.key) < ($1.key.count, $1.key)
        }
        let files = nodes.flatMap { node -> [ComfyFile] in
            let images = (node.value as? [String: Any])?["images"] as? [[String: Any]] ?? []
            return images.compactMap { image in
                guard let filename = image["filename"] as? String else { return nil }
                return ComfyFile(filename: filename, subfolder: image["subfolder"] as? String ?? "", type: image["type"] as? String ?? "output")
            }
        }
        let saved = files.filter { $0.type == "output" }
        return saved.isEmpty ? files : saved
    }

    /// Why a queued prompt failed: the node and the exception ComfyUI reported.
    private static func comfyFailure(_ status: [String: Any]?, job: AICall) -> String {
        for message in status?["messages"] as? [[Any]] ?? [] where message.first as? String == "execution_error" {
            guard let detail = message.last as? [String: Any] else { continue }
            let node = detail["node_type"] as? String ?? ""
            let exception = (detail["exception_message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let what = [node, exception].filter { !$0.isEmpty }.joined(separator: ": ")
            if !what.isEmpty { return String(localized: "ComfyUI couldn't run the workflow for \(job.task.title): \(what)") }
        }
        return String(localized: "ComfyUI couldn't run the workflow for \(job.task.title).")
    }

    /// ComfyUI's refusal of a workflow: its message and the first problem it found in each node.
    private static func comfyRefusal(_ data: Data) -> String? {
        guard let refusal = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return serverMessage(data) }
        var lines: [String] = []
        if let error = refusal["error"] as? [String: Any] {
            lines += [error["message"] as? String, error["details"] as? String].compactMap { $0 }.filter { !$0.isEmpty }
        } else if let error = refusal["error"] as? String {
            lines.append(error)
        }
        for (_, value) in (refusal["node_errors"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let node = value as? [String: Any] else { continue }
            let kind = node["class_type"] as? String ?? ""
            for error in (node["errors"] as? [[String: Any]] ?? []).prefix(1) {
                let text = [error["message"] as? String, error["details"] as? String].compactMap { $0 }.filter { !$0.isEmpty }
                lines.append(([kind] + text).filter { !$0.isEmpty }.joined(separator: ": "))
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: " · ")
    }

    // MARK: Stability

    /// Stable Image's edit endpoints: Erase to remove, Inpaint to fill or replace the background (the masked part is
    /// the background), Outpaint to expand, which takes the original and the border widths rather than a mask.
    private static func stability(_ job: AICall) async throws -> [CGImage] {
        var form = Multipart()
        let endpoint: String
        let middle = job.expansion.map { CGRect(x: $0.left, y: $0.top, width: job.width - $0.left - $0.right, height: job.height - $0.top - $0.bottom) }
        if job.task == .expand, let middle, middle.width > 0, middle.height > 0, middle.size != CGSize(width: job.width, height: job.height),
           let original = job.pixels.image?.cropping(to: middle) {
            // Outpaint answers with the original and its borders: the request's whole picture.
            endpoint = "outpaint"
            let picture = try upload(original, opaque: job.pixels.opaque?.cropping(to: middle), limit: 8_000_000)
            form.file("image", filename: picture.name, type: picture.type, data: picture.data)
            let edges = job.expansion ?? AIEdges(top: 0, left: 0, bottom: 0, right: 0)
            for (side, width) in [("left", edges.left), ("right", edges.right), ("up", edges.top), ("down", edges.bottom)] {
                form.field(side, "\(max(0, width))")
            }
            form.field("prompt", AIPrompt.description(job.task, job.prompt))
        } else {
            let picture = try upload(job.pixels.image, opaque: job.pixels.opaque, limit: 8_000_000)
            form.file("image", filename: picture.name, type: picture.type, data: picture.data)
            form.file("mask", filename: "mask.png", type: "image/png", data: try png(job.pixels.maskImage))
            if job.task == .remove {
                endpoint = "erase"
            } else {
                endpoint = "inpaint"
                form.field("prompt", AIPrompt.description(job.task, job.prompt))
                form.field("negative_prompt", AIPrompt.negative)
            }
        }
        form.field("output_format", "png")
        let body = form.finished, contentType = form.contentType
        let url = try job.url("v2beta/stable-image/edit/\(endpoint)")
        job.progress(String(localized: "Uploading…"))
        return try await concurrently(job.count, job: job) { _ in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            job.authorize(&request)
            request.httpBody = body
            let (data, response) = try await send(request, job: job, uploaded: { job.progress(generating(job.count)) })
            if response.value(forHTTPHeaderField: "finish-reason") == "CONTENT_FILTERED" {
                throw AIImageError(String(localized: "Stability AI's content filter blocked the result."))
            }
            return [try finished(data, job: job)]
        }
    }

    // MARK: Replicate

    /// A prediction per candidate, waited for in the request where Replicate allows, polled after that. The model is
    /// "owner/name", or "owner/name:version" for a particular version.
    private static func replicate(_ job: AICall) async throws -> [CGImage] {
        guard !job.model.isEmpty else { throw noModel(job) }
        let input: [String: Any] = [
            "image": dataURI(try jpeg(job.pixels.opaque), type: "image/jpeg"),
            "mask": dataURI(try png(job.pixels.maskImage), type: "image/png"),
            "prompt": AIPrompt.description(job.task, job.prompt),
            "output_format": "png",
        ]
        let path: String, payload: [String: Any]
        if let colon = job.model.firstIndex(of: ":") {
            path = "predictions"
            payload = ["version": String(job.model[job.model.index(after: colon)...]), "input": input]
        } else {
            path = "models/\(job.model)/predictions"
            payload = ["input": input]
        }
        let url = try job.url(path), body = try JSONSerialization.data(withJSONObject: payload)
        job.progress(String(localized: "Uploading…"))
        return try await concurrently(job.count, job: job) { _ in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("wait", forHTTPHeaderField: "Prefer")
            job.authorize(&request)
            request.httpBody = body
            let (data, _) = try await send(request, job: job, uploaded: { job.progress(generating(job.count)) })
            let prediction = try await replicateFinish(try object(data, job: job), job: job)
            let links = outputLinks(prediction["output"])
            guard !links.isEmpty else { throw noImage(job, detail: nil) }
            var images: [CGImage] = []
            for link in links.prefix(job.count) { images.append(try await download(link, job: job)) }
            return images
        }
    }

    /// `prediction` once it's no longer starting or processing. Stopped, it cancels the prediction on Replicate too.
    private static func replicateFinish(_ prediction: [String: Any], job: AICall) async throws -> [String: Any] {
        var prediction = prediction
        let links = prediction["urls"] as? [String: Any]
        do {
            while ["starting", "processing"].contains(prediction["status"] as? String ?? "") {
                guard let get = (links?["get"] as? String).flatMap(URL.init(string:)) else { throw unreadable(job) }
                try await Task.sleep(for: .seconds(1))
                prediction = try object(try await send(URLRequest(url: get).authorized(by: job), job: job).0, job: job)
            }
        } catch is CancellationError {
            if let cancel = (links?["cancel"] as? String).flatMap(URL.init(string:)) {
                var request = URLRequest(url: cancel).authorized(by: job)
                request.httpMethod = "POST"
                fire(request)
            }
            throw CancellationError()
        }
        if let status = prediction["status"] as? String, status != "succeeded" {
            let detail = prediction["error"].flatMap(message(in:)) ?? status
            throw AIImageError(String(localized: "\(job.name) couldn't make the image: \(detail)"))
        }
        return prediction
    }

    /// Every link in a model's output, which may be one URL, a list of them, or an object holding them.
    private static func outputLinks(_ output: Any?) -> [String] {
        switch output {
        case let link as String: return link.hasPrefix("http") || link.hasPrefix("data:") ? [link] : []
        case let list as [Any]: return list.flatMap(outputLinks)
        case let object as [String: Any]: return object.keys.sorted().flatMap { outputLinks(object[$0]) }
        default: return []
        }
    }

    // MARK: fal

    /// fal's synchronous endpoint, which makes all the candidates in one call.
    private static func fal(_ job: AICall) async throws -> [CGImage] {
        guard !job.model.isEmpty else { throw noModel(job) }
        let body = try JSONSerialization.data(withJSONObject: [
            "image_url": dataURI(try jpeg(job.pixels.opaque), type: "image/jpeg"),
            "mask_url": dataURI(try png(job.pixels.maskImage), type: "image/png"),
            "prompt": AIPrompt.description(job.task, job.prompt),
            "num_images": job.count,
            "output_format": "png",
        ] as [String: Any])
        var request = URLRequest(url: try job.url(job.model))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        job.authorize(&request, scheme: "Key")
        request.httpBody = body
        job.progress(String(localized: "Uploading…"))
        let (data, _) = try await send(request, job: job, uploaded: { job.progress(generating(job.count)) })
        let response = try object(data, job: job)
        var entries = response["images"] as? [[String: Any]] ?? []
        if let single = response["image"] as? [String: Any] { entries.append(single) }
        let links = entries.compactMap { $0["url"] as? String }
        guard !links.isEmpty else { throw noImage(job, detail: serverMessage(data)) }
        job.progress(String(localized: "Downloading…"))
        var images: [CGImage] = []
        for link in links.prefix(job.count) { images.append(try await download(link, job: job)) }
        return images
    }

    // MARK: Requests

    /// Long enough for a slow model's answer, which some services hold the request open for.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 300
        configuration.timeoutIntervalForResource = 900
        return URLSession(configuration: configuration)
    }()

    /// The response to `request`, or an error saying what the server said was wrong. `uploaded` runs once the body
    /// has gone, which is when the wait for the model starts.
    private static func send(_ request: URLRequest, job: AICall, failure: (Data) -> String? = AIImageService.serverMessage,
                             uploaded: (@Sendable () -> Void)? = nil) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: uploaded.map(UploadWatch.init))
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled || error is CancellationError { throw CancellationError() }
            let host = request.url?.host() ?? job.base
            var message = String(localized: "Couldn't reach \(job.name) at \(host): \(error.localizedDescription)")
            if job.config.kind == .comfyUI { message += " " + String(localized: "Is ComfyUI running?") }
            throw AIImageError(message)
        }
        guard let http = response as? HTTPURLResponse else { throw unreadable(job) }
        guard (200..<300).contains(http.statusCode) else {
            let detail = failure(data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            var message = String(localized: "\(job.name) returned an error (\(http.statusCode)): \(detail)")
            if http.statusCode == 401 || http.statusCode == 403 {
                if !".!?。".contains(message.last ?? ".") { message += "." }
                message += " " + String(localized: "Check the API key in Settings › AI.")
            }
            throw AIImageError(message)
        }
        return (data, http)
    }

    /// Fires a request whose answer doesn't matter, such as a cancellation, from outside the task that was stopped.
    private static func fire(_ request: URLRequest) {
        Task.detached { _ = try? await session.data(for: request) }
    }

    /// An image at `link`, which may be a web address or a data URI, fitted to the request.
    private static func download(_ link: String, job: AICall, crop: CGRect? = nil, authorized: Bool = false) async throws -> CGImage {
        if link.hasPrefix("data:"), let comma = link.firstIndex(of: ",") {
            guard let bytes = Data(base64Encoded: String(link[link.index(after: comma)...]), options: .ignoreUnknownCharacters) else {
                throw unreadable(job)
            }
            return try finished(bytes, job: job, crop: crop)
        }
        guard let url = URL(string: link) else { throw unreadable(job) }
        let request = authorized ? URLRequest(url: url).authorized(by: job) : URLRequest(url: url)
        return try finished(try await send(request, job: job).0, job: job, crop: crop)
    }

    /// `count` calls at once, each making candidates. Those that fail are left out unless they all do, so one refusal
    /// among four doesn't lose the other three.
    private static func concurrently(_ count: Int, job: AICall,
                                     _ make: @escaping @Sendable (Int) async throws -> [CGImage]) async throws -> [CGImage] {
        try await withThrowingTaskGroup(of: Result<[CGImage], any Error>.self) { group in
            for index in 0..<count {
                group.addTask {
                    do { return .success(try await make(index)) } catch { return .failure(error) }
                }
            }
            var images: [CGImage] = [], failures: [any Error] = [], done = 0
            for try await result in group {
                done += 1
                switch result {
                case .success(let made): images += made
                case .failure(let error): failures.append(error)
                }
                if done < count, count > 1 { job.progress(String(localized: "Received \(done) of \(count)…")) }
            }
            try Task.checkCancellation()
            if images.isEmpty, let failure = failures.first(where: { !($0 is CancellationError) }) ?? failures.first { throw failure }
            return images
        }
    }

    private static func generating(_ count: Int) -> String {
        count == 1 ? String(localized: "Generating…") : String(localized: "Generating \(count) images…")
    }

    // MARK: Responses

    /// A JSON object, or an error saying the answer couldn't be read.
    private static func object(_ data: Data, job: AICall) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unreadable(job) }
        return object
    }

    /// What a server's error body says, in any of the shapes the services and their relays use: `{"error":
    /// {"message"}}`, `{"errors": [...]}`, `{"detail": ...}` and so on, or its text when it isn't JSON (but not a page
    /// of HTML).
    static func serverMessage(_ data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) { return message(in: json) }
        let text = String(decoding: data.prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.hasPrefix("<") ? nil : text
    }

    private static func message(in json: Any) -> String? {
        switch json {
        case let text as String:
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        case let list as [Any]:
            let messages = list.compactMap(message(in:))
            return messages.isEmpty ? nil : messages.prefix(3).joined(separator: " ")
        case let object as [String: Any]:
            for key in ["message", "error", "detail", "errors", "msg", "error_description", "title", "description", "status"] {
                if let value = object[key], let text = message(in: value) { return text }
            }
            return nil
        default:
            return nil
        }
    }

    /// A provider's picture, cut to `crop` (fractions of it, top left first) when one is given, then redrawn into
    /// 8-bit sRGB at the request's exact size.
    private static func finished(_ data: Data, job: AICall, crop: CGRect? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), var image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw noImage(job, detail: serverMessage(data))
        }
        if let crop, crop != CGRect(x: 0, y: 0, width: 1, height: 1) {
            let width = Double(image.width), height = Double(image.height)
            let area = CGRect(x: (crop.minX * width).rounded(), y: (crop.minY * height).rounded(),
                              width: (crop.width * width).rounded(), height: (crop.height * height).rounded())
            if let cropped = image.cropping(to: area) { image = cropped }
        }
        guard let context = AIPixels.context(width: job.width, height: job.height) else { throw unreadable(job) }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: job.width, height: job.height))
        guard let result = context.makeImage() else { throw unreadable(job) }
        return result
    }

    private static func noImage(_ job: AICall, detail: String?) -> AIImageError {
        guard let detail else { return AIImageError(String(localized: "\(job.name) didn't return an image.")) }
        return AIImageError(String(localized: "\(job.name) didn't return an image: \(detail)"))
    }

    private static func noModel(_ job: AICall) -> AIImageError {
        AIImageError(String(localized: "“\(job.name)” has no model. Choose one in Settings › AI."))
    }

    private static func unreadable(_ job: AICall) -> AIImageError {
        AIImageError(String(localized: "\(job.name) sent back an answer Compositor couldn't read."))
    }

    // MARK: Encoding

    static func png(_ image: CGImage?) throws -> Data { try encode(image, as: .png, properties: [:]) }

    /// For the services that take pictures in JSON as data URIs, where a photo's PNG would be several times larger.
    static func jpeg(_ image: CGImage?) throws -> Data {
        try encode(image, as: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.95])
    }

    /// `image` as a PNG, or where that would be more than `limit` bytes, which a large photo's is for a service that
    /// takes only so much at once, as `opaque` in a JPEG.
    private static func upload(_ image: CGImage?, opaque: CGImage?, limit: Int) throws -> (data: Data, type: String, name: String) {
        let whole = try png(image)
        guard whole.count > limit else { return (whole, "image/png", "image.png") }
        return (try jpeg(opaque), "image/jpeg", "image.jpg")
    }

    private static func encode(_ image: CGImage?, as type: UTType, properties: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        guard let image, let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw AIImageError(String(localized: "The picture couldn't be prepared for sending."))
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw AIImageError(String(localized: "The picture couldn't be prepared for sending."))
        }
        return data as Data
    }

    private static func dataURI(_ data: Data, type: String) -> String { "data:\(type);base64,\(data.base64EncodedString())" }
}

/// One call's settings, with the request's pixels made ready to send.
private nonisolated struct AICall: Sendable {
    let task: AIImageTask
    /// The person's text, trimmed.
    let prompt: String
    let count: Int
    let expansion: AIEdges?
    let config: AIProviderConfig
    let key: String?
    /// The base URL without a trailing slash.
    let base: String
    let pixels: AIPixels
    let progress: @Sendable (String) -> Void

    init(request: AIImageRequest, config: AIProviderConfig, key: String?, progress: @escaping @Sendable (String) -> Void) throws {
        task = request.task
        prompt = request.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        count = min(max(request.count, 1), 4)
        expansion = request.expansion
        self.config = config
        self.key = key
        self.progress = progress
        var base = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let url = URL(string: base), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else {
            throw AIImageError(String(localized: "“\(config.baseURL)” isn't a web address. Check the base URL in Settings › AI."))
        }
        self.base = base
        pixels = try AIPixels(request)
    }

    var width: Int { pixels.width }
    var height: Int { pixels.height }
    var name: String { Self.name(of: config) }
    var model: String { config.model.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func name(of config: AIProviderConfig) -> String {
        let name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? config.kind.title : name
    }

    func url(_ path: String) throws -> URL {
        guard let url = URL(string: "\(base)/\(path)") else {
            throw AIImageError(String(localized: "“\(base)/\(path)” isn't a valid address. Check the settings for \(name)."))
        }
        return url
    }

    func authorize(_ request: inout URLRequest, scheme: String = "Bearer") {
        guard let key, !key.isEmpty else { return }
        request.setValue("\(scheme) \(key)", forHTTPHeaderField: "Authorization")
    }
}

/// A multipart/form-data body, as the image services' upload endpoints take.
private nonisolated struct Multipart {
    private let boundary = "Compositor-\(UUID().uuidString)"
    private var body = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }
    var finished: Data { body + Data("--\(boundary)--\r\n".utf8) }

    mutating func field(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func file(_ name: String, filename: String, type: String, data: Data) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(type)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }
}

private nonisolated extension URLRequest {
    func authorized(by job: AICall) -> URLRequest {
        var request = self
        job.authorize(&request)
        return request
    }
}

/// The request's image and mask as 8-bit sRGB, top row first. The image keeps straight (unpremultiplied) color, so a
/// pixel made see-through for ComfyUI keeps its color underneath; the mask is 0 or 255, 255 where to change.
private nonisolated struct AIPixels: Sendable {
    let width: Int, height: Int
    let rgba: [UInt8]
    let mask: [UInt8]

    /// Mask values from this up count as selected: a feathered edge is handed to the model to redo along with the rest,
    /// rather than kept with whatever was there, since the app blends the result in through the soft mask anyway.
    private static let selectedFrom: UInt8 = 16

    init(_ request: AIImageRequest) throws {
        let width = request.image.width, height = request.image.height
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var mask = [UInt8](repeating: 0, count: width * height)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = Self.context(width: width, height: height, data: buffer.baseAddress) else { return false }
            context.interpolationQuality = .high
            context.draw(request.image, in: area)
            return true
        }
        let masked = mask.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(request.mask, in: area)
            return true
        }
        guard width > 0, height > 0, drawn, masked else {
            throw AIImageError(String(localized: "The picture couldn't be prepared for sending."))
        }
        rgba.withUnsafeMutableBufferPointer { pixels in
            for index in stride(from: 0, to: pixels.count, by: 4) {
                let alpha = Int(pixels[index + 3])
                guard alpha > 0, alpha < 255 else { continue }
                for channel in index..<index + 3 { pixels[channel] = UInt8(min(255, (Int(pixels[channel]) * 255 + alpha / 2) / alpha)) }
            }
        }
        mask.withUnsafeMutableBufferPointer { values in
            for index in values.indices { values[index] = values[index] >= Self.selectedFrom ? 255 : 0 }
        }
        self.width = width
        self.height = height
        self.rgba = rgba
        self.mask = mask
    }

    /// The picture as it came, with its own transparency.
    var image: CGImage? { Self.image(rgba, width: width, height: height, alpha: .last) }
    /// The picture with any transparency ignored, for JPEG.
    var opaque: CGImage? { Self.image(rgba, width: width, height: height, alpha: .noneSkipLast) }
    /// For ComfyUI: see-through where the mask is white, so a Load Image node's MASK output is the area to change.
    var cutOut: CGImage? {
        var pixels = rgba
        for index in mask.indices where mask[index] != 0 { pixels[index * 4 + 3] = 0 }
        return Self.image(pixels, width: width, height: height, alpha: .last)
    }
    var maskImage: CGImage? {
        guard let provider = CGDataProvider(data: Data(mask) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The picture and an OpenAI mask (see-through where to change) at `targetWidth` × `targetHeight`: stretched when
    /// the shapes are close, otherwise fitted inside with the stretched picture filling the bars, so the model sees no
    /// hard edge there (the mask keeps the bars). `crop` is where the picture sits, as fractions, top left first.
    func fitted(width targetWidth: Int, height targetHeight: Int) -> (image: CGImage?, mask: CGImage?, crop: CGRect) {
        let canvas = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)
        var fit = canvas
        let aspect = Double(width) / Double(height), targetAspect = Double(targetWidth) / Double(targetHeight)
        if abs(log(aspect / targetAspect)) > log(1.1) {
            let scale = min(Double(targetWidth) / Double(width), Double(targetHeight) / Double(height))
            let fitWidth = max(1, (Double(width) * scale).rounded()), fitHeight = max(1, (Double(height) * scale).rounded())
            fit = CGRect(x: ((Double(targetWidth) - fitWidth) / 2).rounded(), y: ((Double(targetHeight) - fitHeight) / 2).rounded(),
                         width: fitWidth, height: fitHeight)
        }
        // Core Graphics draws from the bottom up.
        let drawn = CGRect(x: fit.minX, y: canvas.height - fit.maxY, width: fit.width, height: fit.height)
        var picture: CGImage?
        if let source = image, let context = Self.context(width: targetWidth, height: targetHeight) {
            context.interpolationQuality = .high
            if fit != canvas { context.draw(source, in: canvas) }
            context.draw(source, in: drawn)
            picture = context.makeImage()
        }
        var gray = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        let scaled = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let source = maskImage,
                  let context = CGContext(data: buffer.baseAddress, width: targetWidth, height: targetHeight, bitsPerComponent: 8,
                                          bytesPerRow: targetWidth, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(source, in: drawn)
            return true
        }
        var holes = [UInt8](repeating: 255, count: targetWidth * targetHeight * 4)
        for index in gray.indices where gray[index] >= 64 { holes[index * 4 + 3] = 0 }
        let mask = scaled ? Self.image(holes, width: targetWidth, height: targetHeight, alpha: .last) : nil
        let crop = CGRect(x: fit.minX / canvas.width, y: fit.minY / canvas.height, width: fit.width / canvas.width, height: fit.height / canvas.height)
        return (picture, mask, crop)
    }

    /// An 8-bit sRGB context with premultiplied alpha, as the app's pixels are kept.
    static func context(width: Int, height: Int, data: UnsafeMutableRawPointer? = nil) -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private static func image(_ bytes: [UInt8], width: Int, height: Int, alpha: CGImageAlphaInfo) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Notes when a request's body has all gone up.
private nonisolated final class UploadWatch: NSObject, URLSessionTaskDelegate, Sendable {
    let sent: @Sendable () -> Void
    init(_ sent: @escaping @Sendable () -> Void) { self.sent = sent }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        if totalBytesSent == totalBytesExpectedToSend { sent() }
    }
}

/// What each service is asked for. Models that follow instructions (GPT Image, Gemini) are told what to do and what to
/// keep; diffusion inpainting models (Stability, FLUX Fill, most ComfyUI workflows) follow a description of the picture
/// wanted instead, and an instruction would only confuse them.
private nonisolated enum AIPrompt {
    static func instruction(_ task: AIImageTask, _ text: String, maskIsImage: Bool) -> String {
        let area = maskIsImage ? "the area the mask marks in white" : "the masked area"
        let opening = maskIsImage
            ? "You are given two images of the same size. The first is a photograph. The second is a black-and-white mask for it: white marks the area to change, black the area that must stay exactly as it is. Return only the edited photograph, at the first image's exact framing and aspect ratio: never the mask, a collage or a side-by-side.\n\n"
            : ""
        let finish = "The result must be indistinguishable from an unedited photograph: match the existing light direction, softness and color temperature, the shadows and reflections, the perspective and scale, the lens and depth of field, the sharpness, noise and grain, and the color grading. Blend every edge seamlessly, with no halos, seams, smudges, blurred patches or repeated patterns. Don't add text, logos, watermarks, borders or frames. Leave everything outside \(area) exactly as it is."
        let job: String
        switch task {
        case .remove:
            job = "Remove everything inside \(area) and fill it with what would naturally be behind it, as if the removed objects had never been there, including their shadows and reflections. Continue the surrounding surfaces, textures, patterns, lines and structures through the area in correct perspective and at the right scale. Add nothing new: no people, animals or objects. \(finish)"
                + (text.isEmpty ? "" : "\n\nAlso: \(text)")
        case .fill:
            let subject = text.isEmpty ? "whatever would naturally be there, continuing the scene" : text
            job = "Inside \(area), add: \(subject).\n\nIt must belong in the scene, as if it was photographed together with everything else: placed and sized correctly for the perspective and the camera's distance, lit by the same light from the same direction, casting and receiving matching shadows, with contact shadows where it touches a surface and reflections where the surroundings reflect. \(finish)"
        case .background:
            let scene = text.isEmpty ? "a natural setting that suits the subject" : text
            job = "Replace the background, which is \(area), with: \(scene).\n\nThe rest of the image is the subject: keep it exactly as it is, its pose, shape, edges, colors and every detail, without redrawing, moving, resizing or retouching it. The subject and the new scene must look photographed together in one shot: match the light falling on the subject (direction, softness and color temperature), the camera height, perspective and horizon, and the lens's focal length and depth of field, with the background's focus consistent with the subject's. Ground the subject with plausible contact shadows and reflections, and let the new scene's light wrap naturally around its edges and hair. \(finish)"
        case .expand:
            job = "The photograph is being extended outward. The new border around the original picture is \(area); it holds stretched placeholder pixels, which must be replaced entirely. Continue the scene naturally beyond the original frame: extend the surfaces, structures, horizon and lines in correct perspective, completing anything the frame cut off in a plausible way, so the original and its extension read as one seamless, wider photograph. \(finish)"
                + (text.isEmpty ? "" : "\n\nThe new area should show: \(text)")
        }
        return opening + job
    }

    static func description(_ task: AIImageTask, _ text: String) -> String {
        let lead = text.isEmpty ? "" : "\(text), "
        switch task {
        case .remove:
            return lead + "empty background seamlessly continuing the surrounding surfaces and textures, nothing in the way, matching lighting and shadows, consistent perspective, same depth of field, natural noise and grain, photorealistic photograph"
        case .fill:
            return (text.isEmpty ? "a natural continuation of the scene, " : lead)
                + "seamlessly integrated into the photograph, matching light direction and color temperature, realistic shadows and contact shadows, consistent perspective and scale, same depth of field, natural film grain, photorealistic, highly detailed"
        case .background:
            return (text.isEmpty ? "a natural setting, " : lead)
                + "photographed with the same camera as the subject, matching light direction and color temperature, consistent perspective and horizon, natural depth of field, realistic contact shadows, seamless photorealistic photograph"
        case .expand:
            return lead + "seamless natural continuation of the photograph beyond its edges, the same scene, lighting, colors and perspective, consistent textures, natural noise and grain, photorealistic"
        }
    }

    /// For services that take one, the faults a fill most often shows.
    static let negative = "text, watermark, logo, signature, frame, border, seam, visible edge, blurry, smudged, distorted, deformed, cartoon, illustration, painting, CGI, oversaturated, low quality"
}

/// A ComfyUI workflow in API format (Workflow › Export (API)), with Compositor's placeholders: "{{image}}" and
/// "{{mask}}" for the uploaded pictures' names, "{{prompt}}" inside a text, and "{{seed}}", "{{width}}", "{{height}}"
/// and "{{count}}" for numbers, written as whole string values (`"seed": "{{seed}}"`) so the file stays valid JSON.
nonisolated enum ComfyWorkflow {
    nonisolated struct Values: Sendable {
        var image: String, mask: String, prompt: String
        var seed: Int, width: Int, height: Int, count: Int
    }

    static let placeholders = ["{{image}}", "{{mask}}", "{{prompt}}", "{{seed}}", "{{width}}", "{{height}}", "{{count}}"]

    /// `text` with the placeholders filled in, ready to queue. The numbers go first, a quoted one becoming a bare
    /// number, and the prompt last, so text the person wrote is never taken for a placeholder.
    static func filled(_ text: String, with values: Values) throws -> [String: Any] {
        var json = text
        for (name, number) in [("seed", values.seed), ("width", values.width), ("height", values.height), ("count", values.count)] {
            json = json.replacingOccurrences(of: "\"{{\(name)}}\"", with: "\(number)")
            json = json.replacingOccurrences(of: "{{\(name)}}", with: "\(number)")
        }
        json = json.replacingOccurrences(of: "{{image}}", with: escaped(values.image))
        json = json.replacingOccurrences(of: "{{mask}}", with: escaped(values.mask))
        json = json.replacingOccurrences(of: "{{prompt}}", with: escaped(values.prompt))
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)), var workflow = object as? [String: Any] else {
            throw AIImageError(String(localized: "The ComfyUI workflow isn't valid JSON. Export it from ComfyUI with Workflow › Export (API)."))
        }
        if workflow["nodes"] is [Any], workflow["links"] != nil {
            throw AIImageError(String(localized: "This is a ComfyUI workflow as saved for editing. Export it with Workflow › Export (API) instead."))
        }
        // The body of a /prompt request, pasted whole.
        if workflow.count <= 2, let inner = workflow["prompt"] as? [String: Any] { workflow = inner }
        guard !workflow.isEmpty, workflow.values.allSatisfy({ ($0 as? [String: Any])?["class_type"] != nil }) else {
            throw AIImageError(String(localized: "The ComfyUI workflow has no nodes in API format. Export it with Workflow › Export (API)."))
        }
        return workflow
    }

    /// What's wrong with `text` as a workflow, for Settings to show; nil when there's nothing, or nothing wrong.
    static func problem(in text: String) -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            _ = try filled(text, with: Values(image: "image.png", mask: "mask.png", prompt: "", seed: 1, width: 1, height: 1, count: 1))
        } catch {
            return error.localizedDescription
        }
        guard text.contains("{{image}}") || text.contains("{{mask}}") else {
            return String(localized: "It has no {{image}} or {{mask}} placeholder, so it won't get the picture.")
        }
        return nil
    }

    /// `text` as it goes inside a JSON string, without the quotes.
    private static func escaped(_ text: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let data = try? encoder.encode(text), let quoted = String(data: data, encoding: .utf8), quoted.count >= 2 else { return text }
        return String(quoted.dropFirst().dropLast())
    }
}
