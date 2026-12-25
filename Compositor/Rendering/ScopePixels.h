#ifndef ScopePixels_h
#define ScopePixels_h

#include <stddef.h>
#include <stdint.h>

// What the scopes read: every `step`th pixel each way of `rgba` (premultiplied 8-bit sRGB, first row at the top). One counts 0…255
// by its alpha, and by `mask` where there is one, `maskWidth` × `maskHeight` stretched over the picture.
typedef struct {
    const uint8_t *rgba;
    size_t width, height, stride;
    int step;
    const uint8_t *mask;
    size_t maskWidth, maskHeight;
} ScopeSource;

// 256 bins each of red, green and blue, added into `bins`: 1 for a whole pixel.
void scope_histogram(const ScopeSource *source, double *bins);

// The waveforms: for each of `columns` across the picture, how much of it is at each level, white first. `cells` holds
// `columns` × 256 × 4, added to: red, green, blue and brightness. `full`: what each column would come to with all of it counted.
void scope_waves(const ScopeSource *source, int columns, uint32_t *cells, uint32_t *full);

// The vectorscope: `side` × `side` cells, added to, of Cb across and Cr up (Rec. 709, of the encoded values), from -`reach` to
// `reach`. Returns all that was counted, what lies past the edges too.
double scope_colors(const ScopeSource *source, double reach, int side, uint32_t *cells);

// One channel of the waveforms (0…3) as `columns` × 256 premultiplied pixels of one color, the denser the more there is.
// `gain`: more than 1 where only some of the picture was counted.
void scope_paint_wave(const uint32_t *cells, const uint32_t *full, int columns, int channel, double gain, const float color[3], uint8_t *rgba);

// The vectorscope as premultiplied pixels, each in the color it stands for, `brightness` of that, 0…1; or all in `only`.
void scope_paint_colors(const uint32_t *cells, double total, double reach, int side, float brightness, const float *only, uint8_t *rgba);

#endif
