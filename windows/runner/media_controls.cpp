#include "media_controls.h"

#include <flutter/standard_method_codec.h>
#include <roapi.h>
#include <shcore.h>
#include <shlwapi.h>
#include <systemmediatransportcontrolsinterop.h>
#include <windows.foundation.h>
#include <windows.storage.streams.h>
#include <wrl/event.h>
#include <wrl/wrappers/corewrappers.h>

#include <algorithm>

namespace media = ABI::Windows::Media;
namespace streams = ABI::Windows::Storage::Streams;
using ABI::Windows::Foundation::ITypedEventHandler;
using ABI::Windows::Foundation::TimeSpan;
using flutter::EncodableMap;
using flutter::EncodableValue;
using Microsoft::WRL::Callback;
using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Wrappers::HStringReference;

namespace {

constexpr WPARAM kSeek = 1000;

const EncodableValue* Find(const EncodableMap& map, const char* key) {
  auto it = map.find(EncodableValue(key));
  return it == map.end() ? nullptr : &it->second;
}

bool Flag(const EncodableMap& map, const char* key) {
  const EncodableValue* v = Find(map, key);
  const bool* b = v ? std::get_if<bool>(v) : nullptr;
  return b && *b;
}

int64_t Number(const EncodableMap& map, const char* key) {
  const EncodableValue* v = Find(map, key);
  if (!v) {
    return 0;
  }
  if (const int32_t* n = std::get_if<int32_t>(v)) {
    return *n;
  }
  const int64_t* n = std::get_if<int64_t>(v);
  return n ? *n : 0;
}

double Real(const EncodableMap& map, const char* key, double otherwise) {
  const EncodableValue* v = Find(map, key);
  const double* d = v ? std::get_if<double>(v) : nullptr;
  return d ? *d : otherwise;
}

std::wstring Text(const EncodableMap& map, const char* key) {
  const EncodableValue* v = Find(map, key);
  const std::string* s = v ? std::get_if<std::string>(v) : nullptr;
  if (!s || s->empty()) {
    return std::wstring();
  }
  const int size = static_cast<int>(s->size());
  const int length =
      ::MultiByteToWideChar(CP_UTF8, 0, s->data(), size, nullptr, 0);
  std::wstring out(static_cast<size_t>(length), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, s->data(), size, out.data(), length);
  return out;
}

TimeSpan Span(int64_t milliseconds) {
  TimeSpan t = {};
  t.Duration = milliseconds * 10000;
  return t;
}

// The name lib/player/media_controls.dart knows the button by.
const char* ButtonName(WPARAM button) {
  switch (static_cast<media::SystemMediaTransportControlsButton>(button)) {
    case media::SystemMediaTransportControlsButton_Play:
      return "play";
    case media::SystemMediaTransportControlsButton_Pause:
      return "pause";
    case media::SystemMediaTransportControlsButton_Next:
      return "next";
    case media::SystemMediaTransportControlsButton_Previous:
      return "previous";
    case media::SystemMediaTransportControlsButton_Rewind:
      return "back";
    case media::SystemMediaTransportControlsButton_FastForward:
      return "forward";
    default:
      return nullptr;
  }
}

}  // namespace

MediaControls::MediaControls(HWND window, flutter::BinaryMessenger* messenger)
    : window_(window),
      channel_(std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger, "torboxstrm/controls",
          &flutter::StandardMethodCodec::GetInstance())) {
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "show") {
      const auto* film = std::get_if<EncodableMap>(call.arguments());
      if (film) {
        Show(*film);
      }
    } else if (call.method_name() == "poster") {
      SetPoster(std::get_if<std::vector<uint8_t>>(call.arguments()));
    } else if (call.method_name() == "hide") {
      Hide();
    } else {
      result->NotImplemented();
      return;
    }
    result->Success();
  });
}

MediaControls::~MediaControls() { Close(); }

bool MediaControls::Open() {
  if (controls_) {
    return true;
  }
  ComPtr<ISystemMediaTransportControlsInterop> interop;
  if (FAILED(::RoGetActivationFactory(
          HStringReference(
              RuntimeClass_Windows_Media_SystemMediaTransportControls)
              .Get(),
          IID_PPV_ARGS(&interop)))) {
    return false;
  }
  ComPtr<Controls> controls;
  if (FAILED(interop->GetForWindow(window_, IID_PPV_ARGS(&controls))) ||
      FAILED(controls->get_DisplayUpdater(&updater_))) {
    updater_ = nullptr;
    return false;
  }
  controls_ = controls;
  const HWND window = window_;
  controls_->add_ButtonPressed(
      Callback<ITypedEventHandler<
          media::SystemMediaTransportControls*,
          media::SystemMediaTransportControlsButtonPressedEventArgs*>>(
          [window](
              media::ISystemMediaTransportControls*,
              media::ISystemMediaTransportControlsButtonPressedEventArgs* args) {
            media::SystemMediaTransportControlsButton button;
            if (SUCCEEDED(args->get_Button(&button))) {
              ::PostMessage(window, kMessage, static_cast<WPARAM>(button), 0);
            }
            return S_OK;
          })
          .Get(),
      &button_);
  ComPtr<media::ISystemMediaTransportControls2> more;
  if (SUCCEEDED(controls_.As(&more))) {
    more->add_PlaybackPositionChangeRequested(
        Callback<ITypedEventHandler<
            media::SystemMediaTransportControls*,
            media::PlaybackPositionChangeRequestedEventArgs*>>(
            [window](media::ISystemMediaTransportControls*,
                     media::IPlaybackPositionChangeRequestedEventArgs* args) {
              TimeSpan to = {};
              if (SUCCEEDED(args->get_RequestedPlaybackPosition(&to))) {
                ::PostMessage(window, kMessage, kSeek,
                              static_cast<LPARAM>(to.Duration / 10000));
              }
              return S_OK;
            })
            .Get(),
        &seek_);
  }
  return true;
}

void MediaControls::Close() {
  if (!controls_) {
    return;
  }
  Hide();
  controls_->remove_ButtonPressed(button_);
  ComPtr<media::ISystemMediaTransportControls2> more;
  if (SUCCEEDED(controls_.As(&more))) {
    more->remove_PlaybackPositionChangeRequested(seek_);
  }
  updater_ = nullptr;
  controls_ = nullptr;
}

void MediaControls::Show(const EncodableMap& film) {
  if (!Open()) {
    return;
  }
  controls_->put_IsEnabled(true);
  controls_->put_IsPlayEnabled(true);
  controls_->put_IsPauseEnabled(true);
  controls_->put_IsNextEnabled(Flag(film, "next"));
  controls_->put_IsPreviousEnabled(Flag(film, "previous"));
  controls_->put_IsRewindEnabled(true);
  controls_->put_IsFastForwardEnabled(true);
  controls_->put_PlaybackStatus(Flag(film, "playing")
                                    ? media::MediaPlaybackStatus_Playing
                                    : media::MediaPlaybackStatus_Paused);

  const std::wstring title = Text(film, "title"), show = Text(film, "show");
  if (title != title_ || show != show_ || poster_changed_) {
    title_ = title;
    show_ = show;
    poster_changed_ = false;
    updater_->put_Type(media::MediaPlaybackType_Video);
    ComPtr<media::IVideoDisplayProperties> video;
    if (SUCCEEDED(updater_->get_VideoProperties(&video))) {
      video->put_Title(HStringReference(title_.c_str()).Get());
      video->put_Subtitle(HStringReference(show_.c_str()).Get());
    }
    updater_->Update();
  }

  ComPtr<media::ISystemMediaTransportControls2> more;
  ComPtr<IInspectable> made;
  ComPtr<media::ISystemMediaTransportControlsTimelineProperties> line;
  if (FAILED(controls_.As(&more)) ||
      FAILED(::RoActivateInstance(
          HStringReference(
              RuntimeClass_Windows_Media_SystemMediaTransportControlsTimelineProperties)
              .Get(),
          &made)) ||
      FAILED(made.As(&line))) {
    return;
  }
  const int64_t length = (std::max)(Number(film, "duration"), int64_t{0});
  const int64_t at =
      std::clamp(Number(film, "position"), int64_t{0}, length);
  line->put_StartTime(Span(0));
  line->put_MinSeekTime(Span(0));
  line->put_EndTime(Span(length));
  line->put_MaxSeekTime(Span(length));
  line->put_Position(Span(at));
  more->UpdateTimelineProperties(line.Get());
  more->put_PlaybackRate(Real(film, "rate", 1.0));
}

void MediaControls::Hide() {
  if (!controls_) {
    return;
  }
  controls_->put_PlaybackStatus(media::MediaPlaybackStatus_Closed);
  updater_->ClearAll();
  updater_->Update();
  controls_->put_IsEnabled(false);
  title_.clear();
  show_.clear();
  poster_changed_ = false;
}

void MediaControls::SetPoster(const std::vector<uint8_t>* picture) {
  if (!Open()) {
    return;
  }
  ComPtr<streams::IRandomAccessStreamReference> poster;
  if (picture && !picture->empty()) {
    ComPtr<IStream> memory;
    memory.Attach(::SHCreateMemStream(picture->data(),
                                      static_cast<UINT>(picture->size())));
    ComPtr<streams::IRandomAccessStream> stream;
    ComPtr<streams::IRandomAccessStreamReferenceStatics> make;
    if (!memory ||
        FAILED(::CreateRandomAccessStreamOverStream(
            memory.Get(), BSOS_DEFAULT, IID_PPV_ARGS(&stream))) ||
        FAILED(::RoGetActivationFactory(
            HStringReference(
                RuntimeClass_Windows_Storage_Streams_RandomAccessStreamReference)
                .Get(),
            IID_PPV_ARGS(&make))) ||
        FAILED(make->CreateFromStream(stream.Get(), &poster))) {
      return;
    }
  }
  updater_->put_Thumbnail(poster.Get());
  // the panel takes the picture with the name
  poster_changed_ = true;
  if (!title_.empty()) {
    updater_->Update();
    poster_changed_ = false;
  }
}

void MediaControls::OnMessage(WPARAM what, LPARAM value) {
  if (what == kSeek) {
    channel_->InvokeMethod(
        "seek", std::make_unique<EncodableValue>(EncodableMap{
                    {EncodableValue("ms"),
                     EncodableValue(static_cast<int64_t>(value))}}));
  } else if (const char* name = ButtonName(what)) {
    channel_->InvokeMethod(name, nullptr);
  }
}
