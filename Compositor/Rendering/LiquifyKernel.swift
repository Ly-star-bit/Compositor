import CoreImage
import Metal

/// A liquify layer's warp inside a Core Image graph, so the canvas's GPU drawing shows it without leaving the GPU: each
/// pixel drawn from where the field says, as `LayerAdjustment.liquify` does on the CPU for export.
nonisolated final class LiquifyKernel: CIImageProcessorKernel {
    private struct Parameters {
        /// Frame pixels into the field's cells, and a move in cells into one in frame pixels.
        var toCell: SIMD4<Float>
        var toCellOffset: SIMD2<Float>
        var grid: SIMD2<Float>
        var fromCell: SIMD4<Float>
        /// The canvas in the frame, which sampling is held to: its edge pixels carry on past it.
        var inside: SIMD4<Float>
        var outputOrigin: SIMD2<Float> = .zero
        var inputOrigin: SIMD2<Float> = .zero
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private static let pipeline: MTLComputePipelineState? = {
        guard let device, let library = try? device.makeLibrary(source: source, options: nil),
              let function = library.makeFunction(name: "liquify") else { return nil }
        return try? device.makeComputePipelineState(function: function)
    }()
    private static let lock = NSLock()
    nonisolated(unsafe) private static var textures: [(id: UUID, texture: MTLTexture)] = []

    /// The field as a texture, kept for the fields drawn last: it's the same one every frame until it changes.
    private static func texture(of field: LiquifyField) -> MTLTexture? {
        lock.withLock {
            if let index = textures.firstIndex(where: { $0.id == field.id }) {
                textures.append(textures.remove(at: index))
                return textures.last?.texture
            }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: field.columns,
                                                                      height: field.rows, mipmapped: false)
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            guard let texture = device?.makeTexture(descriptor: descriptor) else { return nil }
            field.values.withUnsafeBytes {
                texture.replace(region: MTLRegionMake2D(0, 0, field.columns, field.rows), mipmapLevel: 0,
                                withBytes: $0.baseAddress!, bytesPerRow: field.columns * 2 * MemoryLayout<Float>.stride)
            }
            textures.append((field.id, texture))
            if textures.count > 6 { textures.removeFirst() }
            return texture
        }
    }

    /// `image` (frame pixels) warped by a liquify layer: `mapping` takes the document into the frame, whose canvas is
    /// `document`'s size. Nil when it can't be done on the GPU.
    static func apply(_ settings: LiquifyLayerSettings?, to image: CIImage, mapping: CGAffineTransform, document: CGSize?) -> CIImage? {
        guard let settings, let field = settings.drawn else { return image }
        guard pipeline != nil, let texture = texture(of: field), !image.extent.isEmpty else { return nil }
        let canvas = document ?? image.extent.applying(mapping.inverted()).size
        let page = CGRect(origin: .zero, size: canvas).applying(mapping)
        let cells = settings.placed(over: canvas).concatenating(mapping), toCell = cells.inverted()
        let margin = (CGFloat(field.reach) * max(hypot(cells.a, cells.b), hypot(cells.c, cells.d))).rounded(.up) + 2
        var extent = image.extent.isInfinite ? page.integral : image.extent.insetBy(dx: -margin, dy: -margin).integral
        extent = extent.intersection(page.integral)
        guard !extent.isNull, !extent.isEmpty else { return image }
        var parameters = Parameters(
            toCell: SIMD4(Float(toCell.a), Float(toCell.b), Float(toCell.c), Float(toCell.d)),
            toCellOffset: SIMD2(Float(toCell.tx), Float(toCell.ty)),
            grid: SIMD2(Float(field.columns), Float(field.rows)),
            fromCell: SIMD4(Float(cells.a), Float(cells.b), Float(cells.c), Float(cells.d)),
            inside: SIMD4(Float((page.minX - 0.01).rounded(.up) + 0.5), Float((page.minY - 0.01).rounded(.up) + 0.5),
                          Float((page.maxX + 0.01).rounded(.down) - 0.5), Float((page.maxY + 0.01).rounded(.down) - 0.5)))
        parameters.inside.z = max(parameters.inside.z, parameters.inside.x)
        parameters.inside.w = max(parameters.inside.w, parameters.inside.y)
        return try? Self.apply(withExtent: extent, inputs: [image], arguments: [
            "field": texture, "id": field.id.uuidString, "margin": margin,
            "parameters": withUnsafeBytes(of: parameters) { Data($0) }])
    }

    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let margin = arguments?["margin"] as? CGFloat ?? 0
        return outputRect.insetBy(dx: -margin, dy: -margin)
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first, let source = input.metalTexture, let destination = output.metalTexture,
              let command = output.metalCommandBuffer, let pipeline,
              let data = arguments?["parameters"] as? Data, data.count == MemoryLayout<Parameters>.stride,
              let field = arguments?["field"].map({ $0 as AnyObject }) as? MTLTexture,
              let encoder = command.makeComputeCommandEncoder() else { throw ExportError.render }
        var parameters = data.withUnsafeBytes { $0.loadUnaligned(as: Parameters.self) }
        // A texture's first row is at the top of its region (`DispersionKernel.rowsTopDown`).
        parameters.outputOrigin = SIMD2(Float(output.region.minX), Float(output.region.maxY))
        parameters.inputOrigin = SIMD2(Float(input.region.minX), Float(input.region.maxY))
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setTexture(field, index: 2)
        encoder.setBytes(&parameters, length: MemoryLayout<Parameters>.stride, index: 0)
        encoder.dispatchThreads(MTLSize(width: destination.width, height: destination.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }

    private static let source = """
#include <metal_stdlib>
using namespace metal;

struct Parameters {
    float4 toCell;
    float2 toCellOffset;
    float2 grid;
    float4 fromCell;
    float4 inside;
    float2 outputOrigin;
    float2 inputOrigin;
};

// The move at `cell`: between the four nearest cells' middles, held to the grid's edges (`warp_grid_sample`).
float2 moveAt(texture2d<float, access::read> field, float2 cell) {
    float2 size = float2(field.get_width(), field.get_height());
    float2 g = clamp(cell - 0.5, float2(0), size - 1);
    uint2 a = uint2(min(floor(g), max(size - 2, float2(0))));
    uint2 b = min(a + 1, uint2(size) - 1);
    float2 f = g - float2(a);
    float2 upper = mix(field.read(a).xy, field.read(uint2(b.x, a.y)).xy, f.x);
    float2 lower = mix(field.read(uint2(a.x, b.y)).xy, field.read(b).xy, f.x);
    return mix(upper, lower, f.y);
}

kernel void liquify(texture2d<float, access::sample> image [[texture(0)]],
                    texture2d<float, access::write> result [[texture(1)]],
                    texture2d<float, access::read> field [[texture(2)]],
                    constant Parameters &p [[buffer(0)]],
                    uint2 pixel [[thread_position_in_grid]]) {
    constexpr sampler edges(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 at = float2(p.outputOrigin.x + float(pixel.x) + 0.5, p.outputOrigin.y - float(pixel.y) - 0.5);
    float2 cell = float2(p.toCell.x * at.x + p.toCell.z * at.y, p.toCell.y * at.x + p.toCell.w * at.y) + p.toCellOffset;
    float2 from = at;
    if (all(cell >= 0) && all(cell <= p.grid)) {
        float2 move = moveAt(field, cell);
        if (any(move != 0)) {
            from = at + float2(p.fromCell.x * move.x + p.fromCell.z * move.y, p.fromCell.y * move.x + p.fromCell.w * move.y);
            from = clamp(from, p.inside.xy, p.inside.zw);
        }
    }
    float2 texel = float2(from.x - p.inputOrigin.x, p.inputOrigin.y - from.y);
    result.write(image.sample(edges, texel / float2(image.get_width(), image.get_height())), pixel);
}
"""
}
