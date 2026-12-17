#ifndef WarpFieldPixels_h
#define WarpFieldPixels_h

#include <stddef.h>
#include <stdint.h>

/// One smooth push of a warp, as Face-Aware Liquify builds a face's from its landmarks: within an ellipse around the
/// center (where |S (q − c)| < 1), a point q moves by (M (q − c) + t), fading to nothing at the ellipse's edge as
/// (1 − |S (q − c)|²)². M scales, stretches or turns what's there; t moves it along.
typedef struct {
    float cx, cy;
    float s00, s01, s10, s11;
    float m00, m01, m10, m11;
    float tx, ty;
} warp_primitive;

/// How far the warp moves the point at x, y: the sum of every primitive's push there.
void warp_field_displacement(const warp_primitive *primitives, int count, float x, float y, float *dx, float *dy);

/// Pixel layouts `warp_field` reads: four components a pixel, in any order.
enum { warp_field_8 = 0, warp_field_16 = 1, warp_field_half = 2 };

/// Redraws the pixels in [x0, x1) × [y0, y1) of `destination` (already a copy of `source`, `rowBytes` apart, rows
/// top-down) from `source`, each from where the warp moved it from, sampled between pixels. `freedom`, when given (a
/// byte a pixel, `freedomRowBytes` apart), holds back each pixel's move by how far it is from 255: a selection's
/// coverage, so nothing outside it moves.
void warp_field(const void *source, void *destination, size_t rowBytes, int width, int height, int format,
                const warp_primitive *primitives, int count, const uint8_t *freedom, size_t freedomRowBytes,
                int x0, int y0, int x1, int y1);

#endif
