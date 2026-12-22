#include "WarpFieldPixels.h"
#include <dispatch/dispatch.h>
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

void warp_grid_sample(const float *field, int columns, int rows, float x, float y, float *dx, float *dy) {
    // Each move belongs to its cell's middle.
    float gx = fminf(columns - 1, fmaxf(0, x - 0.5f)), gy = fminf(rows - 1, fmaxf(0, y - 0.5f));
    int left = (int)gx, top = (int)gy;
    if (left > columns - 2) left = columns > 1 ? columns - 2 : 0;
    if (top > rows - 2) top = rows > 1 ? rows - 2 : 0;
    int right = columns > 1 ? left + 1 : left, below = rows > 1 ? top + 1 : top;
    float fx = gx - left, fy = gy - top;
    const float *a = field + ((size_t)top * columns + left) * 2, *b = field + ((size_t)top * columns + right) * 2;
    const float *c = field + ((size_t)below * columns + left) * 2, *d = field + ((size_t)below * columns + right) * 2;
    for (int k = 0; k < 2; k++) {
        float upper = a[k] + (b[k] - a[k]) * fx, lower = c[k] + (d[k] - c[k]) * fx;
        *(k ? dy : dx) = upper + (lower - upper) * fy;
    }
}

void warp_grid(const void *source, void *destination, size_t rowBytes, int width, int height, int format,
               const float *field, int columns, int rows, const double *toCell, const double *fromCell,
               int minX, int minY, int maxX, int maxY, int x0, int y0, int x1, int y1) {
    if (width < 2 || height < 2 || columns < 1 || rows < 1) return;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > width) x1 = width;
    if (y1 > height) y1 = height;
    if (minX < 0) minX = 0;
    if (minY < 0) minY = 0;
    if (maxX > width - 1) maxX = width - 1;
    if (maxY > height - 1) maxY = height - 1;
    if (x1 <= x0 || y1 <= y0 || maxX < minX || maxY < minY) return;
    const int band = 32, bands = (y1 - y0 + band - 1) / band;
    dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t index) {
        int first = y0 + (int)index * band, last = first + band < y1 ? first + band : y1;
        for (int y = first; y < last; y++) {
            for (int x = x0; x < x1; x++) {
                double px = x + 0.5, py = y + 0.5;
                double cx = toCell[0] * px + toCell[2] * py + toCell[4], cy = toCell[1] * px + toCell[3] * py + toCell[5];
                if (cx < 0 || cy < 0 || cx > columns || cy > rows) continue;
                float vx, vy;
                warp_grid_sample(field, columns, rows, (float)cx, (float)cy, &vx, &vy);
                if (vx == 0 && vy == 0) continue;
                double mx = fromCell[0] * vx + fromCell[2] * vy, my = fromCell[1] * vx + fromCell[3] * vy;
                float sx = fminf(maxX, fmaxf(minX, (float)(x + mx))), sy = fminf(maxY, fmaxf(minY, (float)(y + my)));
                int left = (int)sx, top = (int)sy;
                if (left > width - 2) left = width - 2;
                if (top > height - 2) top = height - 2;
                float fx = sx - left, fy = sy - top;
                switch (format) {
                case warp_field_8: WARP_SAMPLE(uint8_t, LOAD_PLAIN, store8) break;
                case warp_field_16: WARP_SAMPLE(uint16_t, LOAD_PLAIN, store16) break;
                case warp_field_half: WARP_SAMPLE(_Float16, LOAD_PLAIN, storeHalf) break;
                default: break;
                }
            }
        }
    });
}

static inline int within(float x, float y, const float *box) {
    return x >= box[0] && y >= box[1] && x <= box[2] && y <= box[3];
}

void warp_grid_compose(float *combined, const float *brush, int columns, int rows,
                       const warp_primitive *body, int bodyCount, const float *bodyBox,
                       const warp_primitive *face, int faceCount, const float *faceBox) {
    if (columns < 1 || rows < 1) return;
    dispatch_apply(rows, DISPATCH_APPLY_AUTO, ^(size_t y) {
        for (int x = 0; x < columns; x++) {
            size_t index = (y * columns + x) * 2;
            float cx = x + 0.5f, cy = y + 0.5f;
            float px = cx, py = cy;
            if (brush) { px += brush[index]; py += brush[index + 1]; }
            // A push draws each point from itself less the displacement there, and nothing past its reach.
            float dx, dy;
            if (bodyCount > 0 && within(px, py, bodyBox)) {
                warp_field_displacement(body, bodyCount, px, py, &dx, &dy);
                px -= dx;
                py -= dy;
            }
            if (faceCount > 0 && within(px, py, faceBox)) {
                warp_field_displacement(face, faceCount, px, py, &dx, &dy);
                px -= dx;
                py -= dy;
            }
            float mx = px - cx, my = py - cy;
            combined[index] = isfinite(mx) ? mx : 0;
            combined[index + 1] = isfinite(my) ? my : 0;
        }
    });
}

void warp_grid_spread(const float *field, int columns, int rows, const double *toCell, const double *fromCell,
                      float *moves, int width, int height) {
    if (columns < 1 || rows < 1 || width < 1 || height < 1) return;
    dispatch_apply(height, DISPATCH_APPLY_AUTO, ^(size_t y) {
        float *row = moves + y * width * 2;
        for (int x = 0; x < width; x++) {
            double px = x + 0.5, py = y + 0.5;
            double cx = toCell[0] * px + toCell[2] * py + toCell[4], cy = toCell[1] * px + toCell[3] * py + toCell[5];
            float vx = 0, vy = 0;
            if (cx >= 0 && cy >= 0 && cx <= columns && cy <= rows)
                warp_grid_sample(field, columns, rows, (float)cx, (float)cy, &vx, &vy);
            row[x * 2] = (float)(fromCell[0] * vx + fromCell[2] * vy);
            row[x * 2 + 1] = (float)(fromCell[1] * vx + fromCell[3] * vy);
        }
    });
}

void warp_grid_gather(float *field, int columns, int rows, const double *toPixel, const double *toCellMove,
                      const float *moves, int left, int top, int width, int height) {
    if (columns < 1 || rows < 1 || width < 1 || height < 1) return;
    dispatch_apply(rows, DISPATCH_APPLY_AUTO, ^(size_t j) {
        for (int i = 0; i < columns; i++) {
            double cx = i + 0.5, cy = j + 0.5;
            double px = toPixel[0] * cx + toPixel[2] * cy + toPixel[4], py = toPixel[1] * cx + toPixel[3] * cy + toPixel[5];
            if (px < left || py < top || px > left + width || py > top + height) continue;
            float mx, my;
            warp_grid_sample(moves, width, height, (float)(px - left), (float)(py - top), &mx, &my);
            field[(j * columns + i) * 2] = (float)(toCellMove[0] * mx + toCellMove[2] * my);
            field[(j * columns + i) * 2 + 1] = (float)(toCellMove[1] * mx + toCellMove[3] * my);
        }
    });
}
