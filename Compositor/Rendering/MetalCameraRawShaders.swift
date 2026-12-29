import Foundation

/// The shaders of `MetalCameraRawChain`. CameraRawKernels.h, with the helpers it calls in AdjustPixels.c, is the reference:
/// it makes every picture that is kept, and what is here only has to look the same while a slider moves. Each kernel names
/// the C function it copies. Whoever changes one of those changes its copy here too; CameraRawChainTests holds the two
/// together, and its failure names the stage that no longer agrees.
nonisolated extension MetalCameraRawChain {
    static let shaders = """
#include <metal_stdlib>
using namespace metal;

// Every loop below ends at a constant, never at the picture's size: the picture is spread over threads instead, and they are
// started in bands (`row`), so that no one command holds the GPU, which draws the desktop too, for long.

// Where a pass reads and writes. A part of a picture is worked with what its neighbors need around it, less from stage to
// stage, and whatever depends on a pixel's place goes by the whole picture.
struct Frame {
    int2 full;      // The whole picture.
    int2 origin;    // Where the first pixel of the texture read lies in it.
    int2 size;      // How much of that texture holds pixels.
    int2 from;      // Where the first pixel written lies in the texture read,
    int2 beside;    // and where in the planes read with it.
    int row;        // The first row of threads in this band.
    float most;     // The largest value of a channel, 255 or 65535: what a pixel is rounded to, as the C code rounds it.
};

constant float3 REC709 = float3(0.2126f, 0.7152f, 0.0722f);
static inline float luminance(float3 c) { return dot(c, REC709); }
static inline float unit(float v) { return clamp(v, 0.0f, 1.0f); }
static inline float3 unit3(float3 v) { return clamp(v, 0.0f, 1.0f); }
static inline float3 straight(float4 p) { return p.a >= 1 ? p.rgb : min(p.rgb / p.a, 1.0f); }
// `write_pixel`.
static inline float4 rounded(float3 c, float a, float most) {
    float alpha = rint(a * most);
    return float4(clamp(floor(c * alpha + 0.5f), 0.0f, alpha) / most, a);
}
// `srgb_decode` and `srgb_encode`.
static inline float3 decoded(float3 c) {
    return select(fast::powr((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f);
}
static inline float3 encoded(float3 v) {
    float3 l = unit3(v);
    return select(1.055f * fast::powr(l, 1.0f / 2.4f) - 0.055f, l * 12.92f, l <= 0.0031308f);
}
// `scale_luminance`.
static inline float3 with_luminance(float3 c, float target) {
    target = unit(target);
    float y = luminance(c);
    if (abs(target - y) < 1e-8f) return c;
    if (y < 1e-8f) return target > y ? float3(target) : c;
    return unit3(c * (target / y));
}

// What a kernel is compiled for (`MetalCameraRawChain.Kind`).
constant bool VERTICAL [[function_constant(0)]];
constant bool SHRINKS [[function_constant(1)]];
constant bool CLEAR [[function_constant(2)]];
constant bool TO_MASK [[function_constant(3)]];
constant int SOURCE [[function_constant(4)]];
constant int RESULT [[function_constant(5)]];

// MARK: Color tables, curves, point colors and Shadows Tint

constant int GRID = 33;
// `composed_lookup`.
static inline float3 looked(device const float4 *table, float3 c) {
    float3 x = unit3(c) * float(GRID - 1);
    int3 i = min(int3(x), GRID - 2);
    float3 f = x - float3(i);
    device const float4 *p = table + (i.x * GRID + i.y) * GRID + i.z;
    device const float4 *q = p + GRID * GRID;
    float3 a = mix(p[0].xyz, p[1].xyz, f.z), b = mix(p[GRID].xyz, p[GRID + 1].xyz, f.z);
    float3 d = mix(q[0].xyz, q[1].xyz, f.z), e = mix(q[GRID].xyz, q[GRID + 1].xyz, f.z);
    return unit3(mix(mix(a, b, f.y), mix(d, e, f.y), f.x));
}

// `rgb_to_hsl` and `hsl_to_rgb`.
static float3 hsl_of(float3 c) {
    float top = max(c.r, max(c.g, c.b)), low = min(c.r, min(c.g, c.b)), l = (top + low) * 0.5f, d = top - low;
    if (d < 1e-6f) return float3(0, 0, l);
    float s = d / (1.0f - abs(2.0f * l - 1.0f)), h;
    if (top == c.r) h = fmod((c.g - c.b) / d, 6.0f);
    else if (top == c.g) h = (c.b - c.r) / d + 2.0f;
    else h = (c.r - c.g) / d + 4.0f;
    h /= 6.0f;
    return float3(h < 0 ? h + 1 : h, s, l);
}
static float hue_part(float p, float q, float t) {
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0f / 6) return p + (q - p) * 6 * t;
    if (t < 0.5f) return q;
    if (t < 2.0f / 3) return p + (q - p) * (2.0f / 3 - t) * 6;
    return p;
}
static float3 rgb_of(float3 hsl) {
    if (hsl.y <= 1e-6f) return float3(hsl.z);
    float q = hsl.z < 0.5f ? hsl.z * (1 + hsl.y) : hsl.z + hsl.y - hsl.z * hsl.y, p = 2 * hsl.z - q;
    return float3(hue_part(p, q, hsl.x + 1.0f / 3), hue_part(p, q, hsl.x), hue_part(p, q, hsl.x - 1.0f / 3));
}
static inline float turned(float hue) { return hue < 0 ? hue + 1 : hue >= 1 ? hue - 1 : hue; }

// `lut_at` on each channel: the tone curve (x) for all three, or each its own (y, z, w).
static inline float3 curved(device const float4 *curves, float3 c, bool tone) {
    float3 scaled = unit3(c) * 255.0f;
    int3 lo = int3(scaled), hi = min(lo + 1, 255);
    float3 t = scaled - float3(lo);
    float3 a = tone ? float3(curves[lo.r].x, curves[lo.g].x, curves[lo.b].x) : float3(curves[lo.r].y, curves[lo.g].z, curves[lo.b].w);
    float3 b = tone ? float3(curves[hi.r].x, curves[hi.g].x, curves[hi.b].x) : float3(curves[hi.r].y, curves[hi.g].z, curves[hi.b].w);
    return a + (b - a) * t;
}

struct Color {
    float refine;   // Refine Saturation, -1 to 1.
    float tint;     // Calibration's Shadows Tint.
    int points;
    int uses;       // Which of the steps below: see `MetalCameraRawChain.Color`.
};
// A point color: its hue, saturation and lightness, the three shifts, the three reaches, its color, Uniformity, and 1 for one
// that reaches what was picked, 0 for one from an older file.
struct Point { float3 at, shift, reach, color; float uniformity, current; };

// `circular_distance`.
static inline float apart(float a, float b) { float d = abs(a - b); return d > 0.5f ? 1 - d : d; }
// `point_weight`.
static inline float weighed(float3 hsl, constant Point &point) {
    float chroma = hsl.y * (1 - abs(2 * hsl.z - 1)), top = hsl.z + chroma / 2;
    float strength = point.current > 0 ? abs(chroma - point.at.y * top) / max(0.1f, top) : abs(hsl.y - point.at.y);
    float3 near = 1 - float3(apart(hsl.x, point.at.x), strength, abs(hsl.z - point.at.z)) / max(point.reach, 0.01f);
    return any(near < 0) ? 0 : near.x * near.y * near.z;
}
// `point_light`.
static float3 lighter(float3 hsl, float by) {
    float l = hsl.z, past = max(0.0f, by > 0 ? 2 * l - 1 : 1 - 2 * l), to = l + by * (1 - past) * (1 + 0.6f * past);
    float was = l < 0.5f ? l : sqrt(l * (1 - l)), now = to < 0.5f ? to : sqrt(max(0.0f, to * (1 - to)));
    float chroma = hsl.y * (1 - abs(2 * l - 1)) * now / max(1e-6f, was);
    return float3(hsl.x, min(1.0f, chroma / max(1e-6f, 1 - abs(2 * to - 1))), to);
}
// `point_gather`, with `point_nearness` and `tonal_smooth`.
static float3 gathered(float3 hsl, constant Point &point) {
    float3 c = rgb_of(hsl), reach = max(point.reach, 0.01f) * float3(1, 1, 1.75f);
    float y = luminance(c), py = luminance(point.color);
    float light = min(1.5f, sqrt(max(0.0f, y * (1 - y)) / max(1e-4f, py * (1 - py))));
    float3 wanted = (point.color - py) * light;
    float top = max(c.r, max(c.g, c.b)), chroma = top - min(c.r, min(c.g, c.b));
    float most = max(1e-6f, max(wanted.r, max(wanted.g, wanted.b)) - min(wanted.r, min(wanted.g, wanted.b)));
    float3 away = min(1.0f, float3(apart(hsl.x, point.at.x) * min(1.0f, chroma / most), abs(chroma - most) / max(0.1f, top),
                                   abs(hsl.z - point.at.z)) / reach);
    float3 left = 1 - away * away * away;
    left *= left;
    c -= y;
    float t = unit((dot(c, wanted) / max(1e-5f, dot(wanted, wanted)) + 0.25f) / 1.25f);
    float sure = unit((point.at.y - 0.08f) / 0.12f);
    float pull = left.x * left.y * left.z * t * t * (3 - 2 * t) * (0.2f + 0.8f * sure * sure * (3 - 2 * sure)) * point.uniformity;
    if (pull <= 0) return hsl;
    c += (wanted - c) * pull;
    y += clamp(py - y, -0.1f, 0.1f) * pull * 0.1f;
    float high = max(c.r, max(c.g, c.b)), low = min(c.r, min(c.g, c.b)), keep = 1;
    if (y + high > 1) keep = (1 - y) / high;
    if (y + low < 0) keep = min(keep, y / -low);
    return hsl_of(unit3(y + c * keep));
}
// Whose each place of the picture is: a map of `size` cells, where `turn` (a, b, c, d) and `from` take the picture's pixels.
struct People { float4 turn; float2 from; int2 size; int count, pad; };
// `people_gather`.
static float3 evened(float3 hsl, float2 place, device const uchar *owners, constant People &p, constant Point *people) {
    float2 spot = clamp(p.turn.xy * place.x + p.turn.zw * place.y + p.from - 0.5f, float2(0), float2(p.size - 1));
    int2 low = int2(spot), high = min(low + 1, p.size - 1);
    int4 who = int4(owners[low.y * p.size.x + low.x], owners[low.y * p.size.x + high.x],
                    owners[high.y * p.size.x + low.x], owners[high.y * p.size.x + high.x]);
    if (all(who == who.x)) return who.x < p.count && people[who.x].uniformity > 0 ? gathered(hsl, people[who.x]) : hsl;
    spot -= float2(low);
    float4 share = float4((1 - spot.x) * (1 - spot.y), spot.x * (1 - spot.y), (1 - spot.x) * spot.y, spot.x * spot.y);
    float3 sum = 0;
    for (int i = 0; i < 4; ++i) {
        sum += share[i] * rgb_of(who[i] < p.count && people[who[i]].uniformity > 0 ? gathered(hsl, people[who[i]]) : hsl);
    }
    return hsl_of(sum);
}

// `adjust_camera_raw` and `adjust_camera_raw_curve_color`, and `adjust_camera_raw_calibration` as far as it is used, for
// Shadows Tint: a turn of the hue of dark colors alone.
kernel void cr_color(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                     constant Frame &f [[buffer(0)]], constant Color &p [[buffer(1)]],
                     device const float4 *before [[buffer(2)]], device const float4 *curves [[buffer(3)]],
                     device const float4 *mixer [[buffer(4)]], constant Point *points [[buffer(5)]],
                     device const float4 *grade [[buffer(6)]], device const uchar *owners [[buffer(7)]],
                     constant People &group [[buffer(8)]], constant Point *people [[buffer(9)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    float4 pixel = in.read(uint2(int2(gid) + f.from));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float3 c = straight(pixel);
    if (p.uses & 1) {
        float3 hsl = hsl_of(c);
        if (hsl.z < 0.35f) hsl.x = turned(hsl.x + p.tint * 0.06f);
        c = rgb_of(hsl);
    }
    if (p.uses & 2) c = looked(before, c);
    if (p.uses & 4) {
        float3 bent = curved(curves, c, true);
        if (p.refine < 0) {
            float target = curved(curves, float3(luminance(c)), true).x;
            bent += (with_luminance(c, target) - bent) * -p.refine;
        } else if (p.refine > 0) {
            float lum = luminance(bent);
            bent = unit3(lum + (bent - lum) * (1 + p.refine));
        }
        c = curved(curves, bent, false);
    }
    if (p.uses & 8) c = looked(mixer, c);
    if (p.points > 0 || group.count > 0) {
        float3 hsl = hsl_of(c);
        if (group.count > 0) hsl = evened(hsl, float2(int2(gid) + f.from + f.origin) + 0.5f, owners, group, people);
        for (int i = 0; i < min(p.points, 9); ++i) {
            constant Point &point = points[i];
            if (point.current > 0 || point.uniformity > 0) hsl.x = turned(hsl.x);
            if (point.uniformity > 0) hsl = gathered(hsl, point);
            float w = weighed(hsl, point);
            if (w <= 0) continue;
            hsl.x += point.shift.x * w * (30.0f / 360);
            hsl.y = unit(hsl.y * (1 + point.shift.y * w));
            if (point.current > 0) hsl = lighter(hsl, point.shift.z * w * 0.25f);
            else hsl.z = unit(hsl.z + point.shift.z * w * 0.25f);
        }
        hsl.x = turned(hsl.x);
        c = rgb_of(hsl);
    }
    if (p.uses & 16) c = looked(grade, c);
    out.write(rounded(c, pixel.a, f.most), gid);
}

// The measured tables' entries are taken for the whole levels they were measured at (`table_spot`).
constant int MEASURED = 17;
constant int ENTRIES = MEASURED * MEASURED * MEASURED * 3;
static inline void measured_spot(float3 c, thread int3 &cell, thread float3 &t) {
    float step = 255.0f / (MEASURED - 1);
    float3 x = unit3(c) * float(MEASURED - 1), level = x * step;
    cell = min(int3(x), MEASURED - 2);
    float3 low = floor(float3(cell) * step + 0.5f), high = floor(float3(cell + 1) * step + 0.5f);
    cell += select(int3(0), int3(1), level >= high && cell < MEASURED - 2) - select(int3(0), int3(1), level < low);
    low = floor(float3(cell) * step + 0.5f); high = floor(float3(cell + 1) * step + 0.5f);
    t = (level - low) / (high - low);
}
static inline float3 measured(device const uchar *table, int3 at, float3 t) {
    float3 sum = 0;
    for (int corner = 0; corner < 8; ++corner) {
        int3 on = int3(corner >> 2, (corner >> 1) & 1, corner & 1), node = at + on;
        float w = (on.x ? t.x : 1 - t.x) * (on.y ? t.y : 1 - t.y) * (on.z ? t.z : 1 - t.z);
        device const uchar *p = table + ((node.x * MEASURED + node.y) * MEASURED + node.z) * 3;
        sum += w * float3(p[0], p[1], p[2]);
    }
    return sum / 255.0f;
}

// `CameraRawStage`: up to eight measured tables blended, by number (-1 for no change).
struct Stage { int table[8]; float weight[8]; };
struct Compose { int before, after, curves, pad; };
// `camera_raw_stage_color`.
static inline float3 staged(constant Stage &stage, device const uchar *tables, float3 c) {
    int3 cell; float3 t, next = 0;
    measured_spot(c, cell, t);
    for (int i = 0; i < 8; ++i) {
        if (stage.weight[i] == 0) continue;
        next += stage.weight[i] * (stage.table[i] < 0 ? c : measured(tables + stage.table[i] * ENTRIES, cell, t));
    }
    return unit3(next);
}
// `camera_raw_compose`, then `camera_raw_table_curves` and `camera_raw_compose_onto` where those are folded in.
kernel void cr_compose(device float4 *out [[buffer(0)]], constant Compose &p [[buffer(1)]], constant Stage *stages [[buffer(2)]],
                       device const uchar *tables [[buffer(3)]], device const float4 *curves [[buffer(4)]],
                       uint gid [[thread_position_in_grid]]) {
    int at = int(gid);
    float3 c = float3(at / (GRID * GRID), at / GRID % GRID, at % GRID) / float(GRID - 1);
    for (int i = 0; i < min(p.before, 63); ++i) c = staged(stages[i], tables, c);
    if (p.curves) c = curved(curves, curved(curves, c, true), false);
    for (int i = 0; i < min(p.after, 63 - p.before); ++i) c = staged(stages[p.before + i], tables, c);
    out[gid] = float4(c, 0);
}

// MARK: Sums over the whole picture

// Adds up `count` groups of four sums, 256 at a time.
kernel void cr_reduce(device const float4 *in [[buffer(0)]], device float4 *out [[buffer(1)]], constant uint &count [[buffer(2)]],
                      uint gid [[thread_position_in_grid]]) {
    float4 sum = 0;
    uint start = gid * 256;
    for (uint i = 0; i < 256; ++i) if (start + i < count) sum += in[start + i];
    out[gid] = sum;
}

// MARK: Shadows (`adjust_camera_raw_shadows`)

constant float FLOOR_Y = 1.0f / 8192;
// `low`: the small copy's size, whose cells are `scale` pixels wide. The rest is CameraRawShadows.Tables'.
struct Shadows { int2 low; int scale, xCount, kCount; float xLow, xStep, kLow, kStep; int hasShown, pad; };

// One cell of the small copy: the mean log2 luminance of its pixels; and its share of the reference, the mean linear
// luminance of the pixels that differ from a neighbor. They are compared as whole 8-bit levels, from the 8-bit copy of a
// 16-bit picture or the picture itself (`shown`).
kernel void cr_shadow_cells(texture2d<float, access::read> color [[texture(0)]], texture2d<float, access::write> low [[texture(1)]],
                            texture2d<float, access::read> shown [[texture(2)]], constant Frame &f [[buffer(0)]],
                            constant Shadows &p [[buffer(1)]], device float4 *sums [[buffer(2)]], uint2 cell [[thread_position_in_grid]]) {
    cell.y += f.row;
    float logs = 0, there = 0;
    float4 sum = 0;
    int scale = min(p.scale, 64);
    int2 start = int2(cell) * p.scale;
    for (int y = 0; y < scale; ++y) {
        for (int x = 0; x < scale; ++x) {
            int2 at = start + int2(x, y);
            if (at.x >= f.size.x || at.y >= f.size.y) continue;
            float4 pixel = color.read(uint2(at));
            if (pixel.a == 0) continue;
            float lum = luminance(decoded(straight(pixel)));
            logs += fast::log2(max(FLOOR_Y, lum)); there += 1;
            float v = p.hasShown ? shown.read(uint2(at)).g : pixel.g;
            float l = at.x > 0 ? shown.read(uint2(at.x - 1, at.y)).g : v, r = at.x + 1 < f.size.x ? shown.read(uint2(at.x + 1, at.y)).g : v;
            float u = at.y > 0 ? shown.read(uint2(at.x, at.y - 1)).g : v, d = at.y + 1 < f.size.y ? shown.read(uint2(at.x, at.y + 1)).g : v;
            bool textured = l != v || r != v || u != v || d != v;
            sum += float4(textured ? lum : 0, textured ? 1 : 0, lum, 1);
        }
    }
    low.write(float4(there > 0 ? logs / there : 0, there > 0 ? 1 : 0, 0, 0), cell);
    sums[cell.y * p.low.x + cell.x] = sum;
}
kernel void cr_shadow_reference(device const float4 *total [[buffer(0)]], device float4 *reference [[buffer(1)]], uint gid [[thread_position_in_grid]]) {
    float4 t = total[0];
    reference[0] = precise::log2(max(FLOOR_Y, t.y > 0 ? t.x / t.y : t.w > 0 ? t.z / t.w : 0.18f));
}
// The lift and the two gains along x, between the two K rows the reference lies between.
kernel void cr_shadow_terms(device const float4 *reference [[buffer(0)]], constant Shadows &p [[buffer(1)]],
                            device const float *coefficients [[buffer(2)]], device float4 *terms [[buffer(3)]],
                            uint gid [[thread_position_in_grid]]) {
    float kp = clamp((reference[0].x - p.kLow) / p.kStep, 0.0f, float(p.kCount - 1));
    int k0 = min(int(kp), p.kCount - 1), k1 = min(k0 + 1, p.kCount - 1), x = int(gid), plane = p.xCount * p.kCount;
    float kt = kp - k0;
    device const float *a = coefficients + k0 * p.xCount + x, *b = coefficients + k1 * p.xCount + x;
    terms[gid] = float4(mix(float3(a[0], a[plane], a[2 * plane]), float3(b[0], b[plane], b[2 * plane]), kt), 0);
}

// `lifted_channel`. Past ten thousand times the room there is no telling the eased from the full.
static inline float3 lifted_channel(float3 value, float gain) {
    float3 rise = value * (gain - 1), room = 1 - value;
    float3 share = min(rise / max(room, 1e-9f), 1e4f), square = share * share, eighth = square * square * square * square;
    return select(value, value + rise / sqrt(sqrt(sqrt(1 + eighth))), room > 0);
}
// `lift_within_white`.
static inline float3 lift_within_white(float3 color, float gain) {
    float top = max(color.r, max(color.g, color.b));
    if (!(gain > 1) || top * (gain - 1) < 0.25f * (1 - top)) return color * gain;
    float held = lifted_channel(float3(top), gain).x / top;
    float3 root = sqrt(color * held), own = sqrt(lifted_channel(color, gain));
    float brightness = luminance(root), white = max(0.0f, luminance(own) - brightness) / max(1e-9f, 1 - brightness);
    float3 mixed = root + (1 - root) * white;
    return mixed * mixed;
}
kernel void cr_shadow_apply(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                            texture2d<float, access::read> low [[texture(2)]],
                            constant Frame &f [[buffer(0)]], constant Shadows &p [[buffer(1)]],
                            device const float4 *reference [[buffer(2)]], device const float4 *terms [[buffer(3)]],
                            uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int2 at = int2(gid) + f.from;
    float4 pixel = in.read(uint2(at));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float3 c = decoded(straight(pixel));
    float lum = luminance(c);
    if (lum <= FLOOR_Y) { out.write(pixel, gid); return; }
    float2 place = clamp((float2(at + f.origin) + 0.5f) / float(p.scale) - 0.5f, 0.0f, float2(p.low - 1));
    uint2 a = uint2(place), b = min(a + 1, uint2(p.low - 1));
    float2 t = place - float2(a);
    float2 s = mix(mix(low.read(a).xy, low.read(uint2(b.x, a.y)).xy, t.x), mix(low.read(uint2(a.x, b.y)).xy, low.read(b).xy, t.x), t.y);
    float level = fast::log2(lum), region = s.x * level + s.y, detail = level - region;
    float xp = clamp((region - reference[0].x - p.xLow) / p.xStep, 0.0f, float(p.xCount - 1));
    int x0 = min(int(xp), p.xCount - 2);
    float3 term = mix(terms[x0].xyz, terms[x0 + 1].xyz, xp - x0);
    float gain = fast::exp2(term.x + term.y * max(detail, 0.0f) + term.z * min(detail, 0.0f));
    out.write(rounded(encoded(lift_within_white(c, gain)), pixel.a, f.most), gid);
}

// MARK: Box means (`box_blur_plane`; with SHRINKS `box_mean_plane`, whose window shrinks at the edges)

// SOURCE, what the window adds up: 0 the planes as they are; 1 one plane and its square; 2 brightness past Glow's threshold;
// 3 the small copy's log luminance and its square, the reference where a cell is clear.
// RESULT, what is kept of the mean: 0 itself; 1 the guided filter's a and b; 2 a and b applied to the plane (the rest of
// `guided_filter_plane`); 3 itself over its weight.
#define RUN 128
#define LARGEST_RADIUS 512
struct Box { int radius; float epsilon, threshold, denominator; };

static inline float4 boxed(texture2d<float, access::read> in, device const float4 *reference, constant Box &p, int line, int k, int length) {
    if (SHRINKS && (k < 0 || k >= length)) return 0;
    k = clamp(k, 0, length - 1);
    float4 v = in.read(VERTICAL ? uint2(line, k) : uint2(k, line));
    if (SOURCE == 1) return float4(v.x, v.x * v.x, 0, 0);
    if (SOURCE == 2) return float4(unit((v.x - p.threshold) / p.denominator), 0, 0, 0);
    if (SOURCE == 3) { float l = v.y > 0 ? v.x : reference[0].x; return float4(l, l * l, 0, 0); }
    return v;
}
// One thread works a run of RUN pixels along a row or column: the window is added up once, then slid.
kernel void cr_box(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                   texture2d<float, access::read> plane [[texture(2)]], constant Frame &f [[buffer(0)]], constant Box &p [[buffer(1)]],
                   device const float4 *reference [[buffer(2)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int length = VERTICAL ? f.size.y : f.size.x, line = VERTICAL ? gid.x : gid.y, start = int(VERTICAL ? gid.y : gid.x) * RUN;
    int radius = min(p.radius, LARGEST_RADIUS);
    float4 sum = 0;
    for (int k = -radius; k <= radius; ++k) sum += boxed(in, reference, p, line, start + k, length);
    float whole = 1.0f / float(2 * radius + 1);
    for (int at = start; at < min(start + RUN, length); ++at) {
        float4 mean = SHRINKS ? sum / float(min(at + radius, length - 1) - max(at - radius, 0) + 1) : sum * whole;
        if (RESULT == 1) {
            float variance = SHRINKS ? max(mean.y - mean.x * mean.x, 0.0f) : mean.y - mean.x * mean.x, a = variance / (variance + p.epsilon);
            mean = float4(a, mean.x - a * mean.x, 0, 0);
        }
        uint2 to = VERTICAL ? uint2(line, at) : uint2(at, line);
        if (RESULT == 2) mean = float4(mean.x * plane.read(to).x + mean.y, 0, 0, 0);
        if (RESULT == 3 && mean.z > 1e-6f) mean.xy /= mean.z;
        out.write(mean, to);
        sum += boxed(in, reference, p, line, at + radius + 1, length) - boxed(in, reference, p, line, at - radius, length);
    }
}

// Each pixel's brightness, and its coverage for the noise reduction: what the stages with neighbors read.
kernel void cr_luma(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                    constant Frame &f [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    float4 pixel = in.read(uint2(int2(gid) + f.from));
    out.write(pixel.a == 0 ? float4(0) : float4(luminance(straight(pixel)), pixel.a, 0, 0), gid);
}

// MARK: Dehaze's haze color (`dehaze_haze`), the mean of the brightest one percent

// Each thread counts a block of 4 x 4 pixels, and each group of threads its own, before adding to the whole.
kernel void cr_haze_levels(texture2d<float, access::read> in [[texture(0)]], constant Frame &f [[buffer(0)]],
                           device atomic_uint *levels [[buffer(1)]], threadgroup atomic_uint *own [[threadgroup(0)]],
                           uint2 gid [[thread_position_in_grid]], uint member [[thread_index_in_threadgroup]]) {
    gid.y += f.row;
    if (member < 256) atomic_store_explicit(own + member, 0, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // Pixels count by their coverage, in as many steps as the largest whole number leaves room for.
    float steps = min(255.0f, floor(4e9f / (float(f.full.x) * float(f.full.y))));
    for (int i = 0; i < 16; ++i) {
        int2 at = int2(gid) * 4 + int2(i & 3, i >> 2);
        if (at.x >= f.size.x || at.y >= f.size.y) continue;
        float4 pixel = in.read(uint2(at));
        if (pixel.a == 0) continue;
        int level = int(floor(255 * luminance(straight(pixel)) + 0.5f));
        atomic_fetch_add_explicit(own + clamp(level, 0, 255), uint(rint(pixel.a * steps)), memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (member < 256) {
        uint count = atomic_load_explicit(own + member, memory_order_relaxed);
        if (count) atomic_fetch_add_explicit(levels + member, count, memory_order_relaxed);
    }
}
kernel void cr_haze_threshold(device const uint *levels [[buffer(0)]], device float4 *threshold [[buffer(1)]], uint gid [[thread_position_in_grid]]) {
    float total = 0, above = 0;
    for (int i = 0; i < 256; ++i) total += levels[i];
    int at = 255;
    for (int i = 0; i < 255; ++i) {
        if (above + levels[at] >= total * 0.01f) break;
        above += levels[at--];
    }
    threshold[0] = float4(at);
}
// By blocks of 16 x 16 pixels, `across` of them in a row, for `cr_reduce`.
kernel void cr_haze_sums(texture2d<float, access::read> in [[texture(0)]], constant Frame &f [[buffer(0)]],
                         device const float4 *threshold [[buffer(1)]], device float4 *sums [[buffer(2)]], constant int &across [[buffer(3)]],
                         uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    float4 sum = 0;
    for (int i = 0; i < 256; ++i) {
        int2 at = int2(gid) * 16 + int2(i & 15, i >> 4);
        if (at.x >= f.size.x || at.y >= f.size.y) continue;
        float4 pixel = in.read(uint2(at));
        if (pixel.a == 0) continue;
        float3 c = straight(pixel);
        if (floor(255 * luminance(c) + 0.5f) >= threshold[0].x) sum += float4(c, 1) * pixel.a;
    }
    sums[gid.y * across + gid.x] = sum;
}

// MARK: How the colors go along with Texture and Clarity below zero (`ColorFollow`)

// The squares' side; the first of them worked, how many are and how many the picture has.
struct Follow { int2 first, here, all; int scale, pad; };
// `color_follow_sums`.
kernel void cr_follow_sums(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> outA [[texture(1)]],
                           texture2d<float, access::write> outB [[texture(2)]], constant Frame &f [[buffer(0)]], constant Follow &p [[buffer(1)]],
                           uint2 cell [[thread_position_in_grid]]) {
    cell.y += f.row;
    float4 a = 0, b = 0;
    int2 start = (int2(cell) + p.first) * p.scale - f.origin;
    int scale = min(p.scale, 96);
    for (int y = 0; y < scale; ++y) {
        for (int x = 0; x < scale; ++x) {
            int2 at = start + int2(x, y);
            if (any(at < 0) || any(at >= f.size)) continue;
            float4 pixel = in.read(uint2(at));
            if (pixel.a == 0) continue;
            float3 c = straight(pixel);
            float tone = luminance(c), red = c.r - tone, blue = c.b - tone;
            a += pixel.a * float4(1, tone, tone * tone, red);
            b += pixel.a * float4(blue, tone * red, tone * blue, red * red + blue * blue);
        }
    }
    outA.write(a, cell); outB.write(b, cell);
}
// `color_follow_fit`, between its two rounds of box means.
kernel void cr_follow_fit(texture2d<float, access::read> inA [[texture(0)]], texture2d<float, access::read> inB [[texture(1)]],
                          texture2d<float, access::write> outA [[texture(2)]], texture2d<float, access::write> outB [[texture(3)]],
                          uint2 cell [[thread_position_in_grid]]) {
    float4 a = inA.read(cell), b = inB.read(cell);
    if (a.x <= 1e-6f) { outA.write(float4(0), cell); outB.write(float4(0), cell); return; }
    float tone = a.y / a.x, variance = max(0.0f, a.z / a.x - tone * tone);
    float2 mean = float2(a.w, b.x) / a.x, together = b.yz / a.x - tone * mean;
    const float unsure = 0.0015f, faint = 0.0008f;
    float2 slope = clamp((together + unsure * mean / max(tone, 0.05f)) / (variance + unsure), -1.0f, 1.0f);
    float left = b.w / a.x - dot(mean, mean) + dot(slope, slope * variance - 2 * together), ease = faint / (max(0.0f, left) + faint);
    outA.write(float4(slope, ease * slope), cell);
    outB.write(float4(ease * (mean - slope * tone), ease, 0), cell);
}
// `color_follow`, for a pixel at `place` in the picture.
static inline float2 followed(texture2d<float, access::read> termsA, texture2d<float, access::read> termsB, constant Follow &p, int2 place,
                              float tone, float rise, float2 own) {
    float2 at = clamp((float2(place) + 0.5f) / float(p.scale) - 0.5f, 0.0f, float2(p.all - 1)) - float2(p.first);
    int2 low = int2(floor(at)), high = min(low + 1, min(p.all - 1 - p.first, p.here - 1));
    float2 t = at - float2(low);
    uint2 a = uint2(max(low, 0)), d = uint2(max(high, 0)), b = uint2(d.x, a.y), c = uint2(a.x, d.y);
    float4 x = mix(mix(termsA.read(a), termsA.read(b), t.x), mix(termsA.read(c), termsA.read(d), t.x), t.y);
    float4 y = mix(mix(termsB.read(a), termsB.read(b), t.x), mix(termsB.read(c), termsB.read(d), t.x), t.y);
    return rise * x.xy - (y.z * own - x.zw * tone - y.xy);
}

// MARK: Effects (`adjust_camera_raw_effects`)

struct Effects {
    float texture, clarity, dehaze;
    int uses;                       // Which of them: see `MetalCameraRawChain.Effects`.
    float4 glow;                    // Red, green, blue, and how much of it.
    float amount, darkening, midpoint, roundness, feather, highlights;
    int style, pad;
};

// `effects_vignette_mask`.
static inline float vignette_mask(float2 at, float2 size, constant Effects &p) {
    float2 n = at / size * 2.0f - 1.0f;
    float square = max(abs(n.x), abs(n.y)), circle = length(n) / sqrt(2.0f);
    float dist = circle + (square - circle) * (1.0f - p.roundness / 100.0f) * 0.5f;
    float t = unit((dist - p.midpoint / 100.0f * 0.85f) / max(p.feather / 100.0f, 0.05f));
    return t * t * (3.0f - 2.0f * t);
}
// `effects_vignette` and `vignette_gain`.
static float3 vignetted(float3 c, float mask, constant Effects &p) {
    float effect = p.amount / 100.0f * mask;
    if (p.style != 0) {
        c = effect < 0 ? c * (1.0f + effect) : c + (1.0f - c) * effect;
        if (p.style != 1 || mask <= 0) return c;
        float lum = luminance(c);
        return unit3(lum + (c - lum) * (1.0f - 0.75f * mask * abs(p.amount / 100.0f)));
    }
    if (mask <= 0) return c;
    float3 linear = decoded(c);
    if (p.amount < 0) {
        float bright = unit((luminance(c) - 0.45f) / 0.55f);
        linear *= precise::exp(p.darkening * mask * (1.0f - 0.3f * bright) * (1.0f - p.highlights / 100.0f * bright));
    } else {
        float a = p.amount / 100.0f;
        linear += (1.0f - linear) * (precise::pow(a, 0.85f) * precise::pow(mask, 1 + 1.5f * (1 - a)));
    }
    return encoded(linear);
}
// `effects_dehaze`.
static inline float3 dehazed(float3 c, float amount, float4 haze) {
    float3 veil = haze.w > 0 ? haze.xyz / haze.w : float3(1);
    if (amount < 0) {
        float share = 0.3f * precise::pow(-amount, 1.3f);
        return unit3(c * (1 - share) + veil * share);
    }
    float3 against = c / max(veil, 1e-3f);
    float dark = min(1.0f, min(against.r, min(against.g, against.b)));
    return unit3((c - veil) / max(0.5f, 1 - 0.7f * amount * dark) + veil);
}

kernel void cr_effects(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       texture2d<float, access::read> fine [[texture(2)]], texture2d<float, access::read> coarse [[texture(3)]],
                       texture2d<float, access::read> glow [[texture(4)]],
                       texture2d<float, access::read> fineA [[texture(5)]], texture2d<float, access::read> fineB [[texture(6)]],
                       texture2d<float, access::read> coarseA [[texture(7)]], texture2d<float, access::read> coarseB [[texture(8)]],
                       constant Frame &f [[buffer(0)]], constant Effects &p [[buffer(1)]], device const float4 *haze [[buffer(2)]],
                       constant Follow &fineFollow [[buffer(3)]], constant Follow &coarseFollow [[buffer(4)]],
                       uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int2 at = int2(gid) + f.from, place = at + f.origin;
    uint2 beside = uint2(int2(gid) + f.beside);
    float4 pixel = in.read(uint2(at));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float3 c = straight(pixel);
    if (p.uses & 3) {
        float tone = luminance(c), riseFine = 0, riseCoarse = 0;
        if (p.uses & 1) riseFine = fine.read(beside).x - tone;
        if (p.uses & 2) riseCoarse = coarse.read(beside).x - tone;
        float detail = -p.texture * riseFine - p.clarity * riseCoarse;
        if (p.uses & 96) {
            // Below zero the color goes along; the brightness is then what it is set to below, either way.
            float2 own = float2(c.r, c.b) - tone, moved = own;
            float smoothed = tone;
            if (p.uses & 32) { smoothed -= p.texture * riseFine; moved -= p.texture * followed(fineA, fineB, fineFollow, place, tone, riseFine, own); }
            if (p.uses & 64) { smoothed -= p.clarity * riseCoarse; moved -= p.clarity * followed(coarseA, coarseB, coarseFollow, place, tone, riseCoarse, own); }
            c = unit3(float3(smoothed + moved.x, smoothed - (0.2126f * moved.x + 0.0722f * moved.y) / 0.7152f, smoothed + moved.y));
        }
        if (detail != 0) c = with_luminance(c, tone + detail);
    }
    if (p.uses & 4) c = dehazed(c, p.dehaze, haze[0]);
    if (p.uses & 8) c = unit3(c + glow.read(beside).x * p.glow.w * p.glow.rgb);
    if (p.uses & 16) c = vignetted(c, vignette_mask(float2(place) + 0.5f, float2(f.full), p), p);
    out.write(rounded(c, pixel.a, f.most), gid);
}

// MARK: Grain (`adjust_grain`)

struct Grain { float strength, rough, size, detail, step; uint seed, fineSeed, pad; };
static inline uint mix32(uint x) {
    x ^= x >> 16; x *= 0x7feb352dU; x ^= x >> 15; x *= 0x846ca68bU; x ^= x >> 16;
    return x;
}
static inline float lattice(int2 i, uint seed) {
    uint h = mix32(uint(i.x) * 0x9E3779B1U ^ mix32(uint(i.y) * 0x85EBCA77U ^ seed));
    return float(h & 0xFFFFU) / 65535.0f + float(h >> 16) / 65535.0f - 1.0f;
}
static inline float grain_field(float2 at, float scale, uint seed) {
    float2 v = at / scale, cell = floor(v), t = v - cell;
    t = t * t * (3.0f - 2.0f * t);
    int2 i = int2(cell);
    return mix(mix(lattice(i, seed), lattice(i + int2(1, 0), seed), t.x),
               mix(lattice(i + int2(0, 1), seed), lattice(i + int2(1, 1), seed), t.x), t.y) * 1.6f;
}
kernel void cr_grain(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                     constant Frame &f [[buffer(0)]], constant Grain &p [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int2 at = int2(gid) + f.from;
    float4 pixel = in.read(uint2(at));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float2 place = (float2(at + f.origin) + 0.5f) * p.step;
    float smooth = grain_field(place, p.size, p.seed), fine = grain_field(place, p.detail, p.fineSeed);
    float noise = smooth + (fine - smooth) * p.rough;
    float3 c = pixel.rgb / pixel.a;
    float level = min(luminance(c), 1.0f);
    c = unit3(c + noise * p.strength * (0.4f + 2.4f * level * (1.0f - level)));
    out.write(float4(floor(c * (pixel.a * f.most) + 0.5f) / f.most, pixel.a), gid);
}

// MARK: Optics (`adjust_camera_raw_optics`)

struct Optics { float distortion, purple, purpleLow, purpleHigh, green, greenLow, greenHigh, vignette, midpoint, pad; };
// `lens_distort`. What it reads for a part of the picture lies elsewhere in it: see `MetalCameraRawChain.bent`.
kernel void cr_distort(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       constant Frame &f [[buffer(0)]], constant Optics &p [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int2 place = int2(gid) + f.from + f.origin;
    float2 middle = float2(f.full) * 0.5f, d = float2(place) + 0.5f - middle;
    // How far the pixel moves, worked out alone: added to its place first, a float has too few digits left.
    float2 moved = -d * (p.distortion * dot(d, d) / dot(middle, middle));
    float2 whole = floor(moved), t = moved - whole;
    float4 sum = 0;
    for (int i = 0; i < 4; ++i) {
        int2 on = int2(i & 1, i >> 1), from = place + int2(whole) + on;
        if (any(from < 0) || any(from >= f.full)) continue;
        sum += in.read(uint2(clamp(from - f.origin, int2(0), f.size - 1))) * ((on.x ? t.x : 1 - t.x) * (on.y ? t.y : 1 - t.y));
    }
    out.write(floor(sum * f.most + 0.5f) / f.most, gid);
}
// `optics_chromatic`.
kernel void cr_chromatic(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                         constant Frame &f [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int2 at = int2(gid) + f.from;
    float4 pixel = in.read(uint2(at));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float2 middle = float2(f.full) * 0.5f, d = float2(at + f.origin) + 0.5f - middle;
    float shift = 0.45f * (dot(d, d) / dot(middle, middle)) * 2.5f;
    // lround(x ± shift), halves away from zero: to the left for one still inside the picture, to the right for the other.
    int whole = at.x + f.origin.x;
    int left = whole - int(ceil(shift - 0.5f)), right = whole + int(floor(shift + 0.5f));
    if (float(whole) - shift < 0) left = -1;
    left = clamp(left, 0, f.full.x - 1) - f.origin.x; right = clamp(right, 0, f.full.x - 1) - f.origin.x;
    float4 red = in.read(uint2(clamp(left, 0, f.size.x - 1), at.y)), blue = in.read(uint2(clamp(right, 0, f.size.x - 1), at.y));
    float least = 1 / f.most;
    float3 c = float3(min(1.0f, red.r / max(red.a, least)), min(1.0f, pixel.g / pixel.a), min(1.0f, blue.b / max(blue.a, least)));
    out.write(rounded(c, pixel.a, f.most), gid);
}

// `hue_in_range`. A color whose hue is right on a range's end belongs to it here, a float landing a hair either side. In the C
// code the last digit of a double decides, so that for a few colors the two differ.
static inline bool between(float hue, float low, float high) {
    low -= 1e-4f; high += 1e-4f;
    return low <= high ? hue >= low && hue <= high : hue >= low || hue <= high;
}
// `optics_defringe` and `optics_vignette_correct`.
kernel void cr_fringes(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       constant Frame &f [[buffer(0)]], constant Optics &p [[buffer(1)]], device const uchar *exposure [[buffer(2)]],
                       uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int2 at = int2(gid) + f.from;
    float4 pixel = in.read(uint2(at));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float3 c = straight(pixel);
    float top = max(c.r, max(c.g, c.b)), chroma = top - min(c.r, min(c.g, c.b));
    if ((p.purple > 0 || p.green > 0) && chroma >= 1e-6f) {
        float hue = top == c.r ? fmod((c.g - c.b) / chroma, 6.0f) : top == c.g ? (c.b - c.r) / chroma + 2 : (c.r - c.g) / chroma + 4;
        hue *= 60;
        if (hue < 0) hue += 360;
        float reduce = 0;
        if (p.purple > 0 && between(hue, p.purpleLow, p.purpleHigh)) reduce = max(reduce, p.purple / 100);
        if (p.green > 0 && between(hue, p.greenLow, p.greenHigh)) reduce = max(reduce, p.green / 100);
        if (reduce > 0) {
            float lum = luminance(c);
            c = unit3(lum + (c - lum) * (1 - reduce * (chroma / top)));
        }
    }
    if (p.vignette != 0) {
        float2 middle = float2(f.full) * 0.5f, d = float2(at + f.origin) + 0.5f - middle;
        float away = length(d) / length(middle) * (1 + (50 - p.midpoint) / 100);
        float stops = sign(p.vignette) * precise::pow(abs(p.vignette) / 100, 1.15f) * 1.98f * precise::pow(away, 4.3f);
        float position = clamp((stops + 5) / 0.5f, 0.0f, 20.0f);
        int index = min(int(position), 19);
        int3 cell; float3 t;
        measured_spot(c, cell, t);
        float3 a = measured(exposure + index * ENTRIES, cell, t), b = measured(exposure + (index + 1) * ENTRIES, cell, t);
        c = unit3(a + (b - a) * (position - index));
    }
    out.write(rounded(c, pixel.a, f.most), gid);
}

// MARK: Noise reduction (`adjust_camera_raw_detail`)

// `noise_sigma`, Immerkær's estimate: how far each pixel strays from what its eight neighbors predict, by blocks of 16 x 16.
kernel void cr_noise_sums(texture2d<float, access::read> luma [[texture(0)]], constant Frame &f [[buffer(0)]],
                          device float4 *sums [[buffer(1)]], constant int &across [[buffer(2)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    float sum = 0, count = 0;
    for (int i = 0; i < 256; ++i) {
        int2 at = int2(gid) * 16 + int2(i & 15, i >> 4);
        if (any(at < 1) || any(at + 1 >= f.size)) continue;
        uint2 q = uint2(at);
        float2 middle = luma.read(q).xy;
        if (middle.y < 0.5f) continue;
        float corners = luma.read(q - 1).x + luma.read(uint2(q.x + 1, q.y - 1)).x + luma.read(uint2(q.x - 1, q.y + 1)).x + luma.read(q + 1).x;
        float sides = luma.read(uint2(q.x, q.y - 1)).x + luma.read(uint2(q.x - 1, q.y)).x + luma.read(uint2(q.x + 1, q.y)).x + luma.read(uint2(q.x, q.y + 1)).x;
        sum += abs(corners - 2 * sides + 4 * middle.x); count += 1;
    }
    sums[gid.y * across + gid.x] = float4(sum, count, 0, 0);
}

// Noise Reduction's reach and strength: `smoothing` and `allowance` go with the noise measured.
struct Noise { int search, patch; float smoothing, allowance, contrast, area; };
#define TILE 16
#define MARGIN 9
#define SPAN (TILE + 2 * MARGIN)
#define WIDE (SPAN + 2)
#define PATCHED (TILE + 4)
// `nonlocal_means`, as MetalNonlocalMeans works it, a block of pixels to a group of threads, but four offsets of a row at
// once: a quarter of the waits, and the brightness read four at a time. `noise` holds the noise's sum and count.
kernel void cr_nonlocal(texture2d<float, access::read> source [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                        constant Frame &f [[buffer(0)]], constant Noise &p [[buffer(1)]], device const float4 *noise [[buffer(2)]],
                        uint2 local [[thread_position_in_threadgroup]], uint2 group [[threadgroup_position_in_grid]]) {
    threadgroup float block[SPAN * WIDE];
    threadgroup half cover[SPAN * WIDE];
    threadgroup float4 difference[PATCHED * PATCHED];
    threadgroup float4 across[PATCHED * TILE];
    float sigma = max(0.5f / 255.0f, noise[0].y > 0 ? sqrt(M_PI_F / 2) * noise[0].x / (6.0f * noise[0].y) : 0.0f);
    float h = sigma * p.smoothing, inverse = 1 / (h * h), least = 2 * (sigma * p.allowance) * (sigma * p.allowance);
    int member = local.y * TILE + local.x;
    int2 first = int2(group) * TILE + int2(0, f.row), corner = first - MARGIN;
    for (int i = member; i < SPAN * WIDE; i += TILE * TILE) {
        float2 v = source.read(uint2(clamp(corner + int2(i % WIDE, i / WIDE), int2(0), f.size - 1))).xy;
        block[i] = v.x; cover[i] = half(v.y);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    int2 pixel = first + int2(local);
    int patch = min(p.patch, 2), search = min(p.search, 7), reach = patch * 2 + 1, size = TILE + 2 * patch, start = MARGIN - patch;
    int home = (int(local.y) + MARGIN) * WIDE + int(local.x) + MARGIN;
    float total = 0, weights = 0, strongest = 0, share = 1 / p.area;
    for (int dy = -search; dy <= search; ++dy) {
        for (int dx = -search; dx <= search; dx += 4) {
            for (int i = member; i < size * size; i += TILE * TILE) {
                int at = (start + i / size) * WIDE + start + i % size;
                float4 d = block[at] - float4(*(threadgroup const packed_float4 *)(block + at + dy * WIDE + dx));
                difference[i] = d * d;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            for (int i = member; i < size * TILE; i += TILE * TILE) {
                int at = i / TILE * size + i % TILE;
                float4 sum = difference[at] + difference[at + 1] + difference[at + 2];
                if (reach > 3) sum += difference[at + 3] + difference[at + 4];
                across[i] = sum;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            float4 distance = across[member] + across[member + TILE] + across[member + 2 * TILE];
            if (reach > 3) distance += across[member + 3 * TILE] + across[member + 4 * TILE];
            float4 scaled = max(distance * share - least, 0.0f) * inverse;
            int4 offset = dx + int4(0, 1, 2, 3);
            bool4 counts = scaled < 6 && offset <= search && !(offset == 0 && dy == 0);
            if (any(counts)) {
                int at = home + dy * WIDE + dx;
                float4 weight = select(float4(0), exp(-scaled), counts) * float4(half4(*(threadgroup const packed_half4 *)(cover + at)));
                total += dot(weight, float4(*(threadgroup const packed_float4 *)(block + at)));
                weights += weight.x + weight.y + weight.z + weight.w;
                strongest = max(strongest, max(max(weight.x, weight.y), max(weight.z, weight.w)));
            }
        }
    }
    // Every thread has helped with every offset; only those on the picture write.
    if (any(pixel >= f.size)) return;
    float own = strongest > 0 ? strongest : 1;
    out.write(float4((total + own * block[home]) / (weights + own), 0, 0, 0), uint2(pixel));
}
kernel void cr_noise_apply(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                           texture2d<float, access::read> smooth [[texture(2)]], texture2d<float, access::read> local [[texture(3)]],
                           constant Frame &f [[buffer(0)]], constant Noise &p [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    uint2 beside = uint2(int2(gid) + f.beside);
    float4 pixel = in.read(uint2(int2(gid) + f.from));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float target = smooth.read(beside).x;
    if (p.contrast != 0) target += p.contrast * 0.5f * (target - local.read(beside).x);
    out.write(rounded(with_luminance(straight(pixel), target), pixel.a, f.most), gid);
}

// Color noise: the red and blue differences from the brightness, and coverage, for the blur.
kernel void cr_color_planes(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                            constant Frame &f [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    float4 pixel = in.read(uint2(int2(gid) + f.from));
    float3 c = pixel.a == 0 ? float3(0) : straight(pixel);
    float lum = luminance(c);
    out.write(float4((c.r - lum) * pixel.a, (c.b - lum) * pixel.a, pixel.a, 0), gid);
}
struct ColorNoise { float strength, preserve; int reach, pad; int2 size; };   // `size`: how much of `blur` holds pixels.
kernel void cr_color_noise(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                           texture2d<float, access::read> blur [[texture(2)]],
                           constant Frame &f [[buffer(0)]], constant ColorNoise &p [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    float4 pixel = in.read(uint2(int2(gid) + f.from));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    int2 at = int2(gid) + f.beside, low = max(at - p.reach, 0), high = min(at + p.reach, p.size - 1);
    float2 dx = abs(blur.read(uint2(high.x, at.y)).xy - blur.read(uint2(low.x, at.y)).xy);
    float2 dy = abs(blur.read(uint2(at.x, high.y)).xy - blur.read(uint2(at.x, low.y)).xy);
    float local = p.strength * (1.0f - p.preserve * min(1.0f, (dx.x + dx.y + dy.x + dy.y) * 3.0f));
    float3 c = straight(pixel);
    float lum = luminance(c);
    float2 own = float2(c.r, c.b) - lum, kept = own + (blur.read(uint2(at)).xy - own) * local;
    c.r = lum + kept.x; c.b = lum + kept.y;
    c.g = (lum - 0.2126f * c.r - 0.0722f * c.b) / 0.7152f;
    out.write(rounded(unit3(c), pixel.a, f.most), gid);
}

// MARK: Sharpening and its Masking (`sharpen_mask`)

// Slopes of the gently blurred brightness, and how far they agree around a pixel. The planes before the last are `pad` rows
// taller above and below than what they are read from, as the C code goes on past the picture's top and bottom. `size` is
// what the plane read holds, `whole` the brightness's.
struct Edges { int2 size, whole; int reach, pad; float perPixel, limit; float weights[17]; };
constant float SLOPES = 4096;   // The products of slopes are tiny: as they are, half floats would have too few digits for them.
// Coverage as the C code takes it, in 255ths: the upper eight bits of sixteen.
static inline float covered(texture2d<float, access::read> state, int2 at) { return floor(state.read(uint2(at)).a * 65535.0f / 256.0f + 0.002f) / 255; }
// `blur_row`, along rows or columns. CLEAR: some pixels are clear or partly so, and each counts by its coverage.
kernel void cr_gauss(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                     texture2d<float, access::read> state [[texture(2)]], constant Frame &f [[buffer(0)]], constant Edges &p [[buffer(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    int reach = min(p.reach, 16), length = VERTICAL ? p.size.y : p.size.x, place = VERTICAL ? int(gid.y) - p.pad : int(gid.x);
    float4 sum = 0;
    for (int k = -reach; k <= reach; ++k) {
        int from = clamp(place + k, 0, length - 1);
        int2 there = VERTICAL ? int2(gid.x, from) : int2(from, gid.y);
        float4 value = in.read(uint2(there));
        // The first pass begins the sums of brightness by coverage and of coverage.
        if (CLEAR && VERTICAL && !TO_MASK) { float part = covered(state, there + f.beside); value = float4(value.x * part, part, 0, 0); }
        sum += p.weights[abs(k)] * value;
    }
    // Below zero where there is nothing in reach.
    if (CLEAR && !VERTICAL && p.perPixel > 0) sum.x = sum.y > 0 ? sum.x / sum.y : -1;
    if (TO_MASK) {
        if (CLEAR) sum *= sum.w > 0 ? 1 / sum.w : 0;
        sum /= SLOPES;
        float middle = (sum.x + sum.z) / 2, off = (sum.x - sum.z) / 2, spread = sqrt(off * off + sum.y * sum.y);
        float edge = max(0.0f, sqrt(max(0.0f, middle + spread)) - 0.7f * sqrt(max(0.0f, middle - spread))), cube = edge * edge * edge;
        sum = cube / (cube + p.limit);
    }
    out.write(sum, gid);
}
kernel void cr_slopes(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                      texture2d<float, access::read> state [[texture(2)]], constant Frame &f [[buffer(0)]], constant Edges &p [[buffer(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    // One row of `in` above and below what is written.
    uint x = gid.x, y = gid.y + 1, last = p.size.x - 1;
    float right = in.read(uint2(min(x + 1, last), y)).x, left = in.read(uint2(x > 0 ? x - 1 : 0, y)).x;
    float below = in.read(uint2(x, y + 1)).x, above = in.read(uint2(x, y - 1)).x, part = 1;
    if (CLEAR) {
        float here = in.read(uint2(x, y)).x;
        right = right < 0 ? here : right; left = left < 0 ? here : left; below = below < 0 ? here : below; above = above < 0 ? here : above;
        part = covered(state, int2(x, clamp(int(gid.y) - p.pad, 0, p.whole.y - 1)) + f.beside);
    }
    float dx = (right - left) * p.perPixel, dy = (below - above) * p.perPixel;
    out.write(float4(float3(dx * dx, dx * dy, dy * dy) * (SLOPES * part), part), gid);
}

struct Sharpen { float strength; int masked; };
kernel void cr_sharpen(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       texture2d<float, access::read> luma [[texture(2)]], texture2d<float, access::read> blur [[texture(3)]],
                       texture2d<float, access::read> mask [[texture(4)]],
                       constant Frame &f [[buffer(0)]], constant Sharpen &p [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    uint2 beside = uint2(int2(gid) + f.beside);
    float4 pixel = in.read(uint2(int2(gid) + f.from));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float center = luma.read(beside).x, share = p.masked ? mask.read(beside).x : 1;
    float sharpened = unit(center + (center - blur.read(beside).x) * p.strength * share);
    out.write(rounded(with_luminance(straight(pixel), sharpened), pixel.a, f.most), gid);
}

// MARK: Over the finished picture

// `PixelAdjust.blend`: as much of the grade as is selected, and the photo as it was for the rest. The planes cover the whole picture.
kernel void cr_chosen(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                      texture2d<float, access::read> mask [[texture(2)]], texture2d<float, access::read> original [[texture(3)]],
                      constant Frame &f [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    uint2 beside = uint2(int2(gid) + f.beside);
    out.write(mix(original.read(beside), in.read(uint2(int2(gid) + f.from)), mask.read(beside).x), gid);
}
// `adjust_camera_raw_clip_overlay` and its `paint_clipped`. `shows`: the shadows, the highlights.
static inline float3 clip_painted(float3 c, float3 paint) { return c * 0.35f + paint * 0.65f; }
kernel void cr_clipped(texture2d<float, access::read> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]],
                       constant Frame &f [[buffer(0)]], constant int2 &shows [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    gid.y += f.row;
    float4 pixel = in.read(uint2(int2(gid) + f.from));
    if (pixel.a == 0) { out.write(pixel, gid); return; }
    float3 c = straight(pixel);
    if (shows.x && any(c <= 0.5f / 255.0f)) c = clip_painted(c, float3(0, 0, 1));
    if (shows.y && any(c >= 254.5f / 255.0f)) c = clip_painted(c, float3(1, 0, 0));
    out.write(rounded(c, pixel.a, f.most), gid);
}
"""
}
