import Compression
import CoreGraphics
import CoreImage
import Foundation

/// A Lighting Effects layer's settings (`AdjustmentKind.lighting`): the panel's lamps and sliders, and what was read in the
/// picture under the layer, which the light falls on. Reading it takes the depth model and looks for the subject and its
/// faces, so it is done as the panel is used and kept in the project: the layer looks the same on a machine without the
/// model, and a change to what's under it doesn't move the light until the panel is opened again.
nonisolated struct LightingLayerSettings: Codable, Equatable, Sendable {
    /// The lamps stand at places in the document's pixels.
    var relight = RelightSettings()
    /// Where the picture that was read lies in the document: what takes its unit places (across, rows running down) there.
    /// Nil: the whole document.
    var place: CGAffineTransform?
    /// The project's file holding `analysis`, as saved.
    var analysisFile: String?
    /// What was read; nil until the panel, or the canvas, has.
    var analysis: LightingAnalysis?

    private enum CodingKeys: String, CodingKey { case relight, place, analysisFile }

    /// Alike when they light alike: the file's name is only where it's kept.
    static func == (a: Self, b: Self) -> Bool { a.relight == b.relight && a.place == b.place && a.analysis === b.analysis }

    init() {}
    /// A new layer on a canvas `size`: all of it, with the lamp above and to the left.
    init(canvas size: CGSize) {
        place = CGAffineTransform(scaleX: size.width, y: size.height)
        relight.place(in: CGRect(origin: .zero, size: size))
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        relight = try values.decodeIfPresent(RelightSettings.self, forKey: .relight) ?? RelightSettings()
        place = try values.decodeIfPresent(CGAffineTransform.self, forKey: .place)
        analysisFile = try values.decodeIfPresent(String.self, forKey: .analysisFile)
    }

    var isValid: Bool {
        func sound(_ values: [CGFloat]) -> Bool { values.allSatisfy { $0.isFinite && abs($0) < 1e7 } }
        return relight == relight.normalized
            && relight.lamps.allSatisfy { $0.position.map { sound([$0.x, $0.y]) } ?? true }
            && (place.map { sound([$0.a, $0.b, $0.c, $0.d, $0.tx, $0.ty]) && abs($0.a * $0.d - $0.b * $0.c) > 1e-6 } ?? true)
    }

    /// `place`, on a document `canvas` large.
    func placement(on canvas: CGSize) -> CGAffineTransform { place ?? CGAffineTransform(scaleX: canvas.width, y: canvas.height) }

    /// This lighting after the canvas under it changed, `canvas` its size before: the lamps and what was read go where `point`
    /// takes them, so they stay on the same content. A perspective is followed only as near as a parallelogram does.
    func moved(canvas: CGSize, _ point: (CGPoint) -> CGPoint) -> Self {
        var result = self
        for index in result.relight.lamps.indices { result.relight.lamps[index].position = result.relight.lamps[index].position.map(point) }
        let map = placement(on: canvas)
        let origin = point(CGPoint.zero.applying(map)), across = point(CGPoint(x: 1, y: 0).applying(map))
        let down = point(CGPoint(x: 0, y: 1).applying(map))
        result.place = CGAffineTransform(a: across.x - origin.x, b: across.y - origin.y, c: down.x - origin.x, d: down.y - origin.y,
                                         tx: origin.x, ty: origin.y)
        return result
    }

    /// `image`, which `toImage` takes the document into, lit by this layer on a document `canvas` large with what `analysis`
    /// read; as it is without that.
    func lit(_ image: CIImage, reading analysis: LightingAnalysis?, toImage: CGAffineTransform, canvas: CGSize) throws -> CIImage {
        guard let analysis, !image.extent.isEmpty, !image.extent.isInfinite else { return image }
        let map = placement(on: canvas), back = map.inverted()
        let lights = relight.lamps.map { lamp in lamp.position.map { $0.applying(back) } ?? Relighting.defaultLight }
        return try Relighting.lit(image, analysis: analysis, settings: relight, lights: lights, place: map.concatenating(toImage))
    }

    /// The layer on `image`, which shows `region` of the document (all of it at one unit a pixel without one). One another
    /// program wrote has nothing read yet: it is read here, which only the whole picture can be.
    func apply(_ image: CGImage, region: CGRect?, document: CGSize?, sixteenBit: Bool) throws -> CGImage {
        let region = region ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard region.width > 0, region.height > 0, !relight.isIdentity else { return image }
        let canvas = document ?? region.size
        var read = analysis, lighting = self
        if read == nil {
            guard region.insetBy(dx: -1, dy: -1).contains(CGRect(origin: .zero, size: canvas)) else { return image }
            read = try LightingAnalysis.reading(image, settings: relight)
            lighting.place = nil
        }
        // Core Image's rows run up from the image's foot, the document's down from its top.
        let across = CGFloat(image.width) / region.width, down = CGFloat(image.height) / region.height
        let toImage = CGAffineTransform(a: across, b: 0, c: 0, d: -down, tx: -region.minX * across,
                                        ty: CGFloat(image.height) + region.minY * down)
        let lit = try lighting.lit(CIImage(cgImage: image), reading: read, toImage: toImage, canvas: canvas)
        return try sixteenBit ? DeepLayer.render(lit, width: image.width, height: image.height, hdr: DeepLayer.isHDR(image))
            : PixelAdjust.render(lit, width: image.width, height: image.height, isMask: false)
    }
}

/// What was read in a picture for lighting it: the surface its depth, subject and faces make (`Relighting.Shape`), and the
/// masks the light goes by. Never changed once made.
nonisolated final class LightingAnalysis: @unchecked Sendable, CustomStringConvertible {
    /// The longer side a picture is read at, and its masks are kept at.
    static let readSide = 2048
    /// The most a project's file holds, packed or unpacked.
    static let byteLimit = 64 * 1024 * 1024

    let id = UUID()
    let shape: Relighting.Shape
    let subject: CGImage?
    let skin: CGImage?
    let irises: CGImage?
    let eyes: [Relighting.Features.Eye]
    /// The skin's evening (`Relighting.Features.evening`) as an image; nil without skin.
    let evening: CIImage?
    private let evened: (values: [Float], width: Int, height: Int)
    /// Read for lighting the subject only, and with the shape model's normals asked for.
    let subjectOnly: Bool
    let detailed: Bool
    /// A small copy of the picture it was read in, to tell when that has changed.
    private let fingerprint: [UInt8]

    /// What tells one from another where a layer is written out, as in the canvas's record of what it drew.
    var description: String { "analysis \(id)" }

    private init(shape: Relighting.Shape, subject: CGImage?, skin: CGImage?, irises: CGImage?, eyes: [Relighting.Features.Eye],
                 evened: (values: [Float], width: Int, height: Int), subjectOnly: Bool, detailed: Bool, fingerprint: [UInt8]) {
        self.shape = shape
        self.subject = subject
        self.skin = skin
        self.irises = irises
        self.eyes = eyes
        self.evened = evened
        self.subjectOnly = subjectOnly
        self.detailed = detailed
        self.fingerprint = fingerprint
        evening = evened.values.isEmpty ? nil : CIImage(bitmapData: evened.values.withUnsafeBufferPointer { Data(buffer: $0) },
                                                        bytesPerRow: evened.width * 16, size: CGSize(width: evened.width, height: evened.height),
                                                        format: .RGBAf, colorSpace: nil)
    }

    /// Reads `picture` as `settings` ask, with whatever models are loaded.
    static func reading(_ picture: CGImage, settings: RelightSettings) throws -> LightingAnalysis {
        let small = try reduced(picture, to: readSide)
        let subject = try? RimLighting.outline(small)
        let shape = try Relighting.shape(for: small, subject: subject, subjectOnly: settings.subjectOnly, detailed: settings.detailedShape)
        let features = Relighting.features(of: small)
        func kept(_ mask: CGImage?) throws -> CGImage? { try mask.map { try Gray($0).image() } }
        return LightingAnalysis(shape: shape, subject: try kept(subject), skin: try kept(features.skin), irises: try kept(features.irises),
                                eyes: features.eyes, evened: (features.evening, features.evenWidth, features.evenHeight),
                                subjectOnly: settings.subjectOnly, detailed: settings.detailedShape,
                                fingerprint: try fingerprint(of: picture))
    }

    /// Whether `picture` is still the one that was read, near enough.
    func matches(_ picture: CGImage) -> Bool {
        guard let other = try? Self.fingerprint(of: picture), other.count == fingerprint.count else { return false }
        var total = 0, most = 0
        for (a, b) in zip(fingerprint, other) {
            let apart = abs(Int(a) - Int(b))
            total += apart
            most = max(most, apart)
        }
        return total <= other.count * 2 && most <= 32
    }

    /// Whether reading again would give more: `settings` ask for another surface, or a model is here that wasn't.
    func isStale(for settings: RelightSettings) -> Bool {
        settings.subjectOnly != subjectOnly || settings.detailedShape != detailed
            || (!shape.hasDepth && DepthModel.isReady) || (detailed && !shape.hasNormals && NormalModel.isReady)
    }

    /// `image` no larger than `side` on its longer side.
    private static func reduced(_ image: CGImage, to side: Int) throws -> CGImage {
        let longer = max(image.width, image.height)
        guard longer > side else { return image }
        let scale = Double(side) / Double(longer)
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        let context = try drawn(image, width: width, height: height)
        guard let result = context.makeImage() else { throw ExportError.render }
        return result
    }

    /// `image` drawn smoothly into 8-bit sRGB `width` × `height`.
    private static func drawn(_ image: CGImage, width: Int, height: Int) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ExportError.render }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private static func fingerprint(of picture: CGImage) throws -> [UInt8] {
        let context = try drawn(picture, width: 32, height: 32)
        guard let data = context.data else { throw ExportError.render }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 32 * 32 * 4))
    }

    // MARK: The project's file

    /// "CPL1", the unpacked length (32 bits, low byte first), then a binary property list, packed with LZFSE.
    private static let magic = Data("CPL1".utf8)
    private let lock = NSLock()
    private var file: Data?

    private struct Stored: Codable {
        var width: Int, height: Int
        var hasDepth: Bool, hasNormals: Bool, subjectOnly: Bool, detailed: Bool
        var middle: CGPoint?
        var slopes: Channels, fields: Channels, surroundings: Channels, hair: Channels, weights: Channels, evening: Channels
        var evenWidth: Int, evenHeight: Int
        var subject: Gray?, skin: Gray?, irises: Gray?
        var eyes: [Relighting.Features.Eye]
        var fingerprint: Data
    }

    /// A grid's numbers kept to 16 bits, each channel by its own largest, as steps from the place before: smooth grids
    /// then pack small.
    private struct Channels: Codable {
        var scales: [Float]
        var steps: Data

        init(_ values: [Float], channels: Int) {
            let places = values.count / channels
            var scales = [Float](repeating: 1, count: channels)
            var steps = [Int16](repeating: 0, count: places * channels)
            for channel in 0..<channels {
                var most: Float = 0
                for place in 0..<places {
                    let size = abs(values[place * channels + channel])
                    if size.isFinite, size > most { most = size }
                }
                if most > 0 { scales[channel] = most / 32767 }
                var before: Int16 = 0
                for place in 0..<places {
                    let value = values[place * channels + channel] / scales[channel]
                    let level = value.isFinite ? Int16(max(-32767, min(32767, value.rounded()))) : 0
                    steps[channel * places + place] = (level &- before).littleEndian
                    before = level
                }
            }
            self.scales = scales
            self.steps = steps.withUnsafeBytes { Data($0) }
        }

        /// The numbers back, `places` of them in each of `channels`; none where none were kept.
        func values(places: Int, channels: Int) throws -> [Float] {
            if steps.isEmpty { return [] }
            guard scales.count == channels, scales.allSatisfy(\.isFinite), steps.count == places * channels * 2 else { throw ProjectError.invalid }
            var result = [Float](repeating: 0, count: places * channels)
            steps.withUnsafeBytes { bytes in
                for channel in 0..<channels {
                    var level: Int16 = 0
                    for place in 0..<places {
                        level &+= Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: (channel * places + place) * 2, as: Int16.self))
                        result[place * channels + channel] = Float(level) * scales[channel]
                    }
                }
            }
            return result
        }
    }

    /// A mask's levels, rows top-down.
    private struct Gray: Codable {
        var width: Int, height: Int
        var levels: Data

        /// `mask`'s levels, at its own size or `readSide` at the longest.
        init(_ mask: CGImage) throws {
            let scale = min(1, Double(LightingAnalysis.readSide) / Double(max(mask.width, mask.height)))
            width = max(1, Int((Double(mask.width) * scale).rounded()))
            height = max(1, Int((Double(mask.height) * scale).rounded()))
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = context.data else { throw ExportError.render }
            context.interpolationQuality = .high
            context.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height))
            levels = Data(bytes: data, count: width * height)
        }

        func image() throws -> CGImage {
            guard (1...4096).contains(width), (1...4096).contains(height), levels.count == width * height,
                  let provider = CGDataProvider(data: levels as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                throw ProjectError.invalid
            }
            return image
        }
    }

    /// The bytes a project keeps it in, made once.
    func fileData() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if let file { return file }
        let stored = Stored(width: shape.width, height: shape.height, hasDepth: shape.hasDepth, hasNormals: shape.hasNormals,
                            subjectOnly: subjectOnly, detailed: detailed, middle: shape.middle,
                            slopes: Channels(shape.slopes, channels: 4), fields: Channels(shape.fields, channels: 4),
                            surroundings: Channels(shape.surroundings, channels: 4), hair: Channels(shape.hair, channels: 4),
                            weights: Channels(shape.weights, channels: 1), evening: Channels(evened.values, channels: 4),
                            evenWidth: evened.width, evenHeight: evened.height, subject: try subject.map { try Gray($0) },
                            skin: try skin.map { try Gray($0) }, irises: try irises.map { try Gray($0) }, eyes: eyes,
                            fingerprint: Data(fingerprint))
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let plain = try encoder.encode(stored)
        guard plain.count <= Self.byteLimit else { throw ProjectError.tooLarge }
        var packed = [UInt8](repeating: 0, count: plain.count + plain.count / 8 + 4096)
        let size = plain.withUnsafeBytes { source in
            compression_encode_buffer(&packed, packed.count, source.bindMemory(to: UInt8.self).baseAddress!, source.count, nil, COMPRESSION_LZFSE)
        }
        guard size > 0 else { throw ExportError.render }
        var length = UInt32(plain.count).littleEndian
        var result = Self.magic
        withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
        result.append(contentsOf: packed[0..<size])
        file = result
        return result
    }

    /// What `data`, a project's file, holds. Throws when it isn't one.
    static func read(_ data: Data) throws -> LightingAnalysis {
        let data = Data(data)
        guard data.count > 8, data.count <= byteLimit, data.prefix(4) == magic else { throw ProjectError.invalid }
        let length = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
        guard length > 0, length <= byteLimit else { throw ProjectError.invalid }
        var plain = [UInt8](repeating: 0, count: length + 1)
        let size = data.dropFirst(8).withUnsafeBytes { source in
            compression_decode_buffer(&plain, plain.count, source.bindMemory(to: UInt8.self).baseAddress!, source.count, nil, COMPRESSION_LZFSE)
        }
        guard size == length else { throw ProjectError.invalid }
        let stored = try PropertyListDecoder().decode(Stored.self, from: Data(plain[0..<size]))
        guard (1...1024).contains(stored.width), (1...1024).contains(stored.height), (0...1024).contains(stored.evenWidth),
              (0...1024).contains(stored.evenHeight), stored.eyes.count <= 512, stored.fingerprint.count == 32 * 32 * 4,
              stored.middle.map({ $0.x.isFinite && $0.y.isFinite }) ?? true else { throw ProjectError.invalid }
        let places = stored.width * stored.height
        let slopes = try stored.slopes.values(places: places, channels: 4)
        guard slopes.count == places * 4 else { throw ProjectError.invalid }
        var shape = Relighting.Shape(width: stored.width, height: stored.height, slopes: slopes, hasDepth: stored.hasDepth)
        shape.hasNormals = stored.hasNormals
        shape.fields = try stored.fields.values(places: places, channels: 4)
        shape.surroundings = try stored.surroundings.values(places: places, channels: 4)
        shape.hair = try stored.hair.values(places: places, channels: 4)
        shape.weights = try stored.weights.values(places: places, channels: 1)
        shape.middle = stored.middle
        let evened = try stored.evening.values(places: stored.evenWidth * stored.evenHeight, channels: 4)
        let result = LightingAnalysis(shape: shape, subject: try stored.subject?.image(), skin: try stored.skin?.image(),
                                      irises: try stored.irises?.image(), eyes: stored.eyes,
                                      evened: (evened, stored.evenWidth, stored.evenHeight), subjectOnly: stored.subjectOnly,
                                      detailed: stored.detailed, fingerprint: Array(stored.fingerprint))
        // Saved again, it is written as it was read.
        result.file = data
        return result
    }
}

nonisolated extension Relighting {
    /// `image` lit with what was read before (`analysis`), where `place` puts that picture: its unit places (across, rows
    /// down) into the image's coordinates. `lights`, unit places, one for each lamp.
    static func lit(_ image: CIImage, analysis: LightingAnalysis, settings: RelightSettings, lights: [CGPoint],
                    place: CGAffineTransform) throws -> CIImage {
        let settings = settings.normalized
        guard !settings.isIdentity else { return image }
        let extent = image.extent
        let covered = settings.subjectOnly ? analysis.subject.map { coverage(of: $0, in: extent, edge: settings.edge, place: place) } : nil
        let skin = settings.skin > 0 ? analysis.skin.map {
            CIImage(cgImage: $0, options: [.colorSpace: NSNull()]).transformed(by: placing(width: $0.width, height: $0.height, place))
                .cropped(to: extent)
        } : nil
        let relit = try lit(image, coverage: covered, shape: analysis.shape, settings: settings, lights: lights, skin: skin,
                            evening: settings.flatten > 0 ? analysis.evening : nil, place: place)
        // Catch lights come from the strongest lamp.
        guard settings.catchLights > 0,
              let index = settings.lamps.indices.max(by: { settings.lamps[$0].strength < settings.lamps[$1].strength }),
              index < lights.count, settings.lamps[index].strength > 0 else { return relit }
        return caughtLights(in: relit, eyes: analysis.eyes, irises: analysis.irises, light: lights[index],
                            amount: settings.catchLights / 100 * min(1, settings.lamps[index].strength / 50), place: place)
    }
}

extension EditorSession {
    /// `snapshot` with only what lies under the layer `id` showing: what an adjustment layer works on.
    nonisolated static func snapshot(_ snapshot: ProjectSnapshot, under id: UUID) -> ProjectSnapshot {
        var manifest = snapshot.manifest
        // Keep records for live-mask references and group ancestry, but exclude the
        // adjustment itself and everything above it from the sampling image.
        let underneath = Set(LayerHierarchy.entries(manifest.layers).prefix { $0.layer.id != id }.map { $0.layer.id })
        for i in manifest.layers.indices where manifest.layers[i].isGroup != true && !underneath.contains(manifest.layers[i].id) {
            manifest.layers[i].isVisible = false
        }
        return ProjectSnapshot(manifest: manifest, images: snapshot.images, masks: snapshot.masks, animations: snapshot.animations)
    }

    // MARK: A Lighting Effects layer with nothing read yet

    /// Reads the picture under a Lighting Effects layer that has nothing read — one another program wrote into the project,
    /// or a copy carried from another photo — with the models this machine already has. Not a step of undo.
    func readLightingLayer(_ id: UUID) {
        guard adjustmentEditingID != id, !lightingReads.contains(id) else { return }
        lightingReads.insert(id)
        Task { await readLighting(layer: id) }
    }

    /// The same for every such layer of the document, waited for, before it is made into a picture without being shown.
    func readLightingLayers() async {
        for layer in document?.layers ?? [] where layer.adjustment?.kind == .lighting && layer.adjustment?.lightingSettings?.analysis == nil {
            lightingReads.insert(layer.id)
            await readLighting(layer: layer.id)
        }
    }

    /// A read that fails stays in `lightingReads`, so the canvas doesn't ask for it again at every frame.
    private func readLighting(layer id: UUID) async {
        func unread() -> LayerAdjustment? {
            let adjustment = document?.layers.first { $0.id == id }?.adjustment
            return adjustment?.kind == .lighting && adjustment?.lightingSettings?.analysis == nil ? adjustment : nil
        }
        guard let settings = unread()?.lighting.relight else { lightingReads.remove(id); return }
        if DepthModel.isDownloaded { await DepthModel.prepare() }
        if settings.detailedShape, NormalModel.isDownloaded { await NormalModel.prepare() }
        guard let snapshot = projectSnapshot(),
              let picture = try? await ImageExporter.shared.render(Self.snapshot(snapshot, under: id)).image,
              let analysis = try? await Task.detached(priority: .userInitiated, operation: {
                  try LightingAnalysis.reading(picture, settings: settings)
              }).value else { return }
        lightingReads.remove(id)
        guard var lighting = unread()?.lighting, adjustmentEditingID != id,
              let index = document?.layers.firstIndex(where: { $0.id == id }) else { return }
        lighting.analysis = analysis
        lighting.place = nil
        document?.layers[index].adjustment?.lightingSettings = lighting
        brushRevision += 1
    }

    // MARK: The panel

    /// A Lighting Effects layer's panel: the filter's, over the picture under the layer (`layer`), its lamps where the layer
    /// has them.
    func lightingEdit(for adjustment: LayerAdjustment, on layer: ImageLayer, canvas: CGSize) throws -> FilterEdit {
        var settings = FilterSettings()
        settings.relight = adjustment.lighting.relight
        let fresh = LightingLayerSettings(canvas: canvas).relight
        var placed: [CGPoint] = []
        for index in settings.relight.lamps.indices {
            let position = settings.relight.lamps[index].position
                ?? (index == 0 ? fresh.position! : Relighting.corner(of: CGRect(origin: .zero, size: canvas), awayFrom: placed))
            settings.relight.lamps[index].position = position
            placed.append(position)
        }
        return try FilterEdit(kind: .relight, layer: layer, selection: nil, settings: settings)
    }

    /// Reads the picture under the lighting layer whose panel is open when what the layer holds won't do: nothing yet, a
    /// picture that has changed since (looked for as the panel opens), another surface asked for, or a model that has
    /// come since.
    func readLighting(for edit: FilterEdit, opening: Bool = false) {
        guard filterEdit === edit, let original = adjustmentOriginal, original.kind == .lighting, edit.lightingTask == nil else { return }
        let held = edit.lighting?.analysis ?? original.lightingSettings?.analysis
        let picture = edit.original.image
        if let held, !held.isStale(for: edit.settings.relight), !opening || held.matches(picture) { return }
        edit.preparing = true
        edit.lightingTask = Task { @MainActor [weak self, weak edit] in
            // The first time downloads the depth model; a slow connection holds the panel only so long, then the light goes
            // by the subject's outline and faces until the model is here.
            if !DepthModel.isReady {
                self?.preparingDepth = true
                let preparing = Task { @MainActor [weak self, weak edit] in
                    let ready = await DepthModel.prepare()
                    self?.preparingDepth = false
                    if ready, let edit { self?.readLighting(for: edit) }
                }
                for _ in 0..<50 where !DepthModel.isReady && self?.preparingDepth == true {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                _ = preparing
            }
            guard let settings = edit?.settings.relight, !Task.isCancelled else { return }
            let analysis = try? await Task.detached(priority: .userInitiated) { try LightingAnalysis.reading(picture, settings: settings) }.value
            guard let self, let edit, !Task.isCancelled else { return }
            edit.lightingTask = nil
            edit.preparing = false
            guard self.filterEdit === edit else { return }
            guard let analysis else {
                self.brushError = String(localized: "The picture under this layer couldn’t be read for lighting.")
                return
            }
            self.took(analysis, for: edit)
        }
    }

    private func took(_ analysis: LightingAnalysis, for edit: FilterEdit) {
        guard let original = adjustmentOriginal, let canvas = document?.size else { return }
        let first = edit.lighting == nil && original.lightingSettings?.analysis == nil
        edit.lighting = (analysis, CGAffineTransform(scaleX: canvas.width, y: canvas.height))
        // A new layer's lamp moves above and to the left of the subject, so the light falls across it.
        if first, let position = LightingLayerSettings(canvas: canvas).relight.position, let subject = analysis.subject,
           let spot = Relighting.startingPlace(beside: subject, width: subject.width, height: subject.height,
                                               mapping: CGAffineTransform(scaleX: canvas.width / CGFloat(subject.width),
                                                                          y: canvas.height / CGFloat(subject.height)),
                                               in: CGRect(origin: .zero, size: canvas)) {
            settleRelightLight(in: edit, from: position, to: spot)
        }
        previewAdjustmentEditing(preview: edit.preview)
        brushRevision += 1
        // Settings changed while it was read may ask for another.
        readLighting(for: edit)
    }
}
