#include "LensProfilePixels.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdbool.h>
#include <string.h>

typedef float LensColor __attribute__((ext_vector_type(4)));

static inline double distorted(const double k[4], double r) { return 1 + r * (k[0] + r * (k[1] + r * (k[2] + r * k[3]))); }

double lens_profile_scale(size_t width, size_t height, const double distortion[4]) {
    if (width == 0 || height == 0) return 1;
    double diagonal = hypot((double)width, (double)height), halfWidth = width / diagonal, halfHeight = height / diagonal;
    // Along the right edge and the bottom one; the others mirror them.
    enum { steps = 64 };
    double low = 0.25, high = 2;
    for (int turn = 0; turn < 40; ++turn) {
        double scale = (low + high) / 2;
        bool fits = true;
        for (int i = 0; i <= steps && fits; ++i) {
            double along = (double)i / steps;
            for (int side = 0; side < 2; ++side) {
                double x = scale * halfWidth * (side ? along : 1), y = scale * halfHeight * (side ? 1 : along);
                double factor = distorted(distortion, hypot(x, y));
                if (!(factor > 0) || x * factor > halfWidth || y * factor > halfHeight) { fits = false; break; }
            }
        }
        if (fits) low = scale; else high = scale;
    }
    return low;
}

// Half floats, read through a table: a picture is read many times over, sixteen pixels for each it makes.
static const float *half_values(void) {
    static float values[65536];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (uint32_t bits = 0; bits < 65536; ++bits) {
            uint32_t exponent = bits >> 10 & 31, mantissa = bits & 1023;
            float value = exponent == 0 ? ldexpf((float)mantissa, -24) : exponent == 31 ? (mantissa ? 0 : 65504)
                : ldexpf((float)(mantissa | 1024), (int)exponent - 25);
            values[bits] = bits & 0x8000 ? -value : value;
        }
    });
    return values;
}

static uint16_t half_bits(float value) {
    uint16_t sign = value < 0 ? 0x8000 : 0;
    value = fminf(fabsf(value), 65504);
    if (!(value > 0)) return sign;
    int exponent;
    float fraction = frexpf(value, &exponent); // 0.5…1
    if (exponent < -13) return sign | (uint16_t)lrintf(ldexpf(value, 24));
    uint32_t mantissa = (uint32_t)lrintf(fraction * 2048);
    if (mantissa == 2048) { mantissa = 1024; ++exponent; }
    return (uint16_t)(sign | ((uint32_t)(exponent + 14) << 10) | (mantissa & 1023));
}

static inline float decoded(float v) { return v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f); }
static inline float encoded(float v) { return v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f; }

typedef struct { const uint8_t *bytes; long width, height; size_t stride; LensPixelDepth depth; const float *halves; } Source;

static inline LensColor pixel(const Source *s, const uint8_t *row, long x) {
    switch (s->depth) {
    case LENS_PIXELS_8: { const uint8_t *p = row + x * 4; return (LensColor){ p[0], p[1], p[2], p[3] } / 255.0f; }
    case LENS_PIXELS_16: { const uint16_t *p = (const uint16_t *)row + x * 4; return (LensColor){ p[0], p[1], p[2], p[3] } / 65535.0f; }
    case LENS_PIXELS_HALF: { const uint16_t *p = (const uint16_t *)row + x * 4;
        return (LensColor){ s->halves[p[0]], s->halves[p[1]], s->halves[p[2]], s->halves[p[3]] }; }
    }
}

static inline void weights(float t, float w[4]) {
    float t2 = t * t, t3 = t2 * t;
    w[0] = (-t + 2 * t2 - t3) / 2; w[1] = (2 - 5 * t2 + 3 * t3) / 2; w[2] = (t + 4 * t2 - 3 * t3) / 2; w[3] = (t3 - t2) / 2;
}

// The photo at a point, in pixels from the first one's center; past its edges the edge's own pixels go on. Below zero only
// where the photo is: HDR's colors outside sRGB are, but not a dark edge beside a bright light.
static LensColor sample(const Source *s, double x, double y) {
    x = fmin(s->width - 1, fmax(0, x)); y = fmin(s->height - 1, fmax(0, y));
    long left = (long)x, top = (long)y;
    float wx[4], wy[4];
    weights((float)(x - left), wx); weights((float)(y - top), wy);
    LensColor sum = 0, least = 0;
    for (int j = 0; j < 4; ++j) {
        if (wy[j] == 0) continue;
        long row = top + j - 1;
        const uint8_t *line = s->bytes + (size_t)(row < 0 ? 0 : row >= s->height ? s->height - 1 : row) * s->stride;
        LensColor across = 0;
        for (int i = 0; i < 4; ++i) {
            if (wx[i] == 0) continue;
            long column = left + i - 1;
            LensColor p = pixel(s, line, column < 0 ? 0 : column >= s->width ? s->width - 1 : column);
            across += p * wx[i];
            if (i == 1 || i == 2) least = __builtin_elementwise_min(least, p);
        }
        sum += across * wy[j];
    }
    return __builtin_elementwise_max(sum, least);
}

void lens_profile_correct(const uint8_t *source, uint8_t *destination, size_t width, size_t height, size_t stride,
                          LensPixelDepth depth, const LensProfile *profile) {
    const LensProfile lens = *profile;
    const bool bends = lens.scale != 1 || lens.distortion[0] != 0 || lens.distortion[1] != 0 || lens.distortion[2] != 0 || lens.distortion[3] != 0;
    const bool fringes = lens.red[0] != 1 || lens.red[1] != 0 || lens.red[2] != 0 || lens.blue[0] != 1 || lens.blue[1] != 0 || lens.blue[2] != 0;
    const bool lightens = lens.lighten > 0 && (lens.vignetting[0] != 0 || lens.vignetting[1] != 0 || lens.vignetting[2] != 0);
    if (!bends && !fringes && !lightens) {
        for (size_t y = 0; y < height; ++y) memcpy(destination + y * stride, source + y * stride, width * (depth == LENS_PIXELS_8 ? 4 : 8));
        return;
    }
    const Source photo = { source, (long)width, (long)height, stride, depth, depth == LENS_PIXELS_HALF ? half_values() : NULL };
    const double centerX = (width - 1) * 0.5, centerY = (height - 1) * 0.5, radius = hypot((double)width, (double)height) / 2;
    size_t bands = height < 64 ? 1 : 64, rows = (height + bands - 1) / bands;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) { for (size_t y = band * rows; y < (band + 1) * rows && y < height; ++y) {
        uint8_t *out = destination + y * stride;
        const uint8_t *line = source + y * stride;
        for (size_t x = 0; x < width; ++x) {
            double dx = x - centerX, dy = y - centerY, r = 0;
            if (bends) {
                dx *= lens.scale; dy *= lens.scale;
                double factor = distorted(lens.distortion, hypot(dx, dy) / radius);
                dx *= factor; dy *= factor;
            }
            if (fringes || lightens) r = hypot(dx, dy) / radius;
            LensColor color = bends ? sample(&photo, centerX + dx, centerY + dy) : pixel(&photo, line, (long)x);
            float alpha = fminf(1, fmaxf(0, color.w));
            if (alpha <= 0) { memset(out + x * (depth == LENS_PIXELS_8 ? 4 : 8), 0, depth == LENS_PIXELS_8 ? 4 : 8); continue; }
            color /= color.w;
            if (fringes) {
                double red = lens.red[0] + r * (lens.red[1] + r * lens.red[2]), blue = lens.blue[0] + r * (lens.blue[1] + r * lens.blue[2]);
                LensColor there = sample(&photo, centerX + dx * red, centerY + dy * red);
                if (there.w > 0.001f) color.x = there.x / there.w;
                there = sample(&photo, centerX + dx * blue, centerY + dy * blue);
                if (there.w > 0.001f) color.z = there.z / there.w;
            }
            if (lightens) {
                double r2 = r * r, light = 1 + r2 * (lens.vignetting[0] + r2 * (lens.vignetting[1] + r2 * lens.vignetting[2]));
                // A light no lens leaves: measurements carried on past where they were taken.
                float gain = (float)(1 + lens.lighten * (1 / fmin(4, fmax(0.0625, light)) - 1));
                if (gain != 1) for (int c = 0; c < 3; ++c) color[c] = copysignf(encoded(decoded(fabsf(color[c])) * gain), color[c]);
            }
            float most = depth == LENS_PIXELS_HALF ? 65504 : 1, least = depth == LENS_PIXELS_HALF ? -65504 : 0;
            for (int c = 0; c < 3; ++c) color[c] = fminf(most, fmaxf(least, color[c])) * alpha;
            color.w = alpha;
            if (depth == LENS_PIXELS_8) for (int c = 0; c < 4; ++c) out[x * 4 + c] = (uint8_t)lrintf(color[c] * 255);
            else if (depth == LENS_PIXELS_16) for (int c = 0; c < 4; ++c) ((uint16_t *)out)[x * 4 + c] = (uint16_t)lrintf(color[c] * 65535);
            else for (int c = 0; c < 4; ++c) ((uint16_t *)out)[x * 4 + c] = half_bits(color[c]);
        }
    } });
}
