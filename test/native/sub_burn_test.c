// cc -std=c11 -g -fsanitize=address,undefined -I tool/ios_mpv test/native/sub_burn_test.c tool/ios_mpv/sub_burn.c -lm -o /tmp/t && /tmp/t
#include "sub_burn.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failed;
static void near_(const char *what, int got, int want, int by)
{
    if (abs(got - want) > by) {
        printf("FAIL %s: %d, want %d\n", what, got, want);
        failed++;
    }
}

static uint32_t px(int a, int r, int g, int b)
{
    return (uint32_t)a << 24 | (uint32_t)(r * a / 255) << 16 | (uint32_t)(g * a / 255) << 8 | (uint32_t)(b * a / 255);
}

struct pic { int w, h, cw, ch, bytes; uint8_t *y, *c; size_t ys, cs; };

static struct pic pic(const struct sub_burn_format *f, int luma, int chroma)
{
    struct pic p = {.w = f->w, .h = f->h, .bytes = f->bits == 8 ? 1 : 2};
    p.cw = (f->w + (1 << f->sx) - 1) >> f->sx;
    p.ch = (f->h + (1 << f->sy) - 1) >> f->sy;
    p.ys = p.w * p.bytes;
    p.cs = p.cw * 2 * p.bytes;
    p.y = malloc(p.ys * p.h);
    p.c = malloc(p.cs * p.ch);
    for (int i = 0; i < p.w * p.h; i++)
        if (p.bytes == 1) p.y[i] = luma; else ((uint16_t *)p.y)[i] = luma << 6;
    for (int i = 0; i < p.cw * 2 * p.ch; i++)
        if (p.bytes == 1) p.c[i] = chroma; else ((uint16_t *)p.c)[i] = chroma << 6;
    return p;
}
static int Y(struct pic p, int x, int y) { return p.bytes == 1 ? p.y[y * p.w + x] : ((uint16_t *)p.y)[y * p.w + x] >> 6; }
static int C(struct pic p, int x, int y, int i)
{
    int n = (y * p.cw + x) * 2 + i;
    return p.bytes == 1 ? p.c[n] : ((uint16_t *)p.c)[n] >> 6;
}
static void drop(struct pic p) { free(p.y); free(p.c); }

int main(void)
{
    struct sub_burn_format sdr = {.w = 64, .h = 32, .sx = 1, .sy = 1, .bits = 8, .kr = 0.2126, .kb = 0.0722};
    uint32_t *o = calloc(64 * 32, 4);
    struct sub_burn *b = sub_burn_create();

    // white 8×4 block, then half-transparent red, then one lone pixel
    for (int y = 8; y < 12; y++) for (int x = 8; x < 16; x++) o[y * 64 + x] = px(255, 255, 255, 255);
    for (int y = 8; y < 12; y++) for (int x = 24; x < 32; x++) o[y * 64 + x] = px(128, 255, 0, 0);
    o[20 * 64 + 41] = px(255, 255, 255, 255);
    if (!sub_burn_set(b, &sdr, (uint8_t *)o, 256, 0, 0, 64, 32) || !sub_burn_visible(b)) failed++;
    struct pic p = pic(&sdr, 100, 60);
    sub_burn_draw(b, p.y, p.ys, p.c, p.cs);
    near_("white Y", Y(p, 10, 9), 235, 0);
    near_("white Cb", C(p, 5, 4, 0), 128, 0);
    near_("half red Y", Y(p, 26, 9), (100 + 63) / 2, 1);
    near_("half red Cb", C(p, 13, 4, 0), (60 + 102) / 2, 1);
    near_("half red Cr", C(p, 13, 4, 1), (60 + 240) / 2, 1);
    near_("between Y", Y(p, 20, 9), 100, 0);
    near_("between Cb", C(p, 10, 4, 0), 60, 0);
    near_("lone Y", Y(p, 41, 20), 235, 0);
    near_("lone neighbour Y", Y(p, 40, 20), 100, 0);
    near_("lone Cb", C(p, 20, 10, 0), 60 + (128 - 60) / 4, 1);
    drop(p);

    sub_burn_clear(b);
    p = pic(&sdr, 100, 60);
    sub_burn_draw(b, p.y, p.ys, p.c, p.cs);
    near_("cleared", Y(p, 10, 9), 100, 0);
    drop(p);

    struct sub_burn_format hdr = sdr;
    hdr.bits = 10; hdr.kr = 0.2627; hdr.kb = 0.0593; hdr.curve = SUB_BURN_PQ;
    sub_burn_set(b, &hdr, (uint8_t *)o, 256, 0, 0, 64, 32);
    p = pic(&hdr, 64, 512);
    sub_burn_draw(b, p.y, p.ys, p.c, p.cs);
    near_("PQ white is 203 nits", Y(p, 10, 9), 573, 2);
    near_("PQ white Cb", C(p, 5, 4, 0), 512, 1);
    drop(p);
    hdr.curve = SUB_BURN_HLG;
    sub_burn_set(b, &hdr, (uint8_t *)o, 256, 0, 0, 64, 32);
    p = pic(&hdr, 64, 512);
    sub_burn_draw(b, p.y, p.ys, p.c, p.cs);
    near_("HLG white is 75 %", Y(p, 10, 9), 721, 2);
    drop(p);
    hdr.full = true; hdr.curve = SUB_BURN_SDR;
    sub_burn_set(b, &hdr, (uint8_t *)o, 256, 0, 0, 64, 32);
    p = pic(&hdr, 64, 512);
    sub_burn_draw(b, p.y, p.ys, p.c, p.cs);
    near_("full range white", Y(p, 10, 9), 1023, 0);
    drop(p);
    free(o);

    // any size, layout and area stays inside its memory (address sanitizer)
    srand(1);
    for (int n = 0; n < 4000; n++) {
        struct sub_burn_format f = {.w = 1 + rand() % 40, .h = 1 + rand() % 40, .sx = rand() % 2, .sy = rand() % 2,
            .bits = rand() % 2 ? 10 : 8, .full = rand() % 2, .kr = 0.299, .kb = 0.114, .curve = rand() % 3};
        uint32_t *m = malloc(f.w * f.h * 4);
        for (int i = 0; i < f.w * f.h; i++) m[i] = rand() % 3 ? 0 : px(rand() % 256, rand() % 256, rand() % 256, rand() % 256);
        sub_burn_set(b, &f, (uint8_t *)m, f.w * 4, rand() % 50 - 5, rand() % 50 - 5, rand() % 50 - 5, rand() % 50 - 5);
        struct pic q = pic(&f, 50, 50);
        sub_burn_draw(b, q.y, q.ys, q.c, q.cs);
        drop(q);
        free(m);
    }
    sub_burn_free(b);
    puts(failed ? "FAILED" : "ok");
    return failed != 0;
}
