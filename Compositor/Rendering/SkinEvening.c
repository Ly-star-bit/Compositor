#include "SkinEvening.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

// Skin smoothing by a smooth correction. On a small copy of the picture the skin's own base is worked out: the skin without its
// spots and blotches, with its edges. What the copy differs from its base by is the correction; it is enlarged and taken off the
// full picture. Nothing finer than a pore is ever in it, so pores, stubble and the picture's grain stay as they are, but for the
// glints in them and for as much of the texture as is asked for.
//
// Hair, freckles, highlights and lines are told apart by what they look like, never by how dark the place is.
// What is farther from a pixel than 0.3 of the face's width does not change it (by a level in 8 bits), so a part cut out with
// that margin comes out as it would in the whole picture.
//
// Lengths are shares of the face's width, lightness runs 0-255, and a pair is where something begins to count and where it counts
// in full.

/// The pores' cut: a Gaussian this wide parts the finest texture, which stays, from what may be evened out.
static const float PORE = 0.0025f;
/// The two sizes evened out one after the other: spots, then blotches. Color goes by broader squares, as the eye sees it broader.
static const float SPOT = 0.015f, BLOTCH = 0.05f, SPOT_COLOR = 0.03f, BLOTCH_COLOR = 0.06f;
/// The steps the evening takes for an edge at the two sizes: in lightness, and in color as shares of the lightness.
static const float SPOT_STEP = 30, BLOTCH_STEP = 18, SPOT_COLOR_STEP = 0.1f, BLOTCH_COLOR_STEP = 0.055f;
/// What differs from the skin's base by more than this is no blemish and is left alone.
static const float LARGEST_STEP = 60;
/// How far round a place "the skin here" is averaged.
static const float AREA = 0.09f;
/// How much of what is darker than the base goes; how much of a small light spot; how much of the broad lightness under one.
static const float DARK_TAKEN = 0.97f, LIGHT_TAKEN = 0.75f, BROAD_LIGHT_TAKEN = 0.45f;
/// How much of a color spot goes, and of a color blotch.
static const float COLOR_TAKEN = 0.95f, BROAD_COLOR_TAKEN = 0.5f;
/// The shine: how much of what lies over the lightness of the skin about it goes, and of the glints in its texture.
static const float SHINE_TAKEN = 0.2f, GLINT_TAKEN = 0.35f;
/// Darker than this a pixel's color is mostly noise.
static const float NEAR_BLACK = 16;
/// How much of the correction's own broad part is given back, so that the light and shade over the face stay as they fell.
static const float SHADE_KEPT = 0.7f;

/// Combed strands: slopes that agree on a direction (0-1), how steep they are, and how much steeper than the grain.
static const float STRANDS_AGREE[2] = { 0.45f, 0.72f }, STRANDS_STEEP[2] = { 9, 20 }, STRANDS_OVER_GRAIN[2] = { 1.6f, 2.6f };
/// Curled, cropped and shaved hair: a coarse dark grain along with the fine one. Rough skin, hard light and a picture's noise are
/// all fine and hardly coarse. The coarse part as a share of the fine one, then each by itself, in hundredths of the lightness.
static const float CURLS_COARSE[2] = { 0.36f, 0.55f }, FINE_GRAIN[2] = { 1.5f, 3 }, COARSE_GRAIN[2] = { 2.4f, 4.5f };
/// How much of the correction hair is kept from.
static const float HAIR_KEPT = 0.95f;

/// Freckles and moles. How much darker than its surroundings a freckle is (a share of their lightness) and a mole.
static const float FRECKLE_DARK[2] = { 0.015f, 0.03f }, MOLE_DARK[2] = { 0.11f, 0.17f };
/// Brown skin takes more blue than green out of the light, and some of the red; blood leaves the red alone; a shade takes all three
/// alike. The drop in blue as a share of that in green (too much of it is a yellow light; a faded, filmlike grading leaves little
/// of it), and the drop in red.
static const float FRECKLE_BLUE[2] = { 1.08f, 1.22f }, TOO_YELLOW[2] = { 1.8f, 2.1f };
static const float FRECKLE_RED[2] = { 0.1f, 0.25f }, SHADE_RED[2] = { 0.58f, 0.7f }, MOLE_RED[2] = { 0.4f, 0.65f };
/// How far a spot stands out over the unevenness round it, and from where a darker area round it makes it part of a blotch.
static const float STANDS_ALONE[2] = { 0.7f, 1.3f }, PART_OF_BLOTCH[2] = { 0.7f, 1.2f };
/// On skin darker than this a freckle's brown cannot be told from the skin's own.
static const float LIGHT_ENOUGH[2] = { 90, 135 };
/// Freckles come in numbers: the share of the skin round a place that is covered by brown spots. A lone one has to be darker.
static const float FRECKLED[2] = { 0.06f, 0.12f };
/// How much darker, at most, a rough texture asks a freckle to be: over a film's grain the size of the texture tells nothing.
static const float ROUGH_MOST = 0.7f;
/// From how sure to how sure a spot is taken for a freckle or a mole, and how much of it then stays. Without color, as in a
/// black-and-white picture, freckles and blemishes look alike, so every small dark spot fades by half and none is wiped out.
static const float SPOT_KEPT[2] = { 0.2f, 0.6f }, KEPT = 0.95f, GRAY_KEPT = 0.5f;

/// Lines (the jaw, lids, folds): how far their slopes agree, and how steep they are.
static const float LINE_AGREES[2] = { 0.6f, 0.9f }, LINE_STEEP[2] = { 10, 22 };
/// How much of a line is kept from the correction, and how far its shoulders are kept along with it: a fold evened up to its very
/// edge would be left as a hard dark mark.
static const float LINE_KEPT = 0.95f, SHOULDER = 0.014f, SHOULDER_KEPT = 2.5f;
/// Edges in the color: what a share of red and one of blue are worth in levels of lightness, how steep they are then, and the
/// lightness under which they show less and less, as the picture's noise shows more in them.
static const float RIM_RED = 150, RIM_BLUE = 110, RIM_STEEP[2] = { 8, 17 }, RIM_LIGHT = 190;
/// How much of a square such an edge covers to be in it, and what it is worth there, in squared steps.
static const float RIM_INSIDE[2] = { 0.01f, 0.1f }, RIM_WORTH = 30;
/// How wide the correction fades out round what is no skin, and how fast: the thin, soft hair at a beard's edge has neither strands
/// nor a grain to be told by, and evened out up to the beard it would leave that with a hard outline.
static const float FRINGE = 0.02f, FRINGE_KEPT = 2.5f;

/// How much paler than the skin about it a place is (0 the skin's own color, 1 none left): teeth, eyes, white things; then a
/// highlight, which is also lighter than the skin about it by this much.
static const float WHITE[2] = { 0.3f, 0.65f }, HIGHLIGHT[2] = { 0.05f, 0.3f }, HIGHLIGHT_LIGHTER[2] = { 4, 18 };
/// How much of their lightness is kept, and how much of the color change of the skin next to them they take on, so that no pale
/// patch is left where the redness round it goes.
static const float WHITE_KEPT = 0.8f, HIGHLIGHT_KEPT = 0.6f, COLOR_FOLLOWS = 0.7f;

enum {
    PLANES = 33,          // the most planes in use at a time
    TILE = 64,            // columns summed side by side
    LARGEST = 6500000,    // pixels of the small copy
    FACE = 600,           // the least width of a face on it, where the picture has it
};

/// The small copy the correction is worked out on, and the room for its planes.
typedef struct {
    int width, height, step;   // a pixel of it is `step` x `step` pixels of the picture
    size_t count;
    float face;                // the face's width in its pixels
    float *room;
    int taken;
} Plate;

static float *take(Plate *p) { return p->room + p->count * (size_t)p->taken++; }

static inline int within(int i, int count) { return i < 0 ? 0 : i >= count ? count - 1 : i; }

/// 0 below the first of `pair`, 1 above the second, smooth between them.
static inline float over(float x, const float pair[2]) {
    float t = fmaxf(0, fminf(1, (x - pair[0]) / (pair[1] - pair[0])));
    return t * t * (3 - 2 * t);
}

/// `body` over 0..<`count` in parts, side by side. No part looks at another's result, so their order and number change nothing.
static void in_parts(int count, int size, void (^body)(int from, int to)) {
    size_t parts = (size_t)((count + size - 1) / size);
    dispatch_apply(parts, DISPATCH_APPLY_AUTO, ^(size_t part) {
        int from = (int)part * size;
        body(from, from + size < count ? from + size : count);
    });
}
/// The statements for each pixel `i` of the small copy.
#define EACH(P, ...) in_parts((P)->height, 16, ^(int from_, int to_) { \
    for (size_t i = (size_t)from_ * (P)->width, end_ = (size_t)to_ * (P)->width; i < end_; ++i) { __VA_ARGS__ } })

/// The mean over a square `radius` each way; past an edge, the edge's own value counts on. `target` may be `source`.
static void box(Plate *p, const float *source, float *target, float radius) {
    const int w = p->width, h = p->height, r = (int)fmaxf(1, rintf(radius * p->face));
    float *between = take(p);
    const double share = 1.0 / (2 * r + 1);
    in_parts(h, 16, ^(int from, int to) {
        for (int y = from; y < to; ++y) {
            const float *s = source + (size_t)y * w;
            float *t = between + (size_t)y * w;
            double sum = 0;
            for (int i = -r; i <= r; ++i) sum += s[within(i, w)];
            for (int x = 0; x < w; ++x) {
                t[x] = (float)(sum * share);
                sum += (double)s[within(x + r + 1, w)] - s[within(x - r, w)];
            }
        }
    });
    in_parts(w, TILE, ^(int from, int to) {
        double sums[TILE] = {0};
        const int n = to - from;
        for (int i = -r; i <= r; ++i) {
            const float *s = between + (size_t)within(i, h) * w + from;
            for (int x = 0; x < n; ++x) sums[x] += s[x];
        }
        for (int y = 0; y < h; ++y) {
            float *t = target + (size_t)y * w + from;
            const float *in = between + (size_t)within(y + r + 1, h) * w + from, *out = between + (size_t)within(y - r, h) * w + from;
            for (int x = 0; x < n; ++x) { t[x] = (float)(sums[x] * share); sums[x] += (double)in[x] - out[x]; }
        }
    });
    p->taken--;
}

/// Two of them: round and smooth, as wide as a Gaussian of 0.8 `radius`.
static void broad(Plate *p, const float *source, float *target, float radius) {
    box(p, source, target, radius);
    box(p, target, target, radius);
}

/// A Gaussian blur. `target` may be `source`.
static void soften(Plate *p, const float *source, float *target, float sigma) {
    const int w = p->width, h = p->height;
    const float s = fmaxf(0.3f, fminf(8, sigma * p->face));
    const int r = (int)ceilf(3.5f * s);
    float weights[2 * 28 + 1], total = 0;
    for (int i = -r; i <= r; ++i) total += weights[i + r] = expf(-0.5f * i * i / (s * s));
    for (int i = 0; i <= 2 * r; ++i) weights[i] /= total;
    const float *k = weights;
    float *between = take(p);
    in_parts(h, 16, ^(int from, int to) {
        for (int y = from; y < to; ++y) {
            const float *in = source + (size_t)y * w;
            float *out = between + (size_t)y * w;
            for (int x = 0; x < w; ++x) {
                float value = 0;
                if (x >= r && x < w - r) for (int i = -r; i <= r; ++i) value += k[i + r] * in[x + i];
                else for (int i = -r; i <= r; ++i) value += k[i + r] * in[within(x + i, w)];
                out[x] = value;
            }
        }
    });
    in_parts(h, 16, ^(int from, int to) {
        for (int y = from; y < to; ++y) {
            float *out = target + (size_t)y * w;
            memset(out, 0, (size_t)w * sizeof(float));
            for (int i = -r; i <= r; ++i) {
                const float *in = between + (size_t)within(y + i, h) * w;
                const float weight = k[i + r];
                for (int x = 0; x < w; ++x) out[x] += weight * in[x];
            }
        }
    });
    p->taken--;
}

/// `source` evened out over the skin (`skin`, its weights): flat where the spread inside the square is under `step`, untouched
/// where an edge crosses it. A square that holds an edge counts for less than a flat one, so no halo runs along the edge.
/// Spread against step goes by its square: a strong edge must lose next to nothing, or it runs far out over the skin beside it.
/// A square that a rim (`rim`) runs through holds an edge whatever the source does there.
static void even(Plate *p, const float *source, const float *skin, const float *rim, float *target, float radius, float step) {
    const int was = p->taken;
    float *weight = take(p), *mean = take(p), *square = take(p), *edge = take(p);
    const float e = step * step;
    box(p, rim, edge, radius);
    box(p, skin, weight, radius);
    EACH(p, mean[i] = source[i] * skin[i]; square[i] = mean[i] * source[i];);
    box(p, mean, mean, radius);
    box(p, square, square, radius);
    EACH(p,
        float q = 1 / fmaxf(1e-3f, weight[i]), m = mean[i] * q;
        float spread = fmaxf(0, square[i] * q - m * m) + RIM_WORTH * e * over(edge[i], RIM_INSIDE);
        float stays = spread * spread / (spread * spread + e * e), k = weight[i] * (1 / (spread + 4 * e) + 1e-6f);
        weight[i] = k; mean[i] = k * stays; square[i] = k * (m - stays * m););
    box(p, weight, weight, radius);
    box(p, mean, mean, radius);
    box(p, square, square, radius);
    EACH(p, target[i] = (mean[i] * source[i] + square[i]) / weight[i];);
    p->taken = was;
}

/// The slopes of `source` gathered over `radius`: how strong the ones that agree on a direction are (`strong`, squared), and how
/// far all of them do (`agree`, 0-1). Along a strand or an edge they agree; round a spot and in a grain they point every way.
/// With an `other` plane, the slopes of both together.
static void slopes(Plate *p, const float *source, const float *other, float radius, float *strong, float *agree) {
    const int w = p->width, h = p->height, was = p->taken;
    float *xx = take(p), *yy = take(p), *xy = take(p);
    in_parts(h, 16, ^(int from, int to) {
        for (int plane = 0; plane < (other ? 2 : 1); ++plane) for (int y = from; y < to; ++y) {
            const float *s = plane ? other : source;
            const float *row = s + (size_t)y * w, *above = s + (size_t)within(y - 1, h) * w, *below = s + (size_t)within(y + 1, h) * w;
            for (int x = 0; x < w; ++x) {
                size_t i = (size_t)y * w + x;
                float across = (row[within(x + 1, w)] - row[within(x - 1, w)]) * 0.5f, down = (below[x] - above[x]) * 0.5f;
                float a = across * across, d = down * down, c = across * down;
                xx[i] = plane ? xx[i] + a : a; yy[i] = plane ? yy[i] + d : d; xy[i] = plane ? xy[i] + c : c;
            }
        }
    });
    broad(p, xx, xx, radius);
    broad(p, yy, yy, radius);
    broad(p, xy, xy, radius);
    EACH(p,
        float d = xx[i] - yy[i], along = sqrtf(d * d + 4 * xy[i] * xy[i]);
        strong[i] = along; agree[i] = along / (fmaxf(0, xx[i]) + fmaxf(0, yy[i]) + 0.02f););
    p->taken = was;
}

/// What the small copy says, the same for every setting. Weights run 0-1.
typedef struct {
    float *light;         // its lightness
    float *plain;         // the same without the finest texture
    float *red, *blue;    // red and blue without it, as shares of the lightness, so that shading is not color
    float *cover;         // how much of the pixel is there at all: the picture's alpha
    float *skin;          // how much it counts as skin when the base is worked out
    float *hair;
    float *open;          // 0 where an area round here is no skin; the correction fades out before it
    float *agree, *steep; // lines: how far the slopes agree, and how steep they are
    float *pale;          // how much paler than the skin about it
    float *grain;         // the mean size of the finest texture
    float *keep;          // freckles and moles
    float *rim;           // edges in the color
} Reading;

/// What is taken off the picture.
typedef struct {
    float *light;         // in lightness
    float *red, *blue;    // in shares of the lightness
    float *glint;         // how much of a glint in the finest texture goes
    float *fine;          // how much of the finest texture may go at all
} Correction;

/// Clear pixels have no color of their own: they take on that of the picture next to them, so that no edge stands at a cut-out's
/// rim.
static void fill_clear(Plate *p, const Reading *r) {
    const int was = p->taken;
    float *solid = take(p), *mean = take(p);
    const float *cover = r->cover;
    float clear = 0;
    double all = 0;
    for (size_t i = 0; i < p->count; ++i) { clear = fmaxf(clear, 1 - cover[i]); all += cover[i]; }
    if (clear > 0 && all > 0) {
        broad(p, cover, solid, AREA);
        float *planes[3] = { r->light, r->red, r->blue };
        for (int k = 0; k < 3; ++k) {
            float *plane = planes[k];
            double sum = 0;
            for (size_t i = 0; i < p->count; ++i) sum += (double)plane[i] * cover[i];
            const float usual = (float)(sum / all);
            EACH(p, mean[i] = plane[i] * cover[i];);
            broad(p, mean, mean, AREA);
            EACH(p,
                float near = (fmaxf(0, mean[i]) + 1e-4f * usual) / (fmaxf(0, solid[i]) + 1e-4f), own = fminf(1, 4 * cover[i]);
                plane[i] = own * plane[i] + (1 - own) * near;);
        }
    }
    p->taken = was;
}

/// The skin's own lightness round each place (`around`), and what is much darker or lighter than it: hair, brows, nostrils and
/// eyes, left out step by step as the mean settles on the skin.
static void find_skin(Plate *p, const Reading *r, float *around) {
    static const float DARK[2] = { -0.42f, -0.2f }, LIGHT[2] = { 0.45f, 0.8f };
    const int was = p->taken;
    float *sum = take(p), *weight = take(p), *skin = r->skin;
    const float *plain = r->plain, *cover = r->cover;
    broad(p, plain, around, 0.045f);
    for (int pass = 0; pass < 3; ++pass) {
        EACH(p,
            float d = (plain[i] - around[i]) / fmaxf(24, around[i]);
            skin[i] = over(d, DARK) * (1 - over(d, LIGHT)) * cover[i]; sum[i] = skin[i] * plain[i];);
        broad(p, skin, weight, 0.045f);
        broad(p, sum, sum, 0.045f);
        EACH(p, around[i] = weight[i] > 0.05f ? sum[i] / weight[i] : plain[i];);
    }
    p->taken = was;
}

/// Hair by its strands. Also the size of the finest texture, which is measured on the way.
static void find_hair(Plate *p, const Reading *r) {
    const int was = p->taken;
    float *scale = take(p), *fine = take(p), *fineRound = take(p), *coarse = take(p), *strong = take(p), *agree = take(p), *t = take(p);
    float *hair = r->hair, *grain = r->grain;
    const float *light = r->light, *plain = r->plain;
    const float reach = 0.027f, longer = 0.005f * p->face;
    broad(p, plain, t, 0.01f);
    broad(p, plain, scale, 0.06f);
    // The dark contrast finer than the pores' cut, and that between it and about 0.8% of the face, in hundredths of the
    // lightness round there. Only the dark part: glints are not hair.
    EACH(p,
        scale[i] = 200 / fmaxf(16, scale[i]);
        grain[i] = fabsf(plain[i] - light[i]);
        coarse[i] = fminf(12, fmaxf(0, t[i] - plain[i]) * scale[i]);
        t[i] = fmaxf(0, plain[i] - light[i]) * scale[i];);
    broad(p, t, fine, 0.0122f);
    broad(p, t, fineRound, reach);
    broad(p, coarse, coarse, reach);
    broad(p, grain, grain, reach);
    soften(p, light, t, 0.0012f);
    slopes(p, t, NULL, 0.01f, strong, agree);
    EACH(p,
        float strand = sqrtf(strong[i]) * longer * scale[i];
        float combed = over(agree[i], STRANDS_AGREE) * over(strand, STRANDS_STEEP) * over(strand / fmaxf(0.3f, fine[i]), STRANDS_OVER_GRAIN);
        float curled = over(coarse[i] / fmaxf(0.3f, fineRound[i]), CURLS_COARSE) * over(fine[i], FINE_GRAIN) * over(coarse[i], COARSE_GRAIN);
        hair[i] = fmaxf(combed, curled););
    p->taken = was;
}

/// Freckles and moles: small spots that stand out by themselves and are brown, or too dark for a blemish. `colored` is 0 where the
/// picture is black and white.
static void find_kept(Plate *p, const Reading *r, const float *around, const float *colored) {
    const int was = p->taken;
    float *red = take(p), *green = take(p), *blue = take(p), *power = take(p), *drop = take(p), *round = take(p), *wide = take(p);
    float *keep = r->keep;
    const float *skin = r->skin, *hair = r->hair, *grain = r->grain, *plain = r->plain;
    // How far each channel lies under its mean round the spot, as a share of it (a difference of logarithms).
    EACH(p,
        float g = (1 - 0.299f * r->red[i] - 0.114f * r->blue[i]) / 0.587f, l = logf(fmaxf(4, plain[i]));
        red[i] = l + logf(fmaxf(0.02f, r->red[i])); green[i] = l + logf(fmaxf(0.02f, g)); blue[i] = l + logf(fmaxf(0.02f, r->blue[i])););
    broad(p, green, wide, 0.04f);
    float *channels[3] = { red, blue, green };
    for (int k = 0; k < 3; ++k) {
        float *channel = channels[k];
        broad(p, channel, round, 0.012f);
        EACH(p, channel[i] = round[i] - channel[i];);
    }
    EACH(p,
        float g = fmaxf(0, green[i]);
        wide[i] -= round[i];                      // how much darker than the skin farther off the whole area is
        round[i] = 2 * fmaxf(0, -green[i]);       // the usual unevenness, by its light side: the dark side has the spots
        drop[i] = g * g * g; power[i] = g * g; red[i] *= g; blue[i] *= g;);
    // One spot's color is known from all its pixels, the darkest most.
    broad(p, round, round, 0.03f);
    broad(p, drop, drop, 0.004f);
    broad(p, power, power, 0.004f);
    broad(p, red, red, 0.004f);
    broad(p, blue, blue, 0.004f);
    // How much blue brown takes depends on the light and the camera, so it is read from all the spots round here together.
    float *alone = green, *weight = round;
    EACH(p,
        float q = 1 / fmaxf(1e-6f, power[i]);
        drop[i] *= q; red[i] *= q;
        alone[i] = over(drop[i] / (round[i] + 0.01f), STANDS_ALONE) * (1 - hair[i]);
        float share = alone[i] * skin[i] * fminf(1, 0.0144f * q);
        weight[i] = share * power[i]; blue[i] *= share;
        alone[i] *= 1 - over(wide[i] / (drop[i] + 0.01f), PART_OF_BLOTCH););
    broad(p, weight, weight, 0.05f);
    broad(p, blue, blue, 0.05f);
    float *brown = power, *mole = wide, *many = round;
    EACH(p,
        float shade = blue[i] / fmaxf(1e-7f, weight[i]);
        brown[i] = over(shade, FRECKLE_BLUE) * (1 - over(shade, TOO_YELLOW)) * over(red[i], FRECKLE_RED) * (1 - over(red[i], SHADE_RED))
            * over(around[i], LIGHT_ENOUGH) * alone[i];
        brown[i] += (1 - colored[i]) * (alone[i] - brown[i]);   // without color there is nothing more to go by
        mole[i] = over(red[i], MOLE_RED) * over(drop[i], MOLE_DARK) * alone[i];
        keep[i] = brown[i] * over(drop[i], FRECKLE_DARK););
    broad(p, keep, many, 0.05f);
    // In rough skin the pores' own shadows are as dark as a faint freckle, so there it has to be darker too.
    EACH(p,
        float freckled = over(many[i], FRECKLED), harder = 1 + 1.5f * (1 - freckled) + fminf(ROUGH_MOST, fmaxf(0, 0.4f * grain[i] - 1));
        float sure = fmaxf(mole[i], brown[i] * over(drop[i] / harder, FRECKLE_DARK)) * (1 + freckled), told = fmaxf(colored[i], mole[i]);
        keep[i] = (GRAY_KEPT + (KEPT - GRAY_KEPT) * told) * fmaxf(0, fminf(1, (sure - SPOT_KEPT[0]) / (SPOT_KEPT[1] - SPOT_KEPT[0]))););
    p->taken = was;
}

/// How much paler than the skin about it each place is, measured along that skin's own color: a highlight has the lamp's color,
/// teeth and paper have next to none, and a blemish is redder or browner, so it is not pale. Also whether that skin has a color at
/// all (`colored`).
static void find_pale(Plate *p, const Reading *r, float *colored) {
    static const float COLORED[2] = { 0.003f, 0.012f };   // below it the skin has no color itself, as in a black-and-white picture
    const int was = p->taken;
    float *red = take(p), *blue = take(p), *weight = take(p), *pale = r->pale;
    const float *skin = r->skin;
    EACH(p, red[i] = (r->red[i] - 1) * skin[i]; blue[i] = (r->blue[i] - 1) * skin[i];);
    broad(p, red, red, AREA);
    broad(p, blue, blue, AREA);
    broad(p, skin, weight, AREA);
    EACH(p,
        float x = red[i] / weight[i], y = blue[i] / weight[i], much = x * x + y * y;
        float left = ((r->red[i] - 1) * x + (r->blue[i] - 1) * y) / fmaxf(1e-4f, much);
        colored[i] = over(much, COLORED);
        pale[i] = fmaxf(0, fminf(1, 1 - left)) * colored[i];);
    p->taken = was;
}

/// Edges in the color, whatever the lightness does there: a face before a backdrop as light as itself has no others, and evened
/// out across them it would get a gray rim, and the backdrop a glow.
static void find_rims(Plate *p, const Reading *r, const float *around) {
    const int was = p->taken;
    const float longer = 0.01f * p->face;
    float *red = take(p), *blue = take(p), *strong = take(p), *agree = take(p), *rim = r->rim;
    EACH(p, red[i] = RIM_RED * r->red[i]; blue[i] = RIM_BLUE * r->blue[i];);
    soften(p, red, red, 0.003f);
    soften(p, blue, blue, 0.003f);
    slopes(p, red, blue, 0.011f, strong, agree);
    EACH(p, rim[i] = over(agree[i], LINE_AGREES) * over(sqrtf(strong[i]) * longer * fminf(1, around[i] / RIM_LIGHT), RIM_STEEP););
    p->taken = was;
}

static void read_skin(Plate *p, const Reading *r) {
    static const float NOT_SKIN[2] = { 0.12f, 0.42f };
    const int was = p->taken;
    const float longer = 0.01f * p->face;
    float *around = take(p), *t = take(p), *weight = take(p);
    float *skin = r->skin, *hair = r->hair, *open = r->open, *agree = r->agree, *steep = r->steep;
    fill_clear(p, r);
    soften(p, r->light, r->plain, PORE);
    soften(p, r->red, r->red, PORE);
    soften(p, r->blue, r->blue, PORE);
    EACH(p, float share = 1 / fmaxf(4, r->plain[i]); r->red[i] *= share; r->blue[i] *= share;);
    find_skin(p, r, around);
    find_hair(p, r);
    // Whole areas that are no skin, not a dark spot by itself. A clear pixel is neither: a cut-out is evened out up to its rim.
    EACH(p, t[i] = r->cover[i] - skin[i];);
    box(p, t, t, 0.015f);
    box(p, r->cover, weight, 0.015f);
    EACH(p,
        open[i] = 1 - over(t[i] / fmaxf(0.01f, weight[i]), NOT_SKIN);
        skin[i] = skin[i] * (1 - 0.85f * hair[i]) + 1e-3f * r->cover[i] + 1e-6f;);
    find_pale(p, r, weight);
    find_kept(p, r, around, weight);
    soften(p, r->plain, t, 0.003f);
    slopes(p, t, NULL, 0.011f, steep, agree);
    EACH(p, agree[i] = over(agree[i], LINE_AGREES); steep[i] = sqrtf(steep[i]) * longer * (150 / fmaxf(40, around[i])););
    find_rims(p, r, around);
    p->taken = was;
}

/// The correction, for one strength of edges to keep.
static void correct(Plate *p, const Reading *r, float edges, const Correction *c) {
    const int was = p->taken;
    float *spots = take(p), *base = take(p), *gate = take(p), *line = take(p), *slow = take(p), *t = take(p), *weight = take(p);
    float *follows = take(p), *own = take(p);
    float *light = c->light, *red = c->red, *blue = c->blue;
    const float *plain = r->plain, *skin = r->skin, *hair = r->hair, *open = r->open, *keep = r->keep, *pale = r->pale, *rim = r->rim;
    even(p, plain, skin, rim, spots, SPOT, SPOT_STEP * edges);
    even(p, spots, skin, rim, base, BLOTCH, BLOTCH_STEP * edges);
    for (int k = 0; k < 2; ++k) {
        const float *from = k ? r->blue : r->red;
        float *to = k ? blue : red;
        even(p, from, skin, rim, t, SPOT_COLOR, SPOT_COLOR_STEP * edges);
        even(p, t, skin, rim, weight, BLOTCH_COLOR, BLOTCH_COLOR_STEP * edges);
        EACH(p, to[i] = COLOR_TAKEN * (from[i] - t[i]) + BROAD_COLOR_TAKEN * (t[i] - weight[i]););
    }
    // Where the correction may go at all.
    EACH(p, line[i] = LINE_KEPT * r->agree[i] * over(r->steep[i] / edges, LINE_STEEP););
    broad(p, line, t, SHOULDER);
    EACH(p, own[i] = 1 - open[i];);
    broad(p, own, own, FRINGE);
    EACH(p,
        line[i] = fmaxf(line[i], fminf(LINE_KEPT, SHOULDER_KEPT * t[i]));
        float d = (plain[i] - base[i]) / (LARGEST_STEP * edges);
        d *= d;
        gate[i] = expf(-d * d) * (1 - HAIR_KEPT * hair[i]) * open[i] * (1 - fminf(1, FRINGE_KEPT * own[i]))
            * (1 - line[i]) * (1 - keep[i]););
    soften(p, gate, gate, PORE);
    EACH(p, t[i] = (plain[i] - base[i]) * gate[i];);
    broad(p, t, slow, 0.05f);
    broad(p, gate, weight, 0.05f);
    EACH(p, slow[i] = SHADE_KEPT * slow[i] / fmaxf(0.05f, weight[i]); t[i] = base[i] * skin[i];);
    // The skin's lightness farther round, to tell the shine by.
    broad(p, t, t, AREA);
    broad(p, skin, weight, AREA);
    EACH(p, t[i] /= weight[i];);
    broad(p, plain, weight, 0.01f);
    EACH(p,
        float shine = fmaxf(0, base[i] - t[i] - 6), lighter = weight[i] - t[i];
        float d = plain[i] - base[i] - slow[i], under = fmaxf(0, spots[i] - base[i]);
        float off = d < 0 ? DARK_TAKEN * d : BROAD_LIGHT_TAKEN * fminf(d, under) + LIGHT_TAKEN * fmaxf(0, d - under);
        off += SHINE_TAKEN * shine * shine / (shine + 6);
        float white = over(pale[i], WHITE), tint = fmaxf(white, over(pale[i], HIGHLIGHT) * over(lighter, HIGHLIGHT_LIGHTER));
        light[i] = off * gate[i] * (off > 0 ? 1 - fmaxf(WHITE_KEPT * white, HIGHLIGHT_KEPT * tint) : 1);
        c->glint[i] = GLINT_TAKEN * fmaxf(0, fminf(1, (lighter - 2) / 12)) * (1 - hair[i]) * open[i] * (1 - white);
        c->fine[i] = (1 - hair[i]) * open[i] * (1 - line[i]) * (1 - keep[i]);
        // Redness runs along the folds too, so more of a line's color goes than of its lightness.
        float color = gate[i] / (1 - line[i]) * (1 - 0.5f * line[i]);
        follows[i] = tint * color; own[i] = 1 - tint;
        red[i] *= color * own[i]; blue[i] *= color * own[i];);
    broad(p, own, weight, 0.03f);
    broad(p, red, t, 0.03f);
    broad(p, blue, slow, 0.03f);
    EACH(p, float k = COLOR_FOLLOWS * follows[i] / fmaxf(0.1f, weight[i]); red[i] += k * t[i]; blue[i] += k * slow[i];);
    p->taken = was;
}

/// A row of a plane at the picture's own size, by straight interpolation.
static void enlarge(const Plate *p, const float *plane, int y, int width, float *row) {
    const float down = (y + 0.5f) / p->step - 0.5f, below = down - floorf(down);
    const int first = (int)floorf(down);
    const float *a = plane + (size_t)within(first, p->height) * p->width, *b = plane + (size_t)within(first + 1, p->height) * p->width;
    for (int x = 0; x < width; ++x) {
        float across = (x + 0.5f) / p->step - 0.5f, right = across - floorf(across);
        int i = within((int)floorf(across), p->width), j = within((int)floorf(across) + 1, p->width);
        row[x] = (a[i] * (1 - right) + a[j] * right) * (1 - below) + (b[i] * (1 - right) + b[j] * right) * below;
    }
}

void skin_evening_end(SkinEveningRoom *room) {
    if (room->start) munmap(room->start, room->length);
    *room = (SkinEveningRoom){0};
}

/// The small copy's size: the face as wide as it takes to see its pores, and less where the picture would leave more than about
/// 6 MP, so that time and memory stay bounded for a small face in a large picture.
/// `more`: how many numbers there is to be room for behind the planes.
static bool lay_out(Plate *p, int width, int height, float faceWidth, size_t more, SkinEveningRoom *room) {
    const float face = fmaxf(1, fminf(faceWidth, 4.0f * (width > height ? width : height)));
    int step = (int)fmaxf(1, face / FACE);
    while (((double)width / step) * ((double)height / step) > LARGEST) step++;
    p->step = step;
    p->face = face / step;
    p->width = (width + step - 1) / step;
    p->height = (height + step - 1) / step;
    p->count = (size_t)p->width * p->height;
    p->taken = 0;
    const size_t length = (p->count * PLANES + more) * sizeof(float);
    if (room->length < length) {
        skin_evening_end(room);
        void *start = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
        if (start == MAP_FAILED) return false;
        *room = (SkinEveningRoom){ start, length };
    }
    p->room = room->start;
    return true;
}

// The two depths share each loop.
#define EVEN(NAME, TYPE, TOP) \
bool NAME(const TYPE *pixels, size_t rowBytes, int width, int height, float faceWidth, const SkinEvening *settings, int count, \
          TYPE *const *outputs, SkinEveningRoom *room) { \
    if (width < 1 || height < 1 || count < 1) return true; \
    Plate plate, *p = &plate; \
    SkinEveningRoom own = {0}; \
    /* Seven planes' rows for each part the picture is written in. */ \
    const int part = height > 64 * 32 ? (height + 63) / 64 : 32; \
    if (!lay_out(p, width, height, faceWidth, (size_t)((height + part - 1) / part) * width * 7, room ? room : &own)) return false; \
    float *rows = p->room + p->count * PLANES; \
    const Reading reading = { take(p), take(p), take(p), take(p), take(p), take(p), take(p), take(p), take(p), take(p), take(p), take(p), take(p), take(p) }; \
    const Correction correction = { take(p), take(p), take(p), take(p), take(p) }; \
    const Plate small = plate; \
    in_parts(p->height, 16, ^(int from, int to) { \
        const int step = small.step; \
        for (int y = from; y < to; ++y) for (int x = 0; x < small.width; ++x) { \
            float sum[4] = {0}; \
            int pixelsHere = 0; \
            for (int j = y * step; j < (y + 1) * step && j < height; ++j) { \
                const TYPE *s = (const TYPE *)((const uint8_t *)pixels + j * rowBytes) + (size_t)x * step * 4; \
                for (int i = x * step; i < (x + 1) * step && i < width; ++i, s += 4) { \
                    for (int c = 0; c < 4; ++c) sum[c] += s[c]; \
                    pixelsHere++; \
                } \
            } \
            size_t i = (size_t)y * small.width + x; \
            float scale = sum[3] > 0 ? 255 / sum[3] : 0; \
            reading.red[i] = sum[0] * scale; \
            reading.blue[i] = sum[2] * scale; \
            reading.light[i] = (0.299f * sum[0] + 0.587f * sum[1] + 0.114f * sum[2]) * scale; \
            reading.cover[i] = sum[3] / (TOP * pixelsHere); \
        } \
    }); \
    read_skin(p, &reading); \
    float last = 0; \
    for (int n = 0; n < count; ++n) { \
        const float edges = fmaxf(1.0f / 3, fminf(3, settings[n].edges)); \
        if (edges != last) correct(p, &reading, edges, &correction); \
        last = edges; \
        const float amount = settings[n].amount, less = 1 - fmaxf(0, fminf(1, settings[n].texture)); \
        TYPE *target = outputs[n]; \
        in_parts(height, part, ^(int from, int to) { \
            float *light = rows + (size_t)(from / part) * width * 7, *red = light + width, *blue = red + width, *glint = blue + width; \
            float *plain = glint + width, *fine = plain + width, *grain = fine + width; \
            for (int y = from; y < to; ++y) { \
                enlarge(&small, correction.light, y, width, light); \
                enlarge(&small, correction.red, y, width, red); \
                enlarge(&small, correction.blue, y, width, blue); \
                enlarge(&small, correction.glint, y, width, glint); \
                enlarge(&small, correction.fine, y, width, fine); \
                enlarge(&small, reading.plain, y, width, plain); \
                enlarge(&small, reading.grain, y, width, grain); \
                const TYPE *s = (const TYPE *)((const uint8_t *)pixels + y * rowBytes); \
                TYPE *t = (TYPE *)((uint8_t *)target + y * rowBytes); \
                for (int x = 0; x < width; ++x, s += 4, t += 4) { \
                    const float alpha = s[3]; \
                    if (alpha <= 0) { memcpy(t, s, 4 * sizeof(TYPE)); continue; } \
                    const float scale = 255 / alpha, color[3] = { s[0] * scale, s[1] * scale, s[2] * scale }; \
                    const float value = 0.299f * color[0] + 0.587f * color[1] + 0.114f * color[2]; \
                    /* The finest texture: its glints first, then as much of the rest as is asked for. A lash or an edge is no */ \
                    /* texture, so nothing moves by more than a few times the usual grain. */ \
                    const float own = value - plain[x], usual = 1.5f * grain[x]; \
                    const float dull = own - glint[x] * fmaxf(0, own - 2 * usual); \
                    float evened = value - own + dull - less * fine[x] * fmaxf(-6 * usual, fminf(6 * usual, dull)); \
                    evened = fmaxf(0, evened - light[x]); \
                    /* Its color goes along with its lightness, but near black that says nothing: what is added there is gray. */ \
                    const float share = 1 / fmaxf(NEAR_BLACK, value), lift = evened - value, gray = lift * (1 - value * share); \
                    const float scaled = 1 + lift * share; \
                    const float r = color[0] * scaled + gray - evened * red[x], b = color[2] * scaled + gray - evened * blue[x]; \
                    const float full[3] = { r, (evened - 0.299f * r - 0.114f * b) / 0.587f, b }; \
                    for (int c = 0; c < 3; ++c) { \
                        float mixed = color[c] + amount * (fmaxf(0, fminf(255, full[c])) - color[c]); \
                        t[c] = (TYPE)fminf(alpha, fmaxf(0, rintf(mixed / scale))); \
                    } \
                    t[3] = s[3]; \
                } \
            } \
        }); \
    } \
    skin_evening_end(&own); \
    return true; \
}
EVEN(skin_even8, uint8_t, 255.0f)
EVEN(skin_even16, uint16_t, 65535.0f)
