#include "AdjustPixels.h"
#include "LensPixels.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// Runs `body` over `count` items split into a few runs per core, each a (start, end) range, all at once.
static void in_bands(size_t count, void (^body)(size_t start, size_t end)) {
    size_t bands = count < 64 ? 1 : 32, size = (count + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        size_t start = band * size, end = start + size < count ? start + size : count;
        if (start < end) body(start, end);
    });
}

void adjust_gradient_map(uint8_t *rgba, size_t width, size_t height, size_t stride, const uint8_t *table) {
    for (size_t y = 0; y < height; y++) {
        uint8_t *p = rgba + y * stride;
        for (size_t x = 0; x < width; x++, p += 4) {
            unsigned a = p[3];
            if (a == 0) continue;
            unsigned r = p[0], g = p[1], b = p[2];
            if (a < 255) {
                r = (r * 255u + a / 2) / a;
                g = (g * 255u + a / 2) / a;
                b = (b * 255u + a / 2) / a;
                if (r > 255) r = 255;
                if (g > 255) g = 255;
                if (b > 255) b = 255;
            }
            unsigned level = (2126u * r + 7152u * g + 722u * b + 5000u) / 10000u;
            const uint8_t *color = table + (level > 255 ? 255 : level) * 3;
            p[0] = (uint8_t)((color[0] * a + 127u) / 255u);
            p[1] = (uint8_t)((color[1] * a + 127u) / 255u);
            p[2] = (uint8_t)((color[2] * a + 127u) / 255u);
        }
    }
}

static inline uint32_t mix32(uint32_t x) {
    x ^= x >> 16;
    x *= 0x7feb352dU;
    x ^= x >> 15;
    x *= 0x846ca68bU;
    x ^= x >> 16;
    return x;
}

// A value in −1…1 for an integer lattice point, fixed by the point and the seed. Two uniform halves
// summed give a triangular spread, closer to film grain than flat noise.
static inline float lattice(int64_t ix, int64_t iy, uint32_t seed) {
    uint32_t h = mix32((uint32_t)ix * 0x9E3779B1U ^ mix32((uint32_t)iy * 0x85EBCA77U ^ seed));
    return (float)(h & 0xFFFFU) / 65535.0f + (float)(h >> 16) / 65535.0f - 1.0f;
}

// Smooth seeded noise whose features follow `scale` document pixels. Keeping both the broad and
// detailed patterns relative to the requested grain size makes Size remain visible at any Roughness.
static inline float grain_field(double u, double v, double scale, uint32_t seed) {
    double cellX = floor(u / scale), cellY = floor(v / scale);
    float tx = (float)(u / scale - cellX), ty = (float)(v / scale - cellY);
    tx = tx * tx * (3.0f - 2.0f * tx);
    ty = ty * ty * (3.0f - 2.0f * ty);
    int64_t ix = (int64_t)cellX, iy = (int64_t)cellY;
    float n00 = lattice(ix, iy, seed), n10 = lattice(ix + 1, iy, seed);
    float n01 = lattice(ix, iy + 1, seed), n11 = lattice(ix + 1, iy + 1, seed);
    float top = n00 + (n10 - n00) * tx, bottom = n01 + (n11 - n01) * tx;
    // Blending neighboring lattice values narrows the spread; restore approximately its original range.
    return (top + (bottom - top) * ty) * 1.6f;
}

static inline float clamp255(float value) { return value < 0 ? 0 : value > 255 ? 255 : value; }

void rgba_clamp_premultiplied(uint8_t *rgba, size_t count) {
    for (size_t i = 0; i < count; i++, rgba += 4) {
        uint8_t a = rgba[3];
        if (rgba[0] > a) rgba[0] = a;
        if (rgba[1] > a) rgba[1] = a;
        if (rgba[2] > a) rgba[2] = a;
    }
}

/// Which of the six ranges a color's primary and secondary fall in, and how much of each it holds.
/// A color is min(r,g,b) of gray, plus (mid-min) of the secondary between its two brightest channels,
/// plus (max-mid) of the primary of its brightest — so the weights below are exactly Photoshop's.
void adjust_black_white(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *weights,
                        int tint, double tintHue, double tintSaturation) {
    for (size_t y = 0; y < height; ++y) {
        uint8_t *row = rgba + y * stride;
        for (size_t x = 0; x < width; ++x) {
            uint8_t *p = row + x * 4;
            float alpha = p[3];
            if (!alpha) continue;
            float r = p[0] * 255.0f / alpha, g = p[1] * 255.0f / alpha, b = p[2] * 255.0f / alpha;
            r = fminf(255.0f, r) / 255.0f; g = fminf(255.0f, g) / 255.0f; b = fminf(255.0f, b) / 255.0f;
            float mx = fmaxf(r, fmaxf(g, b)), mn = fminf(r, fminf(g, b));
            float md = r + g + b - mx - mn;
            // weights: 0 red, 1 yellow, 2 green, 3 cyan, 4 blue, 5 magenta
            int primary, secondary;
            if (mx == r)      { primary = 0; secondary = (g >= b) ? 1 : 5; }
            else if (mx == g) { primary = 2; secondary = (r >= b) ? 1 : 3; }
            else              { primary = 4; secondary = (g >= r) ? 3 : 5; }
            float gray = mn + (md - mn) * weights[secondary] + (mx - md) * weights[primary];
            gray = fminf(1.0f, fmaxf(0.0f, gray));
            float outR = gray, outG = gray, outB = gray;
            if (tint && tintSaturation > 0) {
                // The gray becomes the lightness of a color at the chosen hue.
                double c = (1.0 - fabs(2.0 * gray - 1.0)) * tintSaturation;
                double hp = fmod(tintHue, 360.0) / 60.0;
                double xx = c * (1.0 - fabs(fmod(hp, 2.0) - 1.0));
                double r1 = 0, g1 = 0, b1 = 0;
                if (hp < 1)      { r1 = c; g1 = xx; }
                else if (hp < 2) { r1 = xx; g1 = c; }
                else if (hp < 3) { g1 = c; b1 = xx; }
                else if (hp < 4) { g1 = xx; b1 = c; }
                else if (hp < 5) { r1 = xx; b1 = c; }
                else             { r1 = c; b1 = xx; }
                double m = gray - c / 2.0;
                outR = (float)fmin(1.0, fmax(0.0, r1 + m));
                outG = (float)fmin(1.0, fmax(0.0, g1 + m));
                outB = (float)fmin(1.0, fmax(0.0, b1 + m));
            }
            p[0] = (uint8_t)fminf(alpha, fmaxf(0.0f, roundf(outR * alpha)));
            p[1] = (uint8_t)fminf(alpha, fmaxf(0.0f, roundf(outG * alpha)));
            p[2] = (uint8_t)fminf(alpha, fmaxf(0.0f, roundf(outB * alpha)));
        }
    }
}

/// How much a tone belongs to the shadows, midtones and highlights: three overlapping curves that sum
/// to about one across the range, so a shift fades in and out rather than banding at a threshold.
static void tonal_weights(float v, float *shadow, float *mid, float *highlight) {
    const float a = 0.25f, b = 0.333f, scale = 0.7f;
    float s = (v - b) / -a + 0.5f;
    float h = (v + b - 1.0f) / a + 0.5f;
    s = fminf(1.0f, fmaxf(0.0f, s));
    h = fminf(1.0f, fmaxf(0.0f, h));
    float m1 = fminf(1.0f, fmaxf(0.0f, (v - b) / a + 0.5f));
    float m2 = fminf(1.0f, fmaxf(0.0f, (v + b - 1.0f) / -a + 0.5f));
    *shadow = s * scale;
    *mid = m1 * m2 * scale;
    *highlight = h * scale;
}

void adjust_color_balance(uint8_t *rgba, size_t width, size_t height, size_t stride, const float *shadows,
                          const float *midtones, const float *highlights, int preserveLuminosity) {
    for (size_t y = 0; y < height; ++y) {
        uint8_t *row = rgba + y * stride;
        for (size_t x = 0; x < width; ++x) {
            uint8_t *p = row + x * 4;
            float alpha = p[3];
            if (!alpha) continue;
            float c[3];
            for (int i = 0; i < 3; ++i) c[i] = fminf(255.0f, p[i] * 255.0f / alpha) / 255.0f;
            float before = 0.299f * c[0] + 0.587f * c[1] + 0.114f * c[2];
            for (int i = 0; i < 3; ++i) {
                float s, m, h;
                tonal_weights(c[i], &s, &m, &h);
                c[i] += shadows[i] * s + midtones[i] * m + highlights[i] * h;
                c[i] = fminf(1.0f, fmaxf(0.0f, c[i]));
            }
            if (preserveLuminosity) {
                float after = 0.299f * c[0] + 0.587f * c[1] + 0.114f * c[2];
                if (after > 0.0001f) {
                    float ratio = before / after;
                    for (int i = 0; i < 3; ++i) c[i] = fminf(1.0f, fmaxf(0.0f, c[i] * ratio));
                }
            }
            for (int i = 0; i < 3; ++i) p[i] = (uint8_t)fminf(alpha, fmaxf(0.0f, roundf(c[i] * alpha)));
        }
    }
}

static double camera_clamp(double value) {
    if (value < 0) return 0;
    if (value > 1) return 1;
    return value;
}

static double srgb_decode(double encoded) {
    return encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4);
}

static double srgb_encode(double linear) {
    if (linear <= 0) return 0;
    if (linear >= 1) return 1;
    return linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1.0 / 2.4) - 0.055;
}

// The 8-bit level that light encodes to, `round(srgb_encode(linear) * 255)`, without its power: the light each level begins
// at, found once from that very expression, and a first guess for every 1/4096 of it.
typedef struct { double from[257]; uint8_t guess[4097]; } EncodeLevels;
static const EncodeLevels *encode_levels(void) {
    static EncodeLevels levels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        levels.from[256] = INFINITY;
        for (int level = 1; level < 256; ++level) {
            double below = 0, from = 1;
            for (double middle = 0.5; middle > below && middle < from; middle = below + (from - below) / 2) {
                if (round(srgb_encode(middle) * 255) >= level) from = middle; else below = middle;
            }
            levels.from[level] = from;
        }
        for (int i = 0, level = 0; i <= 4096; ++i) {
            while (levels.from[level + 1] <= i / 4096.0) ++level;
            levels.guess[i] = (uint8_t)level;
        }
    });
    return &levels;
}
static inline uint8_t encoded_level(const EncodeLevels *levels, double linear) {
    if (!(linear > 0)) return 0;
    if (linear >= 1) return 255;
    int level = levels->guess[(int)(linear * 4096)];
    while (linear >= levels->from[level + 1]) ++level;
    return (uint8_t)level;
}
uint8_t camera_raw_encoded_level(double linear) { return encoded_level(encode_levels(), linear); }

static double rec709(double r, double g, double b) {
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

// Moves r, g, b so their Rec. 709 luminance becomes `target`, keeping the hue. Pure black cannot
// be scaled, so a lift paints neutral light of that luminance.
static void scale_luminance(double *r, double *g, double *b, double target) {
    target = camera_clamp(target);
    double y = rec709(*r, *g, *b);
    if (fabs(target - y) < 1e-8) return;
    if (y < 1e-8) {
        if (target > y) *r = *g = *b = target;
        return;
    }
    double scale = target / y;
    *r = camera_clamp(*r * scale);
    *g = camera_clamp(*g * scale);
    *b = camera_clamp(*b * scale);
}

// The level (0…255) a measured table's `i`th entry stands for, `step` levels apart. Photoshop was given 8-bit colors to
// measure, so it is a whole one: 128, not the 127.5 halfway.
static inline double table_level(int i, double step) { return (int)(i * step + 0.5); }

// Where an sRGB color (0…1) lies in a measured table: the first of its eight nearest entries, and how far on toward the
// others. They are taken for the levels they were measured at: taken for evenly spaced ones, each table would pull the
// grays round the middle together by up to half a level, and a run of them by several.
typedef struct { size_t at; double f[3]; } TableSpot;

static TableSpot table_spot(int size, const double in[3]) {
    double step = 255.0 / (size - 1);
    TableSpot spot = {0};
    for (int c = 0; c < 3; ++c) {
        double x = camera_clamp(in[c]) * (size - 1), level = x * step;
        int at = x >= size - 1 ? size - 2 : (int)x;
        if (level < table_level(at, step)) --at;
        else if (at < size - 2 && level >= table_level(at + 1, step)) ++at;
        double low = table_level(at, step);
        spot.at = spot.at * size + at;
        spot.f[c] = (level - low) / (table_level(at + 1, step) - low);
    }
    spot.at *= 3;
    return spot;
}

// The table's color there, along blue, then green, then red.
static void table_lookup(const uint8_t *table, int size, TableSpot spot, double out[3]) {
    const uint8_t *p = table + spot.at, *q = p + (size_t)size * size * 3;
    size_t row = (size_t)size * 3;
    for (int c = 0; c < 3; ++c, ++p, ++q) {
        double a = p[0] + (p[3] - p[0]) * spot.f[2], b = p[row] + (p[row + 3] - p[row]) * spot.f[2];
        double d = q[0] + (q[3] - q[0]) * spot.f[2], e = q[row] + (q[row + 3] - q[row]) * spot.f[2];
        a += (b - a) * spot.f[1];
        d += (e - d) * spot.f[1];
        out[c] = (a + (d - a) * spot.f[0]) / 255.0;
    }
}

void camera_raw_compose(float *out, int grid, const CameraRawStage *stages, int count, int size) {
    in_bands((size_t)grid, ^(size_t first, size_t last) { for (int r = (int)first; r < (int)last; ++r) {
        for (int g = 0; g < grid; ++g) {
            for (int b = 0; b < grid; ++b) {
                double color[3] = {(double)r / (grid - 1), (double)g / (grid - 1), (double)b / (grid - 1)};
                for (int s = 0; s < count; ++s) camera_raw_stage_color(&stages[s], size, color);
                float *o = out + (((size_t)r * grid + g) * grid + b) * 3;
                o[0] = (float)color[0];
                o[1] = (float)color[1];
                o[2] = (float)color[2];
            }
        }
    } });
}

void camera_raw_compose_onto(float *table, int grid, const CameraRawStage *stages, int count, int size) {
    if (count <= 0) return;
    size_t entries = (size_t)grid * grid * grid;
    in_bands(entries, ^(size_t first, size_t last) {
        for (size_t i = first; i < last; ++i) {
            double color[3] = {table[i * 3], table[i * 3 + 1], table[i * 3 + 2]};
            for (int s = 0; s < count; ++s) camera_raw_stage_color(&stages[s], size, color);
            table[i * 3] = (float)color[0];
            table[i * 3 + 1] = (float)color[1];
            table[i * 3 + 2] = (float)color[2];
        }
    });
}

void camera_raw_stage_color(const CameraRawStage *stage, int size, double *rgb) {
    double next[3] = {0, 0, 0};
    TableSpot spot = table_spot(size, rgb);
    for (int t = 0; t < 8; ++t) {
        double w = stage->weight[t];
        if (w == 0) continue;
        double looked[3];
        if (stage->table[t]) table_lookup(stage->table[t], size, spot, looked);
        else memcpy(looked, rgb, sizeof looked);
        for (int c = 0; c < 3; ++c) next[c] += w * looked[c];
    }
    for (int c = 0; c < 3; ++c) rgb[c] = camera_clamp(next[c]);
}

// A composed table's color for an sRGB color, between its eight nearest entries.
static void composed_lookup(const float *table, int grid, double *r, double *g, double *b) {
    double in[3] = {*r, *g, *b}, f[3], out[3] = {0, 0, 0};
    int i[3];
    for (int c = 0; c < 3; ++c) {
        double x = camera_clamp(in[c]) * (grid - 1);
        i[c] = x >= grid - 1 ? grid - 2 : (int)x;
        f[c] = x - i[c];
    }
    for (int corner = 0; corner < 8; ++corner) {
        int dr = corner >> 2, dg = (corner >> 1) & 1, db = corner & 1;
        double w = (dr ? f[0] : 1 - f[0]) * (dg ? f[1] : 1 - f[1]) * (db ? f[2] : 1 - f[2]);
        if (w == 0) continue;
        const float *p = table + (((size_t)(i[0] + dr) * grid + (i[1] + dg)) * grid + (i[2] + db)) * 3;
        out[0] += w * p[0];
        out[1] += w * p[1];
        out[2] += w * p[2];
    }
    *r = camera_clamp(out[0]);
    *g = camera_clamp(out[1]);
    *b = camera_clamp(out[2]);
}

static void write_premultiplied(uint8_t *p, double r, double g, double b, double alpha) {
    p[0] = (uint8_t)fmin(alpha, fmax(0.0, round(r * alpha)));
    p[1] = (uint8_t)fmin(alpha, fmax(0.0, round(g * alpha)));
    p[2] = (uint8_t)fmin(alpha, fmax(0.0, round(b * alpha)));
}

void camera_raw_scope(const uint8_t *rgba, size_t width, size_t height, size_t stride, int step, double *bins, double *scope,
                      int side) {
    enum { bands = 16 };
    size_t binCount = 256 * 3, scopeCount = (size_t)side * side;
    double *parts = calloc(bands * (binCount + scopeCount), sizeof(double));
    if (!parts) return;
    size_t rows = (height + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        double *histogram = parts + band * (binCount + scopeCount), *plot = histogram + binCount;
        size_t end = (band + 1) * rows < height ? (band + 1) * rows : height;
        for (size_t y = band * rows; y < end; y += step) {
            const uint8_t *row = rgba + y * stride;
            for (size_t x = 0; x < width; x += step) {
                const uint8_t *p = row + x * 4;
                double alpha = p[3];
                if (!alpha) continue;
                double red = fmin(1.0, p[0] / alpha), green = fmin(1.0, p[1] / alpha), blue = fmin(1.0, p[2] / alpha);
                double w = alpha / 255.0;
                histogram[(int)lround(red * 255)] += w;
                histogram[256 + (int)lround(green * 255)] += w;
                histogram[512 + (int)lround(blue * 255)] += w;
                double top = fmax(red, fmax(green, blue)), bottom = fmin(red, fmin(green, blue)), chroma = top - bottom;
                if (chroma <= 1e-4 || top <= 1e-4) continue;
                double hue = top == red ? (green - blue) / chroma : top == green ? 2 + (blue - red) / chroma : 4 + (red - green) / chroma;
                hue /= 6;
                if (hue < 0) hue += 1;
                double angle = hue * 2 * M_PI, saturation = chroma / top;
                int column = (int)((0.5 + cos(angle) * saturation * 0.48) * side), line = (int)((0.5 + sin(angle) * saturation * 0.48) * side);
                column = column < 0 ? 0 : column >= side ? side - 1 : column;
                line = line < 0 ? 0 : line >= side ? side - 1 : line;
                plot[line * side + column] += w;
            }
        }
    });
    for (int band = 0; band < bands; ++band) {
        const double *histogram = parts + band * (binCount + scopeCount);
        for (size_t i = 0; i < binCount; ++i) bins[i] += histogram[i];
        for (size_t i = 0; i < scopeCount; ++i) scope[i] += histogram[binCount + i];
    }
    free(parts);
}

int camera_raw_lookup_is_valid(const float *table, int grid) {
    if (!table || grid != 33) return 0;
    size_t count = (size_t)grid * grid * grid * 3;
    for (size_t i = 0; i < count; ++i) {
        if (!isfinite(table[i]) || table[i] < 0 || table[i] > 1) return 0;
    }
    return 1;
}

void camera_raw_repair_lookup(uint8_t *result, const uint8_t *source, const uint8_t *uncertain,
                               size_t width, size_t height, size_t stride, const float *table, int grid) {
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        for (size_t x = 0; x < width; ++x) {
            if (!uncertain[y * width + x]) continue;
            const uint8_t *p = source + y * stride + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            double r = fmin(255.0, p[0] * 255.0 / alpha) / 255.0;
            double g = fmin(255.0, p[1] * 255.0 / alpha) / 255.0;
            double b = fmin(255.0, p[2] * 255.0 / alpha) / 255.0;
            composed_lookup(table, grid, &r, &g, &b);
            write_premultiplied(result + y * stride + x * 4, r, g, b, alpha);
        }
    } });
}

static size_t clamped_index(int index, size_t limit) {
    if (index < 0) return 0;
    if ((size_t)index >= limit) return limit - 1;
    return (size_t)index;
}

// Edge-clamped box blur. `dst` may not alias `src`. Returns 0 when the temporary row buffer cannot be allocated.
static int box_blur_plane(const float *src, float *dst, size_t width, size_t height, int radius) {
    if (radius < 1) {
        memcpy(dst, src, width * height * sizeof(float));
        return 1;
    }
    float *temp = malloc(width * height * sizeof(float));
    if (!temp) return 0;
    int window = radius * 2 + 1;
    __block int failed = 0;
    in_bands(height, ^(size_t first, size_t last) {
        for (size_t y = first; y < last; ++y) {
            double sum = 0;
            for (int k = -radius; k <= radius; ++k) sum += src[y * width + clamped_index(k, width)];
            for (size_t x = 0; x < width; ++x) {
                temp[y * width + x] = (float)(sum / window);
                sum += src[y * width + clamped_index((int)x + radius + 1, width)];
                sum -= src[y * width + clamped_index((int)x - radius, width)];
            }
        }
    });
    in_bands(width, ^(size_t first, size_t last) {
        // Down the plane a row at a time, a running sum for each column: a column at a time, every step was a cache miss.
        size_t columns = last - first;
        double *sums = calloc(columns, sizeof(double));
        if (!sums) { failed = 1; return; }
        for (int k = -radius; k <= radius; ++k) {
            const float *row = temp + clamped_index(k, height) * width + first;
            for (size_t x = 0; x < columns; ++x) sums[x] += row[x];
        }
        for (size_t y = 0; y < height; ++y) {
            float *out = dst + y * width + first;
            const float *entering = temp + clamped_index((int)y + radius + 1, height) * width + first;
            const float *leaving = temp + clamped_index((int)y - radius, height) * width + first;
            for (size_t x = 0; x < columns; ++x) {
                double sum = sums[x];
                out[x] = (float)(sum / window);
                sum += entering[x];
                sum -= leaving[x];
                sums[x] = sum;
            }
        }
        free(sums);
    });
    free(temp);
    return !failed;
}

// An edge-aware blur (He's guided filter, the plane guiding itself): smooth within regions, stopping at edges, so
// the detail taken against it has no halos. `epsilon` is the variance an edge needs to be kept.
static int guided_filter_plane(const float *src, float *dst, size_t width, size_t height, int radius, float epsilon) {
    size_t count = width * height;
    float *mean = malloc(count * sizeof(float)), *square = malloc(count * sizeof(float));
    float *a = malloc(count * sizeof(float)), *b = malloc(count * sizeof(float));
    int ok = mean && square && a && b && box_blur_plane(src, mean, width, height, radius);
    if (ok) {
        in_bands(count, ^(size_t first, size_t last) { for (size_t i = first; i < last; ++i) a[i] = src[i] * src[i]; });
        ok = box_blur_plane(a, square, width, height, radius);
    }
    if (ok) {
        in_bands(count, ^(size_t first, size_t last) { for (size_t i = first; i < last; ++i) {
            float variance = square[i] - mean[i] * mean[i];
            a[i] = variance / (variance + epsilon);
            b[i] = mean[i] - a[i] * mean[i];
        } });
        ok = box_blur_plane(a, mean, width, height, radius) && box_blur_plane(b, square, width, height, radius);
    }
    if (ok) in_bands(count, ^(size_t first, size_t last) { for (size_t i = first; i < last; ++i) dst[i] = mean[i] * src[i] + square[i]; });
    free(mean); free(square); free(a); free(b);
    return ok;
}

// The mean of each pixel's square neighborhood, `radius` either side, over the part of it inside the plane (the window
// shrinks at the edges rather than repeating them). For planes a few hundred pixels across; `dst` may not alias `src`.
static int box_mean_plane(const float *src, float *dst, size_t width, size_t height, int radius) {
    float *temp = malloc(width * height * sizeof(float));
    if (!temp) return 0;
    for (size_t y = 0; y < height; ++y) {
        const float *row = src + y * width;
        double sum = 0;
        size_t lo = 0, hi = 0;   // the window is [lo, hi)
        for (size_t x = 0; x < width; ++x) {
            size_t want_lo = x > (size_t)radius ? x - radius : 0, want_hi = x + radius + 1 < width ? x + radius + 1 : width;
            while (hi < want_hi) sum += row[hi++];
            while (lo < want_lo) sum -= row[lo++];
            temp[y * width + x] = (float)(sum / (double)(hi - lo));
        }
    }
    for (size_t x = 0; x < width; ++x) {
        double sum = 0;
        size_t lo = 0, hi = 0;
        for (size_t y = 0; y < height; ++y) {
            size_t want_lo = y > (size_t)radius ? y - radius : 0, want_hi = y + radius + 1 < height ? y + radius + 1 : height;
            while (hi < want_hi) sum += temp[hi++ * width + x];
            while (lo < want_lo) sum -= temp[lo++ * width + x];
            dst[y * width + x] = (float)(sum / (double)(hi - lo));
        }
    }
    free(temp);
    return 1;
}

// How the colors go along when Texture or Clarity below zero smooths the brightness. Scaled with it, as they are above
// zero, a nostril or the line between the lips, lifted out of the dark, kept its share of deep red and glowed, and
// shine brought down from white stayed gray. So a color is taken as its brightness and how far red and blue lie from
// that, and around each pixel, in the smoothing's own window, a line is fitted from the brightness to those two: what
// is lifted or brought down moves along it, into the color of what lies around. What the line leaves over, blotches
// and speckle of color, is smoothed like the brightness, but only while it is faint: between two colors as bright as
// each other there is no brightness to go by, and one would run into the other. Fitted on squares of `scale` pixels, a
// quarter of the window's radius, since it changes no faster than that: a 45-megapixel photo's takes some 30 MB.
enum { follow_sums = 8, follow_terms = 8 };
typedef struct {
    size_t scale, width, height;   // the squares' side, in pixels, and how many there are across and down
    int radius;                    // the window's, in squares
    float *sums;                   // `follow_sums` planes, until they're fitted
    float *terms;                  // `follow_terms` numbers for each square, side by side: see `color_follow`
} ColorFollow;

// Readies `follow` for its sums, for a smoothing `radius` pixels wide either side. Returns 0 when there isn't the memory.
static int color_follow_start(ColorFollow *follow, size_t width, size_t height, int radius) {
    size_t scale = radius / 4 > 1 ? radius / 4 : 1;
    follow->scale = scale;
    follow->width = (width + scale - 1) / scale;
    follow->height = (height + scale - 1) / scale;
    follow->radius = (int)lround(((2 * radius + 1) / (double)scale - 1) / 2);
    if (follow->radius < 1) follow->radius = 1;
    follow->sums = calloc(follow->width * follow->height * follow_sums, sizeof(float));
    return follow->sums != NULL;
}

// Turns the sums into the terms `color_follow` reads, and lets go of the sums. Returns 0 when there isn't the memory.
static int color_follow_fit(ColorFollow *follow) {
    const size_t width = follow->width, height = follow->height, cells = width * height;
    float *sums = follow->sums, *plane = malloc(cells * sizeof(float)), *terms = malloc(cells * follow_terms * sizeof(float));
    int ok = plane && terms;
    for (int k = 0; ok && k < follow_sums; ++k) {
        ok = box_blur_plane(sums + k * cells, plane, width, height, follow->radius);
        if (ok) memcpy(sums + k * cells, plane, cells * sizeof(float));
    }
    if (ok) {
        in_bands(cells, ^(size_t first, size_t last) { for (size_t i = first; i < last; ++i) {
            float weight = sums[i], term[follow_terms] = {0};
            if (weight > 1e-6f) {
                float mean[follow_sums];
                for (int k = 1; k < follow_sums; ++k) mean[k] = sums[k * cells + i] / weight;
                float variance = fmaxf(0, mean[2] - mean[1] * mean[1]), left = mean[7] - mean[3] * mean[3] - mean[4] * mean[4];
                for (int k = 0; k < 2; ++k) {
                    // Where the brightness hardly changes there is no telling the line from noise, and the color keeps its
                    // proportions to it, as in shading. A line steeper than one is an edge between two things rather than a
                    // color in light and shade.
                    const float unsure = 0.0015f;
                    float together = mean[5 + k] - mean[1] * mean[3 + k];
                    float slope = (together + unsure * mean[3 + k] / fmaxf(mean[1], 0.05f)) / (variance + unsure);
                    slope = slope < -1 ? -1 : slope > 1 ? 1 : slope;
                    left += slope * (slope * variance - 2 * together);
                    term[k] = slope;
                }
                const float faint = 0.0008f;
                float ease = faint / (fmaxf(0, left) + faint);
                term[2] = ease;
                for (int k = 0; k < 2; ++k) {
                    term[3 + k] = ease * term[k];
                    term[5 + k] = ease * (mean[3 + k] - term[k] * mean[1]);
                }
            }
            for (int k = 0; k < follow_terms; ++k) sums[k * cells + i] = term[k];
        } });
    }
    // Averaged over the window once more, as the brightness's own filter does with its line.
    for (int k = 0; ok && k < follow_terms; ++k) {
        ok = box_blur_plane(sums + k * cells, plane, width, height, follow->radius);
        if (ok) in_bands(cells, ^(size_t first, size_t last) { for (size_t i = first; i < last; ++i) terms[i * follow_terms + k] = plane[i]; });
    }
    free(plane); free(sums);
    follow->sums = NULL;
    if (!ok) { free(terms); terms = NULL; }
    follow->terms = terms;
    return ok;
}

// Adds to `movedRed` and `movedBlue` what a color `red` and `blue` off its brightness `tone` gains as `share` of the way
// to the smoothed brightness, `rise` from here, is gone.
static inline void color_follow(const ColorFollow *follow, size_t x, size_t y, double tone, double rise, double red, double blue,
                                double share, double *movedRed, double *movedBlue) {
    const size_t width = follow->width, height = follow->height;
    float fx = fminf(width - 1, fmaxf(0, (x + 0.5f) / follow->scale - 0.5f)), fy = fminf(height - 1, fmaxf(0, (y + 0.5f) / follow->scale - 0.5f));
    size_t x0 = (size_t)fx, x1 = x0 + 1 < width ? x0 + 1 : x0, y0 = (size_t)fy, y1 = y0 + 1 < height ? y0 + 1 : y0;
    float tx = fx - x0, ty = fy - y0;
    const float *a = follow->terms + (y0 * width + x0) * follow_terms, *b = follow->terms + (y0 * width + x1) * follow_terms;
    const float *c = follow->terms + (y1 * width + x0) * follow_terms, *d = follow->terms + (y1 * width + x1) * follow_terms;
    float at[follow_terms];
    for (int k = 0; k < follow_terms; ++k) at[k] = (a[k] * (1 - tx) + b[k] * tx) * (1 - ty) + (c[k] * (1 - tx) + d[k] * tx) * ty;
    *movedRed += share * (rise * at[0] - (at[2] * red - at[3] * tone - at[5]));
    *movedBlue += share * (rise * at[1] - (at[2] * blue - at[4] * tone - at[6]));
}

// `value`, a channel in linear light, lifted by `gain`, more than one, and held under white: hardly at all until most of the
// room up there is used, and eased from there.
static inline double lifted_channel(double value, double gain) {
    double rise = value * (gain - 1), room = 1 - value;
    if (!(room > 0)) return value;
    double share = rise / room, square = share * share, eighth = square * square * square * square;
    return value + rise / sqrt(sqrt(sqrt(1 + eighth)));
}

// Lifts `color`, in linear light, by `gain` with nothing cut off at white. Its channels lifted each on its own have the
// brightness asked for, but as one after another stops at white the hue turns, and a blue shirt goes cyan. So all three go
// up in proportion, as far as the brightest has room, and white makes up for the brightness still missing: the hue
// stays, and so do folds and weave, which would else end up in one and the same blue. The white is mixed in by square roots,
// near enough to how colors are encoded: mixed in linear light it turns a blue to lavender.
static inline void lift_within_white(double color[3], double gain) {
    double top = fmax(color[0], fmax(color[1], color[2]));
    // Nowhere near white the easing is nothing.
    if (!(gain > 1) || top * (gain - 1) < 0.25 * (1 - top)) {
        for (int k = 0; k < 3; ++k) color[k] *= gain;
        return;
    }
    double held = lifted_channel(top, gain) / top, root[3], own[3];
    for (int k = 0; k < 3; ++k) {
        root[k] = sqrt(color[k] * held);
        own[k] = sqrt(lifted_channel(color[k], gain));
    }
    double brightness = rec709(root[0], root[1], root[2]), missing = rec709(own[0], own[1], own[2]) - brightness;
    double white = fmax(0, missing) / fmax(1e-9, 1 - brightness);
    for (int k = 0; k < 3; ++k) {
        double mixed = root[k] + (1 - root[k]) * white;
        color[k] = mixed * mixed;
    }
}

static int effects_radius(double base, double scale) {
    double radius = base * (scale > 0 ? scale : 1);
    if (radius < 1) radius = 1;
    if (radius > 64) radius = 64;
    return (int)lround(radius);
}

// Dehaze, after Camera Raw's: `haze` is the picture's haze color, its brightest one percent. Taking haze away
// (positive) removes it where a pixel's darkest channel, against the haze, says it lies; adding it (negative) veils the
// picture in it. Measured against Photoshop's Camera Raw Filter.
static void effects_dehaze(double *r, double *g, double *b, double amount, const double haze[3]) {
    double d = amount / 100.0, c[3] = {*r, *g, *b};
    if (d < 0) {
        double veil = 0.3 * pow(-d, 1.3);
        for (int k = 0; k < 3; ++k) c[k] = c[k] * (1 - veil) + haze[k] * veil;
    } else {
        double dark = 1;
        for (int k = 0; k < 3; ++k) dark = fmin(dark, c[k] / fmax(haze[k], 1e-3));
        double transmission = fmax(0.5, 1 - 0.7 * d * dark);
        for (int k = 0; k < 3; ++k) c[k] = (c[k] - haze[k]) / transmission + haze[k];
    }
    *r = camera_clamp(c[0]);
    *g = camera_clamp(c[1]);
    *b = camera_clamp(c[2]);
}

/// The vignette's strength at a point `px`, `py` of a `width` × `height` frame (0 at its middle, 1 past its edges).
static double vignette_mask_at(double px, double py, double width, double height,
                               double midpoint, double roundness, double feather) {
    double nx = px / width * 2.0 - 1.0;
    double ny = py / height * 2.0 - 1.0;
    double square = fmax(fabs(nx), fabs(ny));
    double circle = hypot(nx, ny) / sqrt(2.0);
    double shape = (1.0 - roundness / 100.0) * 0.5;
    double dist = circle + (square - circle) * shape;
    double start = (midpoint / 100.0) * 0.85;
    double soft = feather / 100.0;
    if (soft < 0.05) soft = 0.05;
    double t = (dist - start) / soft;
    t = camera_clamp(t);
    return t * t * (3.0 - 2.0 * t);
}

static double vignette_mask(size_t x, size_t y, size_t width, size_t height,
                            double midpoint, double roundness, double feather) {
    return vignette_mask_at((double)x + 0.5, (double)y + 0.5, (double)width, (double)height, midpoint, roundness, feather);
}

// Photoshop's is an ellipse fitted to the frame at Roundness 0, toward a rectangle below it, and starts a little further
// out than the Midpoint alone puts it.
static double effects_vignette_mask(size_t x, size_t y, size_t width, size_t height, double midpoint, double roundness, double feather) {
    return vignette_mask(x, y, width, height, midpoint + 5.9, fmin(100, 100 + roundness), feather);
}

// Darkening's exponent where the mask is whole, and the gain it comes to under `mask` for a color this bright.
static double vignette_darkening(double amount) { return amount < 0 ? -5.8 * pow(-amount / 100.0, 1.43) : 0; }
static double vignette_gain(double r, double g, double b, double darkening, double mask, double highlights) {
    double bright = camera_clamp((rec709(r, g, b) - 0.45) / 0.55);
    double ease = (1.0 - 0.3 * bright) * (1.0 - (highlights / 100.0) * bright);
    return exp(darkening * mask * ease);
}

// Inlined whatever its size: called for each pixel, it slowed the other effects down.
static __attribute__((always_inline)) inline void effects_vignette(double *r, double *g, double *b, double mask, double amount,
                                                                   double darkening, double highlights, int style) {
    double effect = (amount / 100.0) * mask;
    if (style == 0 && mask > 0) {
        // Highlight Priority, measured against Photoshop's, in linear light: darkening is a gain, to near black at
        // −100 in the corners, eased off bright pixels (and more so with Highlights); lightening blends toward white,
        // starting further out the gentler it is.
        double linear[3] = {srgb_decode(*r), srgb_decode(*g), srgb_decode(*b)};
        if (amount < 0) {
            double gain = vignette_gain(*r, *g, *b, darkening, mask, highlights);
            for (int k = 0; k < 3; ++k) linear[k] *= gain;
        } else {
            double a = amount / 100.0, toward = pow(a, 0.85) * pow(mask, 1 + 1.5 * (1 - a));
            for (int k = 0; k < 3; ++k) linear[k] += (1.0 - linear[k]) * toward;
        }
        *r = srgb_encode(linear[0]);
        *g = srgb_encode(linear[1]);
        *b = srgb_encode(linear[2]);
        return;
    }
    if (effect < 0) {
        double factor = 1.0 + effect;
        *r *= factor; *g *= factor; *b *= factor;
    } else if (effect > 0) {
        *r = *r + (1.0 - *r) * effect;
        *g = *g + (1.0 - *g) * effect;
        *b = *b + (1.0 - *b) * effect;
    }
    if (style == 1 && mask > 0) {
        double lum = rec709(*r, *g, *b);
        double sat = 1.0 - 0.75 * mask * fabs(amount / 100.0);
        *r = camera_clamp(lum + (*r - lum) * sat);
        *g = camera_clamp(lum + (*g - lum) * sat);
        *b = camera_clamp(lum + (*b - lum) * sat);
    }
}

void adjust_colored_vignette(uint8_t *rgba, size_t width, size_t height, size_t stride,
                             double frameX, double frameY, double frameWidth, double frameHeight, int fillsClear,
                             double amount, double midpoint, double roundness, double feather,
                             double highlights, double red, double green, double blue) {
    if (!rgba || amount <= 0 || width == 0 || height == 0 || frameWidth <= 0 || frameHeight <= 0) return;
    double strength = camera_clamp(amount / 100.0);
    red = camera_clamp(red); green = camera_clamp(green); blue = camera_clamp(blue);
    for (size_t y = 0; y < height; ++y) {
        uint8_t *row = rgba + y * stride;
        for (size_t x = 0; x < width; ++x) {
            uint8_t *p = row + x * 4;
            if (!p[3] && !fillsClear) continue;
            double mask = vignette_mask_at((double)x + 0.5 - frameX, (double)y + 0.5 - frameY, frameWidth, frameHeight,
                                           midpoint, roundness, feather);
            if (mask <= 0) continue;
            double alpha = p[3] / 255.0;
            double r = 0, g = 0, b = 0, bright = 0;
            if (p[3]) {
                r = fmin(1.0, p[0] / (double)p[3]);
                g = fmin(1.0, p[1] / (double)p[3]);
                b = fmin(1.0, p[2] / (double)p[3]);
                bright = camera_clamp((rec709(r, g, b) - 0.45) / 0.55);
            }
            double effect = strength * mask * (1.0 - (highlights / 100.0) * bright);
            if (!fillsClear) {
                // Only the pixels that are there change color; their coverage stays as it was.
                write_premultiplied(p, r + (red - r) * effect, g + (green - g) * effect, b + (blue - b) * effect, p[3]);
                continue;
            }
            // The color painted over the pixel at `effect`: an opaque pixel moves toward it, a clear one takes it on.
            double out = alpha + effect * (1.0 - alpha);
            if (out <= 0) continue;
            r = (red * effect + r * alpha * (1.0 - effect)) / out;
            g = (green * effect + g * alpha * (1.0 - effect)) / out;
            b = (blue * effect + b * alpha * (1.0 - effect)) / out;
            p[3] = (uint8_t)fmin(255.0, round(out * 255.0));
            write_premultiplied(p, r, g, b, p[3]);
        }
    }
}

void adjust_camera_raw_clip_overlay(uint8_t *rgba, size_t width, size_t height, size_t stride, int shadows, int highlights) {
    if (!shadows && !highlights) return;
    for (size_t y = 0; y < height; ++y) {
        uint8_t *row = rgba + y * stride;
        for (size_t x = 0; x < width; ++x) {
            uint8_t *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) continue;
            double r = fmin(1.0, p[0] / alpha);
            double g = fmin(1.0, p[1] / alpha);
            double b = fmin(1.0, p[2] / alpha);
            if (shadows && (r <= 0.5 / 255.0 || g <= 0.5 / 255.0 || b <= 0.5 / 255.0)) {
                r *= 0.35; g *= 0.35; b = b * 0.35 + 0.65;
            }
            if (highlights && (r >= 254.5 / 255.0 || g >= 254.5 / 255.0 || b >= 254.5 / 255.0)) {
                r = r * 0.35 + 0.65; g *= 0.35; b *= 0.35;
            }
            write_premultiplied(p, r, g, b, alpha);
        }
    }
}

static double tonal_smooth(double low, double high, double value) {
    double t = camera_clamp((value - low) / (high - low));
    return t * t * (3.0 - 2.0 * t);
}

static double lut_at(const float *lut, double value) {
    double scaled = camera_clamp(value) * 255.0;
    int lo = (int)scaled;
    int hi = lo < 255 ? lo + 1 : 255;
    double t = scaled - lo;
    return lut[lo] + (lut[hi] - lut[lo]) * t;
}

static void rgb_to_hsl(double r, double g, double b, double *h, double *s, double *l) {
    double maxc = fmax(r, fmax(g, b)), minc = fmin(r, fmin(g, b));
    *l = (maxc + minc) * 0.5;
    double d = maxc - minc;
    if (d < 1e-6) { *h = 0; *s = 0; return; }
    *s = d / (1.0 - fabs(2.0 * *l - 1.0));
    if (maxc == r) *h = fmod((g - b) / d, 6.0);
    else if (maxc == g) *h = (b - r) / d + 2.0;
    else *h = (r - g) / d + 4.0;
    *h /= 6.0;
    if (*h < 0) *h += 1;
}

static double hue_to_rgb(double p, double q, double t) {
    if (t < 0) t += 1;
    if (t > 1) t -= 1;
    if (t < 1.0 / 6) return p + (q - p) * 6 * t;
    if (t < 0.5) return q;
    if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6;
    return p;
}

static void hsl_to_rgb(double h, double s, double l, double *r, double *g, double *b) {
    if (s <= 1e-6) { *r = *g = *b = l; return; }
    double q = l < 0.5 ? l * (1 + s) : l + s - l * s;
    double p = 2 * l - q;
    *r = hue_to_rgb(p, q, h + 1.0 / 3);
    *g = hue_to_rgb(p, q, h);
    *b = hue_to_rgb(p, q, h - 1.0 / 3);
}

static double circular_distance(double a, double b) {
    double d = fabs(a - b);
    return d > 0.5 ? 1 - d : d;
}

static const double mixer_centers[8] = {0, 30.0 / 360, 60.0 / 360, 120.0 / 360, 180.0 / 360, 240.0 / 360, 270.0 / 360, 300.0 / 360};

// How many numbers there are to a point color (`CameraRawMixerSettings.pointFloats`): its hue, saturation and lightness,
// the three shifts, the three reaches, Uniformity, its red, green and blue, and 1 for a point that reaches what was picked
// (`CameraRawPointColor.reachesPick`).
enum { POINT_NUMBERS = 14 };

// How much a point color's shifts are for a color, 0 to 1. Its saturation is HSB's, the share of the brightest channel
// that is color, as the eyedropper reads it: HSL's is near 1 for any tint of white, and told the pixel picked on bright
// skin from itself. In colors darker than a tenth, where a level or two of noise is much of that share, it counts for less.
// A point from an older file goes on by HSL's, so what was made with it stays as it was.
static double point_weight(double h, double s, double l, const float *point) {
    double hueHalf = point[6] > 0.01f ? point[6] : 0.01f;
    double satHalf = point[7] > 0.01f ? point[7] : 0.01f;
    double lumHalf = point[8] > 0.01f ? point[8] : 0.01f;
    double chroma = s * (1 - fabs(2 * l - 1)), top = l + chroma / 2;
    double hueW = 1 - circular_distance(h, point[0]) / hueHalf;
    double satW = 1 - (point[13] > 0 ? fabs(chroma - point[1] * top) / fmax(0.1, top) : fabs(s - point[1])) / satHalf;
    double lumW = 1 - fabs(l - point[2]) / lumHalf;
    if (hueW < 0 || satW < 0 || lumW < 0) return 0;
    return hueW * satW * lumW;
}

// Luminance Shift: moves a color's lightness by up to `by`, less the nearer it is to white or black already, so bright skin
// doesn't end as chalk. The levels its channels lie apart go with the light below the middle, as in a photo taken darker,
// and are most there, as in `point_gather`: HSL's saturation kept as it is made bright skin orange when it got darker.
static void point_light(double *s, double *l, double by) {
    double past = fmax(0, by > 0 ? 2 * *l - 1 : 1 - 2 * *l), to = *l + by * (1 - past) * (1 + 0.6 * past);
    double was = *l < 0.5 ? *l : sqrt(*l * (1 - *l)), now = to < 0.5 ? to : sqrt(fmax(0, to * (1 - to)));
    double chroma = *s * (1 - fabs(2 * *l - 1)) * now / fmax(1e-6, was);
    *s = fmin(1, chroma / fmax(1e-6, 1 - fabs(2 * to - 1)));
    *l = to;
}

// 1 at the picked color and 0 from the end of the reach on, level at both, so nothing shows where the reach ends.
static double point_nearness(double away) {
    if (away >= 1) return 0;
    double left = 1 - away * away * away;
    return left * left;
}

// Uniformity: pulls a color toward the picked one and returns how much it is for this color, 0 to 1. Color is taken as
// levels away from gray at the same luminance: that has no seam at red, is steady toward gray and black, and leaves light
// and shade alone, but for a hundredth of the range at most. Skin, like any surface, has most color in middling light and
// less toward white and black, so what it is pulled to, and how far its strength is from it, go by the picked color as
// it would be in this pixel's light; the same strength everywhere turned shaded skin gray.
static double point_gather(double *h, double *s, double *l, const float *point) {
    double hueHalf = point[6] > 0.01f ? point[6] : 0.01f;
    double satHalf = point[7] > 0.01f ? point[7] : 0.01f;
    // The shaded side of a nose is as much skin as the lit one, and red left in it stands out once that is even.
    double lumHalf = 1.75 * (point[8] > 0.01f ? point[8] : 0.01f);
    double r, g, b, pr = point[10], pg = point[11], pb = point[12];
    hsl_to_rgb(*h, *s, *l, &r, &g, &b);
    double y = rec709(r, g, b), py = rec709(pr, pg, pb);
    double light = fmin(1.5, sqrt(fmax(0, y * (1 - y)) / fmax(1e-4, py * (1 - py))));
    double wr = (pr - py) * light, wg = (pg - py) * light, wb = (pb - py) * light;
    double top = fmax(r, fmax(g, b)), chroma = top - fmin(r, fmin(g, b));
    double wanted = fmax(1e-6, (fmax(pr, fmax(pg, pb)) - fmin(pr, fmin(pg, pb))) * light);
    // Near gray a hue says little.
    double weight = point_nearness(circular_distance(*h, point[0]) / hueHalf * fmin(1, chroma / wanted))
        * point_nearness(fabs(chroma - wanted) / (fmax(0.1, top) * satHalf)) * point_nearness(fabs(*l - point[2]) / lumHalf);
    if (weight <= 0) return 0;
    r -= y; g -= y; b -= y;
    // Teeth, the whites of eyes and gray hair keep their color: the less of the picked one there is in a color, the less it is
    // pulled, and slowly, as stubble on a cheek is grayish too and would stand out as patches.
    weight *= tonal_smooth(-0.25, 1, (r * wr + g * wg + b * wb) / fmax(1e-5, wr * wr + wg * wg + wb * wb));
    // A pale color, as of a shiny spot on a cheek, says little about the skin around it, and drew all of it to gray.
    weight *= 0.2 + 0.8 * tonal_smooth(0.08, 0.2, point[1]);
    double pull = weight * point[9];
    r += (wr - r) * pull; g += (wg - g) * pull; b += (wb - b) * pull;
    y += fmax(-0.1, fmin(0.1, py - y)) * pull * 0.1;
    // What would leave the range has less color rather than another hue.
    double high = fmax(r, fmax(g, b)), low = fmin(r, fmin(g, b)), keep = 1;
    if (y + high > 1) keep = (1 - y) / high;
    if (y + low < 0) keep = fmin(keep, y / -low);
    rgb_to_hsl(camera_clamp(y + r * keep), camera_clamp(y + g * keep), camera_clamp(y + b * keep), h, s, l);
    return weight;
}

// Skin Tone for several people: `point_gather` toward the color of whoever's place (x, y) of the picture is. Between the middles of
// four cells of the map that aren't all one person's, it is what comes of each, by how near they are.
static void people_gather(double *h, double *s, double *l, double x, double y, const uint8_t *owners, int width, int height,
                          const double *toCells, int count, const float *people) {
    double across = fmin(width - 1, fmax(0, toCells[0] * x + toCells[2] * y + toCells[4] - 0.5));
    double down = fmin(height - 1, fmax(0, toCells[1] * x + toCells[3] * y + toCells[5] - 0.5));
    int left = (int)across, top = (int)down, right = left + 1 < width ? left + 1 : left, bottom = top + 1 < height ? top + 1 : top;
    int who[4] = {owners[(size_t)top * width + left], owners[(size_t)top * width + right],
                  owners[(size_t)bottom * width + left], owners[(size_t)bottom * width + right]};
    if (who[0] == who[1] && who[0] == who[2] && who[0] == who[3]) {
        const float *point = people + who[0] * POINT_NUMBERS;
        if (who[0] < count && point[9] > 0) point_gather(h, s, l, point);
        return;
    }
    across -= left; down -= top;
    double share[4] = {(1 - across) * (1 - down), across * (1 - down), (1 - across) * down, across * down}, r = 0, g = 0, b = 0;
    for (int i = 0; i < 4; ++i) {
        double nh = *h, ns = *s, nl = *l, nr, ng, nb;
        const float *point = people + who[i] * POINT_NUMBERS;
        if (who[i] < count && point[9] > 0) point_gather(&nh, &ns, &nl, point);
        hsl_to_rgb(nh, ns, nl, &nr, &ng, &nb);
        r += nr * share[i]; g += ng * share[i]; b += nb * share[i];
    }
    rgb_to_hsl(r, g, b, h, s, l);
}

void camera_raw_table_curves(float *table, int grid, const float *toneLut, const float *redLut, const float *greenLut,
                             const float *blueLut) {
    size_t entries = (size_t)grid * grid * grid;
    for (size_t i = 0; i < entries; ++i) {
        float *c = table + i * 3;
        c[0] = (float)lut_at(redLut, lut_at(toneLut, c[0]));
        c[1] = (float)lut_at(greenLut, lut_at(toneLut, c[1]));
        c[2] = (float)lut_at(blueLut, lut_at(toneLut, c[2]));
    }
}

static double detail_radius(double slider, double scale) {
    double base = 0.5 + (slider / 100.0) * 2.5;
    double radius = base * (scale > 0 ? scale : 1);
    if (radius < 0.5) radius = 0.5;
    if (radius > 64) radius = 64;
    return radius;
}

static double pixel_hue_deg(double r, double g, double b) {
    double maxc = fmax(r, fmax(g, b)), minc = fmin(r, fmin(g, b));
    double chroma = maxc - minc;
    if (chroma < 1e-6) return 0;
    double hue;
    if (maxc == r) hue = fmod((g - b) / chroma, 6.0);
    else if (maxc == g) hue = (b - r) / chroma + 2.0;
    else hue = (r - g) / chroma + 4.0;
    hue = hue * 60.0;
    if (hue < 0) hue += 360.0;
    return hue;
}

static int hue_in_range(double hue, double low, double high) {
    if (low <= high) return hue >= low && hue <= high;
    return hue >= low || hue <= high;
}

// Weights of a Gaussian `sigma` pixels wide, at 0, 1, 2 … `reach` from its middle, which together come to one over both
// sides. Returns the reach, at most `edge_reach`.
enum { edge_reach = 16 };
static int gaussian_weights(double sigma, float weights[edge_reach + 1]) {
    int reach = sigma < 0.2 ? 0 : (int)fmin(edge_reach, ceil(3 * sigma));
    double total = 0;
    for (int k = 0; k <= reach; ++k) {
        double weight = reach ? exp(-0.5 * k * k / (sigma * sigma)) : 1;
        weights[k] = (float)weight;
        total += k ? 2 * weight : weight;
    }
    for (int k = 0; k <= reach; ++k) weights[k] = (float)(weights[k] / total);
    return reach;
}

// `row` blurred along itself into `out`. It has room for `edge_reach` more either side, filled here with its ends.
static void blur_row(float *row, float *out, size_t width, const float *weights, int reach) {
    for (int k = 1; k <= reach; ++k) { row[-k] = row[0]; row[width - 1 + k] = row[width - 1]; }
    for (size_t x = 0; x < width; ++x) out[x] = row[x] * weights[0];
    for (int k = 1; k <= reach; ++k) {
        const float *before = row - k, *after = row + k;
        const float weight = weights[k];
        for (size_t x = 0; x < width; ++x) out[x] += (before[x] + after[x]) * weight;
    }
}

// Sharpening's Masking: how much of the sharpening each pixel gets, 0 to 1, into `mask`. An edge is told by the slope of
// the brightness, gently blurred, and by how far the slopes in the few pixels around it agree in direction: along a
// lash, a strand of hair or an outline they do, while those of noise and pores point every way and take from each other.
// It is held against a threshold that rises from nothing at Masking 0, past smooth skin and sky (20 to 40) and pores
// and grain (60), to all but the strongest edges at 100, and fades as the threshold goes by rather than being cut off.
// Everything here is a distance in the layer's pixels or a step in brightness, and nothing is told from the picture as a
// whole, so a part of it, or a copy at `scale`, has the same mask. Pixels count by their coverage, so where a cutout ends
// is not an edge in itself: taken for one, it had a white rim at any Masking. `alpha` is the first pixel's (its upper
// eight bits of sixteen), with `step` bytes to the next and `stride` to the next row. Returns 0 when there isn't the memory.
static int sharpen_mask(const float *luma, const uint8_t *alpha, size_t stride, size_t step, float *mask, size_t width, size_t height,
                        double masking, double scale) {
    if (!(scale > 0)) scale = 1;
    // The slope is taken between a pixel's two neighbors, which is already a blur of its own; on a small copy it's enough.
    const double slopeWidth = 1.6, around = 5;
    float near[edge_reach + 1], wide[edge_reach + 1];
    const float *nearWeights = near, *wideWeights = wide;
    const int nearReach = gaussian_weights(sqrt(fmax(0, slopeWidth * slopeWidth * scale * scale - 0.42)), near);
    const int wideReach = gaussian_weights(fmax(0.5, around * scale), wide);
    const float perPixel = (float)(slopeWidth * scale / 2);
    // `CameraRawSettings.sized(by:)` moves the slider along this curve.
    const float threshold = (float)(0.0018 * (exp(2.8 * masking / 100) - 1));
    // Not quite nothing, so that a flat patch is 0 rather than nothing over nothing.
    const float limit = threshold * threshold * threshold + 1e-30f;
    enum { chunk = 32 };
    const size_t room = width + 2 * edge_reach;
    __block int failed = 0, anyClear = 0;
    in_bands(height, ^(size_t first, size_t last) {
        int least = 255;
        for (size_t y = first; y < last; ++y) {
            const uint8_t *covered = alpha + y * stride;
            for (size_t x = 0; x < width; ++x) { int cover = covered[x * step]; least = cover < least ? cover : least; }
        }
        if (least < 255) anyClear = 1;
    });
    const int clear = anyClear, planes = clear ? 4 : 3;
    in_bands(height, ^(size_t first, size_t last) {
        // The blurred brightness of the chunk's rows and those around it, then its slopes' products, three rows a row, and
        // a fourth of coverage when some of the picture is clear.
        const size_t rows = chunk + 2 * wideReach;
        float *blurred = malloc((rows + 2) * width * sizeof(float)), *products = malloc(rows * planes * width * sizeof(float));
        float *line = malloc(room * sizeof(float)), *sums = malloc(planes * width * sizeof(float));
        float *cover = malloc(room * sizeof(float)), *covers = malloc(width * sizeof(float));
        if (!blurred || !products || !line || !sums || !cover || !covers) failed = 1;
        else for (size_t top = first; top < last; top += chunk) {
            const size_t count = last - top < chunk ? last - top : chunk;
            float *middle = line + edge_reach, *share = cover + edge_reach;
            for (size_t i = 0; i < count + 2 * wideReach + 2; ++i) {
                const int y = (int)(top + i) - wideReach - 1;
                float *out = blurred + i * width;
                if (clear) { memset(middle, 0, width * sizeof(float)); memset(share, 0, width * sizeof(float)); }
                for (int k = -nearReach; k <= nearReach; ++k) {
                    const size_t from = clamped_index(y + k, height);
                    const float *row = luma + from * width;
                    const float weight = nearWeights[abs(k)];
                    if (clear) {
                        const uint8_t *covered = alpha + from * stride;
                        for (size_t x = 0; x < width; ++x) { float part = weight * covered[x * step]; middle[x] += row[x] * part; share[x] += part; }
                    }
                    else if (k == -nearReach) for (size_t x = 0; x < width; ++x) middle[x] = row[x] * weight;
                    else for (size_t x = 0; x < width; ++x) middle[x] += row[x] * weight;
                }
                blur_row(middle, out, width, nearWeights, nearReach);
                if (clear) {
                    blur_row(share, covers, width, nearWeights, nearReach);
                    // Below zero where there is nothing in reach.
                    for (size_t x = 0; x < width; ++x) out[x] = covers[x] > 0 ? out[x] / covers[x] : -1;
                }
            }
            for (size_t i = 0; i < count + 2 * wideReach; ++i) {
                const float *above = blurred + i * width, *row = above + width, *below = row + width;
                float *across = products + i * planes * width, *both = across + width, *down = both + width;
                if (clear) {
                    const uint8_t *covered = alpha + clamped_index((int)(top + i) - wideReach, height) * stride;
                    float *covering = down + width;
                    for (size_t x = 0; x < width; ++x) {
                        const float here = row[x], left = row[x ? x - 1 : 0], right = row[x + 1 < width ? x + 1 : x];
                        float dx = ((right < 0 ? here : right) - (left < 0 ? here : left)) * perPixel;
                        float dy = ((below[x] < 0 ? here : below[x]) - (above[x] < 0 ? here : above[x])) * perPixel;
                        float part = covered[x * step];
                        across[x] = dx * dx * part; both[x] = dx * dy * part; down[x] = dy * dy * part; covering[x] = part;
                    }
                }
                else for (size_t x = 0; x < width; ++x) {
                    float dx = (row[x + 1 < width ? x + 1 : x] - row[x ? x - 1 : 0]) * perPixel, dy = (below[x] - above[x]) * perPixel;
                    across[x] = dx * dx; both[x] = dx * dy; down[x] = dy * dy;
                }
            }
            for (size_t i = 0; i < count; ++i) {
                for (int plane = 0; plane < planes; ++plane) {
                    for (int k = -wideReach; k <= wideReach; ++k) {
                        const float *row = products + ((i + (size_t)(k + wideReach)) * planes + (size_t)plane) * width;
                        const float weight = wideWeights[abs(k)];
                        if (k == -wideReach) for (size_t x = 0; x < width; ++x) middle[x] = row[x] * weight;
                        else for (size_t x = 0; x < width; ++x) middle[x] += row[x] * weight;
                    }
                    blur_row(middle, sums + (size_t)plane * width, width, wideWeights, wideReach);
                }
                float *across = sums, *both = sums + width, *down = sums + 2 * width;
                if (clear) {
                    const float *covering = sums + 3 * width;
                    for (size_t x = 0; x < width; ++x) {
                        float part = covering[x] > 0 ? 1 / covering[x] : 0;
                        across[x] *= part; both[x] *= part; down[x] *= part;
                    }
                }
                float *out = mask + (top + i) * width;
                for (size_t x = 0; x < width; ++x) {
                    // The mean slope along the direction it is steepest in, less most of the one square to it.
                    float half = (across[x] + down[x]) / 2, off = (across[x] - down[x]) / 2, spread = sqrtf(off * off + both[x] * both[x]);
                    float edge = fmaxf(0, sqrtf(half + spread) - 0.7f * sqrtf(fmaxf(0, half - spread)));
                    float cube = edge * edge * edge;
                    out[x] = cube / (cube + limit);
                }
            }
        }
        free(blurred); free(products); free(line); free(sums); free(cover); free(covers);
    });
    return !failed;
}

void adjust_camera_raw_sharpen_mask_overlay(uint8_t *rgba, size_t width, size_t height, size_t stride, double sharpenMasking, double scale) {
    if (width == 0 || height == 0) return;
    size_t count = width * height;
    float *luma = malloc(count * sizeof(float)), *mask = malloc(count * sizeof(float));
    if (!luma || !mask) { free(luma); free(mask); return; }
    in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
        const uint8_t *row = rgba + y * stride;
        for (size_t x = 0; x < width; ++x) {
            const uint8_t *p = row + x * 4;
            double alpha = p[3];
            if (!alpha) { luma[y * width + x] = 0; continue; }
            double r = fmin(1.0, p[0] / alpha), g = fmin(1.0, p[1] / alpha), b = fmin(1.0, p[2] / alpha);
            luma[y * width + x] = (float)rec709(r, g, b);
        }
    } });
    // White all over at 0: everything is sharpened.
    if (sharpenMasking <= 0) { for (size_t i = 0; i < count; ++i) mask[i] = 1; }
    if (sharpenMasking <= 0 || sharpen_mask(luma, rgba + 3, stride, 4, mask, width, height, sharpenMasking, scale)) {
        in_bands(height, ^(size_t first, size_t last) { for (size_t y = first; y < last; ++y) {
            uint8_t *row = rgba + y * stride;
            for (size_t x = 0; x < width; ++x) {
                uint8_t *p = row + x * 4;
                p[0] = p[1] = p[2] = (uint8_t)lround(mask[y * width + x] * p[3]);
            }
        } });
    }
    free(luma); free(mask);
}

// How much noise `luma` carries, as its standard deviation (0–1): Immerkær's estimate, from how far each pixel strays
// from what its eight neighbors predict, over the pixels that are there. Texture adds a little; flat grain is what counts.
static double noise_sigma(const float *luma, const float *coverage, size_t width, size_t height) {
    if (width < 3 || height < 3) return 0;
    double sum = 0;
    size_t count = 0;
    for (size_t y = 1; y + 1 < height; ++y) {
        const float *up = luma + (y - 1) * width, *row = luma + y * width, *down = luma + (y + 1) * width;
        for (size_t x = 1; x + 1 < width; ++x) {
            if (coverage[y * width + x] < 0.5f) continue;
            double laplacian = up[x - 1] - 2 * up[x] + up[x + 1] - 2 * row[x - 1] + 4 * row[x] - 2 * row[x + 1]
                + down[x - 1] - 2 * down[x] + down[x + 1];
            sum += fabs(laplacian);
            count++;
        }
    }
    return count ? sqrt(M_PI / 2) * sum / (6.0 * count) : 0;
}

int (*adjust_nonlocal_means_gpu)(const float *, const float *, float *, size_t, size_t, int, int, double, double) = NULL;

// Non-local means: each pixel averaged with the others within `search` pixels whose `patch`-wide surroundings look like
// its own, so grain, random from patch to patch, averages away, while an edge or a texture, matched only by patches
// along it, is kept. `h` is how alike (in brightness, 0–1) patches must be to count, and `sigma` the noise, whose share
// of every distance is taken off first. Clear pixels lend nothing. Worked one band of rows at a time, an offset at a
// time: each offset's squared differences summed over the patch with running sums. On the GPU when the app has set
// `adjust_nonlocal_means_gpu`.
static int nonlocal_means(const float *luma, const float *coverage, float *out, size_t width, size_t height,
                          int search, int patch, double h, double sigma) {
    if (adjust_nonlocal_means_gpu && adjust_nonlocal_means_gpu(luma, coverage, out, width, height, search, patch, h, sigma)) return 1;
    // exp(-d) for d from 0 to 6 in 1024 steps; past 6 a match counts for nothing.
    enum { steps = 1024 };
    static float table[steps + 1];
    static dispatch_once_t once;
    dispatch_once(&once, ^{ for (int i = 0; i <= steps; ++i) table[i] = (float)exp(-6.0 * i / steps); });
    float allowance = (float)(2 * sigma * sigma), toStep = (float)(steps / (6.0 * h * h));
    float area = (float)((2 * patch + 1) * (2 * patch + 1));
    __block int failed = 0;
    in_bands(height, ^(size_t first, size_t last) {
        size_t rows = last - first, span = rows + 2 * patch;
        float *difference = malloc(span * width * sizeof(float));
        float *column = malloc(width * sizeof(float));
        float *total = calloc(rows * width, sizeof(float)), *weights = calloc(rows * width, sizeof(float));
        float *strongest = calloc(rows * width, sizeof(float));
        if (!difference || !column || !total || !weights || !strongest) {
            failed = 1;
            free(difference); free(column); free(total); free(weights); free(strongest);
            return;
        }
        for (int dy = -search; dy <= search; ++dy) {
            for (int dx = -search; dx <= search; ++dx) {
                if (dx == 0 && dy == 0) continue;
                // Squared differences from this offset, over the band and a patch's height either side.
                for (size_t i = 0; i < span; ++i) {
                    size_t y = clamped_index((int)(first + i) - patch, height), shifted = clamped_index((int)y + dy, height);
                    const float *row = luma + y * width, *other = luma + shifted * width;
                    float *into = difference + i * width;
                    for (size_t x = 0; x < width; ++x) {
                        float d = row[x] - other[clamped_index((int)x + dx, width)];
                        into[x] = d * d;
                    }
                }
                memset(column, 0, width * sizeof(float));
                for (int i = 0; i < 2 * patch; ++i) {
                    for (size_t x = 0; x < width; ++x) column[x] += difference[i * width + x];
                }
                for (size_t i = 0; i < rows; ++i) {
                    // The column sums down the patch, then across it.
                    const float *entering = difference + (i + 2 * patch) * width;
                    for (size_t x = 0; x < width; ++x) column[x] += entering[x];
                    size_t y = first + i, shifted = clamped_index((int)y + dy, height);
                    float across = 0;
                    for (int k = -patch; k < patch; ++k) across += column[clamped_index(k, width)];
                    for (size_t x = 0; x < width; ++x) {
                        across += column[clamped_index((int)x + patch, width)];
                        float distance = across / area - allowance;
                        across -= column[clamped_index((int)x - patch, width)];
                        int step = distance <= 0 ? 0 : (int)(distance * toStep);
                        if (step >= steps) continue;
                        size_t neighbor = shifted * width + clamped_index((int)x + dx, width);
                        float weight = table[step] * coverage[neighbor];
                        size_t index = i * width + x;
                        total[index] += weight * luma[neighbor];
                        weights[index] += weight;
                        if (weight > strongest[index]) strongest[index] = weight;
                    }
                    const float *leaving = difference + i * width;
                    for (size_t x = 0; x < width; ++x) column[x] -= leaving[x];
                }
            }
        }
        // The pixel itself counts as much as its best match: as itself it would always count fully, and keep its grain.
        for (size_t i = 0; i < rows; ++i) {
            for (size_t x = 0; x < width; ++x) {
                size_t index = i * width + x, pixel = (first + i) * width + x;
                float own = strongest[index] > 0 ? strongest[index] : 1;
                out[pixel] = (total[index] + own * luma[pixel]) / (weights[index] + own);
            }
        }
        free(difference); free(column); free(total); free(weights); free(strongest);
    });
    return !failed;
}

static void optics_defringe(double *r, double *g, double *b, double purpleAmount, double purpleLow, double purpleHigh,
                            double greenAmount, double greenLow, double greenHigh) {
    double hue = pixel_hue_deg(*r, *g, *b);
    double maxc = fmax(*r, fmax(*g, *b)), minc = fmin(*r, fmin(*g, *b));
    double chroma = maxc - minc;
    if (chroma < 1e-6) return;
    double sat = chroma / maxc;
    double reduce = 0;
    if (purpleAmount > 0 && hue_in_range(hue, purpleLow, purpleHigh)) reduce = fmax(reduce, purpleAmount / 100.0);
    if (greenAmount > 0 && hue_in_range(hue, greenLow, greenHigh)) reduce = fmax(reduce, greenAmount / 100.0);
    if (reduce <= 0) return;
    double lum = rec709(*r, *g, *b);
    double factor = 1.0 - reduce * sat;
    *r = camera_clamp(lum + (*r - lum) * factor);
    *g = camera_clamp(lum + (*g - lum) * factor);
    *b = camera_clamp(lum + (*b - lum) * factor);
}

// Lens vignette correction, as Photoshop's: Exposure, through its measured tables (`exposure`, 21 of them −5…5 by
// 0.5, `size`³ each), by an amount that grows with the distance from the middle (1 at the corners): two stops times
// that distance to the 4.3 at ±100, less as the amount falls, and reaching further in as Midpoint does.
static void optics_vignette_correct(double *r, double *g, double *b, size_t x, size_t y, size_t width, size_t height,
                                    double amount, double midpoint, const uint8_t *exposure, int size) {
    if (amount == 0 || width == 0 || height == 0 || !exposure) return;
    double dx = (double)x + 0.5 - width / 2.0, dy = (double)y + 0.5 - height / 2.0;
    double distance = hypot(dx, dy) / hypot(width / 2.0, height / 2.0) * (1 + (50 - midpoint) / 100);
    double stops = (amount > 0 ? 1 : -1) * pow(fabs(amount) / 100, 1.15) * 1.98 * pow(distance, 4.3);
    double position = fmin(20, fmax(0, (stops + 5) / 0.5));
    int index = position >= 20 ? 19 : (int)position;
    double fraction = position - index, color[3] = {*r, *g, *b}, low[3], high[3];
    size_t entries = (size_t)size * size * size * 3;
    TableSpot spot = table_spot(size, color);
    table_lookup(exposure + index * entries, size, spot, low);
    table_lookup(exposure + (index + 1) * entries, size, spot, high);
    *r = camera_clamp(low[0] + (high[0] - low[0]) * fraction);
    *g = camera_clamp(low[1] + (high[1] - low[1]) * fraction);
    *b = camera_clamp(low[2] + (high[2] - low[2]) * fraction);
}

#define CR_PASTE(name, suffix) name##suffix

#define CR_PIXEL uint8_t
#define CR_FULL 255
#define CR_NAME(name) name
#include "CameraRawKernels.h"

#define CR_PIXEL uint16_t
#define CR_FULL 65535
#define CR_NAME(name) CR_PASTE(name, _16)
#include "CameraRawKernels.h"
