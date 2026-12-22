#ifndef StrayPixels_h
#define StrayPixels_h
#include <stdint.h>
#include <stddef.h>
// Remove Stray Hairs: single strands standing out from a head's hair, found against the backdrop and taken out of it.
//
// Every pixel beside the person is read as a share of hair over backdrop, from the color of the hair nearest and of the
// backdrop round it (both read over small cells, and spread to where there is none), or as hair lit from behind, brighter
// than the backdrop. A strand is a line of more hair than either side of it. How much more it must be follows what the
// backdrop itself is like there: lines the other way about, less than either side, are as frequent as chance lines in it,
// so a busy one asks for more than it has.
//
// `rgba`: premultiplied, 4 bytes a pixel. The rest are `width` × `height`, a value a pixel, tightly packed.

// How far each pixel is a strand's middle, as a multiple of what its surroundings ask for (`strength`; negative where a
// line alone isn't enough, and it has to come out of the hair too), its share of hair (`share`, 255 all) and how much
// hair it is among (`density`, 254 all; 255 marks a thing never to touch). `person` and `hair`: the people, and what of
// them is hair. `guarded`: about the ears, where only what has the hair's own color is a strand, and what is neither that
// nor backdrop is such a thing. `thickness`: of the widest strand, and `reach` how far from the hair, both in pixels.
// `busy`: the part of the backdrop within reach, 0 to 1, whose own detail hides strands. Returns 0, or -1 when memory
// runs out.
int stray_find(const uint8_t *rgba, size_t stride, const uint8_t *person, const uint8_t *hair, const uint8_t *guarded,
               size_t width, size_t height, float thickness, float reach, float *strength, uint8_t *share, uint8_t *density, float *busy);

// Marks the strands an `amount` of 0 to 1 takes out, their edges included, 255 all: the plainest and loosest first. Hair
// close to more of its own stays, so an outline keeps its soft edge. `length`: receives how many pixels of strand.
int stray_mark(const float *strength, const uint8_t *share, const uint8_t *density, size_t width, size_t height, float thickness, float amount,
               uint8_t *mask, long *length);

// `rgba` with the backdrop carried on through what `mask` marks at all, its grain included; the rest as it was. Nothing
// is taken from the person or from hair.
int stray_clear(const uint8_t *rgba, size_t stride, const uint8_t *person, const uint8_t *share, const uint8_t *density, const uint8_t *mask,
                size_t width, size_t height, float thickness, uint8_t *out, size_t out_stride);
#endif
