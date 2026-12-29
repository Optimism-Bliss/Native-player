// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "include/media_kit_video/video_output.h"
#include "include/media_kit_video/texture_gl.h"
#include "include/media_kit_video/texture_sw.h"

#include <epoxy/egl.h>
#include <epoxy/glx.h>
#include <gdk/gdkwayland.h>
#include <gdk/gdkx.h>

#include <iostream>
#include <string>

// ---- gpu-next / renderer selection (client API 2.7, mpv >= 0.43 dev) -------------------------------------
// Dart sets user-data/torbox/renderer-request ("auto" | "gpu-next" | "gpu") before the output is created.
// The outcome is written back to user-data/torbox/renderer(-note) so the app can show what is really active.
// Older libmpv (API < 2.7) has no renderer parameter: it always renders with the legacy gpu renderer.
static const mpv_render_param_type kRenderParamRenderer =
    static_cast<mpv_render_param_type>(23);  // MPV_RENDER_PARAM_RENDERER

static std::string TorboxRendererRequest(mpv_handle* h) {
  char* v = mpv_get_property_string(h, "user-data/torbox/renderer-request");
  std::string s = v ? v : "auto";
  if (v) mpv_free(v);
  // user-data values are read back as JSON: "gpu" comes with its quotes
  if (s.size() >= 2 && s.front() == '"' && s.back() == '"') {
    s = s.substr(1, s.size() - 2);
  }
  return s;
}

static void TorboxRendererReport(mpv_handle* h, const std::string& request,
                                 const std::string& active,
                                 const std::string& note) {
  mpv_set_property_string(h, "user-data/torbox/renderer", active.c_str());
  mpv_set_property_string(h, "user-data/torbox/renderer-note", note.c_str());
  std::cout << "media_kit: renderer request=" << request
            << " active=" << active
            << (note.empty() ? "" : " note=" + note)
            << " api=" << (mpv_client_api_version() >> 16) << "."
            << (mpv_client_api_version() & 0xffff) << std::endl;
}

// Creates the render context with the renderer the request asks for; reports what happened.
template <typename Fill>
static int TorboxCreateRenderContext(mpv_render_context** ctx, mpv_handle* h,
                                     Fill fill) {
  const std::string request = TorboxRendererRequest(h);
  const bool has_selector = mpv_client_api_version() >= MPV_MAKE_VERSION(2, 7);
  auto attempt = [&](const char* renderer) {
    mpv_render_param params[6];
    int n = fill(params);
    if (renderer != nullptr) {
      params[n++] = {kRenderParamRenderer, const_cast<char*>(renderer)};
    }
    params[n] = {MPV_RENDER_PARAM_INVALID, nullptr};
    return mpv_render_context_create(ctx, h, params);
  };
  if (!has_selector) {
    int r = attempt(nullptr);
    TorboxRendererReport(h, request, "gpu",
                         "libmpv API < 2.7: no renderer selection (legacy gpu)");
    return r;
  }
  if (request == "gpu" || request == "legacy") {
    int r = attempt("gpu");
    TorboxRendererReport(h, request, "gpu", r == 0 ? "requested" : "gpu failed");
    return r;
  }
  int r = attempt("gpu-next");
  if (r == 0) {
    TorboxRendererReport(h, request, "gpu-next", "");
    return 0;
  }
  const std::string why = std::string("gpu-next failed: ") + mpv_error_string(r);
  r = attempt("gpu");
  TorboxRendererReport(h, request, "gpu", why);
  return r;
}


struct _VideoOutput {
  GObject parent_instance;
  TextureGL* texture_gl;
  EGLDisplay egl_display; /* EGL display for mpv rendering (shared with flutter). */
  EGLContext egl_context; /* Isolated EGL context (non-shared). */
  EGLSurface egl_surface; /* Place holder surface for activating egl context */
  guint8* pixel_buffer;
  TextureSW* texture_sw;
  GMutex mutex; /* Only used in S/W rendering. */
  mpv_handle* handle;
  mpv_render_context* render_context;
  gint64 width;
  gint64 height;
  VideoOutputConfiguration configuration;
  TextureUpdateCallback texture_update_callback;
  gpointer texture_update_callback_context;
  FlTextureRegistrar* texture_registrar;
  gboolean destroyed;
};

G_DEFINE_TYPE(VideoOutput, video_output, G_TYPE_OBJECT)

static void video_output_dispose(GObject* object) {
  VideoOutput* self = VIDEO_OUTPUT(object);
  self->destroyed = TRUE;
  
  // Make sure that no more callbacks are invoked from mpv.
  if (self->render_context) {
    mpv_render_context_set_update_callback(self->render_context, NULL, NULL);
  }

  // H/W
  if (self->texture_gl) {
    fl_texture_registrar_unregister_texture(self->texture_registrar,
                                            FL_TEXTURE(self->texture_gl));
    
    // Save Flutter's current context before cleanup
    EGLDisplay current_display = eglGetCurrentDisplay();
    EGLContext flutter_context = eglGetCurrentContext();
    EGLSurface flutter_draw_surface = eglGetCurrentSurface(EGL_DRAW);
    EGLSurface flutter_read_surface = eglGetCurrentSurface(EGL_READ);
    
    // Free mpv's GL objects and mpv_render_context in mpv's isolated context.
    // TorBox STRM patch: always leave the thread as we found it. Previously,
    // when no context was current, mpv's (destroyed) context stayed bound to
    // the GTK main thread and Flutter stopped producing frames.
    gboolean mpv_current = FALSE;
    if (self->egl_context != EGL_NO_CONTEXT) {
      mpv_current = eglMakeCurrent(self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, self->egl_context);
      if (!mpv_current) {
        g_printerr("media_kit: VideoOutput: eglMakeCurrent for cleanup failed: 0x%x\n", eglGetError());
      }
    }
    texture_gl_release_mpv_resources(self->texture_gl, self->egl_display, mpv_current);
    if (self->render_context != NULL) {
      mpv_render_context_free(self->render_context);
      self->render_context = NULL;
    }
    if (flutter_context != EGL_NO_CONTEXT) {
      eglMakeCurrent(current_display, flutter_draw_surface, flutter_read_surface, flutter_context);
    } else {
      eglMakeCurrent(self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }

    // Clean up EGL resources (no longer current on this thread)
    if (self->egl_context != EGL_NO_CONTEXT) {
      eglDestroyContext(self->egl_display, self->egl_context);
      self->egl_context = EGL_NO_CONTEXT;
    }

    g_object_unref(self->texture_gl);
  }
  // S/W
  if (self->texture_sw) {
    fl_texture_registrar_unregister_texture(self->texture_registrar,
                                            FL_TEXTURE(self->texture_sw));
    g_free(self->pixel_buffer);
    g_object_unref(self->texture_sw);
    if (self->render_context != NULL) {
      mpv_render_context_free(self->render_context);
      self->render_context = NULL;
    }
  }
  
  g_mutex_clear(&self->mutex);
  G_OBJECT_CLASS(video_output_parent_class)->dispose(object);
}

static void video_output_class_init(VideoOutputClass* klass) {
  G_OBJECT_CLASS(klass)->dispose = video_output_dispose;
}

static void video_output_init(VideoOutput* self) {
  self->texture_gl = NULL;
  self->egl_display = EGL_NO_DISPLAY;
  self->egl_context = EGL_NO_CONTEXT;
  self->egl_surface = EGL_NO_SURFACE;
  self->texture_sw = NULL;
  self->pixel_buffer = NULL;
  self->handle = NULL;
  self->render_context = NULL;
  self->width = 0;
  self->height = 0;
  self->configuration = VideoOutputConfiguration{};
  self->texture_update_callback = NULL;
  self->texture_update_callback_context = NULL;
  self->texture_registrar = NULL;
  self->destroyed = FALSE;
  g_mutex_init(&self->mutex);
}

VideoOutput* video_output_new(FlTextureRegistrar* texture_registrar,
                              FlView* view,
                              gint64 handle,
                              VideoOutputConfiguration configuration) {
  VideoOutput* self = VIDEO_OUTPUT(g_object_new(video_output_get_type(), NULL));
  self->texture_registrar = texture_registrar;
  self->handle = (mpv_handle*)handle;
  self->width = configuration.width;
  self->height = configuration.height;
  self->configuration = configuration;
#ifndef MPV_RENDER_API_TYPE_SW
  // MPV_RENDER_API_TYPE_SW must be available for S/W rendering.
  if (!self->configuration.enable_hardware_acceleration) {
    g_printerr("media_kit: VideoOutput: S/W rendering is not supported.\n");
  }
  self->configuration.enable_hardware_acceleration = TRUE;
#endif
  mpv_set_option_string(self->handle, "video-sync", "audio");
  // Causes frame drops with `pulse` audio output. (SlotSun/dart_simple_live#42)
  // mpv_set_option_string(self->handle, "video-timing-offset", "0");
  gboolean hardware_acceleration_supported = FALSE;
  if (self->configuration.enable_hardware_acceleration) {
    // Flutter (>= 3.38) renders in its own EGL contexts, which are neither
    // shared with GDK nor guaranteed to be current on this thread. mpv renders
    // in an isolated EGL context on the same EGLDisplay & frames are handed to
    // Flutter through an EGLImage (see texture_gl.cc).
    // eglGetPlatformDisplayEXT returns the same EGLDisplay for the same native
    // display, so this matches the one used by Flutter.
    GdkDisplay* display = gdk_display_get_default();
    if (GDK_IS_WAYLAND_DISPLAY(display)) {
      self->egl_display = eglGetPlatformDisplayEXT(
          EGL_PLATFORM_WAYLAND_EXT,
          gdk_wayland_display_get_wl_display(display), NULL);
    } else if (GDK_IS_X11_DISPLAY(display)) {
      self->egl_display = eglGetPlatformDisplayEXT(
          EGL_PLATFORM_X11_EXT, gdk_x11_display_get_xdisplay(display), NULL);
    }

    // Save the OpenGL context current on this thread (if any) to restore it
    // afterwards. GDK caches its current context, so it must be cleared & made
    // current again through GDK itself.
    GdkGLContext* gdk_context = gdk_gl_context_get_current();
    if (gdk_context != NULL) {
      gdk_gl_context_clear_current();
    }
    EGLDisplay previous_display = eglGetCurrentDisplay();
    EGLContext previous_context = eglGetCurrentContext();
    EGLSurface previous_draw = eglGetCurrentSurface(EGL_DRAW);
    EGLSurface previous_read = eglGetCurrentSurface(EGL_READ);

    EGLConfig config = NULL;
    EGLint num_configs = 0;
    const EGLint config_attribs[] = {
        EGL_RED_SIZE,        8,
        EGL_GREEN_SIZE,      8,
        EGL_BLUE_SIZE,       8,
        EGL_ALPHA_SIZE,      8,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_ES2_BIT,
        EGL_NONE,
    };
    if (self->egl_display == EGL_NO_DISPLAY ||
        !eglInitialize(self->egl_display, NULL, NULL)) {
      g_printerr("media_kit: VideoOutput: Failed to get EGL display.\n");
    } else if (!eglBindAPI(EGL_OPENGL_ES_API) ||
               !eglChooseConfig(self->egl_display, config_attribs, &config, 1,
                                &num_configs) ||
               num_configs == 0) {
      g_printerr("media_kit: VideoOutput: Failed to choose EGL config.\n");
    } else {
      // Prefer OpenGL ES 3.0 (better H/W decoding interop), fallback to 2.0.
      const EGLint versions[] = {3, 2};
      for (EGLint version : versions) {
        const EGLint context_attribs[] = {
            EGL_CONTEXT_CLIENT_VERSION,
            version,
            EGL_NONE,
        };
        self->egl_context = eglCreateContext(self->egl_display, config,
                                             EGL_NO_CONTEXT, context_attribs);
        if (self->egl_context != EGL_NO_CONTEXT) {
          break;
        }
      }
      if (self->egl_context == EGL_NO_CONTEXT) {
        g_printerr(
            "media_kit: VideoOutput: Failed to create EGL context. Error: "
            "0x%x\n",
            eglGetError());
      } else if (!eglMakeCurrent(self->egl_display, EGL_NO_SURFACE,
                                 EGL_NO_SURFACE, self->egl_context)) {
        g_printerr(
            "media_kit: VideoOutput: Failed to make EGL context current. "
            "Error: 0x%x\n",
            eglGetError());
      } else {
        self->texture_gl = texture_gl_new(self);
        if (fl_texture_registrar_register_texture(
                texture_registrar, FL_TEXTURE(self->texture_gl))) {
          mpv_opengl_init_params gl_init_params{
              [](auto, auto name) { return (void*)eglGetProcAddress(name); },
              NULL,
          };
          // VAAPI acceleration requires passing X11/Wayland display.
          GdkDisplay* gdk_display = display;
          if (TorboxCreateRenderContext(
                  &self->render_context, self->handle,
                  [&](mpv_render_param* p) {
                    int n = 0;
                    p[n++] = {MPV_RENDER_PARAM_API_TYPE,
                              (void*)MPV_RENDER_API_TYPE_OPENGL};
                    p[n++] = {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS,
                              (void*)&gl_init_params};
                    if (GDK_IS_WAYLAND_DISPLAY(gdk_display)) {
                      p[n++] = {MPV_RENDER_PARAM_WL_DISPLAY,
                                gdk_wayland_display_get_wl_display(gdk_display)};
                    } else if (GDK_IS_X11_DISPLAY(gdk_display)) {
                      p[n++] = {MPV_RENDER_PARAM_X11_DISPLAY,
                                gdk_x11_display_get_xdisplay(gdk_display)};
                    }
                    return n;
                  }) == 0) {
            mpv_render_context_set_update_callback(
                self->render_context,
                [](void* data) {
                  VideoOutput* self = (VideoOutput*)data;
                  if (self->destroyed) {
                    return;
                  }
                  fl_texture_registrar_mark_texture_frame_available(
                      self->texture_registrar, FL_TEXTURE(self->texture_gl));
                },
                self);
            hardware_acceleration_supported = TRUE;
            g_print("media_kit: VideoOutput: Using H/W rendering.\n");
          } else {
            g_printerr(
                "media_kit: VideoOutput: Failed to create mpv_render_context."
                "\n");
          }
        } else {
          g_printerr("media_kit: VideoOutput: Failed to register texture.\n");
        }
        if (!hardware_acceleration_supported) {
          fl_texture_registrar_unregister_texture(
              texture_registrar, FL_TEXTURE(self->texture_gl));
          g_clear_object(&self->texture_gl);
        }
      }
    }

    // Restore the previously current OpenGL context.
    if (previous_context != EGL_NO_CONTEXT) {
      eglMakeCurrent(previous_display, previous_draw, previous_read,
                     previous_context);
    } else if (self->egl_display != EGL_NO_DISPLAY) {
      eglMakeCurrent(self->egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                     EGL_NO_CONTEXT);
    }
    if (gdk_context != NULL) {
      gdk_gl_context_make_current(gdk_context);
    }
    if (!hardware_acceleration_supported &&
        self->egl_context != EGL_NO_CONTEXT) {
      eglDestroyContext(self->egl_display, self->egl_context);
      self->egl_context = EGL_NO_CONTEXT;
    }
  }
#ifdef MPV_RENDER_API_TYPE_SW
  if (!hardware_acceleration_supported) {
    g_printerr("media_kit: VideoOutput: S/W rendering.\n");
    // H/W rendering failed. Fallback to S/W rendering.
    self->pixel_buffer = g_new0(guint8, SW_RENDERING_PIXEL_BUFFER_SIZE);
    self->texture_gl = NULL;
    self->texture_sw = texture_sw_new(self);
    if (fl_texture_registrar_register_texture(texture_registrar,
                                              FL_TEXTURE(self->texture_sw))) {
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_API_TYPE, (void*)MPV_RENDER_API_TYPE_SW},
          {MPV_RENDER_PARAM_INVALID, (void*)0},
      };
      if (mpv_render_context_create(&self->render_context, self->handle,
                                    params) == 0) {
        mpv_render_context_set_update_callback(
            self->render_context,
            [](void* data) {
              gdk_threads_add_idle(
                  [](gpointer data) -> gboolean {
                    VideoOutput* self = (VideoOutput*)data;
                    if (self->destroyed) {
                      return FALSE;
                    }
                    g_mutex_lock(&self->mutex);
                    gint64 width = video_output_get_width(self);
                    gint64 height = video_output_get_height(self);
                    if (width > 0 && height > 0) {
                      gint32 size[]{(gint32)width, (gint32)height};
                      gint32 pitch = 4 * (gint32)width;
                      mpv_render_param params[]{
                          {MPV_RENDER_PARAM_SW_SIZE, size},
                          {MPV_RENDER_PARAM_SW_FORMAT, (void*)"rgb0"},
                          {MPV_RENDER_PARAM_SW_STRIDE, &pitch},
                          {MPV_RENDER_PARAM_SW_POINTER, self->pixel_buffer},
                          {MPV_RENDER_PARAM_INVALID, (void*)0},
                      };
                      mpv_render_context_render(self->render_context, params);
                      fl_texture_registrar_mark_texture_frame_available(
                          self->texture_registrar,
                          FL_TEXTURE(self->texture_sw));
                    }
                    g_mutex_unlock(&self->mutex);
                    return FALSE;
                  },
                  data);
            },
            self);
      }
    }
  }
#endif
  return self;
}

void video_output_set_texture_update_callback(
    VideoOutput* self,
    TextureUpdateCallback texture_update_callback,
    gpointer texture_update_callback_context) {
  self->texture_update_callback = texture_update_callback;
  self->texture_update_callback_context = texture_update_callback_context;
  // Notify initial dimensions as (1, 1) if |width| & |height| are 0 i.e.
  // texture & video frame size is based on playing file's resolution. This
  // will make sure that `Texture` widget on Flutter's widget tree is actually
  // mounted & |fl_texture_registrar_mark_texture_frame_available| actually
  // invokes the |TextureGL| or |TextureSW| callbacks. Otherwise it will be a
  // never ending deadlock where no video frames are ever rendered.
  gint64 texture_id = video_output_get_texture_id(self);
  if (self->width == 0 || self->height == 0) {
    self->texture_update_callback(texture_id, 1, 1,
                                  self->texture_update_callback_context);
  } else {
    self->texture_update_callback(texture_id, self->width, self->height,
                                  self->texture_update_callback_context);
  }
}

void video_output_set_size(VideoOutput* self, gint64 width, gint64 height) {
  // Ideally, a mutex should be used here & |video_output_get_width| +
  // |video_output_get_height|. However, that is throwing everything into a
  // deadlock. Flutter itself seems to have some synchronization mechanism in
  // rendering & platform channels AFAIK.

  // H/W
  if (self->texture_gl) {
    self->width = width;
    self->height = height;
  }
  // S/W
  if (self->texture_sw) {
    self->width = CLAMP(width, 0, SW_RENDERING_MAX_WIDTH);
    self->height = CLAMP(height, 0, SW_RENDERING_MAX_HEIGHT);
  }
}

mpv_render_context* video_output_get_render_context(VideoOutput* self) {
  return self->render_context;
}

EGLDisplay video_output_get_egl_display(VideoOutput* self) {
  return self->egl_display;
}

EGLContext video_output_get_egl_context(VideoOutput* self) {
  return self->egl_context;
}

EGLSurface video_output_get_egl_surface(VideoOutput* self) {
  return self->egl_surface;
}

guint8* video_output_get_pixel_buffer(VideoOutput* self) {
  return self->pixel_buffer;
}

gint64 video_output_get_width(VideoOutput* self) {
  // Fixed width.
  if (self->width) {
    return self->width;
  }

  // Video resolution dependent width.
  gint64 width = 0;
  gint64 height = 0;

  mpv_node params;
  mpv_get_property(self->handle, "video-out-params", MPV_FORMAT_NODE, &params);

  int64_t dw = 0, dh = 0, rotate = 0;
  if (params.format == MPV_FORMAT_NODE_MAP) {
    for (int32_t i = 0; i < params.u.list->num; i++) {
      char* key = params.u.list->keys[i];
      auto value = params.u.list->values[i];
      if (value.format == MPV_FORMAT_INT64) {
        if (strcmp(key, "dw") == 0) {
          dw = value.u.int64;
        }
        if (strcmp(key, "dh") == 0) {
          dh = value.u.int64;
        }
        if (strcmp(key, "rotate") == 0) {
          rotate = value.u.int64;
        }
      }
    }
    mpv_free_node_contents(&params);
  }

  width = rotate == 0 || rotate == 180 ? dw : dh;
  height = rotate == 0 || rotate == 180 ? dh : dw;

  if (self->texture_sw != NULL) {
    // Make sure |width| & |height| fit between |SW_RENDERING_MAX_WIDTH| &
    // |SW_RENDERING_MAX_HEIGHT| while maintaining aspect ratio.
    if (width >= SW_RENDERING_MAX_WIDTH) {
      return SW_RENDERING_MAX_WIDTH;
    }
    if (height >= SW_RENDERING_MAX_HEIGHT) {
      return width / height * SW_RENDERING_MAX_HEIGHT;
    }
  }

  return width;
}

gint64 video_output_get_height(VideoOutput* self) {
  // Fixed height.
  if (self->width) {
    return self->height;
  }

  // Video resolution dependent height.
  gint64 width = 0;
  gint64 height = 0;

  mpv_node params;
  mpv_get_property(self->handle, "video-out-params", MPV_FORMAT_NODE, &params);

  int64_t dw = 0, dh = 0, rotate = 0;
  if (params.format == MPV_FORMAT_NODE_MAP) {
    for (int32_t i = 0; i < params.u.list->num; i++) {
      char* key = params.u.list->keys[i];
      auto value = params.u.list->values[i];
      if (value.format == MPV_FORMAT_INT64) {
        if (strcmp(key, "dw") == 0) {
          dw = value.u.int64;
        }
        if (strcmp(key, "dh") == 0) {
          dh = value.u.int64;
        }
        if (strcmp(key, "rotate") == 0) {
          rotate = value.u.int64;
        }
      }
    }
    mpv_free_node_contents(&params);
  }

  width = rotate == 0 || rotate == 180 ? dw : dh;
  height = rotate == 0 || rotate == 180 ? dh : dw;

  if (self->texture_sw != NULL) {
    // Make sure |width| & |height| fit between |SW_RENDERING_MAX_WIDTH| &
    // |SW_RENDERING_MAX_HEIGHT| while maintaining aspect ratio.
    if (height >= SW_RENDERING_MAX_HEIGHT) {
      return SW_RENDERING_MAX_HEIGHT;
    }
    if (width >= SW_RENDERING_MAX_WIDTH) {
      return height / width * SW_RENDERING_MAX_WIDTH;
    }
  }

  return height;
}

gint64 video_output_get_texture_id(VideoOutput* self) {
  // H/W
  if (self->texture_gl) {
    return (gint64)self->texture_gl;
  }
  // S/W
  if (self->texture_sw) {
    return (gint64)self->texture_sw;
  }
  g_assert_not_reached();
  return -1;
}

void video_output_notify_texture_update(VideoOutput* self) {
  gint64 id = video_output_get_texture_id(self);
  gint64 width = video_output_get_width(self);
  gint64 height = video_output_get_height(self);
  gpointer context = self->texture_update_callback_context;
  if (self->texture_update_callback != NULL) {
    self->texture_update_callback(id, width, height, context);
  }
}
