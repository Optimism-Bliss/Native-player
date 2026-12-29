// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#include "video_output.h"

#include <algorithm>
#include <iostream>
#include <string>
#include <tuple>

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

// Limit the frame size to 1080p in software rendering.
// This is for performance reasons & to avoid allocating too much memory.
#define SW_RENDERING_MAX_WIDTH 1920
#define SW_RENDERING_MAX_HEIGHT 1080
#define SW_RENDERING_PIXEL_BUFFER_SIZE \
  (SW_RENDERING_MAX_WIDTH) * (SW_RENDERING_MAX_HEIGHT) * (4)

// The largest size of the same shape that S/W rendering can take.
static std::pair<int64_t, int64_t> FitSoftware(int64_t width, int64_t height) {
  if (width > SW_RENDERING_MAX_WIDTH) {
    height = std::max<int64_t>(1, height * SW_RENDERING_MAX_WIDTH / width);
    width = SW_RENDERING_MAX_WIDTH;
  }
  if (height > SW_RENDERING_MAX_HEIGHT) {
    width = std::max<int64_t>(1, width * SW_RENDERING_MAX_HEIGHT / height);
    height = SW_RENDERING_MAX_HEIGHT;
  }
  return {width, height};
}

VideoOutput::VideoOutput(int64_t handle,
                         VideoOutputConfiguration configuration,
                         flutter::PluginRegistrarWindows* registrar,
                         ThreadPool* thread_pool_ref)
    : handle_(reinterpret_cast<mpv_handle*>(handle)),
      width_(configuration.width),
      height_(configuration.height),
      configuration_(configuration),
      registrar_(registrar),
      thread_pool_ref_(thread_pool_ref) {
  // The constructor must be invoked through the thread pool, because
  // |ANGLESurfaceManager| & libmpv render context creation can conflict with
  // the existing |Render| or |Resize| calls from another |VideoOutput|
  // instances (which will result in access violation).
  auto future = thread_pool_ref_->Post([&]() {
    mpv_set_option_string(handle_, "video-sync", "audio");
    mpv_set_option_string(handle_, "video-timing-offset", "0");
    // First try to initialize video playback with hardware acceleration &
    // |ANGLESurfaceManager|, use S/W API as fallback.
    auto is_hardware_acceleration_enabled = false;
    // Attempt to use H/W rendering.
    if (configuration.enable_hardware_acceleration) {
      try {
        // OpenGL context needs to be set before |mpv_render_context_create|.
        surface_manager_ = std::make_unique<ANGLESurfaceManager>(
            static_cast<int32_t>(width_.value_or(1)),
            static_cast<int32_t>(height_.value_or(1)));
        surface_manager_->MakeCurrent(true);
        CreateTexture(width_.value_or(1), height_.value_or(1));
        mpv_opengl_init_params gl_init_params{
            [](auto, auto name) {
              return reinterpret_cast<void*>(eglGetProcAddress(name));
            },
            nullptr,
        };
        // Create render context (renderer selected through the client API when libmpv has it).
        if (TorboxCreateRenderContext(
                &render_context_, handle_,
                [&](mpv_render_param* p) {
                  p[0] = {MPV_RENDER_PARAM_API_TYPE,
                          const_cast<char*>(MPV_RENDER_API_TYPE_OPENGL)};
                  p[1] = {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl_init_params};
                  return 2;
                }) == 0) {
          mpv_render_context_set_update_callback(
              render_context_,
              [](void* context) {
                // Notify Flutter that a new frame is available. The actual
                // rendering will take place in the |Render| method, which will
                // be called by Flutter on the render thread.
                auto that = reinterpret_cast<VideoOutput*>(context);
                that->NotifyRender();
              },
              reinterpret_cast<void*>(this));
          // Set flag to true, indicating that H/W rendering is supported.
          is_hardware_acceleration_enabled = true;
          std::cout << "media_kit: VideoOutput: Using H/W rendering."
                    << std::endl;
        }
      } catch (...) {
        // Do nothing.
        // Likely received an |std::runtime_error| from |ANGLESurfaceManager|,
        // which indicates that H/W rendering is not supported.
      }
    }
    if (!is_hardware_acceleration_enabled) {
      std::cout << "media_kit: VideoOutput: Using S/W rendering." << std::endl;
      // May be there without a render context. Only one way of rendering.
      FreeTexture();
      surface_manager_.reset();
      // Allocate a "large enough" buffer ahead of time.
      pixel_buffer_ =
          std::make_unique<uint8_t[]>(SW_RENDERING_PIXEL_BUFFER_SIZE);
      Resize(width_.value_or(1), height_.value_or(1));
      mpv_render_param params[] = {
          {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_SW},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      if (mpv_render_context_create(&render_context_, handle_, params) == 0) {
        mpv_render_context_set_update_callback(
            render_context_,
            [](void* context) {
              // Notify Flutter that a new frame is available. The actual
              // rendering will take place in the |Render| method, which will be
              // called by Flutter on the render thread.
              auto that = reinterpret_cast<VideoOutput*>(context);
              that->NotifyRender();
            },
            reinterpret_cast<void*>(this));
      }
    }
  });
  future.wait();
}

VideoOutput::~VideoOutput() {
  destroyed_ = true;
  // libmpv does not call |NotifyRender| again once this returns.
  if (render_context_ != nullptr) {
    mpv_render_context_set_update_callback(render_context_, nullptr, nullptr);
  }
  // What was posted until now (render or resize) is done after this, and
  // |texture_id_| does not change any more.
  thread_pool_ref_->Post([]() {}).wait();
  auto promise = std::promise<void>();
  // Also without a texture (0, a failed |Resize|): Flutter's raster thread may
  // not be done yet with the one before.
  registrar_->texture_registrar()->UnregisterTexture(texture_id_, [&]() {
    thread_pool_ref_->Post([&]() {
      std::cout << "media_kit: VideoOutput: Free Texture: " << texture_id_
                << std::endl;
      std::cout << "VideoOutput::~VideoOutput: "
                << reinterpret_cast<int64_t>(handle_) << std::endl;
      {
        std::lock_guard<std::mutex> lock(textures_mutex_);
        texture_id_ = 0;
        texture_variants_.clear();
        // H/W
        textures_.clear();
        // S/W
        pixel_buffer_textures_.clear();
      }
      // Free (call destructor) |ANGLESurfaceManager| through the thread
      // pool. This will ensure synchronized EGL or ANGLE usage & won't
      // conflict with |Render| or |CheckAndResize| of other
      // |VideoOutput|s.
      surface_manager_.reset(nullptr);
      promise.set_value();
    });
  });
  promise.get_future().wait();

  if (render_context_ != nullptr) {
    thread_pool_ref_->Post([render_context = render_context_]() {
      mpv_render_context_free(render_context);
    });
  }
}

void VideoOutput::NotifyRender() {
  if (destroyed_) {
    return;
  }
  thread_pool_ref_->Post(std::bind(&VideoOutput::CheckAndResize, this));
  thread_pool_ref_->Post(std::bind(&VideoOutput::Render, this));
}

void VideoOutput::Render() {
  if (texture_id_) {
    // H/W
    if (surface_manager_ != nullptr) {
      surface_manager_->Draw([&]() {
        mpv_opengl_fbo fbo{
            0,
            surface_manager_->width(),
            surface_manager_->height(),
            0,
        };
        mpv_render_param params[]{
            {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
            {MPV_RENDER_PARAM_INVALID, nullptr},
        };
        mpv_render_context_render(render_context_, params);
      });
    }
    // S/W
    if (pixel_buffer_ != nullptr) {
      int32_t size[]{
          static_cast<int32_t>(texture_width_),
          static_cast<int32_t>(texture_height_),
      };
      // libmpv reads a size_t.
      size_t pitch = 4 * static_cast<size_t>(size[0]);
      mpv_render_param params[]{
          {MPV_RENDER_PARAM_SW_SIZE, size},
          {MPV_RENDER_PARAM_SW_FORMAT, "rgb0"},
          {MPV_RENDER_PARAM_SW_STRIDE, &pitch},
          {MPV_RENDER_PARAM_SW_POINTER, pixel_buffer_.get()},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      mpv_render_context_render(render_context_, params);
    }
    try {
      // Notify Flutter that a new frame is available.
      registrar_->texture_registrar()->MarkTextureFrameAvailable(texture_id_);
    } catch (...) {
      // Prevent any redundant exceptions if the texture is unregistered etc.
    }
  }
}

void VideoOutput::SetTextureUpdateCallback(
    std::function<void(int64_t, int64_t, int64_t)> callback) {
  // Through the thread pool, |CheckAndResize| may be using both. The size is the
  // video's, 0 x 0 without one: anything else means that there is a picture.
  thread_pool_ref_
      ->Post([&]() {
        texture_update_callback_ = callback;
        const auto [width, height] = RequiredSize();
        texture_update_callback_(texture_id_, width, height);
      })
      .wait();
}

void VideoOutput::SetSize(std::optional<int64_t> width,
                          std::optional<int64_t> height) {
  thread_pool_ref_->Post([this, width, height]() {
    width_ = width;
    height_ = height;
    if (pixel_buffer_ != nullptr && width && height) {
      std::tie(width_, height_) = FitSoftware(*width, *height);
    }
  });
}

void VideoOutput::CheckAndResize() {
  // Check if a new texture with different dimensions is needed.
  const auto [required_width, required_height] = RequiredSize();
  if (required_width < 1 || required_height < 1) {
    // Invalid.
    return;
  }
  if (texture_id_ && required_width == texture_width_ &&
      required_height == texture_height_) {
    // No creation of new texture required.
    return;
  }
  Resize(required_width, required_height);
}

void VideoOutput::Resize(int64_t required_width, int64_t required_height) {
  std::cout << required_width << " " << required_height << std::endl;
  FreeTexture();
  try {
    CreateTexture(required_width, required_height);
  } catch (const std::exception& e) {
    // No room on the GPU for this size, for example.
    std::cout << "media_kit: VideoOutput: Resize: " << e.what() << std::endl;
    return;
  }
  // Notify public texture update callback.
  texture_update_callback_(texture_id_, required_width, required_height);
}

void VideoOutput::FreeTexture() {
  const auto id = texture_id_;
  if (id == 0) {
    return;
  }
  {
    std::lock_guard<std::mutex> lock(textures_mutex_);
    texture_id_ = 0;
  }
  // Not under the lock: Flutter may call back from here.
  registrar_->texture_registrar()->UnregisterTexture(id, [this, id]() {
    std::cout << "media_kit: VideoOutput: Free Texture: " << id << std::endl;
    std::lock_guard<std::mutex> lock(textures_mutex_);
    texture_variants_.erase(id);
    // H/W
    textures_.erase(id);
    // S/W
    pixel_buffer_textures_.erase(id);
  });
}

void VideoOutput::CreateTexture(int64_t required_width,
                                int64_t required_height) {
  // Flutter's raster thread copies the picture whenever it draws, also right
  // now. It waits until the new texture is complete, and gets nothing for the
  // old one.
  std::lock_guard<std::mutex> lock(textures_mutex_);
  // Known only after the texture is registered.
  auto id = std::make_shared<int64_t>(0);
  std::unique_ptr<flutter::TextureVariant> texture_variant;
  // H/W
  std::unique_ptr<FlutterDesktopGpuSurfaceDescriptor> texture;
  // S/W
  std::unique_ptr<FlutterDesktopPixelBuffer> pixel_buffer_texture;
  if (surface_manager_ != nullptr) {
    // Destroy internal ID3D11Texture2D & EGLSurface & create new with updated
    // dimensions while preserving previous EGLDisplay & EGLContext.
    surface_manager_->SetSize(static_cast<int32_t>(required_width),
                              static_cast<int32_t>(required_height));
    texture = std::make_unique<FlutterDesktopGpuSurfaceDescriptor>();
    texture->struct_size = sizeof(FlutterDesktopGpuSurfaceDescriptor);
    texture->handle = surface_manager_->handle();
    texture->width = texture->visible_width = surface_manager_->width();
    texture->height = texture->visible_height = surface_manager_->height();
    texture->release_context = nullptr;
    texture->release_callback = [](void*) {};
    texture->format = kFlutterDesktopPixelFormatBGRA8888;
    texture_variant =
        std::make_unique<flutter::TextureVariant>(flutter::GpuSurfaceTexture(
            kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle,
            [this, id](auto, auto) -> const FlutterDesktopGpuSurfaceDescriptor* {
              std::lock_guard<std::mutex> lock(textures_mutex_);
              if (*id == 0 || *id != texture_id_) {
                return nullptr;
              }
              surface_manager_->Read();
              return textures_.at(*id).get();
            }));
  } else {
    pixel_buffer_texture = std::make_unique<FlutterDesktopPixelBuffer>();
    pixel_buffer_texture->buffer = pixel_buffer_.get();
    pixel_buffer_texture->width = static_cast<size_t>(required_width);
    pixel_buffer_texture->height = static_cast<size_t>(required_height);
    pixel_buffer_texture->release_context = nullptr;
    pixel_buffer_texture->release_callback = [](void*) {};
    texture_variant =
        std::make_unique<flutter::TextureVariant>(flutter::PixelBufferTexture(
            [this, id](auto, auto) -> const FlutterDesktopPixelBuffer* {
              std::lock_guard<std::mutex> lock(textures_mutex_);
              if (*id == 0 || *id != texture_id_) {
                return nullptr;
              }
              return pixel_buffer_textures_.at(*id).get();
            }));
  }
  // Register new texture.
  *id = registrar_->texture_registrar()->RegisterTexture(texture_variant.get());
  std::cout << "media_kit: VideoOutput: Create Texture: " << *id << std::endl;
  if (texture != nullptr) {
    textures_.emplace(*id, std::move(texture));
  } else {
    pixel_buffer_textures_.emplace(*id, std::move(pixel_buffer_texture));
  }
  texture_variants_.emplace(*id, std::move(texture_variant));
  texture_width_ = required_width;
  texture_height_ = required_height;
  texture_id_ = *id;
}

std::pair<int64_t, int64_t> VideoOutput::RequiredSize() {
  // Fixed size.
  if (width_ && height_) {
    return {*width_, *height_};
  }
  // Size of the video. Left as it is by |mpv_get_property| when there is none.
  mpv_node params{};
  mpv_get_property(handle_, "video-out-params", MPV_FORMAT_NODE, &params);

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
  if (rotate == 90 || rotate == 270) {
    std::swap(dw, dh);
  }
  return pixel_buffer_ != nullptr ? FitSoftware(dw, dh)
                                  : std::make_pair(dw, dh);
}
