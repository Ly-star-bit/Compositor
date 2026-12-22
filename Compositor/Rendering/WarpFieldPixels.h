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

/// Redraws the pixels in [x0, x1) × [y0, y1) of `destination` (already a copy of `source`) from `source`, each from where
/// a grid of moves says it comes from (a liquify layer's). `field` holds `columns` × `rows` moves, two floats each, in
/// cells, one at each cell's middle. `toCell` (a, b, c, d, tx, ty) takes a point in pixels to the grid; `fromCell`
/// (a, b, c, d) takes a move in cells to one in pixels. A pixel outside the grid stays, and sampling is held within the
/// pixels [minX, maxX] × [minY, maxY].
void warp_grid(const void *source, void *destination, size_t rowBytes, int width, int height, int format,
               const float *field, int columns, int rows, const double *toCell, const double *fromCell,
               int minX, int minY, int maxX, int maxY, int x0, int y0, int x1, int y1);

/// The move at (x, y) of a grid of moves, in cells: between the four nearest, held to the grid's edges.
void warp_grid_sample(const float *field, int columns, int rows, float x, float y, float *dx, float *dy);

/// One field for a liquify layer's three warps: the brush's moves (`brush`, or NULL for none) over the body's pushes over
/// the faces', each drawn from what the one before made: the picture's faces are reshaped first, then the bodies, then
/// the brush. `body` and `face` are in the grid's cells, each within its box (minX, minY, maxX, maxY). Writes
/// `columns` × `rows` moves to `combined`.
void warp_grid_compose(float *combined, const float *brush, int columns, int rows,
                       const warp_primitive *body, int bodyCount, const float *bodyBox,
                       const warp_primitive *face, int faceCount, const float *faceBox);

/// The grid's moves spread over a canvas `width` × `height`, two floats a pixel, in pixels: what a brush starts from.
/// `toCell` and `fromCell` as `warp_grid` takes them. A pixel outside the grid gets no move.
void warp_grid_spread(const float *field, int columns, int rows, const double *toCell, const double *fromCell,
                      float *moves, int width, int height);

/// The other way: each cell of the grid whose middle lies in the pixels `moves` covers (`width` × `height` of them at
/// `left`, `top`) takes the move there, turned back into cells. `toPixel` (a, b, c, d, tx, ty) takes a point of the grid
/// to pixels; `toCellMove` (a, b, c, d) a move in pixels to one in cells.
void warp_grid_gather(float *field, int columns, int rows, const double *toPixel, const double *toCellMove,
                      const float *moves, int left, int top, int width, int height);

#endif
