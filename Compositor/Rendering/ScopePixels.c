#include "ScopePixels.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { bands = 8 };

// Which column of the mask each of the picture's reads.
static uint32_t *mask_columns(const ScopeSource *source) {
    if (!source->mask) return NULL;
    uint32_t *columns = malloc(source->width * sizeof(uint32_t));
    if (columns) for (size_t x = 0; x < source->width; ++x) columns[x] = (uint32_t)(x * source->maskWidth / source->width);
    return columns;
}

static inline const uint8_t *mask_row(const ScopeSource *source, size_t y) {
    return source->mask ? source->mask + y * source->maskHeight / source->height * source->maskWidth : NULL;
}

// How much a pixel counts, and its straight colors. Nothing where it's clear.
static inline uint32_t read_pixel(const uint8_t *p, const uint8_t *covered, const uint32_t *columns, size_t x, int rgb[3]) {
    uint32_t alpha = p[3], weight = covered ? (alpha * covered[columns[x]] + 127) / 255 : alpha;
    if (!weight) return 0;
    if (alpha == 255) {
        for (int c = 0; c < 3; ++c) rgb[c] = p[c];
    } else {
        for (int c = 0; c < 3; ++c) {
            uint32_t straight = (p[c] * 510u + alpha) / (2 * alpha);
            rgb[c] = straight > 255 ? 255 : (int)straight;
        }
    }
    return weight;
}

// The rows of a band that are read.
static inline size_t first_row(size_t band, size_t rows, size_t step) { return (band * rows / bands + step - 1) / step * step; }

void scope_histogram(const ScopeSource *source, double *bins) {
    uint64_t *parts = calloc(bands * 768, sizeof(uint64_t));
    uint32_t *columns = mask_columns(source);
    if (parts && (columns || !source->mask)) {
        const ScopeSource from = *source;
        size_t step = from.step > 0 ? from.step : 1;
        dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
            uint64_t *part = parts + band * 768;
            for (size_t y = first_row(band, from.height, step); y < (band + 1) * from.height / bands; y += step) {
                const uint8_t *row = from.rgba + y * from.stride, *covered = mask_row(&from, y);
                for (size_t x = 0; x < from.width; x += step) {
                    int rgb[3];
                    uint32_t weight = read_pixel(row + x * 4, covered, columns, x, rgb);
                    if (!weight) continue;
                    for (int c = 0; c < 3; ++c) part[c * 256 + rgb[c]] += weight;
                }
            }
        });
        for (size_t i = 0; i < 768; ++i) {
            uint64_t sum = 0;
            for (int band = 0; band < bands; ++band) sum += parts[band * 768 + i];
            bins[i] += (double)sum / 255;
        }
    }
    free(columns);
    free(parts);
}

static inline int brightness_of(const int rgb[3]) { return (13933 * rgb[0] + 46871 * rgb[1] + 4732 * rgb[2] + 32768) >> 16; }

void scope_waves(const ScopeSource *source, int columns, uint32_t *cells, uint32_t *full) {
    if (columns <= 0) return;
    uint32_t *covers = mask_columns(source);
    if (covers || !source->mask) {
        const ScopeSource from = *source;
        size_t step = from.step > 0 ? from.step : 1;
        // Split across, not down: each part has columns of its own then, and none has to be added up.
        dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
            size_t first = band * columns / bands, last = (band + 1) * columns / bands;
            // The picture's columns that go into those: the ones with x * columns / width in first..<last.
            size_t left = (first * from.width + columns - 1) / columns, right = (last * from.width + columns - 1) / columns;
            left = (left + step - 1) / step * step;
            for (size_t x = left; x < right; x += step) full[x * columns / from.width] += (uint32_t)((from.height + step - 1) / step) * 255;
            for (size_t y = 0; y < from.height; y += step) {
                const uint8_t *row = from.rgba + y * from.stride, *covered = mask_row(&from, y);
                for (size_t x = left; x < right; x += step) {
                    int rgb[3];
                    uint32_t weight = read_pixel(row + x * 4, covered, covers, x, rgb);
                    if (!weight) continue;
                    uint32_t *column = cells + x * columns / from.width * 4;
                    size_t line = (size_t)columns * 4;
                    for (int c = 0; c < 3; ++c) column[(255 - rgb[c]) * line + c] += weight;
                    column[(255 - brightness_of(rgb)) * line + 3] += weight;
                }
            }
        });
    }
    free(covers);
}

double scope_colors(const ScopeSource *source, double reach, int side, uint32_t *cells) {
    if (side <= 0 || !(reach > 0)) return 0;
    size_t count = (size_t)side * side;
    uint32_t *parts = calloc(bands * count, sizeof(uint32_t)), *covers = mask_columns(source);
    double sum = 0;
    if (parts && (covers || !source->mask)) {
        const ScopeSource from = *source;
        size_t step = from.step > 0 ? from.step : 1;
        uint64_t totals[bands] = {0}, *total = totals;
        const float scale = (float)(side / (2 * reach) / 255), middle = side / 2.f;
        dispatch_apply(bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
            uint32_t *part = parts + band * count;
            uint64_t counted = 0;
            for (size_t y = first_row(band, from.height, step); y < (band + 1) * from.height / bands; y += step) {
                const uint8_t *row = from.rgba + y * from.stride, *covered = mask_row(&from, y);
                for (size_t x = 0; x < from.width; x += step) {
                    int rgb[3];
                    uint32_t weight = read_pixel(row + x * 4, covered, covers, x, rgb);
                    if (!weight) continue;
                    counted += weight;
                    float light = 0.2126f * rgb[0] + 0.7152f * rgb[1] + 0.0722f * rgb[2];
                    float across = middle + (rgb[2] - light) / 1.8556f * scale, down = middle - (rgb[0] - light) / 1.5748f * scale;
                    if (across < 0 || down < 0 || across >= side || down >= side) continue;
                    part[(size_t)down * side + (size_t)across] += weight;
                }
            }
            total[band] = counted;
        });
        for (int band = 0; band < bands; ++band) {
            const uint32_t *part = parts + band * count;
            for (size_t i = 0; i < count; ++i) cells[i] += part[i];
            sum += (double)totals[band];
        }
    }
    free(covers);
    free(parts);
    return sum;
}

// From how much there is, 1 for what an even spread would leave everywhere, to how strongly it's drawn. By a fixed rule, not by
// the densest cell: that one's changes would have everything else flicker while a slider moves, and a gray backdrop hid the rest.
static inline float strength(float amount, float half) {
    float root = sqrtf(amount);
    return root / (root + half);
}

void scope_paint_wave(const uint32_t *cells, const uint32_t *full, int columns, int channel, double gain, const float color[3], uint8_t *rgba) {
    for (int line = 0; line < 256; ++line) {
        const uint32_t *from = cells + (size_t)line * columns * 4 + channel;
        uint8_t *to = rgba + (size_t)line * columns * 4;
        for (int x = 0; x < columns; ++x, to += 4) {
            uint32_t there = from[x * 4];
            if (!there || !full[x]) { memset(to, 0, 4); continue; }
            float alpha = strength((float)(256 * gain) * there / full[x], 1.1f) * 255;
            for (int c = 0; c < 3; ++c) to[c] = (uint8_t)(color[c] * alpha + 0.5f);
            to[3] = (uint8_t)(alpha + 0.5f);
        }
    }
}

void scope_paint_colors(const uint32_t *cells, double total, double reach, int side, float brightness, const float *only, uint8_t *rgba) {
    memset(rgba, 0, (size_t)side * side * 4);
    if (!(total > 0)) return;
    // Evened with their neighbors: 8-bit colors only come to some of the cells, and left a pattern of dots.
    const float even = (float)((double)side * side / total / 16);
    for (int y = 0; y < side; ++y) {
        const uint32_t *rows[3] = { cells + (size_t)(y ? y - 1 : 0) * side, cells + (size_t)y * side, cells + (size_t)(y < side - 1 ? y + 1 : y) * side };
        for (int x = 0; x < side; ++x) {
            int left = x ? x - 1 : 0, right = x < side - 1 ? x + 1 : x;
            float sum = 0;
            for (int k = 0; k < 3; ++k) sum += (k == 1 ? 2.f : 1.f) * ((float)rows[k][left] + 2.f * rows[k][x] + (float)rows[k][right]);
            if (sum <= 0) continue;
            float alpha = strength(sum * even, 2.5f);
            uint8_t *to = rgba + ((size_t)y * side + x) * 4;
            to[3] = (uint8_t)(alpha * 255 + 0.5f);
            if (only) {
                for (int c = 0; c < 3; ++c) to[c] = (uint8_t)(only[c] * alpha * 255 + 0.5f);
                continue;
            }
            float blue = (float)((x + 0.5) / side * 2 - 1) * (float)reach, red = (float)(1 - (y + 0.5) / side * 2) * (float)reach;
            // Stronger than they are, so that skin and other quiet colors can be told apart.
            float far = hypotf(blue, red), more = far > 0 ? fminf(3.f, 0.45f / far) : 0;
            blue *= more; red *= more;
            float rgb[3] = { brightness + 1.5748f * red, brightness - 0.1873f * blue - 0.4681f * red, brightness + 1.8556f * blue };
            for (int c = 0; c < 3; ++c) to[c] = (uint8_t)(fminf(1, fmaxf(0, rgb[c])) * alpha * 255 + 0.5f);
        }
    }
}
