import CoreGraphics
import Foundation

/// A Camera Raw adjustment layer's sliders, and the pattern its grain keeps. Every slider but Geometry's: its amounts and
/// guides have a direction, which a rotated or flipped canvas would leave pointing the wrong way.
///
/// The sliders read the whole picture (how bright it is, where its corners are), so the layer is always worked out over
/// the whole canvas and any part of it cut from that, never from the part alone.
nonisolated struct CameraRawLayerSettings: Codable, Equatable, Sendable {
    var settings = CameraRawSettings()
    var seed: UInt32 = 0

    init(settings: CameraRawSettings = CameraRawSettings(), seed: UInt32 = 0) {
        self.settings = Self.layer(settings)
        self.seed = seed
    }

    /// `settings` as a layer keeps them.
    static func layer(_ settings: CameraRawSettings) -> CameraRawSettings {
        var value = settings
        value.geometry = CameraRawGeometrySettings()
        return value.normalized
    }

    private enum CodingKeys: CodingKey { case settings, seed }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        seed = try values.decodeIfPresent(UInt32.self, forKey: .seed) ?? 0
        // Read over the defaults: a slider added to Camera Raw later doesn't stop a project saved before it from opening.
        let saved = try values.decodeIfPresent(SavedSettings.self, forKey: .settings) ?? .object([:])
        let defaults = try JSONDecoder().decode(SavedSettings.self, from: JSONEncoder().encode(CameraRawSettings()))
        settings = try JSONDecoder().decode(CameraRawSettings.self, from: JSONEncoder().encode(saved.laid(over: defaults)))
    }

    /// Within what the sliders reach, with no list longer than a panel could make.
    var isValid: Bool {
        let curve = settings.curve
        return settings.mixer.points.count <= 100
            && [curve.rgb, curve.red, curve.green, curve.blue].allSatisfy { $0.count <= 1000 }
            && !settings.geometry.adjusts && settings.geometry.guides.isEmpty && settings == settings.normalized
    }

    /// `image`, the whole canvas, as these sliders leave it. `scale`: its pixels per document pixel.
    func apply(_ image: CGImage, scale: CGFloat = 1, sixteenBit: Bool = false) throws -> CGImage {
        try settings.apply(image, scale: scale, seed: seed,
                           usesGPU: image.width * image.height >= MetalCameraRawLookup.minimumPixels, sixteenBit: sixteenBit)
    }

    /// The sliders that work a pixel out from its own color alone: what the canvas shows while the whole picture is
    /// still being made.
    var colorOnly: CameraRawLayerSettings {
        var value = settings.applying(showsLight: true, showsColor: true, showsEffects: false, showsDetail: false,
                                      showsOptics: false, showsGeometry: false)
        value.shadows = 0
        return CameraRawLayerSettings(settings: value, seed: seed)
    }
}

/// The sliders as a project has them, whichever of them it has.
private nonisolated indirect enum SavedSettings: Codable {
    case null, bool(Bool), number(Double), string(String), array([SavedSettings]), object([String: SavedSettings])

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let known = try? value.decode(Bool.self) { self = .bool(known) }
        else if let known = try? value.decode(Double.self) { self = .number(known) }
        else if let known = try? value.decode(String.self) { self = .string(known) }
        else if let known = try? value.decode([SavedSettings].self) { self = .array(known) }
        else { self = .object(try value.decode([String: SavedSettings].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .null: try value.encodeNil()
        case .bool(let known): try value.encode(known)
        case .number(let known): try value.encode(known)
        case .string(let known): try value.encode(known)
        case .array(let known): try value.encode(known)
        case .object(let known): try value.encode(known)
        }
    }

    /// Objects key by key over `defaults`; anything else as it is.
    func laid(over defaults: SavedSettings) -> SavedSettings {
        guard case .object(let mine) = self, case .object(var theirs) = defaults else { return self }
        for (key, value) in mine { theirs[key] = theirs[key].map { value.laid(over: $0) } ?? value }
        return .object(theirs)
    }
}

extension ProjectSnapshot {
    /// What the adjustment layer `id` reads, over the whole canvas: what's under it; for one clipped to a layer, that
    /// layer and those clipped to it below, in straight color at full coverage, as the compositor hands them to it.
    nonisolated func input(of id: UUID) throws -> CGImage {
        var manifest = manifest
        var underneath = Set(LayerHierarchy.entries(manifest.layers).prefix { $0.layer.id != id }.map(\.layer.id))
        let base = manifest.layers.first { $0.id == id }?.maskSourceID
        if let base {
            underneath.formIntersection(manifest.layers.filter { $0.id == base || $0.maskSourceID == base }.map(\.id))
        }
        for index in manifest.layers.indices where manifest.layers[index].isGroup != true {
            if !underneath.contains(manifest.layers[index].id) { manifest.layers[index].isVisible = false }
            if manifest.layers[index].id == base {
                manifest.layers[index].blendMode = .normal
                manifest.layers[index].opacity = 1
            }
        }
        let picture = try SnapshotCompositor.composite(ProjectSnapshot(manifest: manifest, images: images, masks: masks,
                                                                       animations: animations))
        guard base != nil else { return picture }
        let context = try BrushRaster.copy(picture)
        guard let data = context.data else { throw ExportError.render }
        layer_unpremultiply_opaque(data.assumingMemoryBound(to: UInt8.self), context.bytesPerRow, context.width, context.height)
        guard let flat = context.makeImage() else { throw ExportError.render }
        return flat
    }
}
