#include "flutter_window.h"

#include <optional>

#include <desktop_webview_window/early_browser.h>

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

FlutterWindow* g_main = nullptr;

// How far the page is (dww_on_progress).
bool g_environment = false;  // the browser's processes can be started
bool g_asked = false;        // the server has been asked for it, or never will

void OnProgress(const char* step) {
  Mark(step);
  const std::string_view at = step;
  if (at == "opening") {
    if (g_main != nullptr) {
      HWND window = g_main->GetHandle();
      if (IsWindowVisible(window) && !IsZoomed(window) && !IsIconic(window)) {
        ShowWindow(window, SW_MAXIMIZE);  // at once, not when the page is there
      }
      ShowCover(window, g_main->GetPageArea());
    }
  } else if (at == "environment") {
    g_environment = true;
  } else if (at == "navigate") {
    g_asked = true;
  } else if (at == "painted") {
    HideCover();
  } else if (at == "loaded") {
    HideCoverIn(2000);  // it has drawn itself by then, or never will
  } else if (at == "failed") {
    g_environment = g_asked = true;
    HideCoverIn(10000);  // Dart says so, and takes it away (WebWindowNative)
  }
}

// Goes on with this thread's messages, through which WebView2 answers, until
// |done| is set and |also| is signalled (where given), or for |longest|
// milliseconds.
void Await(const bool* done, ULONGLONG longest, HANDLE also = nullptr) {
  const ULONGLONG end = ::GetTickCount64() + longest;
  bool waiting = also != nullptr;
  while (((done != nullptr && !*done) || waiting) && ::GetTickCount64() < end) {
    if (::MsgWaitForMultipleObjects(waiting ? 1 : 0, &also, FALSE, 10,
                                    QS_ALLINPUT) == WAIT_OBJECT_0 && waiting) {
      waiting = false;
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

  // What takes longest goes first. The browser's processes start while the
  // window appears, and ask the server for the page before the engine starts:
  // that keeps this thread and a good part of the processor busy just when the
  // browser needs both (side by side, the page came 100 ms later). While the
  // server answers there is time for the engine.
  wchar_t doc[2] = L"1";  // EXPERIMENT
  ::GetEnvironmentVariableW(L"TBS_DOC", doc, 2);
  HANDLE read = doc[0] == L'1' ? ReadAhead() : nullptr;
  g_main = this;
  const DWWComposer composer = {nullptr, PageOnly, nullptr, nullptr, nullptr};
  dww_set_composer(&composer);
  dww_on_progress(OnProgress);
  const bool page = OpenPage(GetHandle(), GetPageArea().top);
  if (page) {
    Await(&g_environment, 60);
  }
  const bool used = page || HasPage();  // else Flutter asks for a server first
  if (used) {
    ShowCover(GetHandle(), GetPageArea());
  }
  ShowWindow(GetHandle(), used ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  RedrawWindow(GetHandle(), nullptr, nullptr,
               RDW_INVALIDATE | RDW_ERASE | RDW_ALLCHILDREN | RDW_UPDATENOW);
  Mark("window");
  if (doc[0] == L'2') {
    read = ReadAhead();
  }
  // Not for long after the PC has just been started. Without |read| the engine
  // would only wait for the disk.
  Await(page ? &g_asked : nullptr, 1000, read);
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

  flutter_controller_->engine()->SetNextFrameCallback([]() { Mark("frame"); });

  // Flutter can complete the first frame before the callback is registered. The
  // following call ensures a frame is pending. It is a no-op if the first frame
  // hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  g_main = nullptr;
  dww_close_early();  // closed before Dart was there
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
