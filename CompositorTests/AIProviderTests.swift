import CoreGraphics
import Foundation
import Network
import Testing
@testable import Compositor

/// What the AI panel's services are set to and sent: the models and addresses that still answer, the sizes asked for,
/// and the area cut out around a selection.
@MainActor
struct AIProviderTests {
    @Test func aSavedModelThatWasShutDownIsReplacedAtOpenAIsOwnAddressOnly() throws {
        var own = AIProviderConfig(kind: .openAI), relay = own, chosen = own
        own.model = "gpt-image-1"
        relay.id = UUID()
        relay.model = "gpt-image-1"
        relay.baseURL = "https://relay.example.com/v1"
        chosen.id = UUID()
        chosen.model = "gpt-image-1.5"
        let defaults = HeldDefaults()
        defaults.set(try JSONEncoder().encode([own, relay, chosen]), forKey: "ai.providers")
        let store = AIProviderStore(defaults: defaults)
        #expect(store.providers.map(\.model) == ["gpt-image-2.6-sunburst", "gpt-image-1", "gpt-image-1.5"])
        // And saved, so it's replaced once.
        #expect(AIProviderStore(defaults: defaults).providers == store.providers)
    }

    @Test func stabilitysRetiredAddressAndItsKeyElsewhereAreRefused() {
        #expect(AIProviderKind.stability.defaultBaseURL == "https://stability.comfy.org")
        #expect(AIProviderKind.stabilityRefusal(baseURL: "https://api.stability.ai/", key: "sk-1") != nil)
        #expect(AIProviderKind.stabilityRefusal(baseURL: "https://stability.comfy.org", key: "sk-1") != nil)
        #expect(AIProviderKind.stabilityRefusal(baseURL: "https://stability.comfy.org", key: "comfyui-1") == nil)
        #expect(AIProviderKind.stabilityRefusal(baseURL: "https://relay.example.com", key: "sk-1") == nil)
    }

    @Test func newerModelsAreAskedForThePicturesOwnSize() {
        for model in ["gpt-image-2", "gpt-image-2.6-sunburst"] {
            #expect(AIImageService.openAISize(width: 1024, height: 1024, model: model) == (1024, 1024))
            #expect(AIImageService.openAISize(width: 1536, height: 1008, model: model) == (1536, 1008))
            for width in [8, 64, 500, 833, 1023, 1536] {
                for height in [8, 33, 300, 512, 1001, 1536] {
                    let size = AIImageService.openAISize(width: width, height: height, model: model)
                    #expect(size.width % 16 == 0 && size.height % 16 == 0, "\(width)x\(height)")
                    #expect(size.width <= 3840 && size.height <= 3840)
                    #expect((655_360...8_294_400).contains(size.width * size.height), "\(width)x\(height)")
                    #expect(max(size.width, size.height) <= 3 * min(size.width, size.height), "\(width)x\(height)")
                }
            }
        }
        // Services standing in under other names keep the three sizes.
        #expect(AIImageService.openAISize(width: 1200, height: 800, model: "gpt-image-1") == (1536, 1024))
        #expect(AIImageService.openAISize(width: 800, height: 900, model: "some-model") == (1024, 1024))
    }

    @Test func aSmallSelectionIsSentAtThePicturesOwnSize() {
        let canvas = CGRect(x: 0, y: 0, width: 6000, height: 4000)
        for bounds in [CGRect(x: 3000, y: 2000, width: 100, height: 60), CGRect(x: 0, y: 0, width: 80, height: 80),
                       CGRect(x: 5900, y: 3950, width: 100, height: 50)] {
            let area = AIGeneration.area(around: bounds, on: canvas)
            #expect(area.size == CGSize(width: 1024, height: 1024), "\(bounds)")
            #expect(canvas.contains(area) && area.contains(bounds), "\(bounds)")
        }
        // A larger one takes a third of itself around it, as far as the canvas goes.
        #expect(AIGeneration.area(around: CGRect(x: 2000, y: 1000, width: 1800, height: 900), on: canvas)
                == CGRect(x: 1400, y: 400, width: 3000, height: 2100))
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(AIGeneration.area(around: CGRect(x: 10, y: 10, width: 50, height: 50), on: small) == small)
    }

    /// The edit as it goes out, to a server of the test's own on this Mac, which answers with a gray picture.
    @Test func openAIIsSentTheModelAndASizeItMakes() async throws {
        let server = try await StubServer(answer: try JSONSerialization.data(withJSONObject: [
            "data": [["b64_json": try AIImageService.png(Self.gray(944, 704, mask: false)).base64EncodedString()]],
        ]))
        defer { server.stop() }
        var config = AIProviderConfig(kind: .openAI)
        config.baseURL = "http://127.0.0.1:\(server.port)/v1"
        let request = AIImageRequest(task: .fill, image: try Self.gray(64, 48, mask: false), mask: try Self.gray(64, 48, mask: true),
                                     prompt: "a boat", count: 1, expansion: nil)
        let images = try await AIImageService.generate(request, with: config, key: "test") { _ in }
        #expect(images.map { "\($0.width)x\($0.height)" } == ["64x48"])
        let sent = String(decoding: server.received, as: UTF8.self)
        #expect(sent.hasPrefix("POST /v1/images/edits "))
        #expect(sent.contains("name=\"model\"\r\n\r\ngpt-image-2.6-sunburst\r\n"))
        #expect(sent.contains("name=\"size\"\r\n\r\n944x704\r\n"))
    }

    /// The same for Stability's inpainting, on the paths Comfy keeps at its address, with the key as Comfy takes it.
    @Test func stabilitysFillGoesToItsEditPathWithTheKeyAsABearer() async throws {
        let server = try await StubServer(answer: try AIImageService.png(Self.gray(64, 48, mask: false)))
        defer { server.stop() }
        var config = AIProviderConfig(kind: .stability)
        config.baseURL = "http://127.0.0.1:\(server.port)"
        let request = AIImageRequest(task: .fill, image: try Self.gray(64, 48, mask: false), mask: try Self.gray(64, 48, mask: true),
                                     prompt: "a boat", count: 1, expansion: nil)
        let images = try await AIImageService.generate(request, with: config, key: "comfyui-test") { _ in }
        #expect(images.map { "\($0.width)x\($0.height)" } == ["64x48"])
        let sent = String(decoding: server.received, as: UTF8.self)
        #expect(sent.hasPrefix("POST /v2beta/stable-image/edit/inpaint "))
        #expect(sent.contains("Authorization: Bearer comfyui-test\r\n"))
        #expect(sent.contains("name=\"prompt\"") && sent.contains("name=\"mask\""))
    }

    /// Gemini is asked for more than 1K only of a model that makes it, with a picture sent larger than usual.
    @Test(arguments: [("gemini-3-pro-image", 1600, true), ("gemini-3-pro-image", 1200, false), ("gemini-2.5-flash-image", 1600, false)])
    func geminiIsAskedForALargerResult(model: String, width: Int, asks: Bool) async throws {
        let picture = try AIImageService.png(Self.gray(64, 48, mask: false)).base64EncodedString()
        let server = try await StubServer(answer: try JSONSerialization.data(withJSONObject: [
            "candidates": [["content": ["parts": [["inlineData": ["data": picture]]]]]],
        ]))
        defer { server.stop() }
        var config = AIProviderConfig(kind: .gemini)
        config.baseURL = "http://127.0.0.1:\(server.port)/v1beta"
        config.model = model
        let request = AIImageRequest(task: .fill, image: try Self.gray(width, 64, mask: false), mask: try Self.gray(width, 64, mask: true),
                                     prompt: "a boat", count: 1, expansion: nil)
        let images = try await AIImageService.generate(request, with: config, key: "test") { _ in }
        #expect(images.map(\.width) == [width])
        let sent = String(decoding: server.received, as: UTF8.self)
        #expect(sent.contains("\"imageSize\":\"2K\"") == asks)
    }

    private static func gray(_ width: Int, _ height: Int, mask: Bool) throws -> CGImage {
        let context = try BrushRaster.context(width: width, height: height, mask: mask)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }
}

/// Takes one HTTP request on this Mac, keeps its bytes and answers with `answer`.
private nonisolated final class StubServer: @unchecked Sendable {
    private let listener: NWListener
    private let lock = NSLock()
    private var bytes = Data()
    private(set) var port: UInt16 = 0
    var received: Data { lock.withLock { self.bytes } }

    init(answer: Data) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            self?.read(connection, answer: answer)
        }
        let listener = listener
        port = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): continuation.resume(throwing: error)
                default: return
                }
                listener.stateUpdateHandler = nil
            }
            listener.start(queue: .global())
        }
    }

    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, answer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, ended, error in
            guard let self else { return }
            if let data { lock.withLock { self.bytes.append(data) } }
            guard complete(received) else {
                if !ended, error == nil { read(connection, answer: answer) }
                return
            }
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(answer.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + answer, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    /// Whether the body its headers announce has all come.
    private func complete(_ request: Data) -> Bool {
        guard let end = request.range(of: Data("\r\n\r\n".utf8)) else { return false }
        let head = String(decoding: request[..<end.lowerBound], as: UTF8.self).lowercased()
        // A return and line feed are one character to Swift, so the number is read by what is in it.
        let length = head.components(separatedBy: "content-length:").last.flatMap {
            Int($0.drop { $0 == " " }.prefix { $0.isNumber })
        } ?? 0
        return request.distance(from: end.upperBound, to: request.endIndex) >= length
    }
}
