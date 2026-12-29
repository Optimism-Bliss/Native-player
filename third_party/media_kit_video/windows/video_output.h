// This file is a part of media_kit
// (https://github.com/media-kit/media-kit).
//
// Copyright © 2021 & onwards, Hitesh Kumar Saini <saini123hitesh@gmail.com>.
// All rights reserved.
// Use of this source code is governed by MIT license that can be found in the
// LICENSE file.

#ifndef VIDEO_OUTPUT_H_
#define VIDEO_OUTPUT_H_

#include <optional>

#include <client.h>
#include <render.h>
#include <render_gl.h>

#include <atomic>
#include <future>
#include <memory>
#include <utility>

#include <flutter/method_channel.h>
#include <flutter/plugin_registrar_windows.h>
#include <flutter/standard_method_codec.h>

#include "angle_surface_manager.h"
#include "thread_pool.h"

typedef struct _VideoOutputConfiguration {
  std::optional<int64_t> width;
  std::optional<int64_t> height;
  bool enable_hardware_acceleration;

  _VideoOutputConfiguration(std::optional<int64_t> width = std::nullopt,
                            std::optional<int64_t> height = std::nullopt,
                            bool enable_hardware_acceleration = true)
      : width(width),
        height(height),
        enable_hardware_acceleration(enable_hardware_acceleration) {}
} VideoOutputConfiguration;

class VideoOutput {
 public:
  int64_t texture_id() const { return texture_id_; }
  int64_t width() const {
    return texture_id_ ? texture_width_ : width_.value_or(1);
  }
  int64_t height() const {
    return texture_id_ ? texture_height_ : height_.value_or(1);
  }

  VideoOutput(int64_t handle,
              VideoOutputConfiguration configuration,
              flutter::PluginRegistrarWindows* registrar,
              ThreadPool* thread_pool_ref);

  ~VideoOutput();

  void SetTextureUpdateCallback(
      std::function<void(int64_t, int64_t, int64_t)> callback);

  void SetSize(std::optional<int64_t> width, std::optional<int64_t> height);

 private:
  // What Flutter uses for one registered texture. Not kept by texture ID: an ID
  // is an address inside Flutter, and a new texture can get that of the one just
  // unregistered.
  struct Texture {
    std::unique_ptr<flutter::TextureVariant> variant;
    // H/W
    FlutterDesktopGpuSurfaceDescriptor surface{};
    // S/W
    FlutterDesktopPixelBuffer pixels{};
  };

  void NotifyRender();

  void Render();

  void CheckAndResize();

  // Replaces the texture. When that fails |texture_id_| stays 0 and the next
  // frame tries again (|CheckAndResize|).
  void Resize(int64_t required_width, int64_t required_height);

  // From here on Flutter gets no picture. What belongs to the texture is deleted
  // once the raster thread is done with it.
  void FreeTexture();

  void CreateTexture(int64_t required_width, int64_t required_height);

  // The size set with |SetSize|, else that of the video (0 x 0 without one).
  std::pair<int64_t, int64_t> RequiredSize();

  std::optional<int64_t> height_ = std::nullopt;
  std::optional<int64_t> width_ = std::nullopt;
  VideoOutputConfiguration configuration_ = VideoOutputConfiguration{};

  mpv_handle* handle_ = nullptr;
  mpv_render_context* render_context_ = nullptr;
  // 0 while there is no texture. Changed by the thread pool only, always under
  // |textures_mutex_|: Flutter's raster thread asks for the current texture at
  // any moment.
  int64_t texture_id_ = 0;
  int64_t texture_width_ = 0;
  int64_t texture_height_ = 0;
  flutter::PluginRegistrarWindows* registrar_ = nullptr;
  ThreadPool* thread_pool_ref_ = nullptr;
  // For preventing any asynchronous operations (primarily texture objects
  // deletion after unregister in |Resize|) access this object after
  // destruction.
  std::atomic<bool> destroyed_ = false;

  std::mutex textures_mutex_ = std::mutex();

  // The one of |texture_id_|. Those before it are held by |UnregisterTexture|'s
  // callback until the raster thread is done with them.
  std::shared_ptr<Texture> texture_ = nullptr;

  // H/W rendering.

  std::unique_ptr<ANGLESurfaceManager> surface_manager_ = nullptr;

  // S/W rendering.

  std::unique_ptr<uint8_t[]> pixel_buffer_ = nullptr;

  // Public notifier. This is called when a new texture is registered & texture
  // ID is changed. Only happens when video output resolution changes.
  std::function<void(int64_t, int64_t, int64_t)> texture_update_callback_ =
      [](int64_t, int64_t, int64_t) {};
};

#endif  // VIDEO_OUTPUT_H_
