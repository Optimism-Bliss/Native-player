#ifndef RUNNER_PICKER_WINDOW_H_
#define RUNNER_PICKER_WINDOW_H_

#include <windows.h>

// Sent to the app window by lib/util/win_windows.dart while several films play
// (Xem nhiều ô) and another one is chosen: the web page moves into a window of
// its own and back. wparam:
//   1  the page goes out, returns the window (null: no page to show)
//   0  it comes back, hidden
//   2  returns 1 when the viewer has closed the window
constexpr UINT kPickerWindow = WM_APP + 72;

LRESULT HandlePicker(HWND app, WPARAM what);

#endif  // RUNNER_PICKER_WINDOW_H_
