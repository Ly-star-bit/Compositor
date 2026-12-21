import CoreGraphics
import CoreML
import CryptoKit
import Foundation

/// Which way each part of a photo faces, from MoGe-2 (Microsoft, MIT), for Lighting Effects' detailed shape: a nose,
/// brows, lips and a jaw as the depth and its rounding can't give them. It's large (about 190 MB), so it isn't in the
/// app and isn't fetched until asked for: the first time Detailed Shape is turned on it's downloaded as the .zip it is
/// published as, checked against the fingerprint below, unpacked, compiled and kept in Application Support. Until
/// then, or without a connection, `normals` is nil and the light goes by the depth and its rounding.
nonisolated enum NormalModel {
    /// Where the model is published, as a Core ML package in a .zip, and what the .zip must be.
    static var source = URL(string: "https://github.com/john-rocky/CoreML-Models/releases/download/moge2-v1/MoGe2_ViTB_Normal_504.mlpackage.zip")!
    static let sha256 = "f60cfb4804707a489d99e24453188cd31ddcabb299bbf6da4507edc9cecbf9e7"
    /// The square the model takes, the picture fitted into it with bars across what it leaves.
    static let side = 504

    /// The compiled model, kept between launches, in a folder named for the .zip it came from.
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Compositor/Shape Model \(sha256.prefix(12))", isDirectory: true)
    }
    private static var compiled: URL { folder.appendingPathComponent("MoGe2.mlmodelc", isDirectory: true) }

    private static let state = State()
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var model: MLModel?
        var loading: Task<Bool, Never>?
        /// The last image worked out, held so another can't take its place in memory and be mistaken for it.
        var cached: (image: CGImage, normals: NormalMap)?
    }

    /// Whether the model is loaded and `normals` works.
    static var isReady: Bool { state.lock.withLock { state.model != nil } }
    /// Whether it has been downloaded already, so loading it needs no connection.
    static var isDownloaded: Bool { FileManager.default.fileExists(atPath: compiled.path) }

    /// Loads the model, downloading, unpacking and compiling it the first time. True once it's ready; false if it
    /// couldn't be had (no connection, a file that doesn't match), to be tried again next time.
    @discardableResult static func prepare() async -> Bool {
        let task: Task<Bool, Never> = state.lock.withLock {
            if state.model != nil { return Task { true } }
            if let loading = state.loading { return loading }
            let loading = Task.detached(priority: .userInitiated) { await load() }
            state.loading = loading
            return loading
        }
        let ready = await task.value
        state.lock.withLock { state.loading = nil }
        return ready
    }

    private static func load() async -> Bool {
        do {
            if !FileManager.default.fileExists(atPath: compiled.path) { try await download() }
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .all
            let model = try MLModel(contentsOf: compiled, configuration: configuration)
            state.lock.withLock { state.model = model }
            return true
        } catch {
            // A broken copy goes, so the next try downloads afresh.
            try? FileManager.default.removeItem(at: compiled)
            return false
        }
    }

    /// The .zip fetched and checked whole, unpacked into a folder of its own, and its package compiled into place.
    private static func download() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("ShapeModel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let (fetched, response) = try await URLSession.shared.download(from: source)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        let zip = work.appendingPathComponent("model.zip")
        try FileManager.default.moveItem(at: fetched, to: zip)
        guard try digest(of: zip) == sha256 else { throw URLError(.cannotDecodeContentData) }
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try ZipArchive.extract(zip, into: unpacked)
        guard let package = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "mlpackage" }) else { throw URLError(.cannotDecodeContentData) }
        let built = try await MLModel.compileModel(at: package)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: compiled)
        try FileManager.default.moveItem(at: built, to: compiled)
    }

    /// The file's SHA-256, read a piece at a time: the .zip is too big to hold twice.
    static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let piece = try handle.read(upToCount: 1 << 22), !piece.isEmpty { hasher.update(data: piece) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Which way each part of `image` faces, over a `width` × `height` grid (rows top-down): nil until the model is
    /// ready. The picture is fitted into the model's square whole, not squashed into it, so its slopes keep their
    /// proportions.
    static func normals(for image: CGImage, width: Int, height: Int) -> NormalMap? {
        let (model, cached) = state.lock.withLock { (state.model, state.cached) }
        guard let model else { return nil }
        if let cached, cached.image === image, cached.normals.width == width, cached.normals.height == height { return cached.normals }
        let scale = Double(side) / Double(max(image.width, image.height))
        let fitted = (width: max(1, Int((Double(image.width) * scale).rounded())), height: max(1, Int((Double(image.height) * scale).rounded())))
        let left = (side - fitted.width) / 2, top = (side - fitted.height) / 2
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        // Rows run up in the context: the picture's top `top` rows down from the square's.
        context.draw(image, in: CGRect(x: left, y: side - top - fitted.height, width: fitted.width, height: fitted.height))
        guard let square = context.makeImage(),
              let input = try? MLFeatureValue(cgImage: square, pixelsWide: side, pixelsHigh: side, pixelFormatType: kCVPixelFormatType_32BGRA,
                                              options: nil),
              let name = model.modelDescription.inputDescriptionsByName.keys.first,
              let output = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: [name: input])),
              let array = output.featureValue(for: "normal")?.multiArrayValue, array.count == side * side * 3 else { return nil }
        let values = MLShapedArray<Float>(converting: array).scalars
        // Each place of the grid from the four nearest of the model's, within the picture's part of the square.
        var normals = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            let fy = min(Float(side - 1), max(0, Float(top) + (Float(y) + 0.5) * Float(fitted.height) / Float(height) - 0.5))
            let y0 = Int(fy), y1 = min(side - 1, y0 + 1), ty = fy - Float(y0)
            for x in 0..<width {
                let fx = min(Float(side - 1), max(0, Float(left) + (Float(x) + 0.5) * Float(fitted.width) / Float(width) - 0.5))
                let x0 = Int(fx), x1 = min(side - 1, x0 + 1), tx = fx - Float(x0)
                for c in 0..<3 {
                    let a = values[(y0 * side + x0) * 3 + c], b = values[(y0 * side + x1) * 3 + c]
                    let d = values[(y1 * side + x0) * 3 + c], e = values[(y1 * side + x1) * 3 + c]
                    normals[(y * width + x) * 3 + c] = (a * (1 - tx) + b * tx) * (1 - ty) + (d * (1 - tx) + e * tx) * ty
                }
            }
        }
        let map = NormalMap(values: normals, width: width, height: height)
        state.lock.withLock { state.cached = (image, map) }
        return map
    }
}

/// Which way each part of a photo faces, from `NormalModel`: `width` × `height` normals, rows top-down, as the model
/// gives them — x to the right, y down, and z away from the camera, so a surface facing it has z near −1.
nonisolated struct NormalMap: Sendable {
    let values: [Float]
    let width: Int
    let height: Int
}
