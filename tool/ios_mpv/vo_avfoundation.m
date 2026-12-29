/*
 * This file is part of mpv.
 *
 * mpv is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * mpv is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with mpv.  If not, see <http://www.gnu.org/licenses/>.
 */

// TorBox STRM, iOS: video output `avfoundation`. The pictures VideoToolbox decodes go to an AVSampleBufferDisplayLayer
// as they are (no copy, no OpenGL / Metal pass, HDR stays HDR); iOS composes them, on the screen as well as in the
// Picture in Picture window, which goes on working while the app is in the background. Software-decoded pictures are
// copied into pixel buffers first.
//
// --wid is a `MpvPictureSurface` made by the app (media_kit_video, plugin/picture/PictureSurface.swift). Subtitles are
// a layer of their own above the picture; in the small window, which shows nothing but the picture, they are drawn
// into a copy of it (sub_burn.c).
//
// mpv has no registration for outputs from outside: this one takes the place of `tct` (text in a terminal, of no use
// on iOS), whose object file build.sh removes from libmpv. How FFmpeg gets its VideoToolbox device follows
// vo_mediacodec_embed.c and MPVKit's vo_avfoundation patch (both LGPL).

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

#include <stdbool.h>

#include <libavutil/frame.h>
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_videotoolbox.h>

#include "config.h"
#include "common/common.h"
#include "common/msg.h"
#include "options/options.h"
#include "osdep/timer.h"
#include "sub/draw_bmp.h"
#include "sub/osd.h"
#include "video/fmt-conversion.h"
#include "video/hwdec.h"
#include "video/mp_image.h"
#include "video/out/vo.h"

#include "sub_burn.h"

// Every method may be called on any thread.
@protocol MpvPictureSurface <NSObject>
- (AVSampleBufferDisplayLayer *)displayLayer;
/// Clock of the display layer, the same one for the life of the surface.
- (CMTimebaseRef)timebase;
- (void)pixelWidth:(int *)width height:(int *)height;
/// The small window is up, or about to be.
- (BOOL)burnsSubtitles;
/// The layer may have lost its picture since the last call.
- (BOOL)takeLost;
/// Called when any of the above changed. After setWake:nil returns it is not called any more.
- (void)setWake:(void (^)(void))wake;
/// Pixels: where the whole picture goes, and the part of the area it may cover. Degrees clockwise.
- (void)placePicture:(CGRect)picture within:(CGRect)area rotated:(int)degrees;
/// NULL: none.
- (void)showSubtitles:(CGImageRef)image at:(CGRect)area;
@end

struct pool {
    CVPixelBufferPoolRef ref;
    int w, h;
    OSType format;
};

struct priv {
    struct mp_hwdec_ctx hwctx;
    int imgfmt_420p10;
    id<MpvPictureSurface> surface;
    AVSampleBufferDisplayLayer *layer;

    int w, h; // of the area, in pixels
    bool burn;
    struct mp_osd_res osd;

    // the current picture
    CVPixelBufferRef picture;
    struct mp_image_params params;
    uint64_t frame_id;
    bool lost; // not on the layer (any more)

    CMSampleBufferRef next; // for flip_page
    CMVideoFormatDescriptionRef format;
    struct pool uploads, burned;
    int64_t last_flush;

    struct mp_draw_sub_cache *subs;
    int64_t subs_id; // change_id of the subtitles shown, 0 = to be drawn again
    bool subs_visible;
    struct sub_burn *burner;
};

// MARK: pixel buffers

static CVPixelBufferRef from_pool(struct vo *vo, struct pool *pool, int w, int h, OSType format)
{
    if (!pool->ref || pool->w != w || pool->h != h || pool->format != format) {
        CVPixelBufferPoolRelease(pool->ref);
        *pool = (struct pool){.w = w, .h = h, .format = format};
        NSDictionary *attrs = @{
            (id)kCVPixelBufferPixelFormatTypeKey: @(format),
            (id)kCVPixelBufferWidthKey: @(w),
            (id)kCVPixelBufferHeightKey: @(h),
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{},
        };
        if (CVPixelBufferPoolCreate(NULL, NULL, (CFDictionaryRef)attrs, &pool->ref) != kCVReturnSuccess) {
            MP_ERR(vo, "No pixel buffers of %dx%d\n", w, h);
            pool->ref = NULL;
            return NULL;
        }
    }
    CVPixelBufferRef made = NULL;
    CVPixelBufferPoolCreatePixelBuffer(NULL, pool->ref, &made);
    return made;
}

static void free_pool(struct pool *pool)
{
    CVPixelBufferPoolRelease(pool->ref);
    *pool = (struct pool){0};
}

static void put16(uint8_t *p, double v) { uint16_t n = CFSwapInt16HostToBig((uint16_t)MPCLAMP(v + 0.5, 0, 65535)); memcpy(p, &n, 2); }
static void put32(uint8_t *p, double v) { uint32_t n = CFSwapInt32HostToBig((uint32_t)MPCLAMP(v + 0.5, 0, 4294967295.0)); memcpy(p, &n, 4); }

static void attach(CVPixelBufferRef buf, CFStringRef key, const uint8_t *bytes, size_t size)
{
    if (!bytes) {
        CVBufferRemoveAttachment(buf, key);
        return;
    }
    CFDataRef data = CFDataCreate(NULL, bytes, size);
    if (data)
        CVBufferSetAttachment(buf, key, data, kCVAttachmentMode_ShouldPropagate);
    if (data)
        CFRelease(data);
}

// Colours, pixel shape and HDR10 values as mpv knows them. FFmpeg does the first two for its own pictures, but only
// from the video stream: mpv also knows what the container says and guesses what neither says.
static void describe(CVPixelBufferRef buf, struct mp_image *img)
{
    AVFrame *frame = mp_image_to_av_frame(img);
    if (frame)
        av_vt_pixbuf_set_attachments(NULL, buf, frame);
    av_frame_free(&frame);

    struct mp_image_params params = img->params;
    mp_image_params_restore_dovi_mapping(&params);
    const struct pl_hdr_metadata *hdr = &params.color.hdr;
    uint8_t volume[24], light[4];
    bool pq = params.color.transfer == PL_COLOR_TRC_PQ;
    bool has_volume = pq && hdr->prim.green.x > 0 && hdr->prim.white.x > 0 && hdr->max_luma > 0;
    if (has_volume) {
        const struct pl_cie_xy points[] = {hdr->prim.green, hdr->prim.blue, hdr->prim.red, hdr->prim.white};
        for (int i = 0; i < 4; i++) {
            put16(volume + i * 4, points[i].x * 50000);
            put16(volume + i * 4 + 2, points[i].y * 50000);
        }
        put32(volume + 16, hdr->max_luma * 10000);
        put32(volume + 20, hdr->min_luma * 10000);
    }
    bool has_light = pq && hdr->max_cll > 0;
    if (has_light) {
        put16(light, hdr->max_cll);
        put16(light + 2, hdr->max_fall);
    }
    attach(buf, kCVImageBufferMasteringDisplayColorVolumeKey, has_volume ? volume : NULL, sizeof(volume));
    attach(buf, kCVImageBufferContentLightLevelInfoKey, has_light ? light : NULL, sizeof(light));
}

static void copy_plane(uint8_t *dst, size_t dst_stride, const uint8_t *src, ptrdiff_t src_stride, size_t bytes, int rows)
{
    for (int y = 0; y < rows; y++)
        memcpy(dst + y * dst_stride, src + y * src_stride, bytes);
}

// A software-decoded picture as NV12 / P010.
static CVPixelBufferRef upload(struct vo *vo, struct mp_image *img)
{
    struct priv *p = vo->priv;
    bool deep = img->imgfmt == IMGFMT_P010 || (int)img->imgfmt == p->imgfmt_420p10;
    bool full = img->params.repr.levels == PL_COLOR_LEVELS_FULL;
    OSType format = deep ? (full ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
                         : (full ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
    CVPixelBufferRef buf = from_pool(vo, &p->uploads, img->w, img->h, format);
    if (!buf)
        return NULL;
    if (CVPixelBufferLockBaseAddress(buf, 0) != kCVReturnSuccess) {
        CVPixelBufferRelease(buf);
        return NULL;
    }
    uint8_t *y = CVPixelBufferGetBaseAddressOfPlane(buf, 0), *c = CVPixelBufferGetBaseAddressOfPlane(buf, 1);
    size_t ys = CVPixelBufferGetBytesPerRowOfPlane(buf, 0), cs = CVPixelBufferGetBytesPerRowOfPlane(buf, 1);
    int cw = MPMIN((img->w + 1) / 2, (int)CVPixelBufferGetWidthOfPlane(buf, 1));
    int ch = MPMIN((img->h + 1) / 2, (int)CVPixelBufferGetHeightOfPlane(buf, 1));
    if (img->imgfmt == IMGFMT_NV12 || img->imgfmt == IMGFMT_P010) {
        int bytes = deep ? 2 : 1;
        copy_plane(y, ys, img->planes[0], img->stride[0], (size_t)img->w * bytes, img->h);
        copy_plane(c, cs, img->planes[1], img->stride[1], (size_t)cw * 2 * bytes, ch);
    } else if (deep) {
        for (int row = 0; row < img->h; row++) {
            uint16_t *restrict to = (uint16_t *)(y + row * ys);
            const uint16_t *from = (const uint16_t *)(img->planes[0] + row * img->stride[0]);
            for (int x = 0; x < img->w; x++)
                to[x] = from[x] << 6;
        }
        for (int row = 0; row < ch; row++) {
            uint16_t *restrict to = (uint16_t *)(c + row * cs);
            const uint16_t *cb = (const uint16_t *)(img->planes[1] + row * img->stride[1]);
            const uint16_t *cr = (const uint16_t *)(img->planes[2] + row * img->stride[2]);
            for (int x = 0; x < cw; x++) {
                to[x * 2] = cb[x] << 6;
                to[x * 2 + 1] = cr[x] << 6;
            }
        }
    } else {
        copy_plane(y, ys, img->planes[0], img->stride[0], img->w, img->h);
        for (int row = 0; row < ch; row++) {
            uint8_t *restrict to = c + row * cs;
            const uint8_t *cb = img->planes[1] + row * img->stride[1], *cr = img->planes[2] + row * img->stride[2];
            for (int x = 0; x < cw; x++) {
                to[x * 2] = cb[x];
                to[x * 2 + 1] = cr[x];
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buf, 0);
    return buf;
}

// MARK: subtitles

// False: a layout nothing can be drawn into (no subtitles in the small window then).
static bool burn_format(struct priv *p, struct sub_burn_format *f)
{
    *f = (struct sub_burn_format){
        .w = CVPixelBufferGetWidth(p->picture),
        .h = CVPixelBufferGetHeight(p->picture),
        .bits = 8,
    };
    switch (CVPixelBufferGetPixelFormatType(p->picture)) {
    case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: f->full = true; MP_FALLTHROUGH;
    case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: f->sx = f->sy = 1; break;
    case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: f->full = true; MP_FALLTHROUGH;
    case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: f->sx = f->sy = 1; f->bits = 10; break;
    case kCVPixelFormatType_422YpCbCr8BiPlanarFullRange: f->full = true; MP_FALLTHROUGH;
    case kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange: f->sx = 1; break;
    case kCVPixelFormatType_422YpCbCr10BiPlanarFullRange: f->full = true; MP_FALLTHROUGH;
    case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange: f->sx = 1; f->bits = 10; break;
    case kCVPixelFormatType_444YpCbCr8BiPlanarFullRange: f->full = true; MP_FALLTHROUGH;
    case kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange: break;
    case kCVPixelFormatType_444YpCbCr10BiPlanarFullRange: f->full = true; MP_FALLTHROUGH;
    case kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange: f->bits = 10; break;
    default: return false;
    }
    struct mp_image_params params = p->params;
    mp_image_params_restore_dovi_mapping(&params);
    switch (params.repr.sys) {
    case PL_COLOR_SYSTEM_BT_601: f->kr = 0.299; f->kb = 0.114; break;
    case PL_COLOR_SYSTEM_BT_2020_NC:
    case PL_COLOR_SYSTEM_BT_2020_C: f->kr = 0.2627; f->kb = 0.0593; break;
    default: f->kr = 0.2126; f->kb = 0.0722; break;
    }
    f->curve = params.color.transfer == PL_COLOR_TRC_PQ ? SUB_BURN_PQ
             : params.color.transfer == PL_COLOR_TRC_HLG ? SUB_BURN_HLG : SUB_BURN_SDR;
    return true;
}

static void no_subs(struct priv *p)
{
    sub_burn_clear(p->burner);
    if (p->subs_visible)
        [p->surface showSubtitles:NULL at:CGRectZero];
    p->subs_visible = false;
}

static void show_subs(struct priv *p, struct mp_image *overlay, struct mp_rect r)
{
    int w = mp_rect_w(r), h = mp_rect_h(r);
    size_t row = (size_t)w * 4;
    CFMutableDataRef data = CFDataCreateMutable(NULL, row * h);
    if (!data)
        return;
    CFDataSetLength(data, row * h);
    copy_plane(CFDataGetMutableBytePtr(data), row, overlay->planes[0] + r.y0 * overlay->stride[0] + r.x0 * 4,
               overlay->stride[0], row, h);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(w, h, 8, 32, row, space,
                                     (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    CFRelease(data);
    [p->surface showSubtitles:image at:CGRectMake(r.x0, r.y0, w, h)];
    p->subs_visible = image != NULL;
    CGImageRelease(image);
}

// True when what is shown has changed.
static bool draw_subs(struct vo *vo, double pts)
{
    struct priv *p = vo->priv;
    struct sub_burn_format format;
    struct mp_osd_res res = p->osd;
    if (p->burn) {
        // a turned picture is shown lying down there; subtitles would be, too
        if (!p->picture || p->params.rotate || !burn_format(p, &format)) {
            bool had = sub_burn_visible(p->burner) || p->subs_visible;
            no_subs(p);
            return had;
        }
        res = osd_res_from_image_params(&p->params);
        res.w = format.w;
        res.h = format.h;
    }
    if (res.w < 1 || res.h < 1)
        return false;

    struct sub_bitmap_list *list = osd_render(vo->osd, res, pts, 0, mp_draw_sub_formats);
    bool changed = list->change_id != p->subs_id;
    if (changed) {
        p->subs_id = list->change_id;
        struct mp_rect active, modified;
        int num_active = 0, num_modified = 0;
        struct mp_image *overlay = list->num_items
            ? mp_draw_sub_overlay(p->subs, list, &active, 1, &num_active, &modified, 1, &num_modified) : NULL;
        if (!overlay || !num_active) {
            no_subs(p);
        } else if (p->burn) {
            if (p->subs_visible)
                [p->surface showSubtitles:NULL at:CGRectZero];
            p->subs_visible = false;
            sub_burn_set(p->burner, &format, overlay->planes[0], overlay->stride[0],
                         active.x0, active.y0, active.x1, active.y1);
        } else {
            sub_burn_clear(p->burner);
            show_subs(p, overlay, active);
        }
    }
    talloc_free(list);
    return changed;
}

// The current picture with the subtitles in it; NULL when that did not work.
static CVPixelBufferRef burned(struct vo *vo)
{
    struct priv *p = vo->priv;
    CVPixelBufferRef from = p->picture;
    CVPixelBufferRef to = from_pool(vo, &p->burned, CVPixelBufferGetWidth(from), CVPixelBufferGetHeight(from),
                                    CVPixelBufferGetPixelFormatType(from));
    if (!to)
        return NULL;
    bool ok = false;
    if (CVPixelBufferLockBaseAddress(from, kCVPixelBufferLock_ReadOnly) == kCVReturnSuccess) {
        if (CVPixelBufferLockBaseAddress(to, 0) == kCVReturnSuccess) {
            for (int i = 0; i < 2; i++) {
                size_t in = CVPixelBufferGetBytesPerRowOfPlane(from, i), out = CVPixelBufferGetBytesPerRowOfPlane(to, i);
                copy_plane(CVPixelBufferGetBaseAddressOfPlane(to, i), out, CVPixelBufferGetBaseAddressOfPlane(from, i), in,
                           MPMIN(in, out), CVPixelBufferGetHeightOfPlane(from, i));
            }
            sub_burn_draw(p->burner, CVPixelBufferGetBaseAddressOfPlane(to, 0), CVPixelBufferGetBytesPerRowOfPlane(to, 0),
                          CVPixelBufferGetBaseAddressOfPlane(to, 1), CVPixelBufferGetBytesPerRowOfPlane(to, 1));
            CVPixelBufferUnlockBaseAddress(to, 0);
            ok = true;
        }
        CVPixelBufferUnlockBaseAddress(from, kCVPixelBufferLock_ReadOnly);
    }
    if (!ok) {
        CVPixelBufferRelease(to);
        return NULL;
    }
    CVBufferPropagateAttachments(from, to);
    return to;
}

// MARK: output

static void drop_next(struct priv *p)
{
    if (p->next)
        CFRelease(p->next);
    p->next = NULL;
}

static void prepare(struct vo *vo)
{
    struct priv *p = vo->priv;
    CVPixelBufferRef buf = p->burn && sub_burn_visible(p->burner) ? burned(vo) : NULL;
    if (!buf)
        buf = CVPixelBufferRetain(p->picture);
    if (!p->format || !CMVideoFormatDescriptionMatchesImageBuffer(p->format, buf)) {
        if (p->format)
            CFRelease(p->format);
        p->format = NULL;
        CMVideoFormatDescriptionCreateForImageBuffer(NULL, buf, &p->format);
    }
    if (p->format) {
        CMSampleTimingInfo timing = {
            .duration = kCMTimeInvalid,
            .presentationTimeStamp = CMTimebaseGetTime([p->surface timebase]),
            .decodeTimeStamp = kCMTimeInvalid,
        };
        CMSampleBufferCreateReadyWithImageBuffer(NULL, buf, p->format, &timing, &p->next);
    }
    if (p->next) {
        // mpv waits for the picture's time itself (flip_page)
        CFArrayRef all = CMSampleBufferGetSampleAttachmentsArray(p->next, true);
        if (all && CFArrayGetCount(all) > 0)
            CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(all, 0),
                                 kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
    }
    CVPixelBufferRelease(buf);
}

static bool draw_frame(struct vo *vo, struct vo_frame *frame)
{
    struct priv *p = vo->priv;
    @autoreleasepool {
        drop_next(p);
        struct mp_image *img = frame->current;
        bool fresh = img && frame->frame_id != p->frame_id;
        if (!fresh && frame->repeat && !frame->redraw)
            return true;
        if (fresh) {
            CVPixelBufferRef picture = img->imgfmt == IMGFMT_VIDEOTOOLBOX
                ? CVPixelBufferRetain((CVPixelBufferRef)img->planes[3]) : upload(vo, img);
            if (picture) {
                describe(picture, img);
                CVPixelBufferRelease(p->picture);
                p->picture = picture;
                p->params = img->params;
                p->frame_id = frame->frame_id;
            } else {
                fresh = false;
            }
        }
        bool subs = draw_subs(vo, img ? img->pts : 0);
        if (p->picture && (fresh || p->lost || (p->burn && subs)))
            prepare(vo);
    }
    return true;
}

static void flip_page(struct vo *vo)
{
    struct priv *p = vo->priv;
    if (!p->next)
        return;
    @autoreleasepool {
        id<AVQueuedSampleBufferRendering> out = p->layer;
        bool broken;
        if (@available(iOS 17.0, *)) {
            AVSampleBufferVideoRenderer *renderer = p->layer.sampleBufferRenderer;
            broken = renderer.status == AVQueuedSampleBufferRenderingStatusFailed || renderer.requiresFlushToResumeDecoding;
            out = renderer;
        } else {
            broken = p->layer.status == AVQueuedSampleBufferRenderingStatusFailed || p->layer.requiresFlushToResumeDecoding;
        }
        int64_t now = mp_time_ns();
        if (broken && now - p->last_flush > MP_TIME_MS_TO_NS(500)) {
            MP_VERBOSE(vo, "The layer needs a flush\n");
            p->last_flush = now;
            [out flush];
            broken = false;
        }
        if (!broken)
            [out enqueueSampleBuffer:p->next];
        p->lost = broken;
        drop_next(p);
    }
}

static void remove_picture(struct priv *p)
{
    if (@available(iOS 17.0, *)) {
        [p->layer.sampleBufferRenderer flushWithRemovalOfDisplayedImage:YES completionHandler:nil];
    } else {
        [p->layer flushAndRemoveImage];
    }
}

// Where the picture goes in the area.
static void place(struct vo *vo)
{
    struct priv *p = vo->priv;
    vo->dwidth = p->w;
    vo->dheight = p->h;
    if (!vo->params)
        return;
    struct mp_rect src, dst;
    vo_get_src_dst_rects(vo, &src, &dst, &p->osd);
    bool turned = vo->params->rotate % 180 == 90;
    int w = turned ? vo->params->h : vo->params->w, h = turned ? vo->params->w : vo->params->h;
    if (mp_rect_w(src) < 1 || mp_rect_h(src) < 1)
        return;
    // src is what of the picture ends up in dst: the whole picture reaches over it when cropped or zoomed
    double kx = mp_rect_w(dst) / (double)mp_rect_w(src), ky = mp_rect_h(dst) / (double)mp_rect_h(src);
    [p->surface placePicture:CGRectMake(dst.x0 - src.x0 * kx, dst.y0 - src.y0 * ky, w * kx, h * ky)
                      within:CGRectMake(dst.x0, dst.y0, mp_rect_w(dst), mp_rect_h(dst))
                     rotated:vo->params->rotate];
    p->subs_id = 0;
    vo->want_redraw = true;
}

static int reconfig(struct vo *vo, struct mp_image_params *params)
{
    struct priv *p = vo->priv;
    @autoreleasepool {
        [p->surface pixelWidth:&p->w height:&p->h];
        place(vo);
    }
    return 0;
}

static int control(struct vo *vo, uint32_t request, void *data)
{
    struct priv *p = vo->priv;
    switch (request) {
    case VOCTRL_CHECK_EVENTS:
        @autoreleasepool {
            int w = p->w, h = p->h;
            [p->surface pixelWidth:&w height:&h];
            if (w != p->w || h != p->h) {
                p->w = w;
                p->h = h;
                place(vo);
                vo_event(vo, VO_EVENT_RESIZE);
            }
            bool burn = [p->surface burnsSubtitles];
            if (burn != p->burn || [p->surface takeLost]) {
                p->burn = burn;
                p->subs_id = 0;
                p->lost = true;
                vo->want_redraw = true;
            }
        }
        return VO_TRUE;
    case VOCTRL_SET_PANSCAN:
        @autoreleasepool {
            place(vo);
        }
        return VO_TRUE;
    }
    return VO_NOTIMPL;
}

static int query_format(struct vo *vo, int format)
{
    struct priv *p = vo->priv;
    return format == IMGFMT_VIDEOTOOLBOX || format == IMGFMT_NV12 || format == IMGFMT_P010 || format == IMGFMT_420P ||
           (format && format == p->imgfmt_420p10);
}

static AVBufferRef *create_device(void)
{
    AVBufferRef *ref = av_hwdevice_ctx_alloc(AV_HWDEVICE_TYPE_VIDEOTOOLBOX);
    if (ref && av_hwdevice_ctx_init(ref) < 0)
        av_buffer_unref(&ref);
    return ref;
}

static int preinit(struct vo *vo)
{
    struct priv *p = vo->priv;
    @autoreleasepool {
        int64_t wid = vo->opts->WinID;
        id surface = wid == 0 || wid == -1 ? nil : (id)(void *)(intptr_t)wid;
        if (![surface respondsToSelector:@selector(placePicture:within:rotated:)]) {
            MP_ERR(vo, "--wid is not a picture surface\n");
            return -1;
        }
        p->burner = sub_burn_create();
        p->hwctx = (struct mp_hwdec_ctx){
            .driver_name = "avfoundation",
            .av_device_ref = create_device(),
            .hw_imgfmt = IMGFMT_VIDEOTOOLBOX,
        };
        if (!p->burner || !p->hwctx.av_device_ref) {
            MP_ERR(vo, "No VideoToolbox device\n");
            sub_burn_free(p->burner);
            av_buffer_unref(&p->hwctx.av_device_ref);
            return -1;
        }
        vo->hwdec_devs = hwdec_devices_create();
        hwdec_devices_add(vo->hwdec_devs, &p->hwctx);
        p->imgfmt_420p10 = pixfmt2imgfmt(AV_PIX_FMT_YUV420P10);
        p->subs = mp_draw_sub_alloc(p, vo->global);
        p->surface = [surface retain];
        p->layer = [[p->surface displayLayer] retain];
        p->lost = true;
        p->burn = [p->surface burnsSubtitles];
        [p->surface setWake:^{ vo_wakeup(vo); }];
    }
    return 0;
}

static void uninit(struct vo *vo)
{
    struct priv *p = vo->priv;
    @autoreleasepool {
        [p->surface setWake:nil];
        drop_next(p);
        no_subs(p);
        remove_picture(p);
        CVPixelBufferRelease(p->picture);
        if (p->format)
            CFRelease(p->format);
        free_pool(&p->uploads);
        free_pool(&p->burned);
        sub_burn_free(p->burner);
        [p->layer release];
        [p->surface release];
        hwdec_devices_remove(vo->hwdec_devs, &p->hwctx);
        av_buffer_unref(&p->hwctx.av_device_ref);
    }
}

// The name of the variable is what vo.c refers to, the name in it is what --vo takes.
const struct vo_driver video_out_tct = {
    .description = "AVSampleBufferDisplayLayer (TorBox STRM)",
    .name = "avfoundation",
    .caps = VO_CAP_FRAMEDROP | VO_CAP_ROTATE90,
    .preinit = preinit,
    .query_format = query_format,
    .reconfig = reconfig,
    .control = control,
    .draw_frame = draw_frame,
    .flip_page = flip_page,
    .uninit = uninit,
    .priv_size = sizeof(struct priv),
};
