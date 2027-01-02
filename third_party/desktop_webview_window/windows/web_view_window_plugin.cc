//
// Created by yangbin on 2021/11/15.
//
#define _CRT_RAND_S  // rand_s, before anything includes <stdlib.h>

#include "web_view_window_plugin.h"

#include <windows.h>

#include <cstdio>
#include <cstdlib>
#include <map>
#include <optional>
#include <utility>
#include <vector>

#include "include/desktop_webview_window/early_browser.h"
#include "navigation_decider.h"
#include "progress.h"

namespace {

using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;

bool IsWebViewRuntimeAvailable() {
  wil::unique_cotaskmem_string version_info;
  const HRESULT hr =
      GetAvailableCoreWebView2BrowserVersionString(nullptr, &version_info);
  return SUCCEEDED(hr) && version_info != nullptr;
}

const Value* Find(const Map& map, const char* key) {
  const auto found = map.find(Value(key));
  return found == map.end() ? nullptr : &found->second;
}

bool Bool(const Map& map, const char* key, bool fallback) {
  const auto* value = Find(map, key);
  const auto* flag = value ? std::get_if<bool>(value) : nullptr;
  return flag ? *flag : fallback;
}

int64_t Integer(const Map& map, const char* key, int64_t fallback) {
  const auto* value = Find(map, key);
  if (!value) return fallback;
  if (const auto* narrow = std::get_if<int32_t>(value)) return *narrow;
  if (const auto* wide = std::get_if<int64_t>(value)) return *wide;
  return fallback;
}

const std::string* String(const Map& map, const char* key) {
  const auto* value = Find(map, key);
  return value ? std::get_if<std::string>(value) : nullptr;
}

std::shared_ptr<WebviewWindow> NewWindow(int64_t id,
                                         const std::shared_ptr<BrowserLink>& link) {
  return std::make_shared<WebviewWindow>(
      [link](const std::string& method, Map args) {
        link->Emit(method, std::move(args));
      },
      [link](const std::wstring& url) { return !link->decide || link->decide(url); },
      id,
      [link]() {
        if (link->closed) link->closed();
      });
}

// The browser of dww_open_early. Lives on in its own create callback after
// Dart took it over.
struct Early {
  int64_t id = 0;
  std::shared_ptr<BrowserLink> link;
  std::shared_ptr<WebviewWindow> window;
  WebviewWindow::Options options;
  std::string bridge;
  std::string token;
  // Known once WebView2 is there, or cannot be.
  std::optional<WebviewWindow::CreateOutcome> outcome;
  std::string error;
  // Dart asked for it before that.
  WebviewWindow::CreateCallback waiting;
};

std::shared_ptr<Early> early;

std::string WithToken(std::string bridge, const std::string& token) {
  const std::string mark = DWW_BRIDGE_TOKEN;
  if (const auto at = bridge.find(mark); at != std::string::npos) {
    bridge.replace(at, mark.size(), token);
  }
  return bridge;
}

// 32 random hexadecimal digits, like createJavaScriptBridgeToken in Dart.
std::string NewToken() {
  std::string token;
  for (int i = 0; i < 4; ++i) {
    unsigned int value = 0;
    if (rand_s(&value) != 0) return {};
    char text[9];
    sprintf_s(text, "%08x", value);
    token += text;
  }
  return token;
}

// The early browser when it is what Dart asks for and in good order, else
// null and it is closed.
std::shared_ptr<Early> TakeEarly(const WebviewWindow::Options& wanted,
                                 const std::string& wanted_token) {
  const auto found = std::exchange(early, nullptr);
  if (!found) return nullptr;
  const auto& has = found->options;
  const bool same =
      has.parent == wanted.parent &&
      has.user_data_folder == wanted.user_data_folder &&
      has.deny_camera_and_microphone == wanted.deny_camera_and_microphone &&
      (has.first_page.url.empty()
           ? !wanted.first_page.url.empty()
           : has.first_page.url == wanted.first_page.url &&
                 has.first_page.script == wanted.first_page.script &&
                 utf8_to_wide(WithToken(found->bridge, wanted_token)) ==
                     wanted.javascript_bridge);
  const auto& view = found->window->GetWebView();
  if (same && view && !view->LeftFirstSite() &&
      found->outcome.value_or(WebviewWindow::CreateOutcome::kReady) ==
          WebviewWindow::CreateOutcome::kReady) {
    dww::Progress("kept");
    return found;
  }
  dww::Progress("dropped");
  found->window->Close();
  return nullptr;
}

void (*progress_listener)(const char* what) = nullptr;

}  // namespace

namespace dww {

void Progress(const char* what) {
  if (progress_listener != nullptr) progress_listener(what);
}

}  // namespace dww

void dww_on_progress(void (*listener)(const char* what)) {
  progress_listener = listener;
}

int32_t dww_open_early(const DWWEarlyBrowser* browser) {
  if (early || !IsWebViewRuntimeAvailable()) return 0;
  const auto text = [](const char* value) {
    return std::string(value ? value : "");
  };
  auto next = std::make_shared<Early>();
  next->token = NewToken();
  next->bridge = text(browser->bridge);
  if (next->token.empty()) return 0;
  auto& options = next->options;
  options.parent = browser->parent;
  options.top = browser->top;
  options.background = browser->background;
  options.brightness = 0;
  options.user_data_folder = utf8_to_wide(text(browser->user_data_folder));
  options.deny_camera_and_microphone = browser->deny_camera_and_microphone != 0;
  options.javascript_bridge = utf8_to_wide(WithToken(next->bridge, next->token));
  options.first_page = {utf8_to_wide(text(browser->url)),
                        utf8_to_wide(text(browser->document_script)),
                        utf8_to_wide(text(browser->fallback_url))};
  options.open_hidden = options.first_page.url.empty();
  next->id = dww::NextBrowserId();
  next->link = std::make_shared<BrowserLink>();
  next->window = NewWindow(next->id, next->link);
  early = next;
  next->window->CreateAndShow(
      options, [next](WebviewWindow::CreateOutcome outcome, const std::string& error) {
        next->outcome = outcome;
        next->error = error;
        if (auto waiting = std::exchange(next->waiting, nullptr)) {
          waiting(outcome, error);
        }
      });
  if (next->outcome && *next->outcome != WebviewWindow::CreateOutcome::kReady) {
    early = nullptr;
    return 0;
  }
  return 1;
}

void dww_close_early() {
  if (const auto found = std::exchange(early, nullptr)) found->window->Close();
}

void BrowserLink::Emit(const std::string& method, Map args) {
  if (sink_) {
    sink_(method, std::move(args));
  } else {
    kept_.emplace_back(method, std::move(args));
  }
}

void BrowserLink::Listen(Sink sink) {
  sink_ = std::move(sink);
  for (auto& [method, args] : std::exchange(kept_, {})) {
    sink_(method, std::move(args));
  }
}

// static
void WebviewWindowPlugin::RegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar) {
  auto* windows = flutter::PluginRegistrarManager::GetInstance()
                      ->GetRegistrar<flutter::PluginRegistrarWindows>(registrar);
  windows->AddPlugin(std::make_unique<WebviewWindowPlugin>(windows->messenger()));
}

WebviewWindowPlugin::WebviewWindowPlugin(flutter::BinaryMessenger* messenger)
    : channel_(std::make_unique<flutter::MethodChannel<Value>>(
          messenger, "desktop_webview_window",
          &flutter::StandardMethodCodec::GetInstance())),
      windows_() {
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleMethodCall(call, std::move(result));
  });
}

WebviewWindowPlugin::~WebviewWindowPlugin() {
  // The handler is deliberately left registered. A plugin is destroyed while
  // its engine shuts down, and ~FlutterWindowsEngine detaches the messenger
  // from the engine before it runs the registrar's destruction callback, so
  // clearing the handler here dereferences a null engine and crashes the app
  // on exit. An engine that is shutting down dispatches nothing more to it.
  lifetime_.reset();
  // Close the windows before the channel they were emitting on goes away.
  auto windows = std::move(windows_);
  for (const auto& entry : windows) {
    entry.second->Close();
  }
  windows.clear();
}

void WebviewWindowPlugin::Emit(const std::string& method, Map args) {
  channel_->InvokeMethod(method, std::make_unique<Value>(std::move(args)));
}

void WebviewWindowPlugin::Own(int64_t window_id,
                              std::shared_ptr<WebviewWindow> window,
                              const std::shared_ptr<BrowserLink>& link) {
  std::weak_ptr<bool> lifetime = lifetime_;
  link->decide = [lifetime, window_id](const std::wstring& url) {
    return lifetime.expired() ||
           dww::DecideNavigation(window_id, wide_to_utf8(url));
  };
  link->closed = [this, lifetime, window_id]() {
    if (!lifetime.expired()) {
      windows_.erase(window_id);
    }
  };
  windows_.emplace(window_id, std::move(window));
}

void WebviewWindowPlugin::Create(const Map& arguments,
                                 std::unique_ptr<Result> result) {
  if (!IsWebViewRuntimeAvailable()) {
    dww_close_early();
    result->Error("webview_unavailable", "WebView2 runtime is not available");
    return;
  }
  WebviewWindow::Options options;
  options.brightness = static_cast<int>(Integer(arguments, "brightness", -1));
  const auto* title = String(arguments, "title");
  options.title = utf8_to_wide(title ? *title : std::string());
  options.width = static_cast<int>(Integer(arguments, "windowWidth", 1280));
  options.height = static_cast<int>(Integer(arguments, "windowHeight", 720));
  options.x = static_cast<int>(Integer(arguments, "windowPosX", 0));
  options.y = static_cast<int>(Integer(arguments, "windowPosY", 0));
  options.use_position = Bool(arguments, "useWindowPositionAndSize", false);
  options.open_maximized = Bool(arguments, "openMaximized", false);
  options.open_hidden = Bool(arguments, "openHidden", false);
  options.title_bar =
      static_cast<uint32_t>(Integer(arguments, "titleBar", 0xF));
  options.deny_camera_and_microphone =
      Bool(arguments, "denyCameraAndMicrophone", false);
  const auto* user_data_folder = String(arguments, "userDataFolderWindows");
  options.user_data_folder = utf8_to_wide(
      user_data_folder ? *user_data_folder : std::string("webview_window_WebView2"));
  const auto* bridge = String(arguments, "javaScriptBridge");
  options.javascript_bridge = utf8_to_wide(bridge ? *bridge : std::string());
  if (const auto* composer_arguments = String(arguments, "composerArguments")) {
    options.composer_arguments = *composer_arguments;
  }
  options.parent =
      reinterpret_cast<HWND>(Integer(arguments, "parentWindow", 0));
  options.top = static_cast<int>(Integer(arguments, "parentTop", 0));
  if (const auto background = Integer(arguments, "background", -1);
      background >= 0) {
    // 0xRRGGBB to 0xBBGGRR
    options.background = RGB(background >> 16 & 255, background >> 8 & 255,
                             background & 255);
  }
  const auto wide = [&arguments](const char* key) {
    const auto* text = String(arguments, key);
    return text ? utf8_to_wide(*text) : std::wstring();
  };
  options.first_page = {wide("url"), wide("documentScript"), wide("fallbackUrl")};

  std::shared_ptr<Result> pending_result(std::move(result));
  const auto reply = [pending_result](
                         int64_t window_id,
                         const std::weak_ptr<WebviewWindow>& weak_window,
                         const std::string& token,
                         WebviewWindow::CreateOutcome outcome,
                         const std::string& error) {
    switch (outcome) {
      case WebviewWindow::CreateOutcome::kFailed:
        pending_result->Error("create_failed", error);
        return;
      case WebviewWindow::CreateOutcome::kClosed:
        // Closed before WebView2 was ready, possibly from a composer.
        pending_result->Success(Value(Map{
            {Value("id"), Value(window_id)},
            {Value("windowHandle"), Value(int64_t{0})},
            {Value("closed"), Value(true)},
        }));
        return;
      case WebviewWindow::CreateOutcome::kReady: {
        auto window = weak_window.lock();
        const auto handle =
            window ? reinterpret_cast<int64_t>(window->GetHwnd()) : 0;
        Map answer{
            {Value("id"), Value(window_id)},
            {Value("windowHandle"), Value(handle)},
        };
        // The early browser's bridge has a token of its own.
        if (!token.empty()) answer[Value("bridgeToken")] = Value(token);
        pending_result->Success(Value(std::move(answer)));
        return;
      }
    }
  };

  const auto* own_token = String(arguments, "bridgeToken");
  if (auto found = TakeEarly(options, own_token ? *own_token : std::string())) {
    Own(found->id, found->window, found->link);
    waiting_.emplace(found->id, found->link);
    if (found->options.first_page.url.empty()) {
      found->token.clear();  // the page gets Dart's own bridge
      found->window->Begin(options);
    }
    const auto answer = [reply, id = found->id, window = std::weak_ptr<WebviewWindow>(found->window),
                         token = found->token](WebviewWindow::CreateOutcome outcome,
                                               const std::string& error) {
      reply(id, window, token, outcome, error);
    };
    if (found->outcome) {
      answer(*found->outcome, found->error);
    } else {
      found->waiting = answer;
    }
    return;
  }

  const auto window_id = dww::NextBrowserId();
  auto link = std::make_shared<BrowserLink>();
  auto window = NewWindow(window_id, link);
  // Store ownership first: window creation can fail synchronously or pump
  // native messages, including an early close.
  Own(window_id, window, link);
  if (options.first_page.url.empty()) {
    std::weak_ptr<bool> lifetime = lifetime_;
    link->Listen([this, lifetime](const std::string& method, Map args) {
      if (!lifetime.expired()) Emit(method, std::move(args));
    });
  } else {
    waiting_.emplace(window_id, link);
  }
  std::weak_ptr<WebviewWindow> weak_window = window;
  window->CreateAndShow(
      options, [window_id, reply, weak_window](
                   WebviewWindow::CreateOutcome outcome, const std::string& error) {
        reply(window_id, weak_window, std::string(), outcome, error);
      });
}

void WebviewWindowPlugin::HandleMethodCall(
    const flutter::MethodCall<Value>& method_call,
    std::unique_ptr<Result> result) {
  const auto& method = method_call.method_name();
  static const Map kEmpty;
  const auto* map = std::get_if<Map>(method_call.arguments());
  const Map& arguments = map ? *map : kEmpty;

  if (method == "create") {
    Create(arguments, std::move(result));
    return;
  }
  if (method == "isWebviewAvailable") {
    result->Success(Value(IsWebViewRuntimeAvailable()));
    return;
  }
  if (method == "clearAll") {
    // Closing erases map entries; iterate a snapshot.
    std::vector<std::shared_ptr<WebviewWindow>> local;
    for (const auto& entry : windows_) local.push_back(entry.second);
    for (const auto& window : local) window->Close();
    result->Success();
    return;
  }

  const int64_t window_id = Integer(arguments, "viewId", -1);
  const auto found = windows_.find(window_id);
  if (method == "listen") {
    if (const auto link = waiting_.find(window_id); link != waiting_.end()) {
      const auto owned = link->second;
      waiting_.erase(link);
      std::weak_ptr<bool> lifetime = lifetime_;
      owned->Listen([this, lifetime](const std::string& event, Map args) {
        if (!lifetime.expired()) Emit(event, std::move(args));
      });
    }
    result->Success();
    return;
  }
  if (method == "close") {
    // Closing an already closed window is harmless, as on other platforms.
    if (found != windows_.end()) {
      auto window = found->second;
      window->Close();
    }
    result->Success();
    return;
  }
  if (found == windows_.end()) {
    result->Error("browser_closed",
                  "No open browser with id " + std::to_string(window_id));
    return;
  }
  auto window = found->second;
  if (method == "setBrightness") {
    window->SetBrightness(static_cast<int>(Integer(arguments, "brightness", -1)));
    result->Success();
    return;
  }
  const auto& web_view = window->GetWebView();
  if (web_view && method == "setUrlRequestEnabled") {
    web_view->SetUrlRequestEnabled(Bool(arguments, "enabled", false));
    result->Success();
    return;
  }
  if (!web_view) {
    result->Error("browser_not_ready", "The browser view is not ready.");
    return;
  }
  if (method == "launch") {
    const auto* url = String(arguments, "url");
    if (!url) {
      result->Error("invalid_argument", "url is required");
      return;
    }
    web_view->setTriggerOnUrlRequestedEvent(
        Bool(arguments, "triggerOnUrlRequestEvent", true));
    web_view->Navigate(utf8_to_wide(*url));
    result->Success();
  } else if (method == "addScriptToExecuteOnDocumentCreated") {
    const auto* script = String(arguments, "javaScript");
    if (!script) {
      result->Error("invalid_argument", "javaScript is required");
      return;
    }
    web_view->AddScriptToExecuteOnDocumentCreated(utf8_to_wide(*script));
    result->Success();
  } else if (method == "setApplicationNameForUserAgent") {
    const auto* name = String(arguments, "applicationName");
    if (!name) {
      result->Error("invalid_argument", "applicationName is required");
      return;
    }
    web_view->SetApplicationNameForUserAgent(utf8_to_wide(*name));
    result->Success();
  } else if (method == "back") {
    web_view->GoBack();
    result->Success();
  } else if (method == "forward") {
    web_view->GoForward();
    result->Success();
  } else if (method == "reload") {
    web_view->Reload();
    result->Success();
  } else if (method == "stop") {
    web_view->Stop();
    result->Success();
  } else if (method == "getAllCookies") {
    web_view->GetAllCookies(std::move(result));
  } else if (method == "evaluateJavaScript") {
    const auto* script = String(arguments, "javaScriptString");
    if (!script) {
      result->Error("invalid_argument", "javaScriptString is required");
      return;
    }
    web_view->ExecuteJavaScript(utf8_to_wide(*script), std::move(result));
  } else if (method == "postJavaScriptMessage") {
    // Page scripts can read web messages from chrome.webview, so a message
    // with a target origin is dispatched by script and checked by the bridge.
    if (Bool(arguments, "targeted", false)) {
      const auto* script = String(arguments, "script");
      if (!script) {
        result->Error("invalid_argument", "script is required");
        return;
      }
      web_view->ExecuteJavaScript(utf8_to_wide(*script), std::move(result));
      return;
    }
    const auto* message = String(arguments, "message");
    if (!message) {
      result->Error("invalid_argument", "message is required");
      return;
    }
    web_view->PostJavaScriptMessage(utf8_to_wide(*message), std::move(result));
  } else if (method == "openDevToolsWindow") {
    web_view->openDevToolsWindow();
    result->Success();
  } else {
    result->NotImplemented();
  }
}
