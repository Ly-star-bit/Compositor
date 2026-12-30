#include "RetouchPixels.h"
#include <math.h>
#include <string.h>

// The two depths share each loop; `TOP` is a channel's white.
#define HIGH(NAME, TYPE, TOP) \
void NAME(TYPE *original, const TYPE *low, size_t rowBytes, int width, int height) { \
    const float top = TOP; \
    for (int y = 0; y < height; ++y) { \
        TYPE *o = (TYPE *)((uint8_t *)original + y * rowBytes); \
        const TYPE *l = (const TYPE *)((const uint8_t *)low + y * rowBytes); \
        for (int x = 0; x < width; ++x, o += 4, l += 4) { \
            float alpha = o[3]; \
            if (alpha <= 0) { o[0] = o[1] = o[2] = 0; continue; } \
            /* Colors unpremultiplied, the low layer's by its own alpha (spread by the blur near an outline). */ \
            float lowAlpha = l[3] > 0 ? l[3] : alpha; \
            for (int c = 0; c < 3; ++c) { \
                float color = fminf(top, o[c] * top / alpha), under = fminf(top, l[c] * top / lowAlpha); \
                float high = rintf((color - under + top) * 0.5f); \
                o[c] = (TYPE)fminf(alpha, fmaxf(0, rintf(high * alpha / top))); \
            } \
        } \
    } \
}
HIGH(retouch_high8, uint8_t, 255.0f)
HIGH(retouch_high16, uint16_t, 65535.0f)

#define SMOOTH(NAME, TYPE, TOP) \
void NAME(TYPE *original, const TYPE *fine, const TYPE *broad, size_t rowBytes, int width, int height, \
          float texture, float threshold) { \
    const float top = TOP, reach = fmaxf(threshold, 1e-4f); \
    for (int y = 0; y < height; ++y) { \
        TYPE *o = (TYPE *)((uint8_t *)original + y * rowBytes); \
        const TYPE *f = (const TYPE *)((const uint8_t *)fine + y * rowBytes); \
        const TYPE *b = (const TYPE *)((const uint8_t *)broad + y * rowBytes); \
        for (int x = 0; x < width; ++x, o += 4, f += 4, b += 4) { \
            float alpha = o[3]; \
            if (alpha <= 0) continue; \
            float fa = f[3] > 0 ? f[3] : alpha, ba = b[3] > 0 ? b[3] : alpha; \
            float color[3], smooth[3], band[3]; \
            for (int c = 0; c < 3; ++c) { \
                color[c] = fminf(1, o[c] / alpha); \
                smooth[c] = fminf(1, f[c] / fa); \
                band[c] = fminf(1, b[c] / ba) - smooth[c]; \
            } \
            /* How far the band moves lightness: a blotch moves it a little and goes; a feature's edge moves it a */ \
            /* lot and stays, so no halo follows the eyes or the face's outline. */ \
            float lightness = 0.299f * band[0] + 0.587f * band[1] + 0.114f * band[2]; \
            float ratio = lightness / reach, keep = expf(-ratio * ratio); \
            /* Lighter than around it (band below zero) is mostly shine and the face's highlights, which give it its */ \
            /* shape: half of that goes, where a dark blemish or blotch goes whole. */ \
            if (lightness < 0) keep *= 0.5f; \
            for (int c = 0; c < 3; ++c) { \
                float value = smooth[c] + texture * (color[c] - smooth[c]) + keep * band[c]; \
                o[c] = (TYPE)fminf(alpha, fmaxf(0, rintf(fminf(1, fmaxf(0, value)) * alpha))); \
            } \
        } \
    } \
}
SMOOTH(retouch_smooth8, uint8_t, 255.0f)
SMOOTH(retouch_smooth16, uint16_t, 65535.0f)

static inline int within(int i, int count) { return i < 0 ? 0 : i >= count ? count - 1 : i; }

void mask_box_rows(const uint8_t *source, uint8_t *target, int width, int radius, int x0, int x1, int y0, int y1) {
    const float size = radius * 2 + 1;
    // The sums a stretch at a time, one from the last, then their averages side by side.
    enum { STRETCH = 512 };
    int32_t sums[STRETCH];
    // Between these columns the box is all inside the row.
    const int inside = radius < x0 ? x0 : radius > x1 ? x1 : radius, outside = width - radius - 1 < inside ? inside : width - radius - 1 > x1 ? x1 : width - radius - 1;
    for (int y = y0; y < y1; ++y) {
        const uint8_t *s = source + (size_t)y * width;
        uint8_t *t = target + (size_t)y * width;
        int32_t sum = 0;
        for (int k = x0 - radius; k <= x0 + radius; ++k) sum += s[within(k, width)];
        for (int from = x0; from < x1; from += STRETCH) {
            const int to = x1 - from < STRETCH ? x1 : from + STRETCH;
            int x = from;
            for (; x < to && x < inside; ++x) { sums[x - from] = sum; sum += s[within(x + radius + 1, width)] - s[within(x - radius, width)]; }
            for (; x < to && x < outside; ++x) { sums[x - from] = sum; sum += s[x + radius + 1] - s[x - radius]; }
            for (; x < to; ++x) { sums[x - from] = sum; sum += s[within(x + radius + 1, width)] - s[within(x - radius, width)]; }
            for (int i = 0; i < to - from; ++i) t[from + i] = (uint8_t)(int32_t)(sums[i] / size + 0.5f);
        }
    }
}

void mask_box_columns(const uint8_t *source, uint8_t *target, int32_t *restrict sums, int width, int height, int radius,
                      int x0, int x1, int y0, int y1) {
    const float size = radius * 2 + 1;
    const int count = x1 - x0;
    memset(sums, 0, count * sizeof(int32_t));
    for (int k = y0 - radius; k <= y0 + radius; ++k) {
        const uint8_t *s = source + (size_t)within(k, height) * width + x0;
        for (int x = 0; x < count; ++x) sums[x] += s[x];
    }
    for (int y = y0; y < y1; ++y) {
        uint8_t *restrict t = target + (size_t)y * width + x0;
        const uint8_t *in = source + (size_t)within(y + radius + 1, height) * width + x0;
        const uint8_t *out = source + (size_t)within(y - radius, height) * width + x0;
        for (int x = 0; x < count; ++x) t[x] = (uint8_t)(int32_t)(sums[x] / size + 0.5f);
        for (int x = 0; x < count; ++x) sums[x] += in[x] - out[x];
    }
}
