#include "WarpFieldPixels.h"
#include <math.h>

void warp_field_displacement(const warp_primitive *primitives, int count, float x, float y, float *dx, float *dy) {
    float sx = 0, sy = 0;
    for (int i = 0; i < count; i++) {
        const warp_primitive *p = primitives + i;
        float ox = x - p->cx, oy = y - p->cy;
        float a = p->s00 * ox + p->s01 * oy, b = p->s10 * ox + p->s11 * oy;
        float t = a * a + b * b;
        if (t >= 1) continue;
        float fade = (1 - t) * (1 - t);
        sx += (p->m00 * ox + p->m01 * oy + p->tx) * fade;
        sy += (p->m10 * ox + p->m11 * oy + p->ty) * fade;
    }
    *dx = sx;
    *dy = sy;
}

// Bilinear between the four pixels around (fx, fy) from row `top`, column `left`, each of the four components.
#define WARP_SAMPLE(TYPE, LOAD, STORE)                                                                                \
    {                                                                                                                 \
        const TYPE *a = (const TYPE *)((const uint8_t *)source + (size_t)top * rowBytes) + (size_t)left * 4;          \
        const TYPE *b = (const TYPE *)((const uint8_t *)source + (size_t)(top + 1) * rowBytes) + (size_t)left * 4;    \
        TYPE *out = (TYPE *)((uint8_t *)destination + (size_t)y * rowBytes) + (size_t)x * 4;                          \
        for (int k = 0; k < 4; k++) {                                                                                 \
            float upper = LOAD(a[k]) + (LOAD(a[k + 4]) - LOAD(a[k])) * fx;                                            \
            float lower = LOAD(b[k]) + (LOAD(b[k + 4]) - LOAD(b[k])) * fx;                                            \
            out[k] = STORE(upper + (lower - upper) * fy);                                                             \
        }                                                                                                             \
    }

#define LOAD_PLAIN(v) ((float)(v))
static inline uint8_t store8(float v) { return (uint8_t)fminf(255, fmaxf(0, roundf(v))); }
static inline uint16_t store16(float v) { return (uint16_t)fminf(65535, fmaxf(0, roundf(v))); }
static inline _Float16 storeHalf(float v) { return (_Float16)v; }

void warp_field(const void *source, void *destination, size_t rowBytes, int width, int height, int format,
                const warp_primitive *primitives, int count, const uint8_t *freedom, size_t freedomRowBytes,
                int x0, int y0, int x1, int y1) {
    if (width < 2 || height < 2 || count <= 0) return;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > width) x1 = width;
    if (y1 > height) y1 = height;
    for (int y = y0; y < y1; y++) {
        for (int x = x0; x < x1; x++) {
            float dx, dy;
            // Each pixel's center.
            warp_field_displacement(primitives, count, x + 0.5f, y + 0.5f, &dx, &dy);
            if (freedom) {
                float free = freedom[(size_t)y * freedomRowBytes + x] / 255.0f;
                dx *= free;
                dy *= free;
            }
            if (dx == 0 && dy == 0) continue;
            // Drawn from where it came from: its center less the move, back in pixel indices; held to the edges.
            float sx = fminf(width - 1, fmaxf(0, x - dx)), sy = fminf(height - 1, fmaxf(0, y - dy));
            int left = (int)sx, top = (int)sy;
            if (left > width - 2) left = width - 2;
            if (top > height - 2) top = height - 2;
            float fx = sx - left, fy = sy - top;
            switch (format) {
            case warp_field_8: WARP_SAMPLE(uint8_t, LOAD_PLAIN, store8) break;
            case warp_field_16: WARP_SAMPLE(uint16_t, LOAD_PLAIN, store16) break;
            case warp_field_half: WARP_SAMPLE(_Float16, LOAD_PLAIN, storeHalf) break;
            default: return;
            }
        }
    }
}
