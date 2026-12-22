#include "MaskPixels.h"
#include <math.h>

static inline float clamp01(float v) { return v < 0 ? 0 : v > 1 ? 1 : v; }
static inline float eased(float t) { return t * t * (3 - 2 * t); }

// Between 0 and 1, never 0 or 1 themselves, spread evenly over any few neighboring pixels (interleaved gradient noise).
static inline float grain(size_t x, size_t y) {
    float v = 0.06711056f * (float)(x & 4095) + 0.00583715f * (float)(y & 4095);
    v -= floorf(v);
    v *= 52.9829189f;
    v -= floorf(v);
    return 0.002f + v * 0.996f;
}

static inline uint8_t level(float shown, size_t x, size_t y, int invert) {
    if (invert) shown = 1 - shown;
    return (uint8_t)(clamp01(shown) * 255 + grain(x, y) * (shown < 1 ? 1.0f : 0.0f));
}

void mask_linear(uint8_t *mask, size_t width, size_t first, size_t rows, float startX, float startY, float endX, float endY,
                 int invert) {
    float dx = endX - startX, dy = endY - startY, length = dx * dx + dy * dy;
    // A line of no length: all of it shown.
    if (length < 1e-6f) { dx = 0; dy = 0; length = 1; }
    float across = dx / length;
    for (size_t row = 0; row < rows; ++row) {
        size_t y = first + row;
        uint8_t *out = mask + row * width;
        float from = ((0.5f - startX) * dx + ((float)y + 0.5f - startY) * dy) / length;
        for (size_t x = 0; x < width; ++x) out[x] = level(1 - eased(clamp01(from + (float)x * across)), x, y, invert);
    }
}

void mask_radial(uint8_t *mask, size_t width, size_t first, size_t rows, float centerX, float centerY, float radiusX, float radiusY,
                 float angle, float feather, int invert) {
    float rx = radiusX > 0.5f ? radiusX : 0.5f, ry = radiusY > 0.5f ? radiusY : 0.5f;
    float cosine = cosf(angle), sine = sinf(angle);
    // No feather still leaves the rim a pixel to turn over, or it would be a staircase.
    float edge = 1 / (rx < ry ? rx : ry);
    float band = feather > edge ? (feather < 1 ? feather : 1) : (edge < 1 ? edge : 1);
    for (size_t row = 0; row < rows; ++row) {
        size_t y = first + row;
        uint8_t *out = mask + row * width;
        float dy = (float)y + 0.5f - centerY;
        for (size_t x = 0; x < width; ++x) {
            float dx = (float)x + 0.5f - centerX;
            float u = (dx * cosine + dy * sine) / rx, v = (dy * cosine - dx * sine) / ry;
            out[x] = level(eased(clamp01((1 - sqrtf(u * u + v * v)) / band)), x, y, invert);
        }
    }
}

// How far `value` is inside a range that ends at 0, over `fade`: 1 at 0 and inside, 0 at the fade's end.
static inline float inside(float past, float fade) { return past <= 0 ? 1 : fade <= 1e-6f ? 0 : 1 - eased(clamp01(past / fade)); }

void mask_luminance(const uint8_t *rgba, size_t stride, uint8_t *mask, size_t width, size_t first, size_t rows,
                    float low, float high, float lowFade, float highFade, int invert) {
    // Less than half a level either way is rounding, not a tone outside the range.
    const float slack = 0.5f / 255;
    for (size_t row = 0; row < rows; ++row) {
        size_t y = first + row;
        const uint8_t *in = rgba + row * stride;
        uint8_t *out = mask + row * width;
        for (size_t x = 0; x < width; ++x) {
            const uint8_t *p = in + x * 4;
            float shown = 0;
            if (p[3]) {
                float light = (0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2]) / p[3];
                shown = inside(low - slack - light, lowFade) * inside(light - high - slack, highFade) * (p[3] / 255.0f);
            }
            out[x] = level(shown, x, y, invert);
        }
    }
}

// Within a hundred-thousandth of the cube root for 0 to 1, many times sooner.
static inline float cube_root(float v) {
    if (v <= 0) return 0;
    union { float f; uint32_t i; } u = { v };
    u.i = u.i / 3 + 709921077u;
    float r = u.f;
    for (int i = 0; i < 2; ++i) { float c = r * r * r; r = r * (c + 2 * v) / (2 * c + v); }
    return r;
}

static inline void oklab(float r, float g, float b, float *lab) {
    float l = cube_root(0.4122214708f * r + 0.5363325363f * g + 0.0514459929f * b);
    float m = cube_root(0.2119034982f * r + 0.6806995451f * g + 0.1073969566f * b);
    float s = cube_root(0.0883024619f * r + 0.2817188376f * g + 0.6299787005f * b);
    lab[0] = 0.2104542553f * l + 0.7936177850f * m - 0.0040720468f * s;
    lab[1] = 1.9779984951f * l - 2.4285922050f * m + 0.4505937099f * s;
    lab[2] = 0.0259040371f * l + 0.7827717662f * m - 0.8086757660f * s;
}

static inline float linear_light(float v) { return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }

void mask_color(const uint8_t *rgba, size_t stride, uint8_t *mask, size_t width, size_t first, size_t rows,
                const float *color, float reach, float fade, int invert) {
    float light[256], wanted[3];
    for (int i = 0; i < 256; ++i) light[i] = linear_light(i / 255.0f);
    oklab(linear_light(color[0]), linear_light(color[1]), linear_light(color[2]), wanted);
    for (size_t row = 0; row < rows; ++row) {
        size_t y = first + row;
        const uint8_t *in = rgba + row * stride;
        uint8_t *out = mask + row * width;
        uint32_t last = 0;
        float shown = 0;
        for (size_t x = 0; x < width; ++x) {
            const uint8_t *p = in + x * 4;
            uint32_t pixel = (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
            // Runs of one color are worked out once.
            if (!x || pixel != last) {
                last = pixel;
                shown = 0;
                if (p[3]) {
                    int straight[3];
                    for (int c = 0; c < 3; ++c) {
                        int v = p[3] == 255 ? p[c] : (p[c] * 255 + p[3] / 2) / p[3];
                        straight[c] = v > 255 ? 255 : v;
                    }
                    float lab[3];
                    oklab(light[straight[0]], light[straight[1]], light[straight[2]], lab);
                    float dl = 0.4f * (lab[0] - wanted[0]), da = lab[1] - wanted[1], db = lab[2] - wanted[2];
                    shown = inside(sqrtf(dl * dl + da * da + db * db) - reach, fade) * (p[3] / 255.0f);
                }
            }
            out[x] = level(shown, x, y, invert);
        }
    }
}

void mask_combine(const uint8_t *base, uint8_t *shape, size_t count, int how, int invert) {
    int flip = invert ? 255 : 0;
    for (size_t i = 0; i < count; ++i) {
        int a = base[i], b = shape[i];
        int v = how == MASK_ADD ? 255 - ((255 - a) * (255 - b) + 127) / 255
            : how == MASK_SUBTRACT ? (a * (255 - b) + 127) / 255 : (a * b + 127) / 255;
        shape[i] = (uint8_t)(flip ? 255 - v : v);
    }
}

void mask_invert(uint8_t *mask, size_t count) {
    for (size_t i = 0; i < count; ++i) mask[i] = 255 - mask[i];
}

void mask_red(const uint8_t *mask, uint8_t *rgba, size_t count) {
    for (size_t i = 0; i < count; ++i) {
        uint8_t alpha = mask[i] / 2;
        rgba[i * 4] = alpha;
        rgba[i * 4 + 1] = 0;
        rgba[i * 4 + 2] = 0;
        rgba[i * 4 + 3] = alpha;
    }
}

void mask_blend(uint8_t *mask, const uint8_t *other, const uint8_t *share, size_t count) {
    for (size_t i = 0; i < count; i++) {
        int s = share[i], sum = mask[i] * (255 - s) + other[i] * s + 127;
        mask[i] = (uint8_t)(sum / 255);
    }
}
