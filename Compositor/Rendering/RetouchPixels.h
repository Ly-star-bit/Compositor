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
