#ifndef SkinEvening_h
#define SkinEvening_h
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
/// How a copy of the picture is evened out.
typedef struct {
    float amount;   // how far what is uneven goes: 0 leaves the picture as it is, 1 is all the method takes out. A linear scale on the correction.
    float texture;  // how much of the finest texture (pores) stays, 0-1; hair is kept from it.
    float edges;    // how strong a change counts as an edge to keep: 1 as tuned, below 1 (to 1/3) keeps fainter ones too, above 1 (to 3) evens more out.
} SkinEvening;
/// The memory the work is done in, up to about 0.9 GB. Begun as {0} and handed to call after call it is kept from one to the next, and
/// skin_evening_end gives it back to the system, which free would not do. NULL is memory of the call's own.
typedef struct { void *start; size_t length; } SkinEveningRoom;
void skin_evening_end(SkinEveningRoom *room);
/// Premultiplied RGBA, rows rowBytes apart, straight sRGB values; writes outputs[i] (same size and rowBytes, not overlapping pixels) by settings[i], all from one analysis.
/// faceWidth: the face's width in pixels; every length is a share of it. False when there is no memory for it.
/// A face that is small in a large picture is better cut out and evened by itself: the whole picture is read on one copy of at most
/// 6.5 megapixels, on which such a face has too few pixels for its spots to be told and taken out. Cut it out with a margin of 0.3
/// of its width on every side, starting at a multiple of the working step (the whole part of faceWidth / 600, at least 1), and give
/// it its own faceWidth. What lies farther away than that changes a pixel by a level of 8 bits at most.
bool skin_even8(const uint8_t *pixels, size_t rowBytes, int width, int height, float faceWidth, const SkinEvening *settings, int count, uint8_t *const *outputs, SkinEveningRoom *room);
bool skin_even16(const uint16_t *pixels, size_t rowBytes, int width, int height, float faceWidth, const SkinEvening *settings, int count, uint16_t *const *outputs, SkinEveningRoom *room);
#endif
