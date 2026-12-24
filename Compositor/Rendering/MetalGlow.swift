import CoreGraphics
import CoreImage
import Metal
import simd

/// Light Wrap's arithmetic on the GPU (see `LightWrapping`), and Bloom's in its Light Sources style, run inside a Core
/// Image graph as `MetalFinishing` is. Light adds up in linear light, and keeps what an HDR layer has brighter than white.
nonisolated final class MetalGlow: @unchecked Sendable {
    static let shared: MetalGlow? = try? MetalGlow()
    private let pipelines: [String: MTLComputePipelineState]

    struct Parameters {
        /// Where each input's texels sit against the output's: two inputs to a vector.
        var offsets: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        var amount: Float = 0
        /// Bloom: the brightness lights start at, 0–1, and how many pixels of the picture across are gathered into one.
        var threshold: Float = 0
        var block: Int32 = 1
    }

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.render }
        let library = try device.makeLibrary(source: Self.source, options: nil)
        pipelines = try Dictionary(uniqueKeysWithValues: ["glowLinear", "wrapAround", "wrapSpill", "wrapLay", "bloomGather", "bloomSources", "bloomLay"].map { name in
            guard let function = library.makeFunction(name: name) else { throw ExportError.render }
            return (name, try device.makeComputePipelineState(function: function))
        })
    }

    func pipeline(_ name: String) -> MTLComputePipelineState? { pipelines[name] }

    /// `image` in linear light.
    static func linear(_ image: CIImage) throws -> CIImage { try run("glowLinear", [image]) }

    /// How much of the background shows round `shape` (its alpha) in red, and what is canvas at all in green.
    static func around(_ background: CIImage, shape: CIImage) throws -> CIImage { try run("wrapAround", [background, shape]) }

    /// The light that spills onto the edges of `shape`: the background's `light`, blurred, where `near` and `far`, what is
    /// `around` the shape, blurred, reach it.
    static func spill(_ light: CIImage, over shape: CIImage, near: CIImage, far: CIImage, amount: Double) throws -> CIImage {
        try run("wrapSpill", [shape, light, near, far]) { $0.amount = Float(amount) }
    }

    /// `spill` over `image`.
    static func wrap(_ image: CIImage, in spill: CIImage) throws -> CIImage { try run("wrapLay", [image, spill], lays: true) }

    /// `image` with its lights glowing: each a tight core and a halo that thins out over several times `radius`, in the
    /// light's own color. A photo cuts lamps off at white, so a small one is taken for as much brighter as it must have been
    /// to look that way; a wide bright area, such as a sky or a white wall, is taken as it is, so it can't flood the picture.
    /// `inSteps`: the glow is made now and laid over the picture when that's drawn; the canvas has it all done at once.
    static func bloom(_ image: CIImage, radius: CGFloat, amount: Double, threshold: Double, inSteps: Bool) throws -> CIImage {
        guard amount > 0 else { return image }
        let extent = image.extent
        // The glow is worked out from the lights gathered into a smaller picture, as far as its narrowest blur allows: at full
        // size, halos hundreds of pixels wide over a large photo took gigabytes.
        let block = PixelFilter.glowShrink(sigma: radius < 24 ? 1 : max(8, radius * 0.2), width: Int(extent.width), height: Int(extent.height)), size = radius / block
        let small = CGRect(x: extent.minX / block, y: extent.minY / block, width: extent.width / block, height: extent.height / block).integral
        var gathered = try run("bloomGather", [image], over: small) {
            $0.threshold = Float(min(0.98, threshold / 100))
            $0.block = Int32(block)
        }
        if inSteps, block > 1 { gathered = try drawn(gathered) }
        // How much of what's round each place is lit: right there, which sparkles and leaves aren't, and widely.
        let round = blurs(gathered.clampedToExtent(), [size * 0.08, size * 2], within: small).map { $0.cropped(to: small) }
        let lights = try run("bloomSources", [gathered] + round)
        let halos = blurs(lights, [0.15, 0.5, 1, 2].map { size * $0 }, within: small)
        let glow = zip(halos, [0.30, 0.28, 0.24, 0.18]).map { halo, share in
            halo.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: share, y: 0, z: 0, w: 0),
                                                              "inputGVector": CIVector(x: 0, y: share, z: 0, w: 0),
                                                              "inputBVector": CIVector(x: 0, y: 0, z: share, w: 0)])
        }.reduce(CIImage.empty()) { $1.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) }
        return try run("bloomLay", [image, glow.transformed(by: CGAffineTransform(scaleX: block, y: block)).cropped(to: extent)], lays: true) {
            $0.amount = Float(amount / 100)
        }
    }

    /// `image` worked out, half floats and all. Drawing a large picture in parts, Core Image would work it out for each part
    /// again, and keep them all.
    private static func drawn(_ image: CIImage) throws -> CIImage {
        let bounds = image.extent, row = Int(bounds.width) * 8
        var pixels = Data(count: row * Int(bounds.height))
        pixels.withUnsafeMutableBytes {
            PixelAdjust.ciContext.render(image, toBitmap: $0.baseAddress!, rowBytes: row, bounds: bounds, format: .RGBAh, colorSpace: nil)
        }
        return CIImage(bitmapData: pixels, bytesPerRow: row, size: bounds.size, format: .RGBAh, colorSpace: nil)
            .transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
    }

    /// `image` blurred by each of `sigmas`, narrowest first: each goes on from the one before it, made smaller as far as that
    /// one's blur allows.
    private static func blurs(_ image: CIImage, _ sigmas: [CGFloat], within extent: CGRect) -> [CIImage] {
        var last = image, blurred: CGFloat = 0, shrink: CGFloat = 1
        func scaled(_ image: CIImage, by factor: CGFloat) -> CIImage {
            factor == 1 ? image : image.transformed(by: CGAffineTransform(scaleX: factor, y: factor))
        }
        return sigmas.map { sigma in
            let smaller = max(shrink, CGFloat(PixelFilter.glowShrink(sigma: blurred, width: Int(extent.width), height: Int(extent.height))))
            last = scaled(last, by: shrink / smaller)
            shrink = smaller
            // Two blurs one after the other are one of their squares' sum.
            last = last.applyingGaussianBlur(sigma: (sigma * sigma - blurred * blurred).squareRoot() / shrink)
            blurred = sigma
            return scaled(last, by: shrink)
        }
    }

    /// `inputs` all cover the same place, and the result too, unless it's `over` another. `lays`: a light, second, over a
    /// picture, first.
    private static func run(_ kernel: String, _ inputs: [CIImage], over place: CGRect? = nil, lays: Bool = false,
                            _ set: (inout Parameters) -> Void = { _ in }) throws -> CIImage {
        guard shared != nil else { throw ExportError.render }
        var parameters = Parameters()
        set(&parameters)
        let extent = inputs[0].extent
        return try (lays ? GlowLayingKernel.self : GlowKernel.self).apply(withExtent: place ?? extent, inputs: inputs,
                                    arguments: ["parameters": withUnsafeBytes(of: parameters) { Data($0) }, "kernel": kernel,
                                                "extent": CIVector(cgRect: extent), "block": parameters.block])
    }

    // Compiled at launch by the system's Metal compiler, as the brush's is.
    private static let source = """
#include <metal_stdlib>
using namespace metal;

struct Parameters {
    float4 offsets[3];
    float amount;
    float threshold;
    int block;
};

int2 placeIn(constant Parameters &p, int input, uint2 pixel) {
    float4 pair = p.offsets[input / 2];
    return int2(pixel) + int2((input % 2 == 0) ? pair.xy : pair.zw);
}

bool covers(texture2d<float, access::read> t, int2 at) {
    return all(at >= int2(0)) && at.x < int(t.get_width()) && at.y < int(t.get_height());
}

// Clear past the input's own texels.
float4 texel(texture2d<float, access::read> t, constant Parameters &p, int input, uint2 pixel) {
    int2 at = placeIn(p, input, pixel);
    return covers(t, at) ? t.read(uint2(at)) : float4(0);
}

// sRGB's curve and back, carried on past white, and mirrored below black for colors past sRGB's own.
float3 linearOf(float3 c) {
    float3 a = abs(c);
    return copysign(select(pow((a + 0.055) / 1.055, 2.4), a / 12.92, a <= 0.04045), c);
}
float3 encoded(float3 c) {
    float3 a = abs(c);
    return copysign(select(1.055 * pow(a, 1.0 / 2.4) - 0.055, a * 12.92, a <= 0.0031308), c);
}
float3 straight(float4 c) { return c.a > 0 ? c.rgb / c.a : float3(0); }

kernel void glowLinear(texture2d<float, access::read> image [[texture(0)]],
                       texture2d<float, access::write> result [[texture(1)]],
                       constant Parameters &p [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    float4 color = texel(image, p, 0, pixel);
    result.write(float4(linearOf(straight(color)) * color.a, color.a), pixel);
}

kernel void wrapAround(texture2d<float, access::read> background [[texture(0)]],
                       texture2d<float, access::read> shape [[texture(1)]],
                       texture2d<float, access::write> result [[texture(2)]],
                       constant Parameters &p [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    // Asked for more than the canvas, for the blur of it, there is none.
    if (!covers(background, placeIn(p, 0, pixel))) { result.write(float4(0), pixel); return; }
    result.write(float4(texel(background, p, 0, pixel).a * (1.0 - texel(shape, p, 1, pixel).a), 1.0, 0.0, 1.0), pixel);
}

kernel void wrapSpill(texture2d<float, access::read> shape [[texture(0)]],
                      texture2d<float, access::read> light [[texture(1)]],
                      texture2d<float, access::read> near [[texture(2)]],
                      texture2d<float, access::read> far [[texture(3)]],
                      texture2d<float, access::write> result [[texture(4)]],
                      constant Parameters &p [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    float2 close = texel(near, p, 2, pixel).rg, wide = texel(far, p, 3, pixel).rg;
    // What the layer's mask hides keeps its own colors, for when it's brought back.
    float shown = smoothstep(0.0, 0.05, texel(shape, p, 0, pixel).a);
    // One at a straight edge, half of what's round it being outside; the light clings to it and thins out inwards.
    float e = min(1.0, 2.0 * close.r / max(0.001, close.g)), f = min(1.0, 2.0 * wide.r / max(0.001, wide.g));
    float reaches = (0.65 * e * e + 0.35 * f * f) * p.amount * shown;
    result.write(float4(straight(texel(light, p, 1, pixel)) * reaches, 1.0), pixel);
}

kernel void wrapLay(texture2d<float, access::read> image [[texture(0)]],
                    texture2d<float, access::read> spill [[texture(1)]],
                    texture2d<float, access::write> result [[texture(2)]],
                    constant Parameters &p [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    float4 color = texel(image, p, 0, pixel);
    float3 light = max(float3(0), texel(spill, p, 1, pixel).rgb);
    if (color.a <= 0 || all(light <= 0)) { result.write(color, pixel); return; }
    float3 c = linearOf(straight(color)), within = clamp(c, 0.0, 1.0);
    // Mostly in the surface's own color, partly a veil of the light itself, which a black coat takes too.
    float3 tint = 0.35 + 0.65 * within / max(0.05, max(within.r, max(within.g, within.b)));
    float3 added = min(1.0, light * tint);
    // Screened over: a bright edge rolls off into white, and light brighter than white stays as far past it as it was.
    result.write(float4(encoded(1.0 - (1.0 - within) * (1.0 - added) + (c - within)) * color.a, color.a), pixel);
}

// How much of a light source a color is, by its brightest channel: a red lamp is as much of one as a white one, which by
// luminance would hardly count.
float sourceOf(float3 c, float threshold) { return smoothstep(threshold, 1.0, max(c.r, max(c.g, c.b))); }

// The lights in each block of the picture, all that is in it spread evenly, and in alpha how much of it is lit.
kernel void bloomGather(texture2d<float, access::read> image [[texture(0)]],
                        texture2d<float, access::write> result [[texture(1)]],
                        constant Parameters &p [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    int2 corner = int2(pixel) * p.block + int2(p.offsets[0].xy);
    float4 sum = float4(0);
    float there = 0.0;
    for (int y = 0; y < p.block; y++) {
        for (int x = 0; x < p.block; x++) {
            int2 at = corner + int2(x, y);
            if (!covers(image, at)) continue;
            float4 color = image.read(uint2(at));
            float3 c = straight(color);
            float source = sourceOf(c, p.threshold) * color.a;
            sum += float4(max(float3(0), linearOf(c)) * source, source);
            there += 1.0;
        }
    }
    result.write(float4(sum.rgb / float(p.block * p.block), sum.a / max(1.0, there)), pixel);
}

kernel void bloomSources(texture2d<float, access::read> lights [[texture(0)]],
                         texture2d<float, access::read> close [[texture(1)]],
                         texture2d<float, access::read> wide [[texture(2)]],
                         texture2d<float, access::write> result [[texture(3)]],
                         constant Parameters &p [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    float4 light = texel(lights, p, 0, pixel);
    float solid = smoothstep(0.35, 0.9, texel(close, p, 1, pixel).a), alone = 1.0 - clamp(texel(wide, p, 2, pixel).a, 0.0, 1.0);
    // An HDR layer has its lamps' own brightness, and needs none made up.
    float own = max(light.r, max(light.g, light.b)) / max(1e-4, light.a);
    result.write(float4(light.rgb * (1.0 + 8.0 * solid * alone * alone / max(1.0, own)), 1.0), pixel);
}

kernel void bloomLay(texture2d<float, access::read> image [[texture(0)]],
                     texture2d<float, access::read> glow [[texture(1)]],
                     texture2d<float, access::write> result [[texture(2)]],
                     constant Parameters &p [[buffer(0)]], uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    float4 color = texel(image, p, 0, pixel);
    // Eased, so much light nears white rather than passing it, and screened over; past white the picture keeps its own.
    float3 eased = 1.0 - exp(-max(float3(0), texel(glow, p, 1, pixel).rgb) * p.amount);
    float3 c = linearOf(straight(color)), within = clamp(c, 0.0, 1.0);
    float3 over = encoded(1.0 - (1.0 - within) * (1.0 - eased) + (c - within));
    // In the clear beside a layer's lights there is only the glow, as solid as it's bright.
    float3 air = encoded(eased);
    float seen = max(air.r, max(air.g, air.b));
    result.write(float4(over * color.a + air * (1.0 - color.a), color.a + seen * (1.0 - color.a)), pixel);
}
"""
}

/// Runs `MetalGlow`'s kernels inside a Core Image graph, each reading only the texel it writes. What they make is light to
/// be blurred, which half floats hold well enough.
class GlowKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    /// Never past the inputs' own edges, as a blur of the result asks for: Core Image hands over a blurred input that
    /// doesn't reach as far as it was asked to with its pixels out of place. `texel` reads clear there.
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        guard let extent = (arguments?["extent"] as? CIVector)?.cgRectValue else { return outputRect }
        let block = CGFloat(arguments?["block"] as? Int32 ?? 1)
        let inside = CGRect(x: outputRect.minX * block, y: outputRect.minY * block, width: outputRect.width * block, height: outputRect.height * block)
            .intersection(extent)
        return inside.isEmpty ? CGRect(origin: extent.origin, size: CGSize(width: 1, height: 1)) : inside
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count <= 6, let destination = output.metalTexture, let command = output.metalCommandBuffer,
              let name = arguments?["kernel"] as? String, let pipeline = MetalGlow.shared?.pipeline(name),
              let data = arguments?["parameters"] as? Data, data.count >= MemoryLayout<MetalGlow.Parameters>.size,
              let encoder = command.makeComputeCommandEncoder() else { throw ExportError.render }
        var parameters = data.withUnsafeBytes { $0.loadUnaligned(as: MetalGlow.Parameters.self) }
        let block = CGFloat(arguments?["block"] as? Int32 ?? 1)
        // Core Image hands over textures with their first row at the top of their region.
        var offsets = [Float](repeating: 0, count: 12)
        encoder.setComputePipelineState(pipeline)
        for (index, input) in inputs.enumerated() {
            offsets[index * 2] = Float(output.region.minX * block - input.region.minX)
            offsets[index * 2 + 1] = Float(input.region.maxY - output.region.maxY * block)
            guard let texture = input.metalTexture else { encoder.endEncoding(); throw ExportError.render }
            encoder.setTexture(texture, index: index)
        }
        parameters.offsets = (SIMD4(offsets[0], offsets[1], offsets[2], offsets[3]),
                              SIMD4(offsets[4], offsets[5], offsets[6], offsets[7]),
                              SIMD4(offsets[8], offsets[9], offsets[10], offsets[11]))
        encoder.setTexture(destination, index: inputs.count)
        encoder.setBytes(&parameters, length: MemoryLayout<MetalGlow.Parameters>.stride, index: 0)
        encoder.dispatchThreads(MTLSize(width: destination.width, height: destination.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }
}

/// The kernels that lay a light over a picture, whose own 16 bits the result keeps.
final class GlowLayingKernel: GlowKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { input == 0 ? .RGBAf : .RGBAh }
}
