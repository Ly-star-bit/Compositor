#include "StrayPixels.h"
#include "HealPixels.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static void in_rows(long count, long band, void (^body)(long from, long to)) {
    if (count <= 0) return;
    dispatch_apply((size_t)((count + band - 1) / band), DISPATCH_APPLY_AUTO, ^(size_t i) {
        long from = (long)i * band;
        body(from, from + band < count ? from + band : count);
    });
}

static inline long clampl(long v, long low, long high) { return v < low ? low : (v > high ? high : v); }
static inline float clampf(float v, float low, float high) { return v < low ? low : (v > high ? high : v); }
static inline float smooth(float v, float low, float high) {
    float t = clampf((v - low) / (high - low), 0, 1);
    return t * t * (3 - 2 * t);
}

// Values on a coarse grid, `n` a cell, `n` 8 at most; `weight` how much of each is known.
typedef struct { long size, w, h; int n; float *value, *weight; } grid;

static int make_grid(grid *g, long size, long w, long h, int n) {
    g->size = size; g->w = (w + size - 1) / size; g->h = (h + size - 1) / size; g->n = n;
    g->value = calloc((size_t)(g->w * g->h * n), sizeof(float));
    g->weight = calloc((size_t)(g->w * g->h), sizeof(float));
    return g->value && g->weight ? 0 : -1;
}
static void free_grid(grid *g) { free(g->value); free(g->weight); g->value = g->weight = NULL; }

// Cells with nothing known take the nearest that have, through ever smaller copies.
static int spread(float *value, float *weight, long w, long h, int n) {
    if (w <= 1 && h <= 1) return 0;
    long cw = (w + 1) / 2, ch = (h + 1) / 2;
    float *v = calloc((size_t)(cw * ch * n), sizeof(float)), *k = calloc((size_t)(cw * ch), sizeof(float));
    if (!v || !k) { free(v); free(k); return -1; }
    for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) {
        long from = y * w + x, to = (y / 2) * cw + x / 2;
        k[to] += weight[from];
        for (int c = 0; c < n; ++c) v[to * n + c] += value[from * n + c] * weight[from];
    }
    for (long i = 0; i < cw * ch; ++i) if (k[i] > 0) {
        for (int c = 0; c < n; ++c) v[i * n + c] /= k[i];
        k[i] = fminf(1, k[i]);
    }
    int status = spread(v, k, cw, ch, n);
    if (status == 0) {
        for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) {
            long at = y * w + x;
            if (weight[at] >= 1) continue;
            float fx = (x + 0.5f) / 2 - 0.5f, fy = (y + 0.5f) / 2 - 0.5f;
            long x0 = (long)floorf(fx), y0 = (long)floorf(fy);
            fx -= x0; fy -= y0;
            for (int c = 0; c < n; ++c) {
                float sum = 0;
                for (int j = 0; j < 2; ++j) for (int i = 0; i < 2; ++i) {
                    sum += (i ? fx : 1 - fx) * (j ? fy : 1 - fy) * v[(clampl(y0 + j, 0, ch - 1) * cw + clampl(x0 + i, 0, cw - 1)) * n + c];
                }
                value[at * n + c] += (sum - value[at * n + c]) * (1 - weight[at]);
            }
            weight[at] = 1;
        }
    }
    free(v); free(k);
    return status;
}

static inline void read_grid(const grid *g, long x, long y, float *out) {
    float fx = (x + 0.5f) / g->size - 0.5f, fy = (y + 0.5f) / g->size - 0.5f;
    long x0 = (long)floorf(fx), y0 = (long)floorf(fy);
    fx -= x0; fy -= y0;
    for (int c = 0; c < g->n; ++c) out[c] = 0;
    for (int j = 0; j < 2; ++j) for (int i = 0; i < 2; ++i) {
        const float *v = g->value + (clampl(y0 + j, 0, g->h - 1) * g->w + clampl(x0 + i, 0, g->w - 1)) * g->n;
        float k = (i ? fx : 1 - fx) * (j ? fy : 1 - fy);
        for (int c = 0; c < g->n; ++c) out[c] += k * v[c];
    }
}

static int by_value(const void *a, const void *b) { float x = *(const float *)a, y = *(const float *)b; return (x > y) - (x < y); }

// Each known cell takes a low value of those about it: what the backdrop is like all over there, rather than by the few
// cells strands cross.
static int settle(grid *g) {
    float *out = malloc((size_t)(g->w * g->h) * sizeof(float));
    if (!out) return -1;
    in_rows(g->h, 4, ^(long from, long to) {
        float about[81];
        for (long y = from; y < to; ++y) for (long x = 0; x < g->w; ++x) {
            size_t count = 0;
            for (long j = -4; j <= 4; ++j) for (long i = -4; i <= 4; ++i) {
                long nx = x + i, ny = y + j;
                if (nx >= 0 && ny >= 0 && nx < g->w && ny < g->h && g->weight[ny * g->w + nx] > 0.3f) about[count++] = g->value[ny * g->w + nx];
            }
            qsort(about, count, sizeof(float), by_value);
            out[y * g->w + x] = count ? about[count * 2 / 5] : g->value[y * g->w + x];
        }
    });
    memcpy(g->value, out, (size_t)(g->w * g->h) * sizeof(float));
    free(out);
    return 0;
}

// Means over a square `r` pixels each way, in place.
static int box(float *plane, long w, long h, long r) {
    float *scratch = malloc((size_t)(w * h) * sizeof(float));
    if (!scratch) return -1;
    float k = 1.0f / (2 * r + 1);
    in_rows(h, 16, ^(long from, long to) {
        for (long y = from; y < to; ++y) {
            const float *in = plane + y * w; float *o = scratch + y * w;
            double sum = 0;
            for (long x = -r; x <= r; ++x) sum += in[clampl(x, 0, w - 1)];
            for (long x = 0; x < w; ++x) { o[x] = (float)sum * k; sum += in[clampl(x + r + 1, 0, w - 1)] - in[clampl(x - r, 0, w - 1)]; }
        }
    });
    in_rows(w, 32, ^(long from, long to) {
        long n = to - from;
        double *sum = calloc((size_t)n, sizeof(double));
        if (!sum) return;
        for (long y = -r; y <= r; ++y) for (long x = 0; x < n; ++x) sum[x] += scratch[clampl(y, 0, h - 1) * w + from + x];
        for (long y = 0; y < h; ++y) {
            const float *in = scratch + clampl(y + r + 1, 0, h - 1) * w + from, *gone = scratch + clampl(y - r, 0, h - 1) * w + from;
            for (long x = 0; x < n; ++x) { plane[y * w + from + x] = (float)sum[x] * k; sum[x] += in[x] - gone[x]; }
        }
        free(sum);
    });
    free(scratch);
    return 0;
}

// Each pixel's distance from the nearest marked one, near enough.
static void distances(float *d, long w, long h) {
    const float s = 1, q = 1.4142f;
    for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) {
        float v = d[y * w + x];
        if (x > 0) v = fminf(v, d[y * w + x - 1] + s);
        if (y > 0) {
            v = fminf(v, d[(y - 1) * w + x] + s);
            if (x > 0) v = fminf(v, d[(y - 1) * w + x - 1] + q);
            if (x < w - 1) v = fminf(v, d[(y - 1) * w + x + 1] + q);
        }
        d[y * w + x] = v;
    }
    for (long y = h - 1; y >= 0; --y) for (long x = w - 1; x >= 0; --x) {
        float v = d[y * w + x];
        if (x < w - 1) v = fminf(v, d[y * w + x + 1] + s);
        if (y < h - 1) {
            v = fminf(v, d[(y + 1) * w + x] + s);
            if (x < w - 1) v = fminf(v, d[(y + 1) * w + x + 1] + q);
            if (x > 0) v = fminf(v, d[(y + 1) * w + x - 1] + q);
        }
        d[y * w + x] = v;
    }
}

enum { directions = 16, rooted = 30 };
typedef struct { long count; long middle[64], left[64], right[64]; } probe;

// Each step of a probe as how far across and down: its middle, left and right.
typedef struct { long count; long across[3][64], down[3][64]; } probe_steps;

// The same probes at a pixel near the picture's border, which carries on beyond it.
static void close_up(const probe_steps *steps, probe *probes, long x, long y, long w, long h) {
    for (int d = 0; d < directions; ++d) {
        long *lists[3] = {probes[d].middle, probes[d].left, probes[d].right};
        for (int side = 0; side < 3; ++side) for (long k = 0; k < steps[d].count; ++k) {
            lists[side][k] = (clampl(y + steps[d].down[side][k], 0, h - 1) - y) * w + clampl(x + steps[d].across[side][k], 0, w - 1) - x;
        }
        probes[d].count = steps[d].count;
    }
}

// How far the line through `p` stands out from both its sides, in the direction it does so most; `sign` -1 for lines lower
// than their sides.
static inline float line(const float *p, const probe *probes, float sign) {
    float best = 0;
    for (int d = 0; d < directions; ++d) {
        const probe *t = probes + d;
        float m = 0, l = 0, r = 0;
        for (long k = 0; k < t->count; ++k) { m += p[t->middle[k]]; l += p[t->left[k]]; r += p[t->right[k]]; }
        float over = sign > 0 ? m - fmaxf(l, r) : fminf(l, r) - m;
        over /= t->count;
        if (over > best) best = over;
    }
    return best;
}

// The same of the picture itself, how far its colors go along `toward`: a step in the backdrop, read against a backdrop
// smoothed over it, looks like a line, and isn't one.
static inline float plain_line(const uint8_t *rgba, size_t stride, long w, long i, const probe *probes, const float toward[3], float *any) {
    float best = 0;
    *any = 0;
    for (int d = 0; d < directions; ++d) {
        const probe *t = probes + d;
        const long *lists[3] = {t->middle, t->left, t->right};
        float at[3];
        for (int side = 0; side < 3; ++side) {
            long sum[3] = {0, 0, 0};
            for (long k = 0; k < t->count; ++k) {
                long q = i + lists[side][k];
                const uint8_t *p = rgba + (size_t)(q / w) * stride + (q % w) * 4;
                sum[0] += p[0]; sum[1] += p[1]; sum[2] += p[2];
            }
            at[side] = (sum[0] * toward[0] + sum[1] * toward[1] + sum[2] * toward[2]) / (255.0f * t->count);
        }
        // Between two different things, as along a skyline, a line is more likely their edge's.
        float over = at[0] - fmaxf(at[1], at[2]);
        if (over > *any) *any = over;
        over -= 0.5f * fabsf(at[1] - at[2]);
        if (over > best) best = over;
    }
    return best;
}

// Whether `p` is neither backdrop nor hair over it, nor hair darker than most: something worn.
static inline int worn(const uint8_t *p, const float *back, const float *hair) {
    float whole = 0, beside = 1e9f;
    for (int c = 0; c < 3; ++c) whole += (p[c] / 255.0f - back[c]) * (p[c] / 255.0f - back[c]);
    if (whole < 0.02f) return 0;
    for (int dark = 0; dark < 2; ++dark) {
        float along = 0, length = 1e-6f, off = 0;
        for (int c = 0; c < 3; ++c) { float d = (dark ? 0 : hair[c]) - back[c]; along += (p[c] / 255.0f - back[c]) * d; length += d * d; }
        along = fmaxf(0, along / length);
        for (int c = 0; c < 3; ++c) { float d = p[c] / 255.0f - back[c] - along * ((dark ? 0 : hair[c]) - back[c]); off += d * d; }
        beside = fminf(beside, off);
    }
    return beside > 0.25f * whole;
}

int stray_find(const uint8_t *rgba, size_t stride, const uint8_t *person, const uint8_t *hair, const uint8_t *guarded,
               size_t width, size_t height, float thickness, float reach, float *strength, uint8_t *share, uint8_t *density, float *busy) {
    long w = (long)width, h = (long)height, n = w * h, size = clampl(lroundf(2 * thickness + 3), 6, 64);
    *busy = 0;
    memset(strength, 0, (size_t)n * sizeof(float));
    grid hairs = {0}, back = {0}, noise = {0}, bare = {0};
    float *unlike = NULL;
    float *far = malloc((size_t)n * sizeof(float)), *part = malloc((size_t)n * sizeof(float)), *near = malloc((size_t)n * sizeof(float));
    float *mass = malloc((size_t)n * sizeof(float));
    uint8_t *lit = malloc((size_t)n), *solid = calloc((size_t)n, 1);
    int status = -1;
    if (!far || !part || !near || !mass || !lit || !solid || make_grid(&hairs, size, w, h, 3) || make_grid(&back, size, w, h, 3) || make_grid(&noise, size, w, h, 1) || make_grid(&bare, size, w, h, 3)) goto done;

    for (long i = 0; i < n; ++i) far[i] = person[i] > 128 && hair[i] > 128 ? 0 : 1e9f;
    distances(far, w, h);
    // The hair's color, from what is surely hair.
    long cells = hairs.w * hairs.h;
    grid *hairGrid = &hairs, *backGrid = &back, *noiseGrid = &noise, *bareGrid = &bare;
    in_rows(cells, 64, ^(long from, long to) {
        for (long cell = from; cell < to; ++cell) {
            long cx = cell % hairGrid->w * size, cy = cell / hairGrid->w * size, count = 0;
            float sum[3] = {0, 0, 0};
            for (long y = cy; y < cy + size && y < h; ++y) for (long x = cx; x < cx + size && x < w; ++x) {
                if (person[y * w + x] < 230 || hair[y * w + x] <= 128) continue;
                const uint8_t *p = rgba + (size_t)y * stride + x * 4;
                for (int c = 0; c < 3; ++c) sum[c] += p[c] / 255.0f;
                ++count;
            }
            if (count) for (int c = 0; c < 3; ++c) hairGrid->value[cell * 3 + c] = sum[c] / count;
            hairGrid->weight[cell] = fminf(1, (float)count / (size * size) * 2);
        }
    });
    if (spread(hairs.value, hairs.weight, hairs.w, hairs.h, 3)) goto done;
    // The backdrop's: each cell's middle values, which a strand or two crossing it don't move.
    unlike = calloc((size_t)cells, sizeof(float));
    if (!unlike) goto done;
    in_rows(cells, 64, ^(long from, long to) {
        for (long cell = from; cell < to; ++cell) {
            long cx = cell % backGrid->w * size, cy = cell / backGrid->w * size, count = 0;
            uint16_t bins[3][256];
            memset(bins, 0, sizeof bins);
            for (long y = cy; y < cy + size && y < h; ++y) for (long x = cx; x < cx + size && x < w; ++x) {
                const uint8_t *p = rgba + (size_t)y * stride + x * 4;
                if (person[y * w + x] > 25 || p[3] < 250) continue;
                for (int c = 0; c < 3; ++c) ++bins[c][p[c]];
                ++count;
            }
            if (!count) continue;
            float d = 0;
            for (int c = 0; c < 3; ++c) {
                long below = 0; int v = 0;
                while (v < 255 && (below += bins[c][v]) * 2 < count) ++v;
                backGrid->value[cell * 3 + c] = v / 255.0f;
                d += (v / 255.0f - hairGrid->value[cell * 3 + c]) * (v / 255.0f - hairGrid->value[cell * 3 + c]);
            }
            backGrid->weight[cell] = fminf(1, (float)count / (size * size) * 4);
            unlike[cell] = sqrtf(d);
        }
    });
    // A cell as full of hair as to look like it takes its neighbors'; far from the head it is the backdrop's own color.
    float apart = clampl(lroundf(3 * thickness + 4), 6, 200);
    float *trust = calloc((size_t)cells, sizeof(float));
    if (!trust) goto done;
    for (long y = 0; y < back.h; ++y) for (long x = 0; x < back.w; ++x) {
        float most = 0;
        for (long j = -4; j <= 4; ++j) for (long i = -4; i <= 4; ++i) {
            long at = clampl(y + j, 0, back.h - 1) * back.w + clampl(x + i, 0, back.w - 1);
            if (back.weight[at] > 0.1f) most = fmaxf(most, unlike[at]);
        }
        long middle = clampl(y * size + size / 2, 0, h - 1) * w + clampl(x * size + size / 2, 0, w - 1);
        trust[y * back.w + x] = fmaxf(most > 0 ? smooth(unlike[y * back.w + x] / most, 0.5f, 0.8f) : 0,
                                      smooth(far[middle], 2 * apart, 5 * apart));
    }
    for (long i = 0; i < cells; ++i) back.weight[i] *= trust[i];
    // `bare`: the middle values of nine cells together, which strands crossing there don't move.
    for (long y = 0; y < bare.h; ++y) for (long x = 0; x < bare.w; ++x) for (int c = 0; c < 3; ++c) {
        float about[9];
        size_t count = 0;
        for (long j = -1; j <= 1; ++j) for (long i = -1; i <= 1; ++i) {
            long nx = x + i, ny = y + j;
            if (nx >= 0 && ny >= 0 && nx < back.w && ny < back.h && back.weight[ny * back.w + nx] > 0.8f) about[count++] = back.value[(ny * back.w + nx) * 3 + c];
        }
        if (count < 5) continue;
        qsort(about, count, sizeof(float), by_value);
        bare.value[(y * bare.w + x) * 3 + c] = about[count / 2];
        bare.weight[y * bare.w + x] = 1;
    }
    free(trust);
    // Nor is one that lit strands fill, brighter than the nine about it.
    for (long i = 0; i < cells; ++i) if (bare.weight[i] > 0) {
        const float *v = back.value + i * 3, *m = bare.value + i * 3;
        float over = 0.3f * (v[0] - m[0]) + 0.59f * (v[1] - m[1]) + 0.11f * (v[2] - m[2]);
        back.weight[i] *= 1 - smooth(over, 0.015f, 0.05f);
    }
    if (spread(back.value, back.weight, back.w, back.h, 3)) goto done;

    // Each pixel's share of hair, along the line from the backdrop's color to the hair's; one off that line is neither.
    // `part` is how plainly that shows, `lit` 1 where as a brighter line, 2 where it is a thing to leave alone.
    in_rows(h, 16, ^(long from, long to) {
        for (long y = from; y < to; ++y) for (long x = 0; x < w; ++x) {
            long i = y * w + x;
            const uint8_t *p = rgba + (size_t)y * stride + x * 4;
            float value = 0, plain = 0;
            lit[i] = 0;
            if (person[i] > 128) { value = 1; plain = 1; }
            else if (p[3] >= 250 && far[i] < reach * 2 + 64) {
                float f[3], b[3], along = 0, length = 0, off = 0;
                read_grid(hairGrid, x, y, f); read_grid(backGrid, x, y, b);
                for (int c = 0; c < 3; ++c) { float d = f[c] - b[c]; along += (p[c] / 255.0f - b[c]) * d; length += d * d; }
                if (length > 0.0016f) {
                    value = along / length;
                    for (int c = 0; c < 3; ++c) { float d = p[c] / 255.0f - b[c] - value * (f[c] - b[c]); off += d * d; }
                    value = clampf(value, -0.5f, 1.2f);
                    if (value > 0) value *= 1 - smooth(sqrtf(off / length), 0.1f + 0.3f * value, 0.25f + 0.5f * value);
                    plain = value * sqrtf(length);
                }
                // A strand by itself is often darker than the hair near it, which shows its lights and the backdrop too.
                float shade = 0, whole = 0, beside = 0;
                for (int c = 0; c < 3; ++c) { float d = 0.3f * f[c] - b[c]; shade += (p[c] / 255.0f - b[c]) * d; whole += d * d; }
                float darker = 0.3f * (f[0] - p[0] / 255.0f) + 0.59f * (f[1] - p[1] / 255.0f) + 0.11f * (f[2] - p[2] / 255.0f);
                if (whole > 0.02f && darker > 0.03f && 0.3f * f[0] + 0.59f * f[1] + 0.11f * f[2] < 0.45f && shade > 0) {
                    shade /= whole;
                    for (int c = 0; c < 3; ++c) { float d = p[c] / 255.0f - b[c] - shade * (0.3f * f[c] - b[c]); beside += d * d; }
                    shade *= 1 - smooth(sqrtf(beside / whole), 0.1f + 0.3f * shade, 0.25f + 0.5f * shade);
                    if (shade * sqrtf(whole) > plain) { value = shade; plain = shade * sqrtf(whole); }
                }
                float over = 0.3f * (p[0] / 255.0f - b[0]) + 0.59f * (p[1] / 255.0f - b[1]) + 0.11f * (p[2] / 255.0f - b[2]);
                if (!(guarded && guarded[i])) { if (over > plain && over > 0) { plain = over; value = over / 0.3f; lit[i] = 1; } }
                else {
                    long cx = x / size, cy = y / size, cell = cy * bareGrid->w + cx;
                    int alien = worn(p, bareGrid->weight[cell] >= 1 ? bareGrid->value + cell * 3 : b, f);
                    // Among crossing strands the backdrop reads too dark, and its own color shows from a little further on.
                    for (long j = -6; j <= 6 && alien; j += 2) for (long k = -6; k <= 6 && alien; k += 2) {
                        long nx = cx + k, ny = cy + j, at = ny * bareGrid->w + nx;
                        if (nx < 0 || ny < 0 || nx >= bareGrid->w || ny >= bareGrid->h || bareGrid->weight[at] < 1) continue;
                        alien = worn(p, bareGrid->value + at * 3, f);
                    }
                    if (alien) lit[i] = 2;
                }
            }
            part[i] = plain;
            // Thin hair over the backdrop is as much hair to be among as thick.
            near[i] = 0.5f * clampf(value, 0, 1) + 0.5f * smooth(value, 0.1f, 0.4f);
            share[i] = (uint8_t)lroundf(clampf(value, 0, 1) * 255);
        }
    });
    // Something worn is a few pixels wide; single ones are the edges of strands, where the backdrop was read wrongly.
    in_rows(h - 2, 16, ^(long from, long to) {
        for (long y = from + 1; y < to + 1; ++y) for (long x = 1; x < w - 1; ++x) {
            long i = y * w + x, count = 0;
            if (lit[i] != 2) continue;
            for (long j = -1; j <= 1; ++j) for (long k = -1; k <= 1; ++k) count += lit[i + j * w + k] == 2;
            if (count >= 6) solid[i] = 1;
        }
    });
    for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) if (lit[y * w + x] == 2) {
        int beside_one = 0;
        for (long j = -1; j <= 1 && !beside_one; ++j) for (long k = -1; k <= 1; ++k) {
            long nx = x + k, ny = y + j;
            if (nx >= 0 && ny >= 0 && nx < w && ny < h && solid[ny * w + nx]) { beside_one = 1; break; }
        }
        if (!beside_one) lit[y * w + x] = 0;
    }
    long round = clampl(lroundf(3 * thickness + 4), 6, 200);
    if (box(near, w, h, round)) goto done;
    // A few strands crossing out in the open aren't hair to keep: what counts is being among the hair or close to it.
    for (long i = 0; i < n; ++i) mass[i] = person[i] > 128 || near[i] > 0.75f ? 0 : 1e9f;
    distances(mass, w, h);
    // Close to it, never less than `rooted`.
    for (long i = 0; i < n; ++i) {
        density[i] = lit[i] == 2 ? 255 : (uint8_t)lroundf(clampf(near[i] * (1 - 0.6f * smooth(mass[i], round, 3 * round)), mass[i] < 2 * round ? rooted / 255.0f : 0, 1) * 254);
    }

    probe *probes = calloc(directions, sizeof(probe));
    probe_steps *steps = calloc(directions, sizeof(probe_steps));
    if (!probes || !steps) { free(probes); free(steps); goto done; }
    float side = thickness / 2 + 1.5f;
    long half = clampl(lroundf(2 * thickness), 4, 31), margin = half + lroundf(side) + 2;
    for (int d = 0; d < directions; ++d) {
        float a = (float)M_PI * d / directions, ux = cosf(a), uy = sinf(a);
        probe_steps *t = steps + d;
        for (long k = -half; k <= half; ++k, ++t->count) for (int way = 0; way < 3; ++way) {
            float off = way == 0 ? 0 : (way == 1 ? side : -side);
            t->across[way][t->count] = lroundf(ux * k - uy * off);
            t->down[way][t->count] = lroundf(uy * k + ux * off);
        }
        probe *p = probes + d;
        p->count = t->count;
        for (long k = 0; k < t->count; ++k) {
            p->middle[k] = t->down[0][k] * w + t->across[0][k];
            p->left[k] = t->down[1][k] * w + t->across[1][k];
            p->right[k] = t->down[2][k] * w + t->across[2][k];
        }
    }
    // What the backdrop holds of lines by itself, from those the wrong way about.
    in_rows(cells, 64, ^(long from, long to) {
        for (long cell = from; cell < to; ++cell) {
            long cx = cell % noiseGrid->w * size, cy = cell / noiseGrid->w * size;
            float sum = 0, count = 0;
            for (long y = cy; y < cy + size && y < h - margin; y += 2) for (long x = cx; x < cx + size && x < w - margin; x += 2) {
                long i = y * w + x;
                if (x < margin || y < margin || person[i] > 25 || density[i] > 38 || far[i] > reach * 1.5f + 32) continue;
                sum += line(part + i, probes, -1); ++count;
            }
            if (count) noiseGrid->value[cell] = sum / count;
            noiseGrid->weight[cell] = fminf(1, count / (size * size / 4.0f) * 2);
        }
    });
    if (settle(&noise) || spread(noise.value, noise.weight, noise.w, noise.h, 1)) { free(probes); free(steps); goto done; }
    // Nor are the edges of things in it strands: where its color turns sharply, only lines plainer than that turn count.
    memset(unlike, 0, (size_t)cells * sizeof(float));
    for (long y = 0; y < bare.h; ++y) for (long x = 0; x < bare.w; ++x) for (int d = 0; d < 8; ++d) {
        long step = 1 + d / 4, dx = (d % 4 == 1 ? 0 : 1) * step, dy = (d % 4 == 0 ? 0 : (d % 4 == 3 ? -1 : 1)) * step, at = y * bare.w + x;
        if (x - dx < 0 || x + dx >= bare.w || y - dy < 0 || y - dy >= bare.h || y + dy < 0 || y + dy >= bare.h) continue;
        long turn = dy * bare.w + dx;
        if (bare.weight[at] < 1 || bare.weight[at - turn] < 1 || bare.weight[at + turn] < 1) continue;
        const float *here = bare.value + at * 3, *before = here - turn * 3, *after = here + turn * 3;
        for (int c = 0; c < 3; ++c) unlike[at] = fmaxf(unlike[at], fabsf(before[c] - 2 * here[c] + after[c]));
    }
    for (long y = 0; y < noise.h; ++y) for (long x = 0; x < noise.w; ++x) {
        float most = 0;
        for (long j = -1; j <= 1; ++j) for (long i = -1; i <= 1; ++i) {
            most = fmaxf(most, unlike[clampl(y + j, 0, noise.h - 1) * noise.w + clampl(x + i, 0, noise.w - 1)]);
        }
        noise.value[y * noise.w + x] = fmaxf(6 * noise.value[y * noise.w + x], 0.6f * most);
    }
    long *tally = calloc((size_t)((h + 15) / 16 * 3), sizeof(long));
    if (!tally) { free(probes); free(steps); goto done; }
    in_rows(h, 16, ^(long from, long to) {
        probe *border = malloc(directions * sizeof(probe));
        if (!border) return;
        for (long y = from; y < to; ++y) for (long x = 0; x < w; ++x) {
            long i = y * w + x;
            if (far[i] > reach || person[i] > 128) continue;
            float level;
            read_grid(noiseGrid, x, y, &level);
            // At least what the eye sees, some five levels of 255.
            float needed = fmaxf(0.02f, level);
            ++tally[from / 16 * 3];
            if (needed > 0.08f) { ++tally[from / 16 * 3 + 1]; if (density[i] < 15) ++tally[from / 16 * 3 + 2]; }
            if (part[i] < 0.01f) continue;
            const probe *about = probes;
            if (x < margin || y < margin || x >= w - margin || y >= h - margin) { close_up(steps, border, x, y, w, h); about = border; }
            float over = line(part + i, about, 1);
            if (over < needed * 0.05f) continue;
            float toward[3] = {0.3f, 0.59f, 0.11f};
            if (lit[i] != 1) {
                float f[3], b[3], length = 0;
                read_grid(hairGrid, x, y, f); read_grid(backGrid, x, y, b);
                for (int c = 0; c < 3; ++c) { toward[c] = f[c] - b[c]; length += toward[c] * toward[c]; }
                for (int c = 0; c < 3; ++c) toward[c] /= sqrtf(length) + 1e-6f;
            }
            float any, plain = plain_line(rgba, stride, w, i, about, toward, &any), fade = (1 - smooth(far[i], reach * 0.85f, reach)) / needed;
            // Where strands cross, one may carry on through what isn't plainly a line (0.28: never enough to be one).
            over = fmaxf(fminf(over, plain) * fade, fminf(0.28f, 0.25f * fminf(over, any) * fade));
            strength[i] = lit[i] == 1 || needed > 0.05f ? -over : over;
        }
        free(border);
    });
    long all = 0, hidden = 0, clear = 0;
    for (long i = 0; i < (h + 15) / 16; ++i) { all += tally[i * 3]; hidden += tally[i * 3 + 1]; clear += tally[i * 3 + 2]; }
    // Where many strands cross it is they that look busy, so only what lies clear of them counts, unless most of it is.
    *busy = all ? (float)(hidden * 2 > all ? hidden : clear) / all : 0;
    free(tally); free(probes); free(steps);
    status = 0;
done:
    free_grid(&hairs); free_grid(&back); free_grid(&noise); free_grid(&bare);
    free(far); free(part); free(near); free(mass); free(lit); free(solid); free(unlike);
    return status;
}

int stray_mark(const float *strength, const uint8_t *share, const uint8_t *density, size_t width, size_t height, float thickness, float amount,
               uint8_t *mask, long *length) {
    long w = (long)width, h = (long)height, n = w * h;
    memset(mask, 0, (size_t)n);
    *length = 0;
    if (amount <= 0) return 0;
    float seed = 0.6f / amount, grow = seed * 0.5f, loose = 0.16f + 0.3f * amount;
    uint8_t *state = calloc((size_t)n, 1);
    long *stack = malloc((size_t)n * sizeof(long));
    if (!state || !stack) { free(state); free(stack); return -1; }
    long least = clampl(lroundf(3 * thickness), 6, 400);
    // `stack` holds every line found, one after another; `lines` where each begins, and whether it still has to be told
    // from the backdrop's own by coming out of the hair.
    long end = 0, count = 0, room = 256;
    long *lines = malloc((size_t)room * 2 * sizeof(long));
    if (!lines) { free(state); free(stack); return -1; }
    for (long start = 0; start < n; ++start) {
        if (state[start] || fabsf(strength[start]) < seed) continue;
        // A strand is followed on as long as it is half as plain as where it started.
        long first = end, top = end, x0 = w, x1 = 0, y0 = h, y1 = 0, unsure = 0;
        uint8_t among = 0;
        stack[end++] = start; state[start] = 1;
        while (top < end) {
            long i = stack[top++], x = i % w, y = i / w;
            if (x < x0) x0 = x;
            if (x > x1) x1 = x;
            if (y < y0) y0 = y;
            if (y > y1) y1 = y;
            if (strength[i] < 0) ++unsure;
            if (density[i] > among) among = density[i];
            for (long j = -1; j <= 1; ++j) for (long k = -1; k <= 1; ++k) {
                long nx = x + k, ny = y + j;
                if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                long to = ny * w + nx;
                if (state[to] || fabsf(strength[to]) < grow) continue;
                state[to] = 1; stack[end++] = to;
            }
        }
        int doubtful = unsure * 2 > end - first;
        if ((x1 - x0 > y1 - y0 ? x1 - x0 : y1 - y0) + 1 < (doubtful ? 2 * least : least)) { end = first; continue; }
        doubtful = doubtful && among < rooted;
        if (count == room) {
            long *more = realloc(lines, (size_t)(room *= 2) * 2 * sizeof(long));
            if (!more) { free(lines); free(state); free(stack); return -1; }
            lines = more;
        }
        lines[count * 2] = first; lines[count * 2 + 1] = doubtful; ++count;
        if (!doubtful) for (long k = first; k < end; ++k) state[stack[k]] = 2;
    }
    // One that carries on where another left off comes out of the hair with it.
    for (int more = 1; more;) {
        more = 0;
        for (long line = 0; line < count; ++line) {
            if (!lines[line * 2 + 1]) continue;
            long first = lines[line * 2], last = line + 1 < count ? lines[line * 2 + 2] : end;
            int meets = 0;
            for (long k = first; k < last && !meets; ++k) {
                long x = stack[k] % w, y = stack[k] / w;
                for (long j = -least; j <= least && !meets; ++j) for (long i = -least; i <= least; ++i) {
                    long nx = x + i, ny = y + j;
                    if (nx >= 0 && ny >= 0 && nx < w && ny < h && state[ny * w + nx] == 2) { meets = 1; break; }
                }
            }
            if (!meets) continue;
            for (long k = first; k < last; ++k) state[stack[k]] = 2;
            lines[line * 2 + 1] = 0; more = 1;
        }
    }
    free(lines);
    // Where strands cross they stand out less: on from those found, for a little way.
    end = 0;
    for (long i = 0; i < n; ++i) if (state[i] == 2) stack[end++] = i;
    for (long step = 0, top = 0; step < least; ++step) {
        for (long last = end; top < last; ++top) {
            long i = stack[top], x = i % w, y = i / w;
            for (long j = -1; j <= 1; ++j) for (long k = -1; k <= 1; ++k) {
                long nx = x + k, ny = y + j, to = ny * w + nx;
                if (nx < 0 || ny < 0 || nx >= w || ny >= h || state[to] == 2 || fabsf(strength[to]) < seed * 0.2f) continue;
                state[to] = 2; stack[end++] = to;
            }
        }
    }
    free(stack);
    // Its whole width and a little over, fading out where hair gets dense.
    float radius = thickness / 2 + 1.2f;
    long r = (long)ceilf(radius);
    long found = 0;
    for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) {
        if (state[y * w + x] != 2) continue;
        float keep = 1 - smooth(density[y * w + x] / 255.0f, loose, loose + 0.12f);
        if (keep <= 0) continue;
        ++found;
        for (long j = -r; j <= r; ++j) for (long k = -r; k <= r; ++k) {
            long nx = x + k, ny = y + j;
            if (nx < 0 || ny < 0 || nx >= w || ny >= h || density[ny * w + nx] == 255) continue;
            float cover = clampf(radius + 0.5f - sqrtf((float)(j * j + k * k)), 0, 1) * keep;
            uint8_t v = (uint8_t)lroundf(cover * 255);
            if (v > mask[ny * w + nx]) mask[ny * w + nx] = v;
        }
    }
    *length = found;
    // What is left standing alone between the marks, where strands lay too close to tell apart or crossed: it goes too.
    long limit = lroundf(100 * thickness * thickness), wide = lroundf(2 * thickness) + 1;
    long *left = malloc((size_t)limit * sizeof(long));
    if (!left) { free(state); return -1; }
    memset(state, 0, (size_t)n);
    for (long start = 0; start < n; ++start) {
        if (mask[start] > 128 || state[start] || share[start] < 50) continue;
        long top = 0, size = 0, touching = 0;
        int alone = 1;
        left[size++] = start; state[start] = 1;
        while (top < size) {
            long i = left[top++], x = i % w, y = i / w;
            if (density[i] / 255.0f > loose + 0.25f) alone = 0;
            int touches = 0;
            for (long j = -1; j <= 1; ++j) for (long k = -1; k <= 1; ++k) {
                long nx = x + k, ny = y + j, to = ny * w + nx;
                if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
                if (mask[to] > 128) { touches = 1; continue; }
                if (share[to] < 50 || state[to] == 1) continue;
                if (state[to] == 2 || size == limit) { alone = 0; continue; }
                state[to] = 1; left[size++] = to;
            }
            touching += touches;
        }
        // One hardly touched by a mark is something of the backdrop's.
        if (touching * wide < size) alone = 0;
        for (long k = 0; k < size; ++k) state[left[k]] = alone ? 3 : 2;
    }
    for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) if (state[y * w + x] == 3) {
        for (long j = -2; j <= 2; ++j) for (long k = -2; k <= 2; ++k) {
            long nx = x + k, ny = y + j;
            if (nx < 0 || ny < 0 || nx >= w || ny >= h || density[ny * w + nx] == 255) continue;
            uint8_t v = (uint8_t)lroundf(clampf(2.2f - sqrtf((float)(j * j + k * k)), 0, 1) * 255);
            if (v > mask[ny * w + nx]) mask[ny * w + nx] = v;
        }
    }
    free(left);
    free(state);
    return 0;
}

enum { clear_tile = 512, grain_tile = 16, grain_tries = 40 };

// One piece of `stray_clear`: the pixels in columns `x0..<x1` and rows `y0..<y1`, worked out with those `margin` round them.
static int clear_piece(const uint8_t *rgba, size_t stride, const uint8_t *person, const uint8_t *share, const uint8_t *density,
                       const uint8_t *mask, long width, long height, float thickness, long x0, long y0, long x1, long y1, long margin,
                       uint8_t *out, size_t out_stride) {
    long left = x0 > margin ? x0 - margin : 0, top = y0 > margin ? y0 - margin : 0;
    long w = (x1 + margin < width ? x1 + margin : width) - left, h = (y1 + margin < height ? y1 + margin : height) - top, n = w * h;
    uint8_t *role = calloc((size_t)n, 1);
    float *value = malloc((size_t)n * 4 * sizeof(float)), *mean = malloc((size_t)n * 4 * sizeof(float)), *level = malloc((size_t)n * 4 * sizeof(float));
    if (!role || !value || !mean || !level) { free(role); free(value); free(mean); free(level); return -1; }
    // Only backdrop pins the fill: neither the person nor hair, nor what a strand still shades.
    for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) {
        long i = y * w + x, at = (top + y) * width + left + x;
        const uint8_t *p = rgba + (size_t)(top + y) * stride + (left + x) * 4;
        role[i] = mask[at] ? 2 : (person[at] < 25 && (share[at] < 40 || density[at] < 45) && density[at] < 255 && p[3] >= 250 ? 1 : 0);
        for (int c = 0; c < 4; ++c) value[i * 4 + c] = p[c];
    }
    // The backdrop about each pixel without its grain, from known pixels only. The fill meets that rather than the grain of
    // the pixels at its edge.
    long r = 2;
    for (long y = 0; y < h; ++y) for (long x = 0; x < w; ++x) {
        long i = y * w + x;
        for (int c = 0; c < 4; ++c) level[i * 4 + c] = value[i * 4 + c];
        if (role[i] != 1) continue;
        float sum[3] = {0, 0, 0}, count = 0;
        for (long j = -r; j <= r; ++j) for (long k = -r; k <= r; ++k) {
            long nx = x + k, ny = y + j;
            if (nx < 0 || ny < 0 || nx >= w || ny >= h || role[ny * w + nx] != 1) continue;
            const float *v = value + (ny * w + nx) * 4;
            sum[0] += v[0]; sum[1] += v[1]; sum[2] += v[2]; ++count;
        }
        for (int c = 0; c < 3; ++c) level[i * 4 + c] = mean[i * 4 + c] = sum[c] / count;
        mean[i * 4 + 3] = count;
    }
    heal_membrane(level, role, w, h, 0);
    // Its grain is that of clean backdrop nearby, moved over a tile at a time.
    float away = 3 * thickness + 6;
    for (long y = y0 - top; y < y1 - top; ++y) for (long x = x0 - left; x < x1 - left; ++x) {
        long i = y * w + x;
        if (role[i] != 2) continue;
        uint32_t seed = (uint32_t)((top + y) / grain_tile) * 73856093u ^ (uint32_t)((left + x) / grain_tile) * 19349663u ^ 0x9e3779b9u;
        float grain[3] = {0, 0, 0};
        for (int k = 0; k < grain_tries; ++k) {
            seed = seed * 1664525u + 1013904223u;
            float a = (seed >> 16 & 1023) / 1023.0f * 2 * (float)M_PI, d = away * (1 + k / 10.0f);
            long nx = x + lroundf(cosf(a) * d), ny = y + lroundf(sinf(a) * d);
            if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
            long q = ny * w + nx;
            if (role[q] != 1 || mean[q * 4 + 3] < 20) continue;
            for (int c = 0; c < 3; ++c) grain[c] = value[q * 4 + c] - mean[q * 4 + c];
            break;
        }
        uint8_t *o = out + (size_t)(top + y) * out_stride + (left + x) * 4;
        for (int c = 0; c < 3; ++c) o[c] = (uint8_t)lroundf(clampf(level[i * 4 + c] + grain[c], 0, o[3]));
    }
    free(role); free(value); free(mean); free(level);
    return 0;
}

int stray_clear(const uint8_t *rgba, size_t stride, const uint8_t *person, const uint8_t *share, const uint8_t *density,
                const uint8_t *mask, size_t width, size_t height, float thickness, uint8_t *out, size_t out_stride) {
    long w = (long)width, h = (long)height;
    for (long y = 0; y < h; ++y) memcpy(out + (size_t)y * out_stride, rgba + (size_t)y * stride, (size_t)w * 4);
    // A piece at a time: strands are thin, and what fills them comes from close by.
    long across = (w + clear_tile - 1) / clear_tile, down = (h + clear_tile - 1) / clear_tile;
    long margin = clampl(lroundf(12 * thickness + 32), 48, 256);
    int *status = calloc((size_t)(across * down), sizeof(int));
    if (!status) return -1;
    dispatch_apply((size_t)(across * down), DISPATCH_APPLY_AUTO, ^(size_t i) {
        long x0 = (long)i % across * clear_tile, y0 = (long)i / across * clear_tile;
        long x1 = x0 + clear_tile < w ? x0 + clear_tile : w, y1 = y0 + clear_tile < h ? y0 + clear_tile : h;
        for (long y = y0; y < y1; ++y) for (long x = x0; x < x1; ++x) if (mask[y * w + x]) {
            status[i] = clear_piece(rgba, stride, person, share, density, mask, w, h, thickness, x0, y0, x1, y1, margin, out, out_stride);
            return;
        }
    });
    int result = 0;
    for (long i = 0; i < across * down; ++i) if (status[i]) result = -1;
    free(status);
    return result;
}
