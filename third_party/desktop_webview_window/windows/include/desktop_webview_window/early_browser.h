// A browser opened by the runner before the Flutter engine is there, so that
// the page loads while the engine starts. Windows only, platform thread only.
//
// Dart takes it over with the first `WebviewWindow.create` that asks for the
// very same browser (folder, page, scripts); one that asks for another closes
// it. What the page says in the meantime waits for Dart. One opened without a
// page stays hidden and is given the page that Dart asks for.

#ifndef DESKTOP_WEBVIEW_WINDOW_EARLY_BROWSER_H_
#define DESKTOP_WEBVIEW_WINDOW_EARLY_BROWSER_H_

#include <stdint.h>
#include <windows.h>

#include <desktop_webview_window/webview_window_composer.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  HWND parent;          // The browser fills this window of the application,
  int32_t top;          // below its first |top| physical pixels.
  COLORREF background;  // Seen until the page is.
  // As in CreateConfiguration, UTF-8.
  const char* user_data_folder;
  int32_t deny_camera_and_microphone;
  // The JavaScript bridge, with DWW_BRIDGE_TOKEN where its token goes.
  const char* bridge;
  const char* url;  // Null or empty: no page yet.
  const char* document_script;
  const char* fallback_url;
} DWWEarlyBrowser;

#define DWW_BRIDGE_TOKEN "@TOKEN@"

// Returns zero when WebView2 is missing or the window cannot be created.
DWW_COMPOSER_API int32_t dww_open_early(const DWWEarlyBrowser* browser);

// Closes the early browser if Dart has not taken it over.
DWW_COMPOSER_API void dww_close_early(void);

// Called each time a browser gets to: "opening" (one inside a window of the
// application is about to be made), "environment", "controller", "navigate",
// "content" (the page begins to arrive), "painted" (the first of it is on the
// screen; only with a document_script), "loaded". "failed" when there is no
// environment or a page could not be loaded. "kept" or "dropped": what became of
// the early browser when Dart asked for one.
DWW_COMPOSER_API void dww_on_progress(void (*listener)(const char* what));

#ifdef __cplusplus
}
#endif

#endif  // DESKTOP_WEBVIEW_WINDOW_EARLY_BROWSER_H_
