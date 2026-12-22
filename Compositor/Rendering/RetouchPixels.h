#include <stdint.h>
#include <stddef.h>
/// Frequency separation's high layer, written over `original`: half of each channel's difference from `low`, about
/// middle gray, so Linear Light over the low layer rebuilds the original to within a level. Premultiplied RGBA, rows
/// `rowBytes` apart; the alpha is the original's.
void retouch_high8(uint8_t *original, const uint8_t *low, size_t rowBytes, int width, int height);
void retouch_high16(uint16_t *original, const uint16_t *low, size_t rowBytes, int width, int height);
/// Skin smoothing, written over `original`: the blemish-sized band between `fine` (blurred by the texture's radius) and
/// `broad` (blurred past the blemishes) taken out where it's faint, left where it's as strong as an edge (`threshold`,
/// 0–1, of lightness), half as much where it lightens (the face's highlights), and the texture finer than `fine` kept
/// by `texture` (0–1).
void retouch_smooth8(uint8_t *original, const uint8_t *fine, const uint8_t *broad, size_t rowBytes, int width, int height,
                     float texture, float threshold);
void retouch_smooth16(uint16_t *original, const uint16_t *fine, const uint16_t *broad, size_t rowBytes, int width,
                      int height, float texture, float threshold);
/// One pass of a box blur, `radius` each way, over columns `x0`..<`x1` and rows `y0`..<`y1` of an 8-bit mask `width` across
/// and `height` down, its rows packed; past an edge, the edge's own value counts on. Down the columns every column's sum
/// is kept at once (`sums`, room for `x1` - `x0`), so memory is read row by row.
void mask_box_rows(const uint8_t *source, uint8_t *target, int width, int radius, int x0, int x1, int y0, int y1);
void mask_box_columns(const uint8_t *source, uint8_t *target, int32_t *sums, int width, int height, int radius,
                      int x0, int x1, int y0, int y1);
