#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kTitle[] = L"TorBox STRM";

// The window of the copy already running: the app's own, or the web page's
// where that is a window of its own. The class names are not enough, other
// apps made with Flutter use the same ones.
HWND RunningWindow() {
  HWND found = nullptr;
  ::EnumWindows(
      [](HWND window, LPARAM result) -> BOOL {
        wchar_t name[64] = L"";
        wchar_t title[64] = L"";
        ::GetClassNameW(window, name, 64);
        ::GetWindowTextW(window, title, 64);
        if (!::IsWindowVisible(window) || ::lstrcmpW(title, kTitle) != 0 ||
            (::lstrcmpW(name, L"FLUTTER_RUNNER_WIN32_WINDOW") != 0 &&
             ::lstrcmpW(name, L"WebviewWindow") != 0)) {
          return TRUE;
        }
        *reinterpret_cast<HWND*>(result) = window;
        return FALSE;
      },
      reinterpret_cast<LPARAM>(&found));
  return found;
}

// Two copies would write over each other's settings and list of downloads.
// Returns false when one is running already; its window is then in front. A copy
// that shows no window is starting or closing: it gets a moment.
bool OnlyCopy() {
  // Held until the process ends.
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, L"Local\\TorBoxSTRM.running");
  if (mutex == nullptr) {
    return true;
  }
  for (int i = 0; i < 40; i++) {
    if (::WaitForSingleObject(mutex, 200) != WAIT_TIMEOUT) {
      return true;
    }
    if (HWND window = RunningWindow()) {
      if (::IsIconic(window)) {
        ::ShowWindowAsync(window, SW_RESTORE);
      }
      ::SetForegroundWindow(window);
      return false;
    }
  }
  return true;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  if (!OnlyCopy()) {
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(kTitle, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
