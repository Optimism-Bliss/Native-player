#include "start_up.h"

#include <desktop_webview_window/early_browser.h>

#include <mutex>
#include <string>

#include "cover_window.h"

namespace {

constexpr COLORREF kPage = RGB(0x0A, 0x0A, 0x0C);  // --bg of the page

std::mutex g_lock;
std::string g_marks;

ULONGLONG Ticks(const FILETIME& t) {
  return ULARGE_INTEGER{{t.dwLowDateTime, t.dwHighDateTime}}.QuadPart;
}

std::wstring Folder() {
  wchar_t local[MAX_PATH] = L"";
  const DWORD n = ::GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH);
  return n == 0 || n >= MAX_PATH ? L"" : std::wstring(local) + L"\\TorBoxSTRM";
}

// What to open, written by tbs_remember_page: the fields below, each ending with
// a zero byte. One left by another version of the app is as good: Dart only
// takes over a page opened just as it would open it now.
std::wstring NotePath() { return Folder() + L"\\first-page"; }

constexpr char kForm[] = "1";  // of the note itself

struct Note {
  enum { kFormOfIt, kProfile, kUrl, kFallback, kBridge, kScript, kCount };
  std::string field[kCount];
};

std::string Read(const std::wstring& path) {
  std::string text;
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return text;
  }
  LARGE_INTEGER size{};
  if (::GetFileSizeEx(file, &size) && size.QuadPart < 1024 * 1024) {
    text.resize(static_cast<size_t>(size.QuadPart));
    DWORD got = 0;
    if (!::ReadFile(file, text.data(), static_cast<DWORD>(text.size()), &got,
                    nullptr) ||
        got != text.size()) {
      text.clear();
    }
  }
  ::CloseHandle(file);
  return text;
}

bool Parse(const std::string& text, Note* note) {
  size_t at = 0;
  for (std::string& field : note->field) {
    const size_t end = text.find('\0', at);
    if (end == std::string::npos) {
      return false;
    }
    field = text.substr(at, end - at);
    at = end + 1;
  }
  return at == text.size() && note->field[Note::kFormOfIt] == kForm &&
         !note->field[Note::kProfile].empty() && !note->field[Note::kUrl].empty();
}

// Of a library the pages it runs from, of another file what the cache holds.
void Fetch(const std::wstring& path, bool library) {
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_READ,
                              FILE_SHARE_READ | FILE_SHARE_DELETE, nullptr,
                              OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }
  if (library) {
    HANDLE map = ::CreateFileMappingW(file, nullptr, PAGE_READONLY | SEC_IMAGE,
                                      0, 0, nullptr);
    void* view = map != nullptr
                     ? ::MapViewOfFile(map, FILE_MAP_READ, 0, 0, 0)
                     : nullptr;
    if (view != nullptr) {
      const auto* dos = static_cast<const IMAGE_DOS_HEADER*>(view);
      const auto* nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(
          static_cast<const char*>(view) + dos->e_lfanew);
      WIN32_MEMORY_RANGE_ENTRY all = {view, nt->OptionalHeader.SizeOfImage};
      ::PrefetchVirtualMemory(::GetCurrentProcess(), 1, &all, 0);
      ::UnmapViewOfFile(view);
    }
    if (map != nullptr) {
      ::CloseHandle(map);
    }
  } else {
    std::string piece(1024 * 1024, '\0');
    DWORD got = 0;
    while (::ReadFile(file, piece.data(), static_cast<DWORD>(piece.size()),
                      &got, nullptr) &&
           got != 0) {
    }
  }
  ::CloseHandle(file);
}

DWORD WINAPI FetchAll(void*) {
  wchar_t exe[MAX_PATH] = L"";
  ::GetModuleFileNameW(nullptr, exe, MAX_PATH);
  std::wstring folder = exe;
  folder.resize(folder.find_last_of(L'\\') + 1);
  Fetch(folder + L"flutter_windows.dll", true);
  Fetch(folder + L"data\\app.so", false);
  Fetch(folder + L"data\\icudtl.dat", false);
  Mark("read");
  return 0;
}

}  // namespace

HANDLE ReadAhead() {
  return ::CreateThread(nullptr, 0, FetchAll, nullptr, 0, nullptr);
}

void Mark(const char* step) {
  FILETIME made, a, b, c, now;
  ::GetProcessTimes(::GetCurrentProcess(), &made, &a, &b, &c);
  ::GetSystemTimePreciseAsFileTime(&now);
  const ULONGLONG ms = (Ticks(now) - Ticks(made)) / 10000;
  const std::string name = std::string(step) + "=";
  std::lock_guard<std::mutex> hold(g_lock);
  if (g_marks.compare(0, name.size(), name) == 0 ||
      g_marks.find(" " + name) != std::string::npos) {
    return;
  }
  g_marks += (g_marks.empty() ? "" : " ") + name + std::to_string(ms);
}

bool HasPage() {
  const DWORD a = ::GetFileAttributesW((Folder() + L"\\WebWindow").c_str());
  return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY);
}

bool OpenPage(HWND window, int top) {
  const std::wstring path = NotePath();
  Note note;
  const bool good = Parse(Read(path), &note);
  // Written again once the page is there.
  ::DeleteFileW(path.c_str());
  if (!good) {
    return false;
  }
  const DWWEarlyBrowser browser = {window,
                                   top,
                                   kPage,
                                   note.field[Note::kProfile].c_str(),
                                   1,
                                   note.field[Note::kBridge].c_str(),
                                   note.field[Note::kUrl].c_str(),
                                   note.field[Note::kScript].c_str(),
                                   note.field[Note::kFallback].c_str()};
  Mark("t-note");
  const bool opened = dww_open_early(&browser) != 0;
  Mark("t-open");
  return opened;
}

// For Dart (lib/util/start_up.dart), through the executable's export table.
extern "C" {

__declspec(dllexport) void tbs_mark(const char* step) { Mark(step); }

// The steps so far, "window=31 …", and how many bytes that takes.
__declspec(dllexport) int tbs_marks(char* out, int size) {
  std::lock_guard<std::mutex> hold(g_lock);
  const int length = static_cast<int>(g_marks.size());
  if (out != nullptr && size > length) {
    memcpy(out, g_marks.c_str(), g_marks.size() + 1);
  }
  return length;
}

// The page is there: the next start opens it at once. A null |url| forgets.
__declspec(dllexport) void tbs_remember_page(const char* profile,
                                             const char* url,
                                             const char* fallback,
                                             const char* bridge,
                                             const char* script) {
  const std::wstring path = NotePath();
  if (url == nullptr) {
    ::DeleteFileW(path.c_str());
    return;
  }
  std::string text;
  for (const char* field :
       {kForm, profile, url, fallback, bridge, script}) {
    text.append(field).push_back('\0');
  }
  if (text == Read(path)) {
    return;
  }
  // Whole or not at all: a half written one is refused by Parse.
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return;
  }
  DWORD written = 0;
  ::WriteFile(file, text.data(), static_cast<DWORD>(text.size()), &written,
              nullptr);
  ::CloseHandle(file);
}

// Dart opens no page of its own (another server, no server, the embedded web
// view): the one opened early goes away.
__declspec(dllexport) void tbs_drop_page() {
  dww_close_early();
  HideCover();
}

}  // extern "C"
