#include "sub_burn.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

// One value to mix in: out = in * (255 - a) / 255 + v / 255. v is already multiplied by a.
struct cell { uint32_t v; uint32_t a; };
struct cell2 { uint32_t cb, cr; uint32_t a; };
struct span { int from, to; }; // visible part of a row, empty when from >= to

struct sub_burn {
    struct sub_burn_format f;
    bool visible;
    int x, y, w, h;     // luma area, aligned to whole chroma samples
    int cw, ch;         // the same in chroma samples
    struct cell *luma;
    struct cell2 *chroma;
    struct span *rows, *crows;
    size_t luma_cap, chroma_cap, rows_cap, crows_cap;
};

struct sub_burn *sub_burn_create(void) { return calloc(1, sizeof(struct sub_burn)); }

void sub_burn_free(struct sub_burn *b)
{
    if (!b)
        return;
    free(b->luma);
    free(b->chroma);
    free(b->rows);
    free(b->crows);
    free(b);
}

void sub_burn_clear(struct sub_burn *b) { b->visible = false; }
bool sub_burn_visible(const struct sub_burn *b) { return b->visible; }

static bool room(void **p, size_t *cap, size_t count, size_t size)
{
    if (count <= *cap)
        return true;
    void *n = realloc(*p, count * size);
    if (!n)
        return false;
    *p = n;
    *cap = count;
    return true;
}

static double srgb_to_linear(double v) { return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4); }

static double pq(double nits)
{
    double y = pow(nits / 10000.0, 0.1593017578125);
    return pow((0.8359375 + 18.8515625 * y) / (1.0 + 18.6875 * y), 78.84375);
}

// HLG: SDR white is 75 % of the signal (BT.2408), which is 0.265 of the scene light
static double hlg(double linear)
{
    double e = linear * 0.265;
    return e <= 1.0 / 12 ? sqrt(3 * e) : 0.17883277 * log(12 * e - 0.28466892) + 0.55991073;
}

// R'G'B' of the overlay (0..1) in the curve and primaries of the video.
static void to_video(enum sub_burn_curve curve, double rgb[3])
{
    if (curve == SUB_BURN_SDR)
        return;
    double r = srgb_to_linear(rgb[0]), g = srgb_to_linear(rgb[1]), b = srgb_to_linear(rgb[2]);
    // BT.709 → BT.2020
    double l[3] = {
        0.627404 * r + 0.329283 * g + 0.043313 * b,
        0.069097 * r + 0.919540 * g + 0.011362 * b,
        0.016391 * r + 0.088013 * g + 0.895595 * b,
    };
    for (int i = 0; i < 3; i++)
        rgb[i] = curve == SUB_BURN_PQ ? pq(l[i] * 203) : hlg(l[i]);
}

struct code { uint32_t y, cb, cr; };

static uint32_t clamped(double v, double max) { return (uint32_t)(v < 0 ? 0 : v > max ? max : v + 0.5); }

static struct code convert(const struct sub_burn_format *f, uint32_t bgra)
{
    double a = bgra >> 24;
    double rgb[3] = {((bgra >> 16) & 255) / a, ((bgra >> 8) & 255) / a, (bgra & 255) / a};
    for (int i = 0; i < 3; i++)
        rgb[i] = rgb[i] > 1 ? 1 : rgb[i];
    to_video(f->curve, rgb);
    double y = f->kr * rgb[0] + (1 - f->kr - f->kb) * rgb[1] + f->kb * rgb[2];
    double cb = (rgb[2] - y) / (2 * (1 - f->kb)), cr = (rgb[0] - y) / (2 * (1 - f->kr));
    double k = 1 << (f->bits - 8), max = (1 << f->bits) - 1;
    if (f->full)
        return (struct code){clamped(y * max, max), clamped(cb * max + 128 * k, max), clamped(cr * max + 128 * k, max)};
    return (struct code){clamped((16 + 219 * y) * k, max), clamped((128 + 224 * cb) * k, max),
                         clamped((128 + 224 * cr) * k, max)};
}

bool sub_burn_set(struct sub_burn *b, const struct sub_burn_format *f, const uint8_t *bgra, ptrdiff_t stride,
                  int x0, int y0, int x1, int y1)
{
    b->visible = false;
    b->f = *f;
    int mx = (1 << f->sx) - 1, my = (1 << f->sy) - 1;
    // an odd last column / row has no whole chroma sample: left alone
    int maxw = f->w & ~mx, maxh = f->h & ~my;
    x0 = (x0 < 0 ? 0 : x0) & ~mx;
    y0 = (y0 < 0 ? 0 : y0) & ~my;
    x1 = (x1 + mx) & ~mx;
    y1 = (y1 + my) & ~my;
    x1 = x1 > maxw ? maxw : x1;
    y1 = y1 > maxh ? maxh : y1;
    if (x0 >= x1 || y0 >= y1)
        return true;
    b->x = x0;
    b->y = y0;
    b->w = x1 - x0;
    b->h = y1 - y0;
    b->cw = b->w >> f->sx;
    b->ch = b->h >> f->sy;
    if (!room((void **)&b->luma, &b->luma_cap, (size_t)b->w * b->h, sizeof(*b->luma)) ||
        !room((void **)&b->chroma, &b->chroma_cap, (size_t)b->cw * b->ch, sizeof(*b->chroma)) ||
        !room((void **)&b->rows, &b->rows_cap, b->h, sizeof(*b->rows)) ||
        !room((void **)&b->crows, &b->crows_cap, b->ch, sizeof(*b->crows)))
        return false;

    memset(b->chroma, 0, (size_t)b->cw * b->ch * sizeof(*b->chroma));
    for (int y = 0; y < b->ch; y++)
        b->crows[y] = (struct span){b->cw, 0};

    // text is a few flat colours with soft edges: most pixels repeat one of the last ones
    enum { CACHE = 1024 };
    struct { uint32_t key; struct code c; } cache[CACHE];
    memset(cache, 0, sizeof(cache)); // key 0 is transparent, never looked up

    for (int y = 0; y < b->h; y++) {
        const uint8_t *src = bgra + (y0 + y) * stride + (ptrdiff_t)x0 * 4;
        struct cell *l = b->luma + (size_t)y * b->w;
        struct cell2 *c = b->chroma + (size_t)(y >> f->sy) * b->cw;
        struct span *row = &b->rows[y], *crow = &b->crows[y >> f->sy];
        *row = (struct span){b->w, 0};
        for (int x = 0; x < b->w; x++) {
            uint32_t px;
            memcpy(&px, src + x * 4, 4);
            uint32_t a = px >> 24;
            if (!a) {
                l[x] = (struct cell){0, 0};
                continue;
            }
            unsigned slot = (px * 2654435761u) >> 22;
            if (cache[slot].key != px) {
                cache[slot].key = px;
                cache[slot].c = convert(f, px);
            }
            struct code k = cache[slot].c;
            l[x] = (struct cell){k.y * a, a};
            struct cell2 *s = &c[x >> f->sx];
            s->cb += k.cb * a;
            s->cr += k.cr * a;
            s->a += a;
            if (x < row->from)
                row->from = x;
            row->to = x + 1;
        }
        if (row->from < row->to) {
            b->visible = true;
            int from = row->from >> f->sx, to = ((row->to - 1) >> f->sx) + 1;
            crow->from = from < crow->from ? from : crow->from;
            crow->to = to > crow->to ? to : crow->to;
        }
    }
    // chroma: the mean of the pixels it stands for
    int shift = f->sx + f->sy;
    if (shift) {
        uint32_t half = 1u << (shift - 1);
        for (size_t i = 0, n = (size_t)b->cw * b->ch; i < n; i++) {
            struct cell2 *s = &b->chroma[i];
            s->cb = (s->cb + half) >> shift;
            s->cr = (s->cr + half) >> shift;
            s->a = (s->a + half) >> shift;
        }
    }
    return true;
}

static inline uint32_t mix(uint32_t in, uint32_t v, uint32_t a, uint32_t max)
{
    uint32_t out = (in * (255 - a) + v + 127) / 255;
    return out > max ? max : out;
}

void sub_burn_draw(const struct sub_burn *b, uint8_t *yp, ptrdiff_t y_stride, uint8_t *cp, ptrdiff_t c_stride)
{
    if (!b->visible)
        return;
    const struct sub_burn_format *f = &b->f;
    for (int y = 0; y < b->h; y++) {
        const struct cell *l = b->luma + (size_t)y * b->w;
        uint8_t *row = yp + (b->y + y) * y_stride;
        if (f->bits == 8) {
            for (int x = b->rows[y].from; x < b->rows[y].to; x++)
                row[b->x + x] = (uint8_t)mix(row[b->x + x], l[x].v, l[x].a, 255);
        } else {
            uint16_t *row16 = (uint16_t *)row;
            for (int x = b->rows[y].from; x < b->rows[y].to; x++)
                row16[b->x + x] = (uint16_t)(mix(row16[b->x + x] >> 6, l[x].v, l[x].a, 1023) << 6);
        }
    }
    int cx = b->x >> f->sx, cy = b->y >> f->sy;
    for (int y = 0; y < b->ch; y++) {
        const struct cell2 *c = b->chroma + (size_t)y * b->cw;
        uint8_t *row = cp + (cy + y) * c_stride;
        if (f->bits == 8) {
            for (int x = b->crows[y].from; x < b->crows[y].to; x++) {
                uint8_t *p = row + (cx + x) * 2;
                p[0] = (uint8_t)mix(p[0], c[x].cb, c[x].a, 255);
                p[1] = (uint8_t)mix(p[1], c[x].cr, c[x].a, 255);
            }
        } else {
            for (int x = b->crows[y].from; x < b->crows[y].to; x++) {
                uint16_t *p = (uint16_t *)row + (cx + x) * 2;
                p[0] = (uint16_t)(mix(p[0] >> 6, c[x].cb, c[x].a, 1023) << 6);
                p[1] = (uint16_t)(mix(p[1] >> 6, c[x].cr, c[x].a, 1023) << 6);
            }
        }
    }
}
