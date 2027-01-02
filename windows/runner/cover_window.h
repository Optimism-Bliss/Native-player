#ifndef RUNNER_COVER_WINDOW_H_
#define RUNNER_COVER_WINDOW_H_

#include <windows.h>

// Sent to the app window by lib/util/win_windows.dart: show (1) or hide (0).
// (WM_APP + 73 is MediaControls.)
constexpr UINT kCoverWindow = WM_APP + 74;

// What the viewer sees from the first moment until the web page has drawn
// itself: the outline of the home page, which begins to breathe when that takes
// longer than usual. It lies over the page's window, in which WebView2 shows a
// plain surface for as long as the server does not answer.
//
// |area| is that of the page, in |app|'s client coordinates.
void ShowCover(HWND app, const RECT& area);
void FitCover(const RECT& area);

// The cover's place is above every other window in the app's; null without one.
HWND CoverWindow();

// The page has drawn itself, or the app has something to say instead.
void HideCover();

// The page says so itself (flutter_window.cpp). Should it never do, the cover
// goes this many milliseconds from now.
void HideCoverIn(UINT milliseconds);

// The title bar of lib/util/window_frame.dart, in |bar| of |window|, until
// Flutter draws the real one over it.
void PaintTitleBar(HWND window, HDC dc, const RECT& bar);

#endif  // RUNNER_COVER_WINDOW_H_
