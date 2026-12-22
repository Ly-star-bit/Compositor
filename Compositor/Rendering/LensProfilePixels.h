#ifndef LensProfilePixels_h
#define LensProfilePixels_h
#include <stddef.h>
#include <stdint.h>

// A lens's own faults, taken out by its measurements: how far it bends the picture, how much darker its corners are and how
// far apart its red and blue fall. All radii are measured from the picture's center, 1 at its corners, whatever its size.
typedef struct {
    // Where a point of the straightened picture is in the photo: its radius r times 1 + d[0]r + d[1]r² + d[2]r³ + d[3]r⁴.
    double distortion[4];
    // Where its red and its blue are, from there: that radius times c[0] + c[1]r + c[2]r².
    double red[3], blue[3];
    // The light at that radius, 1 in the center: 1 + v[0]r² + v[1]r⁴ + v[2]r⁶. Its falloff is undone by `lighten`, 0…1.
    double vignetting[3], lighten;
    // How much of the photo the straightened picture shows: below 1 enlarges it (`lens_profile_scale`).
    double scale;
} LensProfile;

typedef enum { LENS_PIXELS_8, LENS_PIXELS_16, LENS_PIXELS_HALF } LensPixelDepth;

// The scale at which the straightened picture just fills a frame of these proportions, with no empty edges.
double lens_profile_scale(size_t width, size_t height, const double distortion[4]);

// `source` into `destination`, both premultiplied RGBA in sRGB with rows `stride` bytes apart, 8 or 16 bits a channel or,
// for HDR, 16-bit floats that go on past white. Bicubic; the falloff is undone in linear light. A pixel moved by nothing is
// copied exactly.
void lens_profile_correct(const uint8_t *source, uint8_t *destination, size_t width, size_t height, size_t stride,
                          LensPixelDepth depth, const LensProfile *profile);
#endif
