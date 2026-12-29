import CoreGraphics
import CoreImage
import Metal
import simd

/// Lighting Effects' lighting on the GPU (see `Relighting`): at each pixel the surface's normal from its slopes, the ray
/// from it to the lamp in front of the picture, how much of the light falls on it against how much falls on the subject
/// on average, and the photo brightened or darkened by the difference — less where something stands between it
/// and the lamp or another lamp lights the shade, with the shade given back a little in the colors round it, and skin
/// answering the light as skin does.
/// Run inside a Core Image graph, as `MetalRimLight` is.
nonisolated final class MetalRelight: @unchecked Sendable {
    static let shared: MetalRelight? = try? MetalRelight()
    let pipeline: MTLComputePipelineState
    let shadows: MTLComputePipelineState

    struct Parameters {
        /// The lamps, up to three: x and y in the image's coordinates (Core Image's, y up) until the kernel runs, then in
        /// the output's pixels (rows running down); z, how far in front of the picture each stands, in longer sides;
        /// w, how strongly its change fades with distance (Falloff, as a multiplier on (across / height)²).
        var lights: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        /// Per lamp: how much brighter it makes what faces it squarely, a channel each (together, by their brightness), with
        /// how strongly it tints what it lights in w.
        var colors: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        /// Per lamp: its hue at the brightness of white (its channels sum as white's do, 1.0), with how dark its shadow
        /// where none of it reaches in w.
        var tints: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        /// Per lamp: where it stands from the middle of what it's aimed at, in pixels, x right and y up; how much of its
        /// rays' direction is taken from there rather than from each place; and in w how much light it gives what is lit on
        /// average, the level its light and its shade part at.
        var aims: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        /// Where each input's texels sit against the output's: two inputs to a vector.
        var offsets: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
        /// How the picture's slopes turn in the image, a 2 × 2 matrix by rows: as they are unless the picture is turned
        /// or mirrored there.
        var turn = SIMD4<Float>(1, 0, 0, 1)
        /// How much of the depth's slopes and of the rounding's go into the surface.
        var depthGain: Float = 1
        var roundGain: Float = 1
        /// How far the lights wrap round, 0–1.
        var wrap: Float = 0
        /// The image's longer side, in pixels.
        var side: Float = 1
        /// How much of the lamps' light a cast shadow takes, 0–1; how much of the shade is given back in the colors round
        /// it, 0–1; skin's sheen, warm edge and color in the shade, 0–1; and the power the broad light's evening is raised
        /// to, 0–1.
        var cast: Float = 0
        var ambient: Float = 0
        var skin: Float = 0
        var flatten: Float = 0
        /// How many lamps are in use, 1–3.
        var lampCount: Int32 = 1
    }

    struct ShadowParameters {
        /// The lamps over the grid, up to three: x and y in its places, rows running down; z, its height there in places.
        /// Then the output's first place, rows running down.
        var lamps: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero)
        var origin: SIMD4<Float> = .zero
        /// How tall Depth makes what casts shadows against the fields' own heights, and the grid's longer side in places.
        var gain: Float = 1
        var side: Float = 1
        /// The lamps' size, as how wide a shadow's soft edge spreads for each place of distance.
        var size: Float = 0.05
        /// How many lamps are in use, 1–3.
        var lampCount: Int32 = 1
    }

    /// How far past white the light is taken to go when it's dimmed: a white collar or a shine that is all white in the photo
    /// was brighter than white where it was lit, so it stays light in the shade rather than turning a flat gray.
    static let headroom: Float = 0.35

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw ExportError.render }
        let library = try device.makeLibrary(source: Self.source, options: nil)
        guard let function = library.makeFunction(name: "relight"), let shadow = library.makeFunction(name: "relightShadow")
        else { throw ExportError.render }
        pipeline = try device.makeComputePipelineState(function: function)
        shadows = try device.makeComputePipelineState(function: shadow)
    }

    /// The lamp's height in front of the picture, in longer sides.
    static func lampHeight(_ lamp: RelightLamp) -> Double {
        Double(Relighting.nearHeight) + lamp.height / 100 * Double(Relighting.farHeight - Relighting.nearHeight)
    }

    /// How much of each lamp each place of a grid sees, 1 all of it, the first in red, the second in green, the third in
    /// blue, over `fields` (the grid's own size: how tall what casts shadows stands in its red, in longer sides): from
    /// each place toward the lamp at its place in `lights` (unit points, rows running down), whatever stands above the ray
    /// to it shades it, softly by the lamp's size. Worked out over the whole small grid in one piece, so no tile of it is
    /// cut off from what shades it.
    static func visibility(of fields: CIImage, lights: [CGPoint], settings: RelightSettings) throws -> CIImage {
        guard shared != nil else { throw ExportError.render }
        let grid = fields.extent
        var parameters = ShadowParameters()
        let side = Float(max(grid.width, grid.height))
        parameters.side = side
        var rows = [SIMD4<Float>](repeating: .zero, count: RelightSettings.maximumLamps)
        let lit = Array(zip(settings.lamps, lights).prefix(rows.count))
        for (index, (lamp, light)) in lit.enumerated() {
            rows[index] = SIMD4(Float(light.x * grid.width), Float(light.y * grid.height), Float(lampHeight(lamp)) * side, 0)
        }
        parameters.lamps = (rows[0], rows[1], rows[2])
        parameters.lampCount = Int32(lit.count)
        parameters.gain = Float(settings.depth / 50)
        // A lamp that wraps its light far round is a broad one, and its shadows' edges are soft.
        parameters.size = Float(0.02 + 0.6 * settings.softness / 100)
        return try RelightShadowKernel.apply(withExtent: grid, inputs: [fields],
                                             arguments: ["parameters": withUnsafeBytes(of: parameters) { Data($0) },
                                                         "grid": CIVector(cgRect: grid)])
    }

    /// `image` lit as `settings` say, where `coverage` (its red, 0–1) lets it, over the surface `slopes` gives: rows
    /// running down, the depth's slopes in red and green, the rounding's in blue and alpha. `visibility` is how
    /// much of each lamp each place sees, a lamp to a channel; `fields`' green how much the broad light is raised or lowered to even it out,
    /// `surroundings` the colors round the subject there, `hair` the subject's own near its outline, and `skin`'s red where the
    /// faces' skin is; `lights` are the lamps' places and `middle` the subject's in the image's own coordinates (Core Image's,
    /// y up), and `levels` how much light each lamp gives what is lit on average. `side`, the longer side of the picture in
    /// the image's pixels (the image's own without it), and `turn`, how the slopes lie in it (`Parameters.turn`).
    static func lit(_ image: CIImage, coverage: CIImage, slopes: CIImage, visibility: CIImage, fields: CIImage, surroundings: CIImage,
                    hair: CIImage, skin: CIImage, settings: RelightSettings, lights: [CGPoint], middle: CGPoint?, levels: [Float],
                    side: CGFloat? = nil, turn: SIMD4<Float> = SIMD4(1, 0, 0, 1)) throws -> CIImage {
        guard shared != nil else { throw ExportError.render }
        let lamps = settings.lamps
        var parameters = Parameters()
        parameters.side = Float(side ?? max(image.extent.width, image.extent.height))
        parameters.turn = turn
        parameters.wrap = Float(settings.softness / 100)
        parameters.depthGain = Float(settings.depth / 50)
        parameters.roundGain = Float(settings.roundness / 50)
        parameters.cast = Float(settings.castShadows / 100)
        parameters.ambient = Float(settings.ambient / 100)
        parameters.skin = Float(settings.skin / 100)
        parameters.flatten = Float(settings.flatten / 100)
        let count = min(RelightSettings.maximumLamps, max(1, lamps.count))
        parameters.lampCount = Int32(count)
        var lightRows = [SIMD4<Float>](repeating: .zero, count: 3)
        var colorRows = [SIMD4<Float>](repeating: .zero, count: 3)
        var tintRows = [SIMD4<Float>](repeating: .zero, count: 3)
        var aimRows = [SIMD4<Float>](repeating: .zero, count: 3)
        for index in 0..<count {
            let lamp = lamps[min(index, lamps.count - 1)]
            let at = lights.indices.contains(index) ? lights[index] : (lights.first ?? .zero)
            lightRows[index] = SIMD4(Float(at.x), Float(at.y), Float(lampHeight(lamp)), Float(lamp.falloff / 100) * Relighting.fullFalloff)
            aimRows[index] = SIMD4(Float(at.x - (middle?.x ?? at.x)), Float(at.y - (middle?.y ?? at.y)), middle == nil ? 0 : Relighting.aim,
                                   levels.indices.contains(index) ? levels[index] : 1)
            // Its color, its channel sums brought to the brightness white would give, so a color changes the hue of
            // what the light adds and not how much it adds; short of that for a very pure one, which is dimmer.
            let tintColor = SIMD3(lamp.color.red, lamp.color.green, lamp.color.blue)
            let luminance = max(0.04, (tintColor * SIMD3(0.2126, 0.7152, 0.0722)).sum())
            let brightest = max(tintColor.x, max(tintColor.y, tintColor.z))
            let gain = lamp.strength / 100 * Relighting.fullStrength / max(luminance, 0.45 * brightest)
            colorRows[index] = SIMD4(Float(tintColor.x * gain), Float(tintColor.y * gain), Float(tintColor.z * gain),
                                     Float(lamp.strength / 100) * Relighting.fullTint)
            // Its hue at the brightness of white, for tinting what it lights; kept within reach on very pure colors.
            let raw = brightest > 0.001 ? tintColor / luminance : SIMD3<Double>(1, 1, 1)
            let hue = SIMD3<Double>(min(3, max(0.2, raw.x)), min(3, max(0.2, raw.y)), min(3, max(0.2, raw.z)))
            tintRows[index] = SIMD4(Float(hue.x), Float(hue.y), Float(hue.z), Float(lamp.shadows / 100 * Relighting.fullShadow))
        }
        parameters.lights = (lightRows[0], lightRows[1], lightRows[2])
        parameters.colors = (colorRows[0], colorRows[1], colorRows[2])
        parameters.tints = (tintRows[0], tintRows[1], tintRows[2])
        parameters.aims = (aimRows[0], aimRows[1], aimRows[2])
        return try RelightKernel.apply(withExtent: image.extent,
                                       inputs: [image, coverage, slopes, visibility, fields, surroundings, skin, hair],
                                       arguments: ["parameters": withUnsafeBytes(of: parameters) { Data($0) }])
    }

    // Compiled at launch by the system's Metal compiler, as the brush's is.
    private static let source = """
#define HEADROOM \(headroom)
#include <metal_stdlib>
using namespace metal;

struct Parameters {
    float4 lights[3];
    float4 colors[3];
    float4 tints[3];
    float4 aims[3];
    float4 offsets[4];
    float4 turn;
    float depthGain;
    float roundGain;
    float wrap;
    float side;
    float cast;
    float ambient;
    float skin;
    float flatten;
    int lampCount;
};

struct ShadowParameters {
    float4 lamps[3];
    float4 origin;
    float gain;
    float side;
    float size;
    int lampCount;
};

float4 texel(texture2d<float, access::read> t, int2 at) {
    at = clamp(at, int2(0), int2(t.get_width() - 1, t.get_height() - 1));
    return t.read(uint2(at));
}

int2 offsetOf(constant Parameters &p, int input) {
    float4 pair = p.offsets[input / 2];
    return int2((input % 2 == 0) ? pair.xy : pair.zw);
}

// Between the four places nearest `at` (in places, from the grid's corner), as the grid is laid over the picture.
float heightAt(texture2d<float, access::read> t, float2 at) {
    float2 p = at - 0.5;
    float2 f = floor(p), w = p - f;
    int2 i = int2(f);
    float a = texel(t, i).r, b = texel(t, i + int2(1, 0)).r, c = texel(t, i + int2(0, 1)).r, d = texel(t, i + int2(1, 1)).r;
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

// From each place toward each lamp: wherever what stands there rises above the ray to the lamp, it is in shadow; where
// the ray passes just over it, partly, by how near against how far the lamp's light has come (its size).
kernel void relightShadow(texture2d<float, access::read> fields [[texture(0)]],
                          texture2d<float, access::write> result [[texture(1)]],
                          constant ShadowParameters &p [[buffer(0)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    float2 here = float2(pixel) + 0.5 + p.origin.xy;
    float h0 = heightAt(fields, here) * p.gain * p.side;
    float3 all = float3(1.0);
    for (int lamp = 0; lamp < p.lampCount; lamp++) {
        float2 toward = p.lamps[lamp].xy - here;
        float distance = length(toward), top = p.lamps[lamp].z;
        float seen = 1.0;
        if (distance > 1.0 && top > h0) {
            float run = length(float3(toward, top - h0));
            // However broad, the lamp stands clear of open ground, which would otherwise shade itself far from it.
            float size = min(p.size, 1.8 * (top - h0) / run);
            for (int i = 1; i <= 48; i++) {
                float t = float(i) / 48.0;
                float there = heightAt(fields, here + toward * t) * p.gain * p.side;
                float ray = h0 + t * (top - h0);
                // Against how wide the lamp looks from what stands there: open ground keeps all of it, however near the
                // lamp, and the farther in front of here that stands, an ear before a back, the softer its shadow ends.
                float spread = max(t * run, length(float2(distance * t, there - h0))) * size;
                // What rises only a little over the ray, as a forehead does where it turns from the lamp, takes only some of
                // the light, or its shadow would end as a line across the skin.
                seen = min(seen, (ray - there - 0.5 * spread) / max(1e-3, max(spread, 0.02 * p.side)) + 1.0);
            }
        }
        all[lamp] = clamp(seen, 0.0, 1.0);
    }
    result.write(float4(all, 1.0), pixel);
}

float greatest(float3 v) { return max(v.r, max(v.g, v.b)); }

// How bright an encoded color looks, as the gray that is as light.
float brightnessOf(float3 v) { return pow(dot(pow(max(v, 0.0), 2.2), float3(0.2126, 0.7152, 0.0722)), 1.0 / 2.2); }

// `value` lit `gain` times as brightly (1 or more), taken where white is endlessly far, so a bright cheek nears white without
// reaching it and keeps its texture. Light already past white goes on past it by as much, and a color past sRGB's, below 0,
// is multiplied as it is: each joins the next without a step.
float3 lifted(float3 value, float3 gain) {
    return select(select(value * gain, value * gain / max(1.0 - value + value * gain, 1e-6), value > 0.0),
                  1.0 + (value - 1.0) * gain, value >= 1.0);
}

// `value` dimmed to `share` (0-1) of its light, white taken to have been brighter than white by HEADROOM.
float3 dimmed(float3 value, float3 share) {
    float3 white = min(value, 1.0);
    float3 below = (1.0 + HEADROOM) * white * share / max(1.0 + HEADROOM - white + white * share, 1e-6);
    return select(value * share, below + max(value - 1.0, 0.0) * share, value > 0.0);
}

kernel void relight(texture2d<float, access::read> image [[texture(0)]],
                    texture2d<float, access::read> coverage [[texture(1)]],
                    texture2d<float, access::read> slopes [[texture(2)]],
                    texture2d<float, access::read> visibility [[texture(3)]],
                    texture2d<float, access::read> fields [[texture(4)]],
                    texture2d<float, access::read> surroundings [[texture(5)]],
                    texture2d<float, access::read> skinMask [[texture(6)]],
                    texture2d<float, access::read> hair [[texture(7)]],
                    texture2d<float, access::write> result [[texture(8)]],
                    constant Parameters &p [[buffer(0)]],
                    uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= result.get_width() || pixel.y >= result.get_height()) return;
    int2 here = int2(pixel);
    float4 color = texel(image, here + offsetOf(p, 0));
    // The faintest of the mask's soft edge lies on the scene behind the subject, where light would show as a fringe.
    float covered = clamp((texel(coverage, here + offsetOf(p, 1)).r - 0.1) / 0.8, 0.0, 1.0);
    if (color.a <= 0 || covered <= 0.002) { result.write(color, pixel); return; }
    float4 slope = texel(slopes, here + offsetOf(p, 2));
    float2 rise = slope.xy * p.depthGain + slope.zw * p.roundGain;
    if (!all(isfinite(rise))) rise = float2(0);
    rise = float2(dot(p.turn.xy, rise), dot(p.turn.zw, rise));
    // Rows run down, so a surface rising down the image faces up.
    float3 normal = normalize(float3(-rise.x, rise.y, 1.0));
    float3 original = color.rgb / color.a, base = original;
    // The photo's own broad light evened out first, as much as asked, so the new light isn't laid over its shadows.
    if (p.flatten > 0) {
        float raised = pow(clamp(texel(fields, here + offsetOf(p, 4)).g, 0.2, 5.0), p.flatten);
        base = raised >= 1.0 ? lifted(base, float3(raised)) : dimmed(base, float3(raised));
    }
    // What the shade takes is given back a little in the colors round it, as the surroundings light it: half their hue,
    // at their brightness against white.
    float4 behind = max(float4(0), texel(surroundings, here + offsetOf(p, 5)));
    float3 around = behind.rgb;
    float brightness = max(0.02, dot(around, float3(0.2126, 0.7152, 0.0722)));
    float3 fill = mix(float3(1.0), around / brightness, 0.5);
    float onSkin = p.skin > 0 ? clamp(texel(skinMask, here + offsetOf(p, 6)).r, 0.0, 1.0) : 0.0;
    // How much of each lamp is seen from here, a lamp to a channel.
    float3 seenFromHere = clamp(texel(visibility, here + offsetOf(p, 3)).rgb, 0.0, 1.0);
    // First how much of each lamp's light falls here: how squarely this faces it, and how near it is.
    const float3 luma = float3(0.2126, 0.7152, 0.0722);
    float light[3] = {0.0, 0.0, 0.0}, reach[3] = {0.0, 0.0, 0.0};
    float3 sheenLight = float3(0.0);
    float edge = 0.0;
    float px = float(pixel.x) + 0.5, py = float(pixel.y) + 0.5;
    for (int i = 0; i < p.lampCount; i++) {
        float4 lamp = p.lights[i], aim = p.aims[i];
        // With neither strength nor shadows it lights nothing, skin included.
        if (p.colors[i].w <= 0.0 && p.tints[i].w <= 0.0) continue;
        // From this pixel toward the lamp: x right, y up, z toward the camera, in pixels; the lamp stands lamp.z longer
        // sides in front of the picture, which is that times the picture's longer side. Its rays are aimed at the subject
        // more than they fan out from the lamp: a cheek beside it would otherwise see it nearly straight ahead, and turn away.
        float2 across = float2(lamp.x - px, py - lamp.y);
        float3 ray = normalize(float3(mix(across, aim.xy, aim.z), max(lamp.z * p.side, 0.001)));
        // Its distance across the picture, against its own height: what stands right under it is lit fully, and with
        // distance its change fades, rather than the light being taken away: what stands far from a lamp held close keeps
        // nearly the light it has, and the picture never darkens as a whole.
        float apart = length(across) / p.side / max(lamp.z, 0.05);
        reach[i] = 1.0 / (1.0 + lamp.w * apart * apart);
        // Where something stands between it and the lamp, the lamp's light is taken, as much as Cast Shadows says.
        float open = 1.0 - p.cast * (1.0 - seenFromHere[i]);
        light[i] = clamp((dot(normal, ray) + p.wrap) / (1.0 + p.wrap), 0.0, 1.0) * open;
        if (onSkin > 0.002) {
            float3 halfway = normalize(ray + float3(0.0, 0.0, 1.0));
            sheenLight += p.colors[i].rgb * pow(max(0.0, dot(normal, halfway)), 30.0) * p.skin * onSkin * reach[i] * open;
            edge += exp(-pow((light[i] - aim.w * 0.75) / 0.18, 2.0)) * p.skin * onSkin * 0.5 * reach[i];
        }
    }
    // Then every lamp at once. What gets more of a lamp's light than the subject does on average (`aims`' w) gains, all of
    // its Strength where it faces the lamp squarely; what gets less is in its shade, all of its Shadows where none falls.
    // The lamps' light adds up, and what one throws into another's shade lights it, in its own color, as a fill light does.
    // The light's brightness and its hue are kept apart, so that the roll-off near white can hold back the one without
    // turning the other.
    float3 shade = float3(0.0), hues = float3(0.0);
    float gain = 1.0, hueWeight = 0.0, untinted = 1.0;
    for (int i = 0; i < p.lampCount; i++) {
        if (reach[i] <= 0.0) continue;
        float4 lampColor = p.colors[i], lampTint = p.tints[i];
        float level = max(p.aims[i].w, 0.05);
        gain += clamp((light[i] - level) / max(1.0 - level, 0.3), 0.0, 1.0) * reach[i] * dot(lampColor.rgb, luma);
        float3 filled = float3(0.0);
        for (int j = 0; j < p.lampCount; j++) {
            if (j == i || reach[j] <= 0.0) continue;
            float3 other = p.colors[j].rgb / max(1e-4, greatest(p.colors[j].rgb));
            filled += min(light[j] / max(p.aims[j].w, 0.05), 1.5) * reach[j] * min(1.0, p.colors[j].w / max(lampColor.w, 0.01)) * other;
        }
        // Turned away from several lamps, a place is as dark as the darkest of their shadows and no darker.
        shade = max(shade, clamp((1.0 - light[i] / level - filled) / 0.6, 0.0, 1.0) * reach[i] * lampTint.w);
        // The lamp's own color where its light falls: what faces it takes the lamp's hue, more the more light reaches
        // it, at the brightness the light gave (the hue's channels sum as white's). White leaves colors as they were.
        float taken = min(light[i] * reach[i] * lampColor.w, 0.95), weight = taken * light[i];
        hues += lampTint.rgb * weight;
        hueWeight += weight;
        untinted *= 1.0 - taken;
    }
    float3 tint = hueWeight > 1e-5 ? mix(hues / hueWeight, float3(1.0), untinted) : float3(1.0);
    // As bright as white as it's seen, or a very pure blue would leave a face darker for being lit.
    tint /= max(brightnessOf(tint), 1e-3);
    // Where the photo is nearly black there is little for a lamp to light but noise: it gains less there.
    float brightest = greatest(base), held = clamp(brightest, 0.0, 1.0), takes = held * 1.2 / (held + 0.2);
    // In the mask's soft edge, and between loose hairs, lies some of the scene behind the subject: there, the closer a color is
    // to that scene's the less it is lit, and the soft edge less than its share, or the hair would stand in a haze or behind a
    // light line. Where the mask is whole that is what is nearer the scene's color than the hair's own, and only where the two
    // are apart enough to tell: a cheek or gray hair before a wall of its color is lit as the rest is. Dark hair before a dark
    // scene ends nowhere the eye can see, and lit it would end at the mask.
    float4 own = max(float4(0), texel(hair, here + offsetOf(p, 7)));
    float3 scene = pow(around, float3(1.0 / 2.2)), inward = pow(own.rgb, float3(1.0 / 2.2)), across = scene - inward;
    float alike = 1.0 - smoothstep(0.05, 0.36, greatest(abs(original - scene)));
    float toward = dot(original - inward, across) / max(dot(across, across), 1e-4);
    float told = smoothstep(0.05, 0.1, greatest(abs(across))) * smoothstep(-0.2, 0.8, toward);
    float loose = own.a * max(told, 1.0 - smoothstep(0.12, 0.3, greatest(scene)));
    takes *= covered * (1.0 - max(behind.a * min((1.0 - covered) * 2.0, 1.0), loose) * alike);
    gain = 1.0 + (gain - 1.0) * takes;
    tint = 1.0 + (tint - 1.0) * takes;
    // What the shade takes, given back a little in the colors round it, and skin's warm edge where light gives way to
    // shadow, as light that has been through skin comes out redder.
    float3 kept = 1.0 - shade * (1.0 - p.ambient * 0.4 * fill);
    if (onSkin > 0.002) {
        // A black-and-white photo's skin has no color to warm.
        float colored = smoothstep(0.02, 0.12, (brightest - min(base.r, min(base.g, base.b))) / max(brightest, 1e-3));
        tint *= 1.0 + edge * colored * float3(0.14, -0.03, -0.12);
        // In deep shade skin that was pale only for being so bright would go gray: it takes back the red it has by less light.
        float ruddy = smoothstep(0.01, 0.06, (base.r - base.b) / max(brightest, 1e-3));
        kept *= 1.0 + shade * shade * p.skin * onSkin * ruddy * float3(0.3, -0.05, -0.3);
    }
    // Near white the light is held back, in two ways that are then mixed. One by as much as its brightest channel is, which
    // keeps the color whole.
    float3 whole = base * gain * tint;
    float strongest = greatest(whole), raised = strongest / max(brightest, 1e-4);
    float top = raised >= 1.0 ? lifted(float3(brightest), float3(raised)).x : strongest;
    // The other each channel by itself, at the brightness white light would give: a bright cheek pales as it does in a photo
    // and keeps its form. What the lamp's hue would still carry past white goes toward gray, and not to white a channel at a
    // time, which would turn a blue lamp's light cyan and an orange one's yellow.
    float3 pale = lifted(base, float3(gain));
    float plain = brightnessOf(pale);
    pale *= tint;
    float3 relit = dimmed(pale, kept);
    if (brightest > 1e-4 && strongest > 1e-4) {
        float over = greatest(pale), seen = min(brightnessOf(pale), plain), most = max(top, 0.98);
        if (over > most) pale = seen + (pale - seen) * max(most - seen, 0.0) / max(over - seen, 1e-5);
        // Two thirds of the first under white light leaves lit skin neither chalky nor as orange as a plain exposure; under a
        // colored lamp less of it, as it would flatten the face.
        float purity = 1.0 - min(tint.r, min(tint.g, tint.b)) / greatest(tint);
        relit = mix(dimmed(pale, kept), whole / strongest * dimmed(float3(top), kept), mix(0.65, 0.3, smoothstep(0.0, 0.5, purity)));
    }
    // And the sheen where the lamps glance off skin toward the camera, on what is left up to white.
    if (onSkin > 0.002) relit += sheenLight * 0.04 * max(1.0 - relit, 0.0);
    result.write(float4(mix(original, relit, covered) * color.a, color.a), pixel);
}
"""
}

/// Runs `MetalRelight` inside a Core Image graph: the photo, where it's lit, the surface's slopes, how much of the lamp
/// each place sees, the broad light's evening, the colors round the subject, the faces' skin, and the subject's own colors.
final class RelightKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count == 8, let destination = output.metalTexture,
              let command = output.metalCommandBuffer, let gpu = MetalRelight.shared,
              let data = arguments?["parameters"] as? Data, data.count >= MemoryLayout<MetalRelight.Parameters>.size,
              let encoder = command.makeComputeCommandEncoder() else { throw ExportError.render }
        var parameters = data.withUnsafeBytes { $0.loadUnaligned(as: MetalRelight.Parameters.self) }
        // Core Image hands over textures with their first row at the top of their region.
        var offsets = [Float](repeating: 0, count: 16)
        for (index, input) in inputs.enumerated() {
            offsets[index * 2] = Float(output.region.minX - input.region.minX)
            offsets[index * 2 + 1] = Float(input.region.maxY - output.region.maxY)
        }
        parameters.offsets = (SIMD4(offsets[0], offsets[1], offsets[2], offsets[3]), SIMD4(offsets[4], offsets[5], offsets[6], offsets[7]),
                              SIMD4(offsets[8], offsets[9], offsets[10], offsets[11]), SIMD4(offsets[12], offsets[13], offsets[14], offsets[15]))
        // The lamps into this output's pixels, rows running down.
        var lampRows = [parameters.lights.0, parameters.lights.1, parameters.lights.2]
        for index in 0..<3 {
            lampRows[index].x -= Float(output.region.minX)
            lampRows[index].y = Float(output.region.maxY) - lampRows[index].y
        }
        parameters.lights = (lampRows[0], lampRows[1], lampRows[2])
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

/// Runs `MetalRelight`'s shadows over the small grid: each piece of the output reads the whole grid, as a shadow can
/// fall from anywhere on it.
final class RelightShadowKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        (arguments?["grid"] as? CIVector)?.cgRectValue ?? outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
                                output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first, let source = input.metalTexture, let destination = output.metalTexture,
              let command = output.metalCommandBuffer, let gpu = MetalRelight.shared,
              let grid = (arguments?["grid"] as? CIVector)?.cgRectValue,
              let data = arguments?["parameters"] as? Data, data.count >= MemoryLayout<MetalRelight.ShadowParameters>.size,
              let encoder = command.makeComputeCommandEncoder() else { throw ExportError.render }
        var parameters = data.withUnsafeBytes { $0.loadUnaligned(as: MetalRelight.ShadowParameters.self) }
        // The input is the whole grid, its first row at the top; the output's first place, in the grid's places with
        // rows running down.
        parameters.origin = SIMD4(Float(output.region.minX - grid.minX), Float(grid.maxY - output.region.maxY), 0, 0)
        encoder.setComputePipelineState(gpu.shadows)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(destination, index: 1)
        encoder.setBytes(&parameters, length: MemoryLayout<MetalRelight.ShadowParameters>.stride, index: 0)
        encoder.dispatchThreads(MTLSize(width: destination.width, height: destination.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
    }
}
