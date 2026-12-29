// Draws a picture with transparency (subtitles) into a YCbCr picture in memory, with the CPU only: iOS forbids the GPU
// while the app is in the background, which is where Picture in Picture runs. Plain C, no Apple headers
// (test/native/sub_burn_test.c runs it anywhere).
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum sub_burn_curve { SUB_BURN_SDR, SUB_BURN_PQ, SUB_BURN_HLG };

struct sub_burn_format {
    int w, h;                  // luma size
    int sx, sy;                // chroma is 1 << sx times narrower and 1 << sy times lower
    int bits;                  // 8: one byte per value; 10: two bytes, value in the upper 10 bits (P010)
    bool full;                 // full range instead of video range
    double kr, kb;             // luma weights of the matrix (BT.601 / 709 / 2020)
    enum sub_burn_curve curve; // SDR colours are brought into this one, white at 203 nits
};

struct sub_burn;

struct sub_burn *sub_burn_create(void);
void sub_burn_free(struct sub_burn *b);

// The overlay to draw from now on: BGRA, premultiplied, the size of the picture. Only [x0,x1) × [y0,y1) is looked at.
// False: out of memory (nothing is drawn then).
bool sub_burn_set(struct sub_burn *b, const struct sub_burn_format *f, const uint8_t *bgra, ptrdiff_t stride,
                  int x0, int y0, int x1, int y1);
void sub_burn_clear(struct sub_burn *b);

// There is something to draw.
bool sub_burn_visible(const struct sub_burn *b);

// Draws over a picture of the format given to sub_burn_set. c: Cb and Cr interleaved.
void sub_burn_draw(const struct sub_burn *b, uint8_t *y, ptrdiff_t y_stride, uint8_t *c, ptrdiff_t c_stride);
