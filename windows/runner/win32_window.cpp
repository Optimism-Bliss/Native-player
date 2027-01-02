#include "win32_window.h"

#include <dwmapi.h>
#include <shellscalingapi.h>

#include <algorithm>

#include "cover_window.h"
#include "picker_window.h"
#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

// WindowFrame in lib/util/window_frame.dart, and captionHeight in
// lib/util/win_windows.dart.
constexpr COLORREF kFrameColour = RGB(0x0A, 0x0A, 0x0C);
constexpr int kCaptionHeight = 32;

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title, const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  POINT mouse = {};
  GetCursorPos(&mouse);
  HMONITOR monitor = MonitorFromPoint(mouse, MONITOR_DEFAULTTONEAREST);
  MONITORINFO screen = {sizeof(MONITORINFO)};
  GetMonitorInfo(monitor, &screen);
  const LONG screen_width = screen.rcWork.right - screen.rcWork.left;
  const LONG screen_height = screen.rcWork.bottom - screen.rcWork.top;
  // Nothing of Flutter here: the window comes before it (CMakeLists.txt).
  UINT dpi = 96, same = 96;
  GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpi, &same);
  double scale_factor = dpi / 96.0;
  const LONG width = std::min<LONG>(Scale(size.width, scale_factor), screen_width);
  const LONG height = std::min<LONG>(Scale(size.height, scale_factor), screen_height);

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
      screen.rcWork.left + (screen_width - width) / 2,
      screen.rcWork.top + (screen_height - height) / 2, width, height,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);
  // WM_NCCALCSIZE below, for the size it has already
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_, SW_SHOWNORMAL);
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_NCCALCSIZE: {
      // The app draws its own title bar (lib/util/window_frame.dart), so its
      // area begins at the top of the window. The other edges stay those of
      // Windows: resizing, shadow, snapping. Full screen has no caption.
      if (!wparam || (GetWindowLongPtr(hwnd, GWL_STYLE) & WS_CAPTION) != WS_CAPTION) {
        break;
      }
      RECT& area = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam)->rgrc[0];
      const LONG top = area.top;
      const LRESULT result = DefWindowProc(hwnd, message, wparam, lparam);
      // a maximized window reaches beyond the screen by the width of its frame
      const UINT dpi = GetDpiForWindow(hwnd);
      area.top = top + (IsZoomed(hwnd) ? GetSystemMetricsForDpi(SM_CYSIZEFRAME, dpi) +
                                             GetSystemMetricsForDpi(SM_CXPADDEDBORDER, dpi)
                                       : 0);
      return result;
    }

    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      FitPage();
      return 0;
    }

    case kFitPage:
      FitPage();
      return 0;

    case WM_PARENTNOTIFY:
      // A new window inside another begins under those already there. The page
      // belongs above Flutter and under its cover.
      if (LOWORD(wparam) == WM_CREATE && reinterpret_cast<HWND>(lparam) == Page()) {
        SetWindowPos(Page(), CoverWindow() != nullptr ? CoverWindow() : HWND_TOP,
                     0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
      }
      return 0;

    case WM_ERASEBKGND: {
      // Seen until Flutter has drawn.
      RECT rect = GetClientArea();
      HBRUSH brush = CreateSolidBrush(kFrameColour);
      FillRect(reinterpret_cast<HDC>(wparam), &rect, brush);
      DeleteObject(brush);
      if (child_content_ == nullptr) {
        rect.bottom = GetPageArea().top;
        PaintTitleBar(hwnd, reinterpret_cast<HDC>(wparam), rect);
      }
      return 1;
    }

    case WM_ACTIVATE:
      if (LOWORD(wparam) != WA_INACTIVE) {
        FocusContent();
        if (HIWORD(wparam)) {
          // Still minimized: nothing takes the keyboard until it is restored.
          PostMessage(hwnd, kFocusContent, 0, 0);
        }
      }
      return 0;

    case kFocusContent:
      // Another application in front keeps the keyboard.
      if (GetForegroundWindow() == hwnd) {
        FocusContent();
      }
      return 0;

    case kPickerWindow:
      return HandlePicker(hwnd, wparam);

    case kCoverWindow:
      if (wparam) {
        ShowCover(hwnd, GetPageArea());
      } else {
        HideCover();
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

HWND Win32Window::Page() {
  // A window of desktop_webview_window (start_up.cpp, lib/screens/web_window.dart).
  return FindWindowEx(window_handle_, nullptr, L"WebviewWindow", nullptr);
}

void Win32Window::FitPage() {
  const RECT area = GetPageArea();
  if (area.bottom <= 0) {
    return;  // minimized
  }
  if (HWND page = Page()) {
    SetWindowPos(page, nullptr, area.left, area.top, area.right - area.left,
                 area.bottom - area.top, SWP_NOZORDER | SWP_NOACTIVATE);
  }
  FitCover(area);
}

RECT Win32Window::GetPageArea() {
  RECT area = GetClientArea();
  if ((GetWindowLongPtr(window_handle_, GWL_STYLE) & WS_CAPTION) == WS_CAPTION) {
    area.top = std::min<LONG>(
        area.bottom, MulDiv(kCaptionHeight, GetDpiForWindow(window_handle_), 96));
  }
  return area;
}

void Win32Window::FocusContent() {
  // Told that it became active, the page hands the keyboard on to WebView2.
  HWND page = Page();
  if (page != nullptr && (GetWindowLongPtr(page, GWL_STYLE) & WS_VISIBLE)) {
    SendMessage(page, WM_ACTIVATE, WA_ACTIVE, 0);
  } else if (child_content_ != nullptr) {
    SetFocus(child_content_);
  }
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  // Under the page, which may be there already, and never over it.
  SetWindowLongPtr(content, GWL_STYLE,
                   GetWindowLongPtr(content, GWL_STYLE) | WS_CLIPSIBLINGS);
  SetWindowPos(content, HWND_BOTTOM, frame.left, frame.top,
               frame.right - frame.left, frame.bottom - frame.top,
               SWP_NOACTIVATE);

  FocusContent();
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
