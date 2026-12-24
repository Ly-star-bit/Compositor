import CoreGraphics
import Foundation

/// Filter › Diffusion Filter: the glass a photographer puts on the lens to soften the light, as Film Simulation's camera
/// has it, on its own with no film behind it. Part of the light from every point is spread around it, so lights bloom,
/// shadows beside them lift and detail softens, without the picture getting brighter overall. The values are the film
/// engine's own, in its units.
nonisolated struct DiffusionFilterSettings: Equatable, Sendable {
    enum Family: String, CaseIterable, Sendable {
        case blackProMist = "black_pro_mist", proMist = "pro_mist", glimmerglass, cinebloom

        var title: String {
            switch self {
            case .blackProMist: String(localized: "Black Pro-Mist")
            case .proMist: String(localized: "Pro-Mist")
            case .glimmerglass: String(localized: "Glimmerglass")
            case .cinebloom: String(localized: "CineBloom")
            }
        }
    }

    var family = Family.blackProMist
    /// 0–2; 0.5 is a moderate filter.
    var strength = 0.5
    /// How far the light goes, as a multiple of the filter's own, 0.25–4.
    var spread = 1.0
    /// The halo's color, cool to warm, −1.5–1.5.
    var warmth = 0.0
    /// The light's three reaches, from the tightest (core) to the widest (bloom): how much and how far.
    var coreIntensity = 1.0, coreSize = 1.0
    var haloIntensity = 1.0, haloSize = 1.0
    var bloomIntensity = 1.0, bloomSize = 1.0

    var isIdentity: Bool { strength <= 0 }

    var normalized: Self {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        var result = self
        result.strength = clamp(strength, 0...2, 0.5)
        result.spread = clamp(spread, 0.25...4, 1)
        result.warmth = clamp(warmth, -1.5...1.5, 0)
        result.coreIntensity = clamp(coreIntensity, 0...4, 1)
        result.coreSize = clamp(coreSize, 0.25...4, 1)
        result.haloIntensity = clamp(haloIntensity, 0...4, 1)
        result.haloSize = clamp(haloSize, 0.25...4, 1)
        result.bloomIntensity = clamp(bloomIntensity, 0...4, 1)
        result.bloomSize = clamp(bloomSize, 0.25...4, 1)
        return result
    }

    var engineValues: [String: FilmValue] {
        ["diffusion_filter_active": .bool(true), "diffusion_filter_family": .text(family.rawValue),
         "diffusion_filter_strength": .number(strength), "diffusion_filter_spatial_scale": .number(spread),
         "diffusion_filter_halo_warmth": .number(warmth),
         "diffusion_filter_core_intensity": .number(coreIntensity), "diffusion_filter_core_size": .number(coreSize),
         "diffusion_filter_halo_intensity": .number(haloIntensity), "diffusion_filter_halo_size": .number(haloSize),
         "diffusion_filter_bloom_intensity": .number(bloomIntensity), "diffusion_filter_bloom_size": .number(bloomSize)]
    }
}

nonisolated enum DiffusionFiltering {
    /// `image` through the filter, its transparency as it was: at 16 bits (or HDR) when `sixteenBit`, else dithered to
    /// 8 so a wide veil on dark ground doesn't band. The engine takes the picture's long side as a 35 mm frame's, so the
    /// look is the same at any size, a smaller preview included.
    static func apply(_ settings: DiffusionFilterSettings, to image: CGImage, sixteenBit: Bool) throws -> CGImage {
        let width = image.width, height = image.height
        // A sliver or a strip has nothing around it for light to spread to, and isn't a shape to hand the GPU.
        guard !settings.isIdentity, min(width, height) >= 8, max(width, height) <= min(width, height) * 200 else { return image }
        guard width <= FilmPixels.maxPixels / height else {
            throw FilmError(message: String(localized: "The picture is too large for the Diffusion Filter."))
        }
        // Drained each time, as Film Simulation's renders are: the GPU's work holds its buffers until then, and a dragged
        // slider makes one of these after another.
        return try autoreleasepool {
            // The engine works in Film Simulation's light: linear ProPhoto, keeping what's brighter than white.
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
            guard let light = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16,
                                        space: FilmPixels.space, bitmapInfo: info), let data = light.data else { throw ExportError.render }
            light.interpolationQuality = .none
            light.setBlendMode(.copy)
            light.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            try FilmEngine.shared().diffuse(data.assumingMemoryBound(to: Float.self), width: width, height: height, settings.engineValues)
            guard let filtered = light.makeImage() else { throw ExportError.render }
            let target = try DeepLayer.context(width: width, height: height, hdr: DeepLayer.isHDR(image))
            BrushRaster.draw(filtered, in: CGRect(x: 0, y: 0, width: width, height: height), mask: false, context: target)
            guard let deep = target.makeImage() else { throw ExportError.render }
            return sixteenBit ? deep : try DeepLayer.dithered(deep)
        }
    }
}
