#include "single_copy.h"

#include <windows.h>

#include <string>

namespace {

constexpr DWORD kStep = 200;             // ms between two looks
constexpr DWORD kNoWindow = 20 * 1000;   // longer than AppQuit takes at most
constexpr DWORD kAnswer = 1000;          // for a window to answer
constexpr int kNoAnswer = 6;             // times in a row it did not

// The folder the app keeps its WebView2 profiles and log in: the lock is on what
// two copies cannot share, so that it holds whatever rights or Windows session
// each was started with (a named mutex does not).
std::wstring LockPath() {
  wchar_t local[MAX_PATH] = L"";
  DWORD n = ::GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) {
    return L"";
  }
  std::wstring folder = std::wstring(local) + L"\\TorBoxSTRM";
  ::CreateDirectoryW(folder.c_str(), nullptr);
  return folder + L"\\running.lock";
}

// Held until the process ends, however it ends. The file says whose it is.
bool TakeLock(const std::wstring& path, bool* busy) {
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                              nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  *busy = file == INVALID_HANDLE_VALUE &&
          ::GetLastError() == ERROR_SHARING_VIOLATION;
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  DWORD pid = ::GetCurrentProcessId();
  DWORD written = 0;
  ::WriteFile(file, &pid, sizeof(pid), &written, nullptr);
  return true;
}

DWORD Holder(const std::wstring& path) {
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_READ,
                              FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                              OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return 0;
  }
  DWORD pid = 0;
  DWORD read = 0;
  if (!::ReadFile(file, &pid, sizeof(pid), &read, nullptr) ||
      read != sizeof(pid)) {
    pid = 0;
  }
  ::CloseHandle(file);
  return pid;
}

struct Search {
  DWORD pid;
  HWND found;
};

// The front-most window of that copy: the app's own, or the web page's where
// that is a window of its own.
HWND WindowOf(DWORD pid) {
  Search search{pid, nullptr};
  ::EnumWindows(
      [](HWND window, LPARAM param) -> BOOL {
        auto* s = reinterpret_cast<Search*>(param);
        DWORD owner = 0;
        wchar_t name[64] = L"";
        ::GetWindowThreadProcessId(window, &owner);
        ::GetClassNameW(window, name, 64);
        if (owner != s->pid || !::IsWindowVisible(window) ||
            (::lstrcmpW(name, L"FLUTTER_RUNNER_WIN32_WINDOW") != 0 &&
             ::lstrcmpW(name, L"WebviewWindow") != 0)) {
          return TRUE;
        }
        s->found = window;
        return FALSE;
      },
      reinterpret_cast<LPARAM>(&search));
  return search.found;
}

// Asked directly: Windows only calls a window hung once it has left input
// unread for 5 s, and not at all while nobody touches it.
bool Answers(HWND window) {
  DWORD_PTR result = 0;
  return ::SendMessageTimeoutW(window, WM_NULL, 0, 0, SMTO_BLOCK, kAnswer,
                               &result) != 0;
}

bool InThisSession(DWORD pid) {
  DWORD mine = 0;
  DWORD its = 0;
  return !::ProcessIdToSessionId(::GetCurrentProcessId(), &mine) ||
         !::ProcessIdToSessionId(pid, &its) || mine == its;
}

// Only ever a copy of this very program: the number in the file may be that of
// another one by now.
bool End(DWORD pid) {
  HANDLE process = ::OpenProcess(
      PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,
      FALSE, pid);
  if (process == nullptr) {
    return false;
  }
  wchar_t its[MAX_PATH] = L"";
  wchar_t mine[MAX_PATH] = L"";
  DWORD size = MAX_PATH;
  ::QueryFullProcessImageNameW(process, 0, its, &size);
  ::GetModuleFileNameW(nullptr, mine, MAX_PATH);
  const wchar_t* its_name = ::wcsrchr(its, L'\\');
  const wchar_t* my_name = ::wcsrchr(mine, L'\\');
  bool ended = its_name != nullptr && my_name != nullptr &&
               ::lstrcmpiW(its_name, my_name) == 0 &&
               ::TerminateProcess(process, 1) &&
               ::WaitForSingleObject(process, 5000) == WAIT_OBJECT_0;
  ::CloseHandle(process);
  return ended;
}

}  // namespace

bool OnlyCopy(const wchar_t* title) {
  const std::wstring path = LockPath();
  if (path.empty()) {
    return true;
  }
  DWORD no_window = 0;
  int no_answer = 0;
  for (;;) {
    bool busy = false;
    if (TakeLock(path, &busy)) {
      return true;
    }
    if (!busy) {
      return true;  // the folder cannot be written: nothing to go by
    }
    const DWORD pid = Holder(path);
    if (pid != 0 && !InThisSession(pid)) {
      ::MessageBoxW(nullptr,
                    L"TorBox STRM đang mở ở một phiên đăng nhập Windows khác. "
                    L"Hãy đóng bên đó trước.",
                    title, MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND);
      return false;
    }
    HWND window = pid != 0 ? WindowOf(pid) : nullptr;
    if (window != nullptr && Answers(window)) {
      if (::IsIconic(window)) {
        ::ShowWindowAsync(window, SW_RESTORE);
      }
      ::SetForegroundWindow(window);
      return false;
    }
    // Starting, closing, or stuck.
    if (window != nullptr) {
      no_window = 0;
      if (++no_answer >= kNoAnswer) {
        if (::MessageBoxW(nullptr,
                          L"TorBox STRM đang mở nhưng không trả lời. "
                          L"Đóng bản đó và mở lại?",
                          title,
                          MB_YESNO | MB_ICONWARNING | MB_SETFOREGROUND) !=
            IDYES) {
          return false;
        }
        End(pid);
        no_answer = 0;
      }
    } else {
      no_answer = 0;
      no_window += kStep;
      if (no_window >= kNoWindow) {
        if (pid == 0 || !End(pid)) {
          ::MessageBoxW(nullptr,
                        L"Một bản TorBox STRM còn chạy ngầm và không đóng được. "
                        L"Hãy khởi động lại máy.",
                        title, MB_OK | MB_ICONWARNING | MB_SETFOREGROUND);
          return false;
        }
        no_window = 0;
      }
    }
    ::Sleep(kStep);
  }
}
