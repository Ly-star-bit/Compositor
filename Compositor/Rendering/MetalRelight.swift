import CoreGraphics
import CoreImage
import Metal
import simd

/// Lighting Effects' lighting on the GPU (see `Relighting`): at each pixel the surface's normal from its slopes, the ray
/// from it to the lamp in front of the picture, how much of the light falls on it against how much falls on a surface
/// facing the camera, and the photo brightened or darkened by the difference. Run inside a Core Image graph, as
/// `MetalRimLight` is.
nonisolated final class MetalRelight: @unchecked Sendable {
    static let shared: MetalRelight? = try? MetalRelight()
    let pipeline: MTLComputePipelineState

    struct Parameters {
        /// The light: x and y in the image's coordinates (Core Image's, y up) until the kernel runs, then in the output's
        /// pixels (rows running down); z, how far in front of the picture it stands, in longer sides. And its color
        /// times its strength.
        var light: SIMD4<Float> = .zero
        var color: SIMD4<Float> = .zero
        /// Where each input's texels sit against the output's: two inputs to a vector.
        var offsets: (SIMD4<Float>, SIMD4<Float>) = (.zero, .zero)
        /// How much of the depth's slopes and of the rounding's go into the surface.
        var depthGain: Float = 1
        var roundGain: Float = 1
        /// How far the light wraps round, 0–1, and how dark the shadow is where none reaches, 0–1.
        var wrap: Float = 0
        var shadow: Float = 0
        /// How fast the light's change fades, as a multiplier on (distance across the picture / height)².
        var falloff: Float = 0
        /// The image's longer side, in pixels.
        var side: Float = 1
    }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.render }
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let function = library.makeFunction(name: "relight") else { throw ExportError.render }
        pipeline = try device.makeComputePipelineState(function: function)
    }

    /// `image` lit as `settings` say, where `coverage` (its red, 0–1) lets it, over the surface `slopes` gives: rows
    /// running down, the depth's slopes in red and green, the rounding's in blue and alpha; `light` the lamp's place in
    /// the image's own coordinates (Core Image's, y up).
    static func lit(_ image: CIImage, coverage: CIImage, slopes: CIImage, settings: RelightSettings, light: CGPoint) throws -> CIImage {
        guard shared != nil else { throw ExportError.render }
        var parameters = Parameters()
        let near = Double(Relighting.nearHeight), far = Double(Relighting.farHeight)
        let height = near + settings.height / 100 * (far - near)
        parameters.light = SIMD4(Float(light.x), Float(light.y), Float(height), 0)
        parameters.side = Float(max(image.extent.width, image.extent.height))
        parameters.wrap = Float(settings.softness / 100)
        parameters.shadow = Float(settings.shadows / 100 * Relighting.fullShadow)
        parameters.falloff = Float(settings.falloff / 100) * Relighting.fullFalloff
        parameters.depthGain = Float(settings.depth / 50)
        parameters.roundGain = Float(settings.roundness / 50)
        // Warm toward candlelight, cool toward shade, each at the brightness of white.
        let warmth: Double = settings.warmth / 100
        let tint: SIMD3<Double> = warmth >= 0 ? SIMD3(1, 1 - 0.14 * warmth, 1 - 0.34 * warmth) : SIMD3(1 + 0.28 * warmth, 1 + 0.14 * warmth, 1)
        let luminance: Double = (tint * SIMD3(0.2126, 0.7152, 0.0722)).sum()
        let color: SIMD3<Double> = tint * (settings.strength / 100 * Relighting.fullStrength / luminance)
        parameters.color = SIMD4(SIMD3<Float>(color), 0)
        return try RelightKernel.apply(withExtent: image.extent, inputs: [image, coverage, slopes],
                                       arguments: ["parameters": withUnsafeBytes(of: parameters) { Data($0) }])
    }

    // Compiled at launch by the system's Metal compiler, as the brush's is.
    private static let source = """
#include <metal_stdlib>
using namespace metal;

struct Parameters {
    float4 light;
    float4 color;
    float4 offsets[2];
    float depthGain;
    float roundGain;
    float wrap;
    float shadow;
    float falloff;
    float side;
};

float4 texel(texture2d<float, access::read> t, int2 at) {
    at = clamp(at, int2(0), int2(t.get_width() - 1, t.get_height() - 1));
    return t.read(uint2(at));
}

kernel void relight(texture2d<float, access::read> image [[texture(0)]],
                    texture2d<float, access::read> coverage [[texture(1)]],
                    texture2d<float, access::read> slopes [[texture(2)]],
                    texture2d<float, access::write> result [[texture(3)]],
                    constant Parameters &p [[buffer(0)]],
                    uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    int2 here = int2(pixel);
    float4 color = texel(image, here + int2(p.offsets[0].xy));
    float covered = clamp(texel(coverage, here + int2(p.offsets[0].zw)).r, 0.0, 1.0);
    if (color.a <= 0 || covered <= 0.002) { result.write(color, pixel); return; }
    float4 slope = texel(slopes, here + int2(p.offsets[1].xy));
    float2 rise = slope.xy * p.depthGain + slope.zw * p.roundGain;
    if (!all(isfinite(rise))) rise = float2(0);
    // Rows run down, so a surface rising down the image faces up.
    float3 normal = normalize(float3(-rise.x, rise.y, 1.0));
    // From this pixel toward the light: x right, y up, z toward the camera, in pixels; the light stands p.light.z
    // longer sides in front of the picture, which is that times the picture's longer side.
    float3 toward = float3(p.light.x - (float(pixel.x) + 0.5), (float(pixel.y) + 0.5) - p.light.y, p.light.z * p.side);
    float range = max(length(toward), 0.001);
    float3 ray = toward / range;
    float lit = clamp((dot(normal, ray) + p.wrap) / (1.0 + p.wrap), 0.0, 1.0);
    // Against a surface facing the camera, which keeps its brightness: what turns toward the light gains and what turns
    // away loses, down to 1 - shadow where none reaches. With distance across the picture that change fades, rather
    // than the light being taken away: what stands far from a lamp held close keeps nearly the light it has, and the
    // picture never darkens as a whole. A surface's brightness is its color times the light on it, so each is
    // multiplied by how much more or less it has.
    float flat = clamp((ray.z + p.wrap) / (1.0 + p.wrap), 0.0, 1.0);
    // Its distance across the picture, against its own height: what stands right under it is lit fully.
    float apart = length(toward.xy) / p.side / max(p.light.z, 0.05);
    float reach = 1.0 / (1.0 + p.falloff * apart * apart);
    float difference = (lit - flat) * reach;
    float3 base = color.rgb / color.a, relit;
    if (difference > 0) {
        float3 gain = 1.0 + p.color.rgb * difference;
        // Below white, the gain is taken where white is endlessly far (b / (1 - b)), so a bright cheek nears white
        // without reaching it and keeps its texture; light already brighter than white is multiplied as it is.
        float3 below = clamp(base, 0.0, 0.999);
        float3 far = below / (1.0 - below) * gain;
        relit = select(far / (1.0 + far), base * gain, base >= 1.0);
    } else {
        relit = base * (1.0 + p.shadow * difference / max(flat, 0.05));
    }
    result.write(float4(mix(base, relit, covered) * color.a, color.a), pixel);
}
"""
}

/// Runs `MetalRelight` inside a Core Image graph: the photo, where it's lit, and the surface's slopes.
final class RelightKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count == 3, let destination = output.metalTexture,
              let command = output.metalCommandBuffer, let gpu = MetalRelight.shared,
              let data = arguments?["parameters"] as? Data, data.count >= MemoryLayout<MetalRelight.Parameters>.size,
              let encoder = command.makeComputeCommandEncoder() else { throw ExportError.render }
        var parameters = data.withUnsafeBytes { $0.loadUnaligned(as: MetalRelight.Parameters.self) }
        // Core Image hands over textures with their first row at the top of their region.
        var offsets = [Float](repeating: 0, count: 8)
        for (index, input) in inputs.enumerated() {
            offsets[index * 2] = Float(output.region.minX - input.region.minX)
            offsets[index * 2 + 1] = Float(input.region.maxY - output.region.maxY)
        }
        parameters.offsets = (SIMD4(offsets[0], offsets[1], offsets[2], offsets[3]), SIMD4(offsets[4], offsets[5], offsets[6], offsets[7]))
        // The light into this output's pixels, rows running down.
        parameters.light.x -= Float(output.region.minX)
        parameters.light.y = Float(output.region.maxY) - parameters.light.y
        encoder.setComputePipelineState(gpu.pipeline)
        for (index, input) in inputs.enumerated() {
            guard let texture = input.metalTexture else { encoder.endEncoding(); throw ExportError.render }
            encoder.setTexture(texture, index: index)
        }
        encoder.setTexture(destination, index: inputs.count)
        encoder.setBytes(&parameters, length: MemoryLayout<MetalRelight.Parameters>.stride, index: 0)
        encoder.dispatchThreads(MTLSize(width: destination.width, height: destination.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }
}
