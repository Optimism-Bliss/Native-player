#include "picker_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include "resource.h"

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

namespace {

constexpr wchar_t kClassName[] = L"TORBOX_PICKER_WINDOW";

// Kept hidden between two picks: it opens again where the viewer left it.
HWND g_window = nullptr;
bool g_closed = false;

int Scaled(HWND window, int value) {
  return MulDiv(value, FlutterDesktopGetDpiForHWND(window), 96);
}

// The window of desktop_webview_window, a child of the app window or of this one.
HWND PageIn(HWND window) {
  return FindWindowEx(window, nullptr, L"WebviewWindow", nullptr);
}

void Layout(HWND window) {
  HWND page = PageIn(window);
  if (page == nullptr) {
    return;
  }
  RECT r;
  GetClientRect(window, &r);
  if (r.right <= 0 || r.bottom <= 0) {
    return;  // minimized
  }
  SetWindowPos(page, nullptr, 0, 0, r.right, r.bottom,
               SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
}

// The page is told that it is shown or hidden only while the window it is in is
// visible (Windows leaves the message out otherwise), and WebView2 draws
// nothing until it is: the window appears first and goes last.
void Show(HWND window, HWND page) {
  ShowWindow(window, SW_SHOW);
  ShowWindow(page, SW_SHOW);
}

void Hide(HWND window) {
  if (HWND page = PageIn(window)) {
    ShowWindow(page, SW_HIDE);
  }
  ShowWindow(window, SW_HIDE);
}

LRESULT CALLBACK WndProc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
  switch (message) {
    case WM_SIZE:
      Layout(window);
      return 0;
    case WM_CLOSE:
      // Closing would take the page with it. The app is told (2) and fetches the page.
      g_closed = true;
      Hide(window);
      return 0;
    case WM_ACTIVATE:
      if (LOWORD(wparam) != WA_INACTIVE) {
        // the page hands the keyboard on to WebView2, as in Win32Window::FocusContent
        if (HWND page = PageIn(window)) {
          SendMessage(page, WM_ACTIVATE, WA_ACTIVE, 0);
        }
      }
      return 0;
    case WM_DPICHANGED: {
      const RECT* r = reinterpret_cast<RECT*>(lparam);
      SetWindowPos(window, nullptr, r->left, r->top, r->right - r->left,
                   r->bottom - r->top, SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }
    case WM_GETMINMAXINFO: {
      MINMAXINFO* info = reinterpret_cast<MINMAXINFO*>(lparam);
      info->ptMinTrackSize = {Scaled(window, 640), Scaled(window, 420)};
      return 0;
    }
    case WM_DESTROY:
      g_window = nullptr;
      return 0;
  }
  return DefWindowProc(window, message, wparam, lparam);
}

// Above the app window [app] and minimized with it, most of its screen wide.
HWND Create(HWND app) {
  const HINSTANCE instance = GetModuleHandle(nullptr);
  WNDCLASS c{};
  c.hCursor = LoadCursor(nullptr, IDC_ARROW);
  c.hIcon = LoadIcon(instance, MAKEINTRESOURCE(IDI_APP_ICON));
  c.hInstance = instance;
  c.hbrBackground = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
  c.lpszClassName = kClassName;
  c.lpfnWndProc = WndProc;
  RegisterClass(&c);

  MONITORINFO monitor{sizeof(MONITORINFO)};
  GetMonitorInfo(MonitorFromWindow(app, MONITOR_DEFAULTTONEAREST), &monitor);
  const RECT& area = monitor.rcWork;
  const int w = (area.right - area.left) * 3 / 4, h = (area.bottom - area.top) * 4 / 5;
  HWND window = CreateWindow(
      kClassName, L"TorBox STRM", WS_OVERLAPPEDWINDOW,
      area.left + (area.right - area.left - w) / 2,
      area.top + (area.bottom - area.top - h) / 2, w, h, app, nullptr, instance, nullptr);
  if (window != nullptr) {
    const BOOL dark = TRUE;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark, sizeof(dark));
  }
  return window;
}

}  // namespace

LRESULT HandlePicker(HWND app, WPARAM what) {
  if (what == 2) {
    return g_window == nullptr || g_closed;
  }
  if (what == 0) {
    if (g_window != nullptr) {
      Hide(g_window);
      if (HWND page = PageIn(g_window)) {
        SetParent(page, app);
      }
    }
    return 0;
  }
  HWND page = PageIn(app);
  if (page == nullptr && g_window != nullptr) {
    page = PageIn(g_window);  // already out
  }
  if (page == nullptr) {
    return 0;
  }
  if (g_window == nullptr) {
    g_window = Create(app);
    if (g_window == nullptr) {
      return 0;
    }
  }
  g_closed = false;
  SetParent(page, g_window);
  Layout(g_window);
  Show(g_window, page);
  SetForegroundWindow(g_window);
  return reinterpret_cast<LRESULT>(g_window);
}
