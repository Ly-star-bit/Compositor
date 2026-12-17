#include "RetouchPixels.h"
#include <math.h>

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
