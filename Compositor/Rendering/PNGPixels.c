#include "PNGPixels.h"
#include <string.h>

static inline uint8_t paeth(int left, int up, int corner) {
    int a = up - corner, b = left - corner, c = a + b;
    a = a < 0 ? -a : a;
    b = b < 0 ? -b : b;
    c = c < 0 ? -c : c;
    return (uint8_t)(a <= b && a <= c ? left : b <= c ? up : corner);
}

static uint64_t weight(const uint8_t *bytes, size_t count) {
    uint64_t sum = 0;
    for (size_t i = 0; i < count; i++) sum += bytes[i] < 128 ? bytes[i] : 256 - bytes[i];
    return sum;
}

void png_filter_rows(const uint8_t *source, const uint8_t *above, size_t stride, size_t rows, size_t row, size_t pixel,
                     uint8_t *restrict out, uint8_t *restrict scratch) {
    uint8_t *sub = scratch, *up = scratch + row, *average = scratch + 2 * row, *four = scratch + 3 * row;
    uint8_t *zeros = scratch + 4 * row;
    if (!above) {
        memset(zeros, 0, row);
        above = zeros;
    }
    size_t first = pixel < row ? pixel : row;
    for (size_t y = 0; y < rows; y++) {
        const uint8_t *now = source + y * stride;
        // The first pixel has nothing to its left.
        for (size_t i = 0; i < first; i++) {
            sub[i] = now[i];
            average[i] = (uint8_t)(now[i] - (above[i] >> 1));
            four[i] = (uint8_t)(now[i] - above[i]);
        }
        for (size_t i = 0; i < row; i++) up[i] = (uint8_t)(now[i] - above[i]);
        for (size_t i = first; i < row; i++) sub[i] = (uint8_t)(now[i] - now[i - pixel]);
        for (size_t i = first; i < row; i++) average[i] = (uint8_t)(now[i] - ((now[i - pixel] + above[i]) >> 1));
        for (size_t i = first; i < row; i++) four[i] = (uint8_t)(now[i] - paeth(now[i - pixel], above[i], above[i - pixel]));
        const uint8_t *kinds[5] = { now, sub, up, average, four };
        int best = 0;
        uint64_t least = UINT64_MAX;
        for (int kind = 0; kind < 5; kind++) {
            uint64_t sum = weight(kinds[kind], row);
            if (sum < least) {
                least = sum;
                best = kind;
            }
        }
        *out = (uint8_t)best;
        memcpy(out + 1, kinds[best], row);
        out += row + 1;
        above = now;
    }
}
