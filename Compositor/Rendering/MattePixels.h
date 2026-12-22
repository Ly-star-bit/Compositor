#ifndef MattePixels_h
#define MattePixels_h
#include <stdint.h>
#include <stddef.h>
// A mask worked out anew along its edge from the picture's own colors, for hair and fur (Select and Mask).
//
// Within `reach` pixels of where the mask turns from hiding to showing, each pixel is taken to be a mix of a
// foreground and a backdrop color. What those two are like there (an average and how far colors stray from it) comes
// from the surely shown and surely hidden pixels nearest by, and the share of the foreground is the one that makes the
// pixel's color the likeliest. Where the two look alike and the color tells nothing, the mask as it was decides.
//
// `rgba`: premultiplied, 4 bytes a pixel, `stride` bytes a row; `mask`: width * height bytes, 255 shown;
// `alpha`: the new mask, as large. Returns 0, or -1 when memory runs out.
int matte_refine(const uint8_t *rgba, size_t stride, const uint8_t *mask, size_t width, size_t height, float reach,
                 uint8_t *alpha);
// The picture with the backdrop's color taken out of the pixels `alpha` shows only partly (Decontaminate Colors), and the
// foreground's color carried on past them for `beyond` pixels, so a softened or grown edge shows no backdrop either.
// `amount`: how much of the way, 0 to 1. `out`: as `rgba`, its own transparency kept, and every other pixel as it was.
int matte_decontaminate(const uint8_t *rgba, size_t stride, const uint8_t *alpha, size_t width, size_t height, float beyond,
                        float amount, uint8_t *out, size_t out_stride);
#endif
