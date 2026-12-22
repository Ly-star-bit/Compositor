#include "MattePixels.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

// What the foreground's or the backdrop's colors are like around a cell of pixels: how much there is to tell by, their
// sum and the sums of their products (rr, gg, bb, rg, rb, gb), then their average and covariance.
enum { W = 0, SUM = 1, PRODUCT = 4, CHANNELS = 10 };

typedef struct {
    long width, height;
    float *fore, *back;
} Level;

static void in_rows(long rows, long least, void (^body)(long from, long to)) {
    long bands = rows / least < 1 ? 1 : (rows / least > 64 ? 64 : rows / least);
    dispatch_apply((size_t)bands, DISPATCH_APPLY_AUTO, ^(size_t band) {
        body(rows * (long)band / bands, rows * ((long)band + 1) / bands);
    });
}

static inline long clampl(long v, long low, long high) { return v < low ? low : (v > high ? high : v); }
static inline float clampf(float v, float low, float high) { return v < low ? low : (v > high ? high : v); }

// How many of the pixels within `r` (a square) are marked in `mark`, as 0, some or all: 0, 1 or 2.
static void surroundings(const uint8_t *mark, uint8_t *out, long w, long h, long r, uint8_t *scratch) {
    in_rows(h, 16, ^(long from, long to) {
        for (long y = from; y < to; ++y) {
            const uint8_t *row = mark + y * w;
            uint8_t *o = scratch + y * w;
            long sum = 0;
            for (long x = -r; x <= r; ++x) sum += row[clampl(x, 0, w - 1)];
            for (long x = 0; x < w; ++x) {
                o[x] = sum == 0 ? 0 : (sum == 2 * r + 1 ? 2 : 1);
                sum += row[clampl(x + r + 1, 0, w - 1)] - row[clampl(x - r, 0, w - 1)];
            }
        }
    });
    in_rows(w, 16, ^(long from, long to) {
        long n = to - from;
        int32_t *some = calloc((size_t)n * 2, sizeof(int32_t));
        if (!some) return;
        int32_t *all = some + n;
        for (long y = -r; y <= r; ++y) {
            const uint8_t *row = scratch + clampl(y, 0, h - 1) * w + from;
            for (long x = 0; x < n; ++x) { some[x] += row[x] != 0; all[x] += row[x] == 2; }
        }
        for (long y = 0; y < h; ++y) {
            uint8_t *o = out + y * w + from;
            const uint8_t *in = scratch + clampl(y + r + 1, 0, h - 1) * w + from, *gone = scratch + clampl(y - r, 0, h - 1) * w + from;
            for (long x = 0; x < n; ++x) {
                o[x] = some[x] == 0 ? 0 : (all[x] == 2 * r + 1 ? 2 : 1);
                some[x] += (in[x] != 0) - (gone[x] != 0);
                all[x] += (in[x] == 2) - (gone[x] == 2);
            }
        }
        free(some);
    });
}

// The mean over a square, for the mask as a guess of its own.
static int soften(const uint8_t *in, uint8_t *out, long w, long h, long r) {
    uint8_t *pass = malloc((size_t)(w * h));
    if (!pass) return -1;
    in_rows(h, 16, ^(long from, long to) {
        for (long y = from; y < to; ++y) {
            const uint8_t *row = in + y * w;
            long sum = 0;
            for (long x = -r; x <= r; ++x) sum += row[clampl(x, 0, w - 1)];
            for (long x = 0; x < w; ++x) {
                pass[y * w + x] = (uint8_t)((sum + r) / (2 * r + 1));
                sum += row[clampl(x + r + 1, 0, w - 1)] - row[clampl(x - r, 0, w - 1)];
            }
        }
    });
    in_rows(w, 16, ^(long from, long to) {
        long n = to - from;
        int32_t *sum = calloc((size_t)n, sizeof(int32_t));
        if (!sum) return;
        for (long y = -r; y <= r; ++y) {
            const uint8_t *row = pass + clampl(y, 0, h - 1) * w + from;
            for (long x = 0; x < n; ++x) sum[x] += row[x];
        }
        for (long y = 0; y < h; ++y) {
            const uint8_t *next = pass + clampl(y + r + 1, 0, h - 1) * w + from, *gone = pass + clampl(y - r, 0, h - 1) * w + from;
            for (long x = 0; x < n; ++x) {
                out[y * w + from + x] = (uint8_t)((sum[x] + r) / (2 * r + 1));
                sum[x] += next[x] - gone[x];
            }
        }
        free(sum);
    });
    free(pass);
    return 0;
}

static inline void color_at(const uint8_t *p, float c[3]) {
    float scale = p[3] == 255 ? 1 / 255.0f : (p[3] ? 1 / (float)p[3] : 0);
    for (int k = 0; k < 3; ++k) c[k] = fminf(1, p[k] * scale);
}

static inline void add_color(float *cell, const float c[3], float weight) {
    cell[W] += weight;
    for (int k = 0; k < 3; ++k) cell[SUM + k] += weight * c[k];
    cell[PRODUCT] += weight * c[0] * c[0];
    cell[PRODUCT + 1] += weight * c[1] * c[1];
    cell[PRODUCT + 2] += weight * c[2] * c[2];
    cell[PRODUCT + 3] += weight * c[0] * c[1];
    cell[PRODUCT + 4] += weight * c[0] * c[2];
    cell[PRODUCT + 5] += weight * c[1] * c[2];
}

static inline void bilinear(const float *cells, long w, long h, float x, float y, float *out) {
    x = clampf(x, 0, (float)(w - 1)); y = clampf(y, 0, (float)(h - 1));
    long x0 = (long)x, y0 = (long)y, x1 = x0 + 1 < w ? x0 + 1 : x0, y1 = y0 + 1 < h ? y0 + 1 : y0;
    float fx = x - x0, fy = y - y0;
    const float *a = cells + (y0 * w + x0) * CHANNELS, *b = cells + (y0 * w + x1) * CHANNELS;
    const float *c = cells + (y1 * w + x0) * CHANNELS, *d = cells + (y1 * w + x1) * CHANNELS;
    float wa = (1 - fx) * (1 - fy), wb = fx * (1 - fy), wc = (1 - fx) * fy, wd = fx * fy;
    for (int k = 0; k < CHANNELS; ++k) out[k] = a[k] * wa + b[k] * wb + c[k] * wc + d[k] * wd;
}

static void free_levels(Level *levels, int count) {
    for (int l = 0; l < count; ++l) { free(levels[l].fore); free(levels[l].back); }
}

// How much farther a color may stray for each doubling of the distance it was taken from, squared.
static const float doubt = 4e-4f;

// Fills cells with little of their own from what lies around them, the nearest first: each level is the one before at
// half the size, and passes down only what the finer one lacks.
static void spread(Level *levels, int count, int side) {
    for (int l = 1; l < count; ++l) {
        const Level *fine = &levels[l - 1];
        Level *coarse = &levels[l];
        const float *from = side ? fine->back : fine->fore;
        float *to = side ? coarse->back : coarse->fore;
        in_rows(coarse->height, 8, ^(long y0, long y1) {
            for (long y = y0; y < y1; ++y) {
                for (long x = 0; x < coarse->width; ++x) {
                    float *o = to + (y * coarse->width + x) * CHANNELS;
                    memset(o, 0, CHANNELS * sizeof(float));
                    for (long j = 2 * y; j < 2 * y + 2 && j < fine->height; ++j)
                        for (long i = 2 * x; i < 2 * x + 2 && i < fine->width; ++i) {
                            const float *in = from + (j * fine->width + i) * CHANNELS;
                            for (int k = 0; k < CHANNELS; ++k) o[k] += in[k];
                        }
                }
            }
        });
    }
    for (int l = count - 1; l >= 0; --l) {
        Level *level = &levels[l];
        float *cells = side ? level->back : level->fore;
        const Level *above = l + 1 < count ? &levels[l + 1] : NULL;
        const float *wider = above ? (side ? above->back : above->fore) : NULL;
        in_rows(level->height, 8, ^(long y0, long y1) {
            for (long y = y0; y < y1; ++y) {
                for (long x = 0; x < level->width; ++x) {
                    float *o = cells + (y * level->width + x) * CHANNELS, up[CHANNELS];
                    // A cell counts for one at most, however many pixels a coarse one holds.
                    if (o[W] > 1) { float s = 1 / o[W]; for (int k = 0; k < CHANNELS; ++k) o[k] *= s; }
                    if (!wider) continue;
                    bilinear(wider, above->width, above->height, (x + 0.5f) * 0.5f - 0.5f, (y + 0.5f) * 0.5f - 0.5f, up);
                    if (up[W] <= 0) continue;
                    float lack = 1 - o[W], s = (0.06f + 0.94f * lack);
                    for (int k = 0; k < CHANNELS; ++k) o[k] += up[k] * s;
                    // The farther off the colors are, the less surely they are the ones here.
                    for (int k = 0; k < 3; ++k) o[PRODUCT + k] += up[W] * s * lack * doubt;
                }
            }
        });
    }
}

// Sums to average and covariance.
static void settle(float *cells, long count) {
    in_rows(count, 4096, ^(long from, long to) {
        for (long i = from; i < to; ++i) {
            float *c = cells + i * CHANNELS;
            if (c[W] <= 1e-9f) continue;
            float s = 1 / c[W];
            for (int k = 1; k < CHANNELS; ++k) c[k] *= s;
            float r = c[1], g = c[2], b = c[3];
            c[4] = fmaxf(0, c[4] - r * r); c[5] = fmaxf(0, c[5] - g * g); c[6] = fmaxf(0, c[6] - b * b);
            c[7] -= r * g; c[8] -= r * b; c[9] -= g * b;
        }
    });
}

// Models of the foreground and the backdrop on a grid of `size`-pixel cells, from the pixels `alpha` surely shows and
// surely hides (at least `shown`, at most `hidden`).
typedef struct {
    Level levels[16];
    int count;
    long size;
} Model;

static int make_model(Model *model, const uint8_t *rgba, size_t stride, const uint8_t *alpha, const uint8_t *band, long w, long h, long size,
                      int shown, int hidden) {
    memset(model, 0, sizeof *model);
    // Three million cells at most, some 320 MB for the two.
    while ((w / size + 1) * (h / size + 1) > 3000000) ++size;
    model->size = size;
    long gw = (w + size - 1) / size, gh = (h + size - 1) / size;
    while (model->count < 16) {
        Level *level = &model->levels[model->count];
        level->width = gw; level->height = gh;
        level->fore = calloc((size_t)(gw * gh * CHANNELS), sizeof(float));
        level->back = calloc((size_t)(gw * gh * CHANNELS), sizeof(float));
        model->count++;
        if (!level->fore || !level->back) { free_levels(model->levels, model->count); return -1; }
        if (gw == 1 && gh == 1) break;
        gw = (gw + 1) / 2; gh = (gh + 1) / 2;
    }
    Level *base = &model->levels[0];
    float whole = 1 / (float)(size * size);
    in_rows(base->height, 4, ^(long y0, long y1) {
        for (long gy = y0; gy < y1; ++gy)
            for (long y = gy * size; y < (gy + 1) * size && y < h; ++y)
                for (long x = 0; x < w; ++x) {
                    uint8_t a = alpha[y * w + x];
                    if (a < shown && a > hidden) continue;
                    const uint8_t *p = rgba + y * (long)stride + x * 4;
                    if (p[3] < 8) continue;
                    float c[3];
                    color_at(p, c);
                    // One only worked out to be so counts for less than one that was sure from the start.
                    float weight = whole * (band && band[y * w + x] == 1 ? 0.6f : 1);
                    add_color((a >= shown ? base->fore : base->back) + (gy * base->width + x / size) * CHANNELS, c, weight);
                }
    });
    for (int side = 0; side < 2; ++side) spread(model->levels, model->count, side);
    settle(base->fore, base->width * base->height);
    settle(base->back, base->width * base->height);
    return 0;
}

enum { STEPS = 16 };
// How decided the choice between shares is.
static const float sureness = 3;
// The noise a color is taken to have, squared: about 2.5 of 255.
static const float noise = 1e-4f;

// The inverse of a symmetric 3 × 3 (as rr, gg, bb, rg, rb, gb), and the logarithm of its determinant.
static inline float invert(const float m[6], float out[6]) {
    float a = m[1] * m[2] - m[5] * m[5], b = m[4] * m[5] - m[3] * m[2], c = m[3] * m[5] - m[1] * m[4];
    float det = m[0] * a + m[3] * b + m[4] * c;
    if (det < 1e-18f) det = 1e-18f;
    float s = 1 / det;
    out[0] = a * s; out[1] = (m[0] * m[2] - m[4] * m[4]) * s; out[2] = (m[0] * m[1] - m[3] * m[3]) * s;
    out[3] = b * s; out[4] = c * s; out[5] = (m[3] * m[4] - m[0] * m[5]) * s;
    return logf(det);
}

static inline float quadratic(const float m[6], const float d[3]) {
    return m[0] * d[0] * d[0] + m[1] * d[1] * d[1] + m[2] * d[2] * d[2]
        + 2 * (m[3] * d[0] * d[1] + m[4] * d[0] * d[2] + m[5] * d[1] * d[2]);
}

// The likely share of the foreground in color `c`.
static float likely_share(const float c[3], const float *fore, const float *back, float guess, float trust) {
    float cost[STEPS + 1];
    int best = 0;
    for (int i = 0; i <= STEPS; ++i) {
        float a = i / (float)STEPS, b = 1 - a, spread[6], inverse[6], d[3];
        for (int k = 0; k < 6; ++k) spread[k] = a * a * fore[PRODUCT + k] + b * b * back[PRODUCT + k] + (k < 3 ? noise : 0);
        float size = invert(spread, inverse);
        for (int k = 0; k < 3; ++k) d[k] = c[k] - a * fore[SUM + k] - b * back[SUM + k];
        cost[i] = quadratic(inverse, d) + size + trust * (a - guess) * (a - guess) - (i == 0 || i == STEPS ? 1.0f : 0);
        if (cost[i] < cost[best]) best = i;
    }
    // Between shares about as likely, their middle: choosing one would break a soft edge into steps.
    float total = 0, sum = 0;
    for (int i = 0; i <= STEPS; ++i) {
        float weight = expf((cost[best] - cost[i]) * sureness);
        total += weight; sum += weight * i;
    }
    return sum / (total * STEPS);
}

int matte_refine(const uint8_t *rgba, size_t stride, const uint8_t *mask, size_t width, size_t height, float reach, uint8_t *alpha) {
    long w = (long)width, h = (long)height, r = lroundf(reach);
    memcpy(alpha, mask, width * height);
    if (r < 1 || w < 2 || h < 2) return 0;
    uint8_t *band = malloc(width * height), *scratch = malloc(width * height), *guess = malloc(width * height), *mark = malloc(width * height);
    long inner = r * 2 / 5 > 1 ? r * 2 / 5 : 1;
    int failed = !band || !scratch || !guess || !mark;
    if (!failed) {
        // Surely shown (2) or hidden (0) where everything within reach is; between them (1) lies what is worked out. A
        // gray with not both of them near isn't an edge: it was meant, and stays (3).
        for (size_t i = 0; i < width * height; ++i) mark[i] = mask[i] > 20;
        surroundings(mark, band, w, h, r, scratch);
        for (size_t i = 0; i < width * height; ++i) mark[i] = mask[i] >= 235;
        // Not as deep inside: hair is told by the hair within it, which a band as deep as it is wide would leave none of.
        surroundings(mark, guess, w, h, inner, scratch);
        for (size_t i = 0; i < width * height; ++i) band[i] = band[i] == 0 ? 0 : (guess[i] == 2 ? 2 : (band[i] == 2 ? 3 : 1));
        surroundings(mark, guess, w, h, r + 3, scratch);
        for (size_t i = 0; i < width * height; ++i) if (band[i] == 1 && guess[i] == 0) band[i] = 3;
        failed = soften(mask, guess, w, h, r / 3 > 1 ? r / 3 : 1) != 0 || soften(mask, mark, w, h, r) != 0;
    }
    for (int pass = 0; !failed && pass < 3; ++pass) {
        Model model;
        if (pass == 0) for (size_t i = 0; i < width * height; ++i) alpha[i] = band[i] == 0 ? 0 : (band[i] == 2 ? 255 : 128);
        failed = make_model(&model, rgba, stride, alpha, band, w, h, clampl(r / 6, 2, 6), 250, 5) != 0;
        if (failed) break;
        const Level *base = &model.levels[0];
        float cell = 1 / (float)model.size;
        in_rows(h, 4, ^(long y0, long y1) {
            for (long y = y0; y < y1; ++y)
                for (long x = 0; x < w; ++x) {
                    long i = y * w + x;
                    if (band[i] != 1) continue;
                    float c[3], fore[CHANNELS], back[CHANNELS];
                    color_at(rgba + y * (long)stride + x * 4, c);
                    bilinear(base->fore, base->width, base->height, (x + 0.5f) * cell - 0.5f, (y + 0.5f) * cell - 0.5f, fore);
                    bilinear(base->back, base->width, base->height, (x + 0.5f) * cell - 0.5f, (y + 0.5f) * cell - 0.5f, back);
                    if (fore[W] <= 0 || back[W] <= 0) { alpha[i] = mask[i]; continue; }
                    alpha[i] = (uint8_t)lroundf(255 * likely_share(c, fore, back, guess[i] / 255.0f, 2));
                }
        });
        free_levels(model.levels, model.count);
    }
    // Up to the band's ends it eases into what lies past them, so a strand longer than the reach fades out rather than
    // being cut off: `mark` runs evenly from none at the outer end to its inner one's.
    float outside = 0.5f * 0.14f, inside = 0.5f + 0.5f * inner / r;
    if (!failed) in_rows(h, 16, ^(long y0, long y1) {
        for (long i = y0 * w; i < y1 * w; ++i) {
            if (band[i] != 1) { alpha[i] = mask[i]; continue; }
            float a = clampf((alpha[i] / 255.0f - 0.04f) / 0.92f, 0, 1), level = mark[i] / 255.0f;
            a *= clampf(level / outside, 0, 1);
            a = 1 - (1 - a) * clampf((inside - level) / 0.06f, 0, 1);
            alpha[i] = (uint8_t)lroundf(a * 255);
        }
    });
    free(band); free(scratch); free(guess); free(mark);
    return failed ? -1 : 0;
}

int matte_decontaminate(const uint8_t *rgba, size_t stride, const uint8_t *alpha, size_t width, size_t height, float beyond,
                        float amount, uint8_t *out, size_t out_stride) {
    long w = (long)width, h = (long)height, r = lroundf(fmaxf(1, beyond));
    in_rows(h, 16, ^(long from, long to) {
        for (long y = from; y < to; ++y) memcpy(out + y * (long)out_stride, rgba + y * (long)stride, width * 4);
    });
    uint8_t *near = malloc(width * height), *scratch = malloc(width * height), *mark = malloc(width * height);
    Model model;
    int failed = !near || !scratch || !mark;
    if (!failed) {
        for (size_t i = 0; i < width * height; ++i) mark[i] = alpha[i] > 5;
        surroundings(mark, near, w, h, r, scratch);
        failed = make_model(&model, rgba, stride, alpha, NULL, w, h, 3, 250, 5) != 0;
    }
    free(scratch); free(mark);
    if (failed) { free(near); return -1; }
    const Level *base = &model.levels[0];
    float cell = 1 / (float)model.size;
    in_rows(h, 4, ^(long y0, long y1) {
        for (long y = y0; y < y1; ++y)
            for (long x = 0; x < w; ++x) {
                long i = y * w + x;
                const uint8_t *p = rgba + y * (long)stride + x * 4;
                if (near[i] == 0 || alpha[i] >= 254 || p[3] == 0) continue;
                float c[3], fore[CHANNELS], back[CHANNELS], a = alpha[i] / 255.0f, b = 1 - a;
                color_at(p, c);
                bilinear(base->fore, base->width, base->height, (x + 0.5f) * cell - 0.5f, (y + 0.5f) * cell - 0.5f, fore);
                bilinear(base->back, base->width, base->height, (x + 0.5f) * cell - 0.5f, (y + 0.5f) * cell - 0.5f, back);
                if (fore[W] <= 0 || back[W] <= 0) continue;
                // The likeliest two colors that mix to this one at this share.
                float spread[6], inverse[6], d[3], pull[3];
                for (int k = 0; k < 6; ++k) spread[k] = a * a * fore[PRODUCT + k] + b * b * back[PRODUCT + k] + (k < 3 ? noise : 0);
                invert(spread, inverse);
                for (int k = 0; k < 3; ++k) d[k] = c[k] - a * fore[SUM + k] - b * back[SUM + k];
                pull[0] = inverse[0] * d[0] + inverse[3] * d[1] + inverse[4] * d[2];
                pull[1] = inverse[3] * d[0] + inverse[1] * d[1] + inverse[5] * d[2];
                pull[2] = inverse[4] * d[0] + inverse[5] * d[1] + inverse[2] * d[2];
                const float *f = fore + PRODUCT, *g = back + PRODUCT;
                float front[3] = { f[0] * pull[0] + f[3] * pull[1] + f[4] * pull[2], f[3] * pull[0] + f[1] * pull[1] + f[5] * pull[2],
                                   f[4] * pull[0] + f[5] * pull[1] + f[2] * pull[2] };
                float behind[3] = { g[0] * pull[0] + g[3] * pull[1] + g[4] * pull[2], g[3] * pull[0] + g[1] * pull[1] + g[5] * pull[2],
                                    g[4] * pull[0] + g[5] * pull[1] + g[2] * pull[2] };
                // Mostly shown, it is what is left once the backdrop's share is out, its own detail kept; fainter, that
                // would be mostly noise.
                float exact = clampf((a - 0.35f) / 0.5f, 0, 1);
                exact = exact * exact * (3 - 2 * exact);
                uint8_t *o = out + y * (long)out_stride + x * 4;
                for (int k = 0; k < 3; ++k) {
                    float likely = fore[SUM + k] + a * front[k];
                    if (exact > 0) {
                        float left = (c[k] - b * clampf(back[SUM + k] + b * behind[k], 0, 1)) / a;
                        likely += (left - likely) * exact;
                    }
                    o[k] = (uint8_t)lroundf((c[k] + (clampf(likely, 0, 1) - c[k]) * amount) * p[3]);
                }
            }
    });
    free(near);
    free_levels(model.levels, model.count);
    return 0;
}
