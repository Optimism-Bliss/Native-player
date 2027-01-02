#include "cover_window.h"

#include <algorithm>
#include <cmath>
#include <string>

namespace {

constexpr wchar_t kClassName[] = L"TORBOX_COVER_WINDOW";
constexpr UINT_PTR kBreathe = 1;
constexpr UINT_PTR kEnd = 2;

constexpr ULONGLONG kCalm = 700;    // ms: most starts are over by then
constexpr ULONGLONG kSayWhy = 5000;

// The page's own colours: --bg, and --surface up to --surface-2.
constexpr COLORREF kBack = RGB(0x0A, 0x0A, 0x0C);
constexpr COLORREF kText = RGB(0xB9, 0xB6, 0xC3);
constexpr int kDim = 0x16;
constexpr int kBright = 0x20;

HWND g_window = nullptr;
ULONGLONG g_since = 0;
SIZE g_painted = {};  // the area whose background is there

ULONGLONG Age() { return ::GetTickCount64() - g_since; }

HFONT Font(const wchar_t* name, int height) {
  return ::CreateFontW(-height, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                       DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                       CLEARTYPE_QUALITY, DEFAULT_PITCH, name);
}

// The sizes below are those of the page (src/ui.html of the server) in its own
// pixels; |scale| turns them into the screen's.
class Outline {
 public:
  Outline(HDC dc, const RECT& area, double scale, COLORREF colour)
      : dc_(dc), scale_(scale), brush_(::CreateSolidBrush(colour)) {
    width_ = area.right / scale;
    height_ = area.bottom / scale;
    old_brush_ = ::SelectObject(dc_, brush_);
    old_pen_ = ::SelectObject(dc_, ::GetStockObject(NULL_PEN));
  }
  ~Outline() {
    ::SelectObject(dc_, old_pen_);
    ::SelectObject(dc_, old_brush_);
    ::DeleteObject(brush_);
  }

  void Draw() {
    // the bar at the top: menu, search, account
    Box(32, 20, 20, 12, 3);
    Box(width_ / 2 - 220, 8, 440, 36, 18);
    Box(width_ - 191, 10, 32, 32, 16);
    Box(width_ - 151, 20, 86, 12, 5);
    // the bar at the side
    for (int i = 0; i < 8; ++i) {
      const double y = 73 + 62 * i + (i > 2 ? 13 : 0);
      Box(31, y, 22, 22, 6);
      Box(21, y + 28, 42, 8, 4);
    }
    // the film at the top
    const double hero = 52 + std::min(height_ * 0.54, 560.0);
    Box(140, hero - 298, 460, 42, 8);
    Box(140, hero - 244, 330, 20, 5);
    Box(140, hero - 204, 610, 11, 5);
    Box(140, hero - 182, 590, 11, 5);
    Box(140, hero - 160, 420, 11, 5);
    Box(140, hero - 125, 97, 45, 7);
    Box(245, hero - 125, 124, 45, 7);
    Box(377, hero - 125, 143, 45, 7);
    // rows of films
    const int across = width_ < 1500 ? 6 : width_ < 2200 ? 8 : 10;
    const double card = (width_ - 196 + 13) / across - 13;
    double y = hero + 5;
    while (y < height_ && card > 40) {
      Box(140, y, 110, 18, 5);
      for (int i = 0; i < across; ++i) {
        const double x = 140 + i * (card + 13);
        Box(x, y + 41, card, card * 1.5, 10);
        Box(x + 2, y + 41 + card * 1.5 + 12, card * 0.55, 11, 5);
        Box(x + 2, y + 41 + card * 1.5 + 33, card * 0.35, 9, 4);
      }
      y += card * 1.5 + 136;
    }
  }

  // A line in the lower part, in one go with what is under it: drawn again and
  // again, it must not flicker.
  void Say(const std::wstring& text) {
    HFONT font = Font(L"Segoe UI", Pixels(14));
    HGDIOBJ old = ::SelectObject(dc_, font);
    const RECT pill = {Pixels(width_ / 2 - 130), Pixels(height_ - 64),
                       Pixels(width_ / 2 + 130), Pixels(height_ - 28)};
    HRGN shape = ::CreateRoundRectRgn(pill.left, pill.top, pill.right,
                                      pill.bottom, Pixels(36), Pixels(36));
    ::SelectClipRgn(dc_, shape);
    ::SetBkColor(dc_, kBack);
    ::SetTextColor(dc_, kText);
    ::SetTextAlign(dc_, TA_CENTER | TA_TOP);
    ::ExtTextOutW(dc_, Pixels(width_ / 2), pill.top + Pixels(8), ETO_OPAQUE,
                  &pill, text.c_str(), static_cast<UINT>(text.size()), nullptr);
    // the shapes drawn next leave it alone
    ::SelectClipRgn(dc_, nullptr);
    ::ExtSelectClipRgn(dc_, shape, RGN_DIFF);
    ::DeleteObject(shape);
    ::SelectObject(dc_, old);
    ::DeleteObject(font);
  }

 private:
  int Pixels(double v) const { return static_cast<int>(std::lround(v * scale_)); }

  void Box(double x, double y, double width, double height, double round) {
    // without a pen the right and the lower edge are left out
    const int across = Pixels(round * 2);
    ::RoundRect(dc_, Pixels(x), Pixels(y), Pixels(x + width) + 1,
                Pixels(y + height) + 1, across, across);
  }

  HDC dc_;
  double scale_;
  HBRUSH brush_;
  HGDIOBJ old_brush_ = nullptr;
  HGDIOBJ old_pen_ = nullptr;
  double width_ = 0;
  double height_ = 0;
};

void Paint(HWND window, HDC dc) {
  RECT area;
  ::GetClientRect(window, &area);
  if (area.right != g_painted.cx || area.bottom != g_painted.cy) {
    HBRUSH back = ::CreateSolidBrush(kBack);
    ::FillRect(dc, &area, back);
    ::DeleteObject(back);
    g_painted = {area.right, area.bottom};
  }
  const ULONGLONG age = Age();
  const double turn =
      age < kCalm
          ? 0
          : (1 - std::cos(static_cast<double>(age - kCalm) / 1000 * 3.6)) / 2;
  const int light = kDim + static_cast<int>(std::lround((kBright - kDim) * turn));
  Outline outline(dc, area, ::GetDpiForWindow(window) / 96.0,
                  RGB(light, light, light + 5));
  if (age >= kSayWhy) {
    outline.Say(L"Đang chờ máy chủ trả lời…");
  }
  outline.Draw();
}

LRESULT CALLBACK WndProc(HWND window, UINT message, WPARAM wparam,
                         LPARAM lparam) {
  switch (message) {
    case WM_ERASEBKGND:
      return 1;  // Paint does
    case WM_PAINT: {
      PAINTSTRUCT paint;
      HDC dc = ::BeginPaint(window, &paint);
      Paint(window, dc);
      ::EndPaint(window, &paint);
      return 0;
    }
    case WM_TIMER:
      if (wparam == kEnd) {
        HideCover();
      } else if (Age() >= kCalm) {
        // the same shapes in another shade: nothing to erase
        ::InvalidateRect(window, nullptr, FALSE);
      }
      return 0;
    case WM_DESTROY:
      g_window = nullptr;
      return 0;
  }
  return ::DefWindowProc(window, message, wparam, lparam);
}

}  // namespace

void ShowCover(HWND app, const RECT& area) {
  if (g_window != nullptr) {
    ::KillTimer(g_window, kEnd);
    return;
  }
  WNDCLASS c{};
  c.style = CS_HREDRAW | CS_VREDRAW;
  c.hCursor = ::LoadCursor(nullptr, IDC_APPSTARTING);
  c.hInstance = ::GetModuleHandle(nullptr);
  c.lpszClassName = kClassName;
  c.lpfnWndProc = WndProc;
  ::RegisterClass(&c);
  g_since = ::GetTickCount64();
  g_painted = {};
  // Layered: it has a surface of its own, so the page draws itself under it as if
  // nothing lay above, and is there the moment the cover goes.
  g_window = ::CreateWindowEx(
      WS_EX_LAYERED, kClassName, L"", WS_CHILD | WS_CLIPSIBLINGS, area.left,
      area.top, area.right - area.left, area.bottom - area.top, app, nullptr,
      c.hInstance, nullptr);
  if (g_window != nullptr) {
    ::SetLayeredWindowAttributes(g_window, 0, 255, LWA_ALPHA);
    ::SetTimer(g_window, kBreathe, 50, nullptr);
    ::SetWindowPos(g_window, HWND_TOP, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
    ::UpdateWindow(g_window);
  }
}

void FitCover(const RECT& area) {
  if (g_window != nullptr) {
    ::SetWindowPos(g_window, nullptr, area.left, area.top,
                   area.right - area.left, area.bottom - area.top,
                   SWP_NOZORDER | SWP_NOACTIVATE);
  }
}

HWND CoverWindow() { return g_window; }

void HideCover() {
  if (g_window != nullptr) {
    ::DestroyWindow(g_window);
  }
}

void HideCoverIn(UINT milliseconds) {
  if (g_window != nullptr) {
    ::SetTimer(g_window, kEnd, milliseconds, nullptr);
  }
}

void PaintTitleBar(HWND window, HDC dc, const RECT& bar) {
  const int dpi = static_cast<int>(::GetDpiForWindow(window));
  const auto px = [dpi](int v) { return ::MulDiv(v, dpi, 96); };
  HBRUSH back = ::CreateSolidBrush(kBack);
  ::FillRect(dc, &bar, back);
  ::DeleteObject(back);

  HBRUSH red = ::CreateSolidBrush(RGB(0xE5, 0x24, 0x2A));
  HGDIOBJ old_brush = ::SelectObject(dc, red);
  HGDIOBJ old_pen = ::SelectObject(dc, ::GetStockObject(NULL_PEN));
  ::RoundRect(dc, px(16), px(8), px(32) + 1, px(24) + 1, px(8), px(8));
  ::SelectObject(dc, ::GetStockObject(WHITE_BRUSH));
  const POINT play[] = {{px(21), px(12)}, {px(28), px(16)}, {px(21), px(20)}};
  ::Polygon(dc, play, 3);

  ::SetBkMode(dc, TRANSPARENT);
  ::SetTextColor(dc, kText);
  HFONT text = Font(L"Segoe UI", px(12));
  HGDIOBJ old_font = ::SelectObject(dc, text);
  RECT title = {px(40), bar.top, px(240), bar.bottom};
  ::DrawTextW(dc, L"TorBox STRM", -1, &title, DT_SINGLELINE | DT_VCENTER);

  // minimize, maximize or restore, close
  HFONT signs = Font(L"Segoe MDL2 Assets", px(10));
  ::SelectObject(dc, signs);
  ::SetTextColor(dc, RGB(0xFF, 0xFF, 0xFF));
  const wchar_t* glyphs[] = {L"\uE8BB", ::IsZoomed(window) ? L"\uE923" : L"\uE922",
                             L"\uE921"};
  for (int i = 0; i < 3; ++i) {
    RECT button = {bar.right - px(46) * (i + 1), bar.top,
                   bar.right - px(46) * i, bar.bottom};
    ::DrawTextW(dc, glyphs[i], 1, &button, DT_SINGLELINE | DT_VCENTER | DT_CENTER);
  }

  ::SelectObject(dc, old_font);
  ::SelectObject(dc, old_pen);
  ::SelectObject(dc, old_brush);
  ::DeleteObject(signs);
  ::DeleteObject(text);
  ::DeleteObject(red);
}
