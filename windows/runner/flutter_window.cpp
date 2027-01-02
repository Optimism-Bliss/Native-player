#include "flutter_window.h"

#include <optional>

#include <desktop_webview_window/early_browser.h>

#include <string>
#include <string_view>

#include "cover_window.h"
#include "flutter/generated_plugin_registrant.h"
#include "start_up.h"

namespace {

// The web page lies inside a window of this app (lib/util/win_windows.dart), which has its title bar already: the page
// fills its own window, without the title bar the plugin would draw.
DWWComposeResult PageOnly(void*, const DWWComposeRequest*) {
  return DWW_COMPOSE_HANDLED;
}

bool g_answered = false;
bool g_environment = false;  // EXPERIMENT

std::wstring Try(const wchar_t* name) {  // EXPERIMENT
  wchar_t value[64] = L"";
  ::GetEnvironmentVariableW(name, value, 64);
  return value;
}

void OnProgress(const char* step) {
  Mark(step);
  const std::string_view at = step;
  if (at == "environment" || at == "failed") g_environment = true;
  static const std::wstring wait = Try(L"TBS_WAIT");
  const std::string_view until = wait == L"content" ? "content" : wait == L"painted" ? "painted" : wait == L"environment" ? "environment" : "navigate";
  if (at == until || at == "failed" || at == "loaded") g_answered = true;
  if (at == "painted" || at == "failed") {
    HideCover();
  } else if (at == "loaded") {
    HideCoverIn(2000);  // it has drawn itself by then, or never will
  }
}

// Starting the engine keeps this thread busy, and WebView2 answers through the
// thread's messages. Two things are waited for here with the messages going on:
// WebView2's first answer, a matter of moments, after which the browser's
// processes start and go on beside the engine; and |read|, without which the
// engine would only wait for the disk.
void AwaitStart(bool page, HANDLE read) {
  const std::wstring cap = Try(L"TBS_CAP");
  const ULONGLONG end = ::GetTickCount64() + (cap.empty() ? 3000 : _wtoi(cap.c_str()));
  bool reading = read != nullptr;
  while (((page && !g_answered) || reading) && ::GetTickCount64() < end) {
    if (::MsgWaitForMultipleObjects(reading ? 1 : 0, &read, FALSE, 20,
                                    QS_ALLINPUT) == WAIT_OBJECT_0 && reading) {
      reading = false;
    }
    MSG message;
    while (::PeekMessage(&message, nullptr, 0, 0, PM_REMOVE)) {
      if (message.message == WM_QUIT) {
        ::PostQuitMessage(static_cast<int>(message.wParam));
        return;
      }
      ::TranslateMessage(&message);
      ::DispatchMessage(&message);
    }
  }
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  HANDLE read = Try(L"TBS_READ") == L"0" ? nullptr : ReadAhead();
  const DWWComposer composer = {nullptr, PageOnly, nullptr, nullptr, nullptr};
  dww_set_composer(&composer);
  dww_on_progress(OnProgress);
  const bool first = Try(L"TBS_ORDER") == L"page";
  bool opened = first && OpenPage(GetHandle(), 32);
  if (opened) {
    const ULONGLONG end = ::GetTickCount64() + 60;
    while (!g_environment && ::GetTickCount64() < end) {
      ::MsgWaitForMultipleObjects(0, nullptr, FALSE, 5, QS_ALLINPUT);
      MSG message;
      while (!g_environment && ::PeekMessage(&message, nullptr, 0, 0, PM_REMOVE)) {
        ::TranslateMessage(&message);
        ::DispatchMessage(&message);
      }
    }
  }
  if (HasPage()) {
    shown_ = true;
    ShowCover(GetHandle(), GetPageArea());
    ShowWindow(GetHandle(), SW_SHOWMAXIMIZED);
    RedrawWindow(GetHandle(), nullptr, nullptr,
                 RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW);
    Mark("window");
  }
  if (!first) opened = OpenPage(GetHandle(), GetPageArea().top);
  AwaitStart(opened && Try(L"TBS_WAIT") != L"none", read);
  if (read != nullptr) {
    CloseHandle(read);
  }
  if (GetHandle() == nullptr) {
    return false;  // closed already
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  media_controls_ = std::make_unique<MediaControls>(
      GetHandle(), flutter_controller_->engine()->messenger());
  Mark("engine");
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    Mark("frame");
    if (!shown_) {
      shown_ = true;
      this->Show();
      Mark("window");
    }
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  media_controls_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == MediaControls::kMessage) {
    if (media_controls_) {
      media_controls_->OnMessage(wparam, lparam);
    }
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
