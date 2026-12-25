import CoreGraphics
import CoreML
import Foundation
import Observation

/// What in a picture is hair, skin and clothes, from Google's Selfie Multiclass model (MediaPipe, Apache-2.0), 16 MB: for
/// Camera Raw's Clothes mask, and for skin and hair where macOS has no finder of its own (`PeopleSegments`). It isn't in the
/// app, and nothing fetches it but the Download button in Settings › AI (`SelfieModelDownload`): whoever else wants it asks
/// `isReady`, and goes without.
nonisolated struct SelfieModel: Sendable {
    /// Where the files are published, and what each must be.
    var source = URL(string: "https://github.com/kpgalligan/doctored-models/releases/download/mediapipe-selfie-multiclass-256x256-coreml-1/")!
    var package = ModelPackage(files: [
        .init(name: "selfie_multiclass_256x256-Manifest.json", path: "Manifest.json",
              sha256: "04735bcd9171e169a68f08879bdb00962d5e27890b44bf6243eee4b4b78a5f05"),
        .init(name: "selfie_multiclass_256x256-model.mlmodel", path: "Data/com.apple.CoreML/model.mlmodel",
              sha256: "8c636fc6029188ff19bb313f6918fda0d6ecf642668d925a7cefa2125337ea86"),
        .init(name: "selfie_multiclass_256x256-weight.bin", path: "Data/com.apple.CoreML/weights/weight.bin",
              sha256: "19be63ebfc121cc84cfdbf9451a791ae473fc1c238d1d6696b07f17f8ab7cd3e"),
    ])
    /// How many bytes the files are together.
    var size: Int64 = 16_607_746
    /// Where the models are kept: Application Support.
    var home = (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("Compositor", isDirectory: true)

    /// The compiled model, kept between launches, in a folder named for its weights as the other models' are.
    var folder: URL { home.appendingPathComponent("Selfie Model \(package.files.last!.sha256.prefix(12))", isDirectory: true) }
    private var compiled: URL { folder.appendingPathComponent("SelfieMulticlass.mlmodelc", isDirectory: true) }

    /// Whether it has been downloaded, and so works.
    var isReady: Bool { FileManager.default.fileExists(atPath: compiled.path) }

    /// Fetches it, compiled, into a temporary folder, and sees that it opens. Only for `SelfieModelDownload`.
    func fetched(progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let size = Double(size)
        let built = try await package.compiled(from: source) { progress(min(1, Double($0) / size)) }
        do { _ = try Self.open(built) } catch {
            try? FileManager.default.removeItem(at: built)
            throw error
        }
        return built
    }
    func keep(_ built: URL) throws { try ModelPackage.keep(built, at: compiled) }
    func delete() throws { try FileManager.default.removeItem(at: folder) }

    private static func open(_ url: URL) throws -> MLModel {
        // It takes a fiftieth of a second on the processor alone, no longer than on the Neural Engine, and opens sooner there.
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        return try MLModel(contentsOf: url, configuration: configuration)
    }

    /// How much of each place of a picture is each thing, coarse: the model sees the picture in squares of `side` places.
    struct Shares: Sendable {
        enum Thing: Int, CaseIterable, Sendable { case background, hair, bodySkin, faceSkin, clothes, others }
        /// The square the model takes.
        static let side = 256
        /// The longest side they are laid out at.
        static let longestSide = 1280
        let width: Int, height: Int
        /// All the places for each thing in turn, rows top-down: 0…1, at each place 1 in all.
        let values: [Float]

        /// All of `things` together.
        func plane(_ things: Thing...) -> [Float] {
            let count = width * height
            var result = [Float](repeating: 0, count: count)
            for thing in things { for i in 0..<count { result[i] += values[thing.rawValue * count + i] } }
            return result
        }
    }

    /// What it finds in `image`; nil where it hasn't been downloaded. The picture is looked at whole, squashed into the model's
    /// square, and again in squares as high or as wide as it is, one beside the other: whole, a sleeve that fills a corner is
    /// known for what it is, and in the squares nothing is squashed and small people are larger. The two are averaged. A copy of
    /// the model that no longer opens goes, so it can be downloaded afresh.
    func shares(in image: CGImage) -> Shares? {
        guard isReady else { return nil }
        guard let model = try? Self.open(compiled) else {
            try? delete()
            return nil
        }
        // Drawn at 8 bits first: Core ML takes a 16-bit or HDR layer's pixels no other way.
        let scale = min(1, Double(Shares.longestSide) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let copy = Self.drawn(image, width: width, height: height) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        guard var found = Self.look(model, at: copy, in: [whole], width: width, height: height) else { return nil }
        let squares = Self.squares(width: width, height: height)
        if squares.count > 1 {
            guard let close = Self.look(model, at: copy, in: squares, width: width, height: height) else { return nil }
            for i in found.indices { found[i] = (found[i] + close[i]) / 2 }
        }
        return Shares(width: width, height: height, values: found)
    }

    /// Squares side by side over the longer side of a picture, each over the next by two fifths or more.
    static func squares(width: Int, height: Int) -> [CGRect] {
        let side = min(width, height), rest = max(width, height) - side
        let steps = Int((Double(rest) / (Double(side) * 0.6)).rounded(.up))
        return (0...steps).map { step in
            let along = steps == 0 ? 0 : rest * step / steps
            return CGRect(x: width > height ? along : 0, y: width > height ? 0 : along, width: side, height: side)
        }
    }

    private static func drawn(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// What `model` finds in each of `parts` of `image`, laid out over it. Where parts lie over one another, each counts for
    /// less toward its ends, where it sees less of what is round a place.
    private static func look(_ model: MLModel, at image: CGImage, in parts: [CGRect], width: Int, height: Int) -> [Float]? {
        let side = Shares.side, things = Shares.Thing.allCases.count, count = width * height
        var sums = [Float](repeating: 0, count: count * things), weights = [Float](repeating: 0, count: count)
        for part in parts {
            guard let piece = image.cropping(to: part), let small = drawn(piece, width: side, height: side),
                  let input = try? MLFeatureValue(cgImage: small, pixelsWide: side, pixelsHigh: side, pixelFormatType: kCVPixelFormatType_32BGRA, options: nil),
                  let output = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input])),
                  let array = output.featureValue(for: "classes")?.multiArrayValue, array.count == things * side * side else { return nil }
            let found = MLShapedArray<Float>(converting: array).scalars
            let x0 = Int(part.minX), y0 = Int(part.minY), across = Int(part.width), down = Int(part.height)
            /// Each pixel along a side of the part: the places before and after it, how far it is on to the second, and its weight.
            func steps(_ length: Int) -> [(from: Int, to: Int, on: Float, weight: Float)] {
                (0..<length).map { i in
                    let at = min(Float(side - 1), max(0, (Float(i) + 0.5) * Float(side) / Float(length) - 0.5)), from = Int(at)
                    return (from, min(side - 1, from + 1), at - Float(from), min(Float(i) + 0.5, Float(length - i) - 0.5) * 2 / Float(length) + 0.02)
                }
            }
            let columns = steps(across), rows = steps(down)
            for y in 0..<down { for x in 0..<across { weights[(y0 + y) * width + x0 + x] += min(rows[y].weight, columns[x].weight) } }
            found.withUnsafeBufferPointer { found in
                sums.withUnsafeMutableBufferPointer { sums in
                    nonisolated(unsafe) let sums = sums, found = found
                    DispatchQueue.concurrentPerform(iterations: things) { thing in
                        for y in 0..<down {
                            let row = rows[y], above = (thing * side + row.from) * side, below = (thing * side + row.to) * side
                            let into = thing * count + (y0 + y) * width + x0
                            for x in 0..<across {
                                let column = columns[x]
                                let top = found[above + column.from] * (1 - column.on) + found[above + column.to] * column.on
                                let bottom = found[below + column.from] * (1 - column.on) + found[below + column.to] * column.on
                                sums[into + x] += (top * (1 - row.on) + bottom * row.on) * min(row.weight, column.weight)
                            }
                        }
                    }
                }
            }
        }
        for thing in 0..<things { for i in 0..<count { sums[thing * count + i] /= weights[i] } }
        return sums
    }
}

/// The download of `SelfieModel`, and the only thing that starts one: the card in Settings › AI. It is the app's, not the
/// Settings window's, and goes on when that closes.
@Observable
final class SelfieModelDownload {
    static let shared = SelfieModelDownload()

    enum State: Equatable {
        case absent
        /// How much of it has come, 0…1.
        case downloading(Double)
        case ready
    }
    private(set) var state = State.absent
    /// Why the last download came to nothing.
    private(set) var problem: String?
    @ObservationIgnored let model: SelfieModel
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Which download is the one that counts: one that was cancelled may take a moment to end.
    @ObservationIgnored private var run = 0

    init(_ model: SelfieModel = SelfieModel()) {
        self.model = model
        refresh()
    }

    /// Looks again whether the model is there: a copy that no longer opens goes when it is used.
    func refresh() {
        guard task == nil else { return }
        state = model.isReady ? .ready : .absent
    }

    /// Starts the download, unless it is under way or the model is there already.
    func start() {
        refresh()
        guard state == .absent else { return }
        problem = nil
        state = .downloading(0)
        run += 1
        let run = run, model = model
        task = Task.detached(priority: .userInitiated) {
            let fetched: Result<URL, any Error>
            do {
                fetched = .success(try await model.fetched { share in
                    Task { @MainActor in self.advance(to: share, in: run) }
                })
            } catch { fetched = .failure(error) }
            await self.finish(fetched, in: run)
        }
    }

    /// Stops the download. Nothing of it stays.
    func cancel() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        run += 1
        refresh()
    }

    /// Takes the model off this Mac.
    func delete() {
        guard task == nil else { return }
        do { try model.delete(); problem = nil } catch { problem = error.localizedDescription }
        refresh()
    }

    private func advance(to share: Double, in run: Int) {
        guard run == self.run, case .downloading(let now) = state, share >= now + 0.01 || share == 1 else { return }
        state = .downloading(share)
    }

    private func finish(_ fetched: Result<URL, any Error>, in run: Int) {
        guard run == self.run else {
            if case .success(let built) = fetched { try? FileManager.default.removeItem(at: built) }
            return
        }
        do {
            let built = try fetched.get()
            defer { try? FileManager.default.removeItem(at: built) }
            try model.keep(built)
        } catch { problem = Self.words(for: error) }
        task = nil
        refresh()
    }

    /// What went wrong, as the card says it.
    static func words(for error: any Error) -> String {
        guard let error = error as? URLError else { return String(localized: "The model couldn’t be kept on this Mac: \(error.localizedDescription)") }
        switch error.code {
        case .cannotDecodeContentData: return String(localized: "What came isn’t the model as it was published, so nothing of it was kept. Try again.")
        case .badServerResponse: return String(localized: "GitHub, where the model is published, didn’t send it. Try again later.")
        default: return String(localized: "GitHub, where the model is published, couldn’t be reached. The download needs the internet, this once: check the connection and try again.")
        }
    }
}
