#ifndef RUNNER_MEDIA_CONTROLS_H_
#define RUNNER_MEDIA_CONTROLS_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <windows.media.h>
#include <wrl/client.h>

#include <memory>
#include <string>
#include <vector>

// The film in the media controls of Windows: media keys, headphone buttons, the
// panel next to the volume. Told what to show by lib/player/media_controls.dart.
class MediaControls {
 public:
  // Posted to the window for what was pressed there, which Windows tells on a
  // thread of its own.
  static constexpr UINT kMessage = WM_APP + 0x4D43;

  MediaControls(HWND window, flutter::BinaryMessenger* messenger);
  ~MediaControls();

  void OnMessage(WPARAM what, LPARAM value);

 private:
  using Controls = ABI::Windows::Media::ISystemMediaTransportControls;
  using Updater =
      ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater;

  bool Open();
  void Close();
  void Show(const flutter::EncodableMap& film);
  void Hide();
  void SetPoster(const std::vector<uint8_t>* picture);

  HWND window_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  Microsoft::WRL::ComPtr<Controls> controls_;
  Microsoft::WRL::ComPtr<Updater> updater_;
  EventRegistrationToken button_ = {};
  EventRegistrationToken seek_ = {};
  // What the panel has now: setting it again makes it flicker.
  std::wstring title_, show_;
  bool poster_changed_ = false;
};

#endif  // RUNNER_MEDIA_CONTROLS_H_
