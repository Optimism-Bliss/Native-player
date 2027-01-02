#ifndef RUNNER_START_UP_H_
#define RUNNER_START_UP_H_

#include <windows.h>

// How long opening the app takes, in milliseconds since the process was made.
// Each step counts once. Read by lib/util/start_up.dart, which logs them.
void Mark(const char* step);

// The web page is the face of the app, and WebView2 and the network take far
// longer than anything else. So the page that lib/screens/web_window.dart
// opened last time is opened here, before the Flutter engine is even loaded,
// inside |window| and below |top| pixels; Dart takes it over when it is there.
// False when there is no page to open: the first start, after an update, or
// when the last start did not get as far as showing its page (what broke it
// is not tried twice).
bool OpenPage(HWND window, int top);

// The app has been used before: it will open its page over the whole screen.
bool HasPage();

// Brings the engine and the app's code into memory on a thread of its own. As
// they are needed they come from the disk in small pieces, each holding up the
// window. Signalled when done; the caller closes the handle.
HANDLE ReadAhead();

#endif  // RUNNER_START_UP_H_
