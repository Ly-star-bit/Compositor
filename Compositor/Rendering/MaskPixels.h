#ifndef MaskPixels_h
#define MaskPixels_h
#include <stdint.h>
#include <stddef.h>
// The masks a Camera Raw layer's panel draws: gradients in document pixels, and the tones or colors of a picture.
//
// Each writes `rows` rows of `width` bytes, 255 where the adjustment shows wholly, starting `first` rows down the mask,
// so a large one is drawn on every core. They are worked out in floating point and rounded with a fixed pattern of
// noise finer than a level, so a long gradient has no steps in it; what is wholly shown or wholly hidden stays so.
// `invert` turns the mask the other way round.

// Shown at (startX, startY) and before it, hidden at (endX, endY) and past it, eased in between.
void mask_linear(uint8_t *mask, size_t width, size_t first, size_t rows, float startX, float startY, float endX, float endY,
                 int invert);
// Shown inside an ellipse whose own axes, `radiusX` and `radiusY` long, are turned by `angle` radians clockwise as the
// rows run down. `feather`, 0 to 1: how much of the way in from its rim the edge takes to come to full strength.
void mask_radial(uint8_t *mask, size_t width, size_t first, size_t rows, float centerX, float centerY, float radiusX, float radiusY,
                 float angle, float feather, int invert);
// `rgba` below: premultiplied, 4 bytes a pixel, `stride` bytes a row, pointing at row `first`. A pixel shows as much as
// it is opaque.
//
// The pixels whose brightness (0 to 1, as the histogram has it) is from `low` to `high`, fading out over `lowFade` below
// and `highFade` above.
void mask_luminance(const uint8_t *rgba, size_t stride, uint8_t *mask, size_t width, size_t first, size_t rows,
                    float low, float high, float lowFade, float highFade, int invert);
// The pixels whose color is within `reach` of `color` (straight sRGB, 0 to 1), fading out over `fade` past that.
// Measured in Oklab, where equal steps look equal, brightness counting for less than hue and strength, so light and
// shade on one color stay together.
void mask_color(const uint8_t *rgba, size_t stride, uint8_t *mask, size_t width, size_t first, size_t rows,
                const float *color, float reach, float fade, int invert);

enum { MASK_ADD, MASK_SUBTRACT, MASK_INTERSECT };
// `shape` put together with `base`, into `shape`, pixel by pixel.
void mask_combine(const uint8_t *base, uint8_t *shape, size_t count, int how, int invert);
void mask_invert(uint8_t *mask, size_t count);
// The mask as red, half covering where it shows wholly: premultiplied RGBA.
void mask_red(const uint8_t *mask, uint8_t *rgba, size_t count);
// `mask` turned toward `other` by `share` (255 all the way), in place.
void mask_blend(uint8_t *mask, const uint8_t *other, const uint8_t *share, size_t count);
#endif
