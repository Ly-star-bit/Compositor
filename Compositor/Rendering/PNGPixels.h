#ifndef PNGPixels_h
#define PNGPixels_h

#include <stddef.h>
#include <stdint.h>

// Filters rows for a PNG: `rows` of them, `row` bytes each and `stride` apart, `pixel` bytes to a pixel. `above` is the row
// before the first, NULL at the picture's top. Each row out is its filter's number and then its bytes, `row + 1` in all. Of
// the five filters each row gets the one whose bytes, read as signed, come to the least, as libpng and ImageIO choose.
// `scratch` holds `5 * row` bytes.
void png_filter_rows(const uint8_t *source, const uint8_t *above, size_t stride, size_t rows, size_t row, size_t pixel,
                     uint8_t *out, uint8_t *scratch);

#endif
