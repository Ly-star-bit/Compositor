import CoreGraphics
import Foundation

/// The vendored engine's C interface (`ThirdParty/SpektraEngine/include/spektralab/spk_engine.h`) as Swift objects
/// that release what they hold. A failure's message is per thread, so it is read right after the call that failed.
nonisolated final class FilmEngine {
    fileprivate let engine: OpaquePointer

    init(data: URL) throws {
        guard let engine = spk_engine_create(data.path, nil) else { throw FilmEngine.failure(nil) }
        self.engine = engine
    }

    deinit { spk_engine_destroy(engine) }

    private static let sharing = NSLock()
    nonisolated(unsafe) private static var kept: FilmEngine?

    /// The one engine, made when first asked for and kept, since compiling its kernels takes a moment. Film Simulation
    /// and Filter › Diffusion Filter both use it; `trim` gives back what a render took, and `forget` the engine.
    static func shared() throws -> FilmEngine {
        sharing.lock()
        defer { sharing.unlock() }
        if let kept { return kept }
        let made = try FilmEngine(data: FilmCatalog.dataDirectory())
        kept = made
        return made
    }

    /// Lets the shared engine go once nothing is using it; the next to ask makes another.
    static func forget() {
        sharing.lock()
        defer { sharing.unlock() }
        kept = nil
    }

    /// The camera's diffusion filter alone, over linear premultiplied RGBA floats, in place (`spk_diffuse`).
    func diffuse(_ rgba: UnsafeMutablePointer<Float>, width: Int, height: Int, _ values: [String: FilmValue]) throws {
        let json = String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
        let status = spk_diffuse(engine, rgba, UInt32(width), UInt32(height), json)
        trim()
        guard status == spk_status(SPK_OK) else { throw FilmEngine.failure(engine) }
    }

    fileprivate static func failure(_ engine: OpaquePointer?) -> FilmError {
        let reason = String(cString: spk_last_error(engine))
        // The one refusal the window's own sliders can reach: some films can't take that much contrast or coupling.
        if reason.contains("no usable neutral contrast") {
            return FilmError(message: String(localized: "This film can’t be developed with that much Film contrast or Coupler amount. Turn one of them down."))
        }
        return FilmError(message: reason.isEmpty
            ? String(localized: "The film engine failed.")
            : String(localized: "The film engine failed: \(reason)"))
    }

    /// Gives the render buffers back to the system.
    func trim() { _ = spk_trim_pool(engine, 0) }

    /// One row of the engine's `params_schema`.
    struct Field: Decodable {
        let name: String
        let type: String
        let layer: String
        let `default`: FilmValue
        let range: [Double]?
    }

    func schema() throws -> [Field] {
        struct Reply: Decodable { let fields: [Field] }
        return try JSONDecoder().decode(Reply.self, from: Data(String(cString: spk_params_schema(engine)).utf8)).fields
    }

    /// The film gauges the film edge can draw. Needs no engine.
    static func formats() throws -> [FilmEdgeFormat] {
        var reply: UnsafeMutablePointer<CChar>?
        guard spk_overscan_formats(&reply) == spk_status(SPK_OK), let reply else { throw failure(nil) }
        defer { spk_string_free(reply) }
        struct Format: Decodable { let name: String; let film_mm, across_mm, along_mm: Double }
        struct Reply: Decodable { let formats: [Format] }
        return try JSONDecoder().decode(Reply.self, from: Data(String(cString: reply).utf8)).formats.map {
            FilmEdgeFormat(name: $0.name, filmMM: $0.film_mm, acrossMM: $0.across_mm, alongMM: $0.along_mm)
        }
    }
}

/// One frame open in the engine: its source on the GPU, its parameters and its cached negatives.
nonisolated final class FilmEngineSession {
    /// Held so the engine outlives the session.
    private let engine: FilmEngine
    private let session: OpaquePointer
    /// Every parameter as the engine now holds it.
    private(set) var params: [String: FilmValue]

    /// `pixels` is tightly packed linear ProPhoto RGB, which the engine copies. `delta` is what differs from its
    /// defaults; `product_defaults` makes exposure compensation brighten and darken the finished print.
    init(engine: FilmEngine, pixels: [Float], width: Int, height: Int, delta: [String: FilmValue]) throws {
        var values = delta
        values["product_defaults"] = .bool(true)
        let json = try Self.json(values)
        var reply: UnsafeMutablePointer<CChar>?
        let opened = pixels.withUnsafeBufferPointer { buffer -> OpaquePointer? in
            var image = spk_image(data: buffer.baseAddress, width: UInt32(width), height: UInt32(height), channels: 3)
            return spk_open(engine.engine, &image, json, &reply)
        }
        guard let opened else { throw FilmEngine.failure(engine.engine) }
        defer { spk_string_free(reply) }
        do {
            params = try Self.params(reply)
        } catch {
            spk_session_release(opened)
            throw error
        }
        self.engine = engine
        session = opened
    }

    deinit { spk_session_release(session) }

    /// Changes `delta` and keeps the rest. After a failure the session may be half changed: drop it.
    func set(_ delta: [String: FilmValue]) throws {
        var reply: UnsafeMutablePointer<CChar>?
        guard spk_set_params(session, try Self.json(delta), &reply) == spk_status(SPK_OK) else {
            throw FilmEngine.failure(engine.engine)
        }
        defer { spk_string_free(reply) }
        params = try Self.params(reply)
    }

    /// A tier's print, developing the negative first when there is none to print again. `body` sees the
    /// engine's RGBA16 rows, `stride` pixels apart, which are gone once it returns.
    func render<T>(_ tier: FilmTier, _ body: (_ pixels: UnsafePointer<UInt16>, _ width: Int, _ height: Int,
                                              _ stride: Int) throws -> T) throws -> T {
        var result = spk_result()
        guard spk_reprint(session, tier.rawValue, &result) == spk_status(SPK_OK) else {
            throw FilmEngine.failure(engine.engine)
        }
        defer { spk_result_free(&result) }
        guard let pixels = result.rgba16 else { throw FilmEngine.failure(engine.engine) }
        return try body(pixels, Int(result.width), Int(result.height), Int(result.row_stride_px))
    }

    private static func json(_ values: [String: FilmValue]) throws -> String {
        do {
            return String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
        } catch {
            throw FilmError(message: String(localized: "A film setting is not a number."))
        }
    }

    /// The `params` of an `open` or `set_params` reply.
    private static func params(_ reply: UnsafeMutablePointer<CChar>?) throws -> [String: FilmValue] {
        struct Reply: Decodable { let params: [String: FilmValue] }
        guard let reply else { throw FilmError(message: String(localized: "The film engine failed.")) }
        return try JSONDecoder().decode(Reply.self, from: Data(String(cString: reply).utf8)).params
    }
}
