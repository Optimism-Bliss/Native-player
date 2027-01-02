import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_all/webview_all.dart' show WebViewJavaScriptCall, WebViewJavaScriptWorld;
import 'package:webview_all_windows/webview_all_windows.dart' show WindowsWebViewController;

import '../bridge.dart';
import '../player/player_settings.dart';
import '../settings.dart' show appEntry;
import '../util/log.dart';
import '../util/start_up.dart';
import '../util/tv_mode.dart';
import '../util/win_windows.dart';

/// Microsoft's WebView2 runtime is not on this PC.
class WebViewMissing implements Exception {
  const WebViewMissing();

  static const message =
      'Máy chưa có Microsoft Edge WebView2 Runtime. Tải tại https://go.microsoft.com/fwlink/p/?LinkId=2124703 rồi mở lại app.';

  @override
  String toString() => message;
}

/// Windows: the web UI in its own native WebView2 window instead of inside the
/// Flutter window. The embedded WebView draws through Windows Graphics
/// Capture, which shows nothing on some PCs (page loads, window stays dark);
/// a native window has no such step. Playback still opens in the app's player.
///
/// The page talks to the app exactly as in the embedded WebView: a script
/// added at document creation provides `window.TorBoxStrmApp` and
/// `window.webviewAll.callHandler`, carried over `window.desktopWebview`.
class WebWindow {
  WebWindow({required this.server, required this.onCall});

  final Uri server;

  /// Same handler as the embedded WebView's bridge.
  final FutureOr<Object?> Function(WebViewJavaScriptCall call) onCall;

  /// Navigations to other sites (opened in the system browser instead).
  void Function(Uri uri)? onExternal;

  /// The page could not be loaded; the window shows the browser's own error page, address included.
  void Function(String message)? onLoadError;

  /// A page is there (again).
  void Function()? onLoaded;

  final ValueNotifier<bool> isOpen = ValueNotifier(false);
  Webview? _w;

  String get origin => server.origin;

  static const _prefKey = 'web_window';

  /// Separate window by default on Windows; `TORBOXSTRM_WEB_WINDOW=1` tries it elsewhere.
  static Future<bool> enabled() async {
    if (Platform.environment['TORBOXSTRM_WEB_WINDOW'] == '1') return true;
    if (!Platform.isWindows) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefKey) ?? true;
  }

  static Future<void> setEnabled(bool on) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefKey, on);
  }

  /// No server is known yet: the browser starts while the viewer is asked for one. The very first time that takes seconds.
  static Future<void> warmUp() async {
    if (Platform.isWindows && await enabled() && !_opened) StartUp.warmUp(_profile);
  }

  /// A window was asked for in this run.
  static bool _opened = false;

  static String get _profile {
    if (Platform.isWindows) return '${Platform.environment['LOCALAPPDATA']}\\TorBoxSTRM\\WebWindow';
    return '${Platform.environment['HOME']}/.local/share/torbox-strm/web-window';
  }

  String _shim() =>
      '''
(() => {
  if (location.origin !== ${jsonEncode(origin)} || window.webviewAll) return;
  const dw = window.desktopWebview;
  if (!dw) return;
  let seq = 0;
  const waiting = new Map();
  dw.addEventListener('torboxReply', (r) => {
    const done = r && waiting.get(r.id);
    if (done) { waiting.delete(r.id); done(r.result); }
  });
  dw.addEventListener('torboxEvent', (e) => {
    if (window.TorBoxStrmBridge) window.TorBoxStrmBridge.event(e);
  });
  Object.defineProperty(window, 'TorBoxStrmApp', {value: Object.freeze({v: $bridgeVersion, platform: ${jsonEncode(Platform.operatingSystem)}, dl: 1, files: 1, mv: ${Platform.isWindows ? (PlayerSettings.multiView ? 2 : 1) : 0}, screen: ${screenJs()}})});
  Object.defineProperty(window, 'webviewAll', {value: Object.freeze({
    callHandler(name, msg) {
      const id = ++seq;
      return new Promise((resolve) => {
        waiting.set(id, resolve);
        dw.postMessage('torboxCall', {id, name: String(name), msg});
        setTimeout(() => { if (waiting.delete(id)) resolve({ok: false, error: 'App không phản hồi'}); }, 15000);
      });
    },
  })});
})();
''';

  /// The window (Windows), 0 when there is none.
  int get handle => _w?.nativeWindowHandle ?? 0;

  /// The mark that [appEntry] leaves lasts over a year, so the page is asked for directly: one round trip less, or none
  /// when the browser still has it. A server that wants the mark and does not find it answers 404, and then [appEntry] is
  /// opened. [renewMark] keeps the mark.
  String get _page => server.replace(path: server.path.isEmpty ? '/' : server.path).toString();

  bool _marked = false;

  /// Once per start, when there is time: asks for the mark again, in the background.
  void renewMark() {
    if (_marked || !Platform.isWindows) return;
    _marked = true;
    Timer(const Duration(seconds: 5), () async {
      try {
        await _w?.evaluateJavaScript('void fetch(${jsonEncode(appEntry(server, '/health').toString())}, {redirect: "manual"}).catch(() => {})');
      } catch (e) {
        appLog('web window: mark: $e');
      }
    });
  }

  /// The next start of the app opens the page by itself, as it would be opened now ([_shim] holds settings).
  void remember() {
    if (_w == null || _forgotten || WebWindowNative.appWindow == 0) return;
    StartUp.rememberPage(
      profile: _profile,
      url: _page,
      fallback: appEntry(server).toString(),
      bridge: WebviewWindow.earlyBridge,
      script: _shim(),
    );
  }

  bool _forgotten = false;

  /// Another server, or no window of its own from now on: the next start opens nothing by itself.
  void forget() {
    _forgotten = true;
    StartUp.forgetPage();
  }

  Future<void> open() async {
    final w = _w;
    if (w != null) {
      await w.launch(appEntry(server).toString());
      return;
    }
    _opened = true;
    final entry = appEntry(server).toString();
    final Webview created;
    try {
      created = await WebviewWindow.create(
        configuration: CreateConfiguration(
          windowWidth: 1280,
          windowHeight: 800,
          title: 'TorBox STRM',
          openMaximized: true,
          brightness: Brightness.dark,
          windows: WindowsWebviewOptions(
            userDataFolder: _profile,
            denyCameraAndMicrophone: true,
            parentWindow: WebWindowNative.appWindow,
            parentTop: WebWindowNative.captionPixels,
            background: 0x0A0A0C, // --bg of the page
            url: _page,
            fallbackUrl: entry,
            documentScript: _shim(),
          ),
        ),
      );
    } on PlatformException catch (e) {
      if (e.code != 'webview_unavailable') rethrow;
      throw const WebViewMissing();
    }
    _w = created;
    isOpen.value = true;
    created.addJavaScriptMessageHandler('torboxCall', _onMessage);
    // a failure is reported before the end of the loading it belongs to
    var loading = false, failed = false;
    created.navigationState.addListener(() {
      final now = created.navigationState.value.isLoading;
      if (now == loading) return;
      loading = now;
      if (loading) {
        failed = false;
      } else if (!failed) {
        onLoaded?.call();
      }
    });
    created.onLoadError.listen((e) {
      failed = true;
      appLog('web window load error ${e.kind.name}: ${e.description}');
      onLoadError?.call(switch (e.kind) {
        WebviewLoadErrorKind.hostLookup => 'Không tìm thấy máy chủ. Kiểm tra mạng (hoặc DNS).',
        WebviewLoadErrorKind.connection => 'Không kết nối được máy chủ. Kiểm tra mạng.',
        WebviewLoadErrorKind.timeout => 'Máy chủ không trả lời.',
        WebviewLoadErrorKind.certificate => 'Chứng chỉ bảo mật của máy chủ không hợp lệ hoặc đã hết hạn.',
        WebviewLoadErrorKind.other => 'Lỗi tải trang.',
      });
    });
    unawaited(
      created.onClose.then((_) {
        appLog('web window closed');
        if (identical(_w, created)) {
          _w = null;
          isOpen.value = false;
        }
      }),
    );
    await created.setOnUrlRequestCallback(_allow);
    if (Platform.isWindows) {
      await created.listen();
      remember();
      return;
    }
    await created.addScriptToExecuteOnDocumentCreated(_shim());
    appLog('web window: load');
    await created.launch(entry);
  }

  bool _allow(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    if ((scheme == 'http' || scheme == 'https') && uri.origin == origin) return true;
    if (scheme == 'about' || scheme == 'blob' || scheme == 'data') return true;
    if (scheme == 'http' || scheme == 'https') onExternal?.call(uri);
    return false;
  }

  Future<void> _onMessage(JavaScriptMessage m) async {
    final w = _w;
    final data = m.data;
    if (w == null || data is! Map || m.origin != origin) {
      appLog('web window: refused a message from ${m.origin}');
      return;
    }
    final id = data['id'];
    Object? result;
    try {
      result = await onCall(
        WebViewJavaScriptCall(
          arguments: [data['msg']],
          world: WebViewJavaScriptWorld.page,
          cancelled: Completer<void>().future,
          sourceUrl: m.url?.toString() ?? '$origin/',
          sourceOrigin: m.origin,
          isMainFrame: true,
        ),
      );
    } catch (e) {
      result = {'ok': false, 'error': '$e'};
    }
    try {
      await w.postMessage('torboxReply', {'id': id, 'result': result}, targetOrigin: origin);
    } catch (e) {
      appLog('web window reply: $e');
    }
  }

  /// App → page (`window.TorBoxStrmBridge.event`).
  Future<void> send(Map<String, Object?> event) async {
    try {
      await _w?.postMessage('torboxEvent', event, targetOrigin: origin);
    } catch (e) {
      debugPrint('web window event failed: $e');
    }
  }

  Future<void> reload() async => _w?.reload();
  Future<void> back() async => _w?.back();
  Future<void> home() async => _w?.launch(appEntry(server).toString());

  /// A page of the server, e.g. `logout`.
  Future<void> go(String path) async => _w?.launch(server.resolve(path).toString());

  Future<void> close() async {
    final w = _w;
    _w = null;
    isOpen.value = false;
    await w?.close();
  }
}

/// The web UI inside the Flutter window ([WebWindow.enabled] is off): WebView2 keeps its profile in a folder we own (not
/// next to the exe, which may be read-only), and a missing runtime is reported instead of a blank page.
Future<void> prepareWindowsWebView() async {
  try {
    final version = await WindowsWebViewController.getWebViewVersion();
    appLog('WebView2 runtime: ${version ?? 'missing'}');
    if (version == null || version.isEmpty) {
      webViewProblem = WebViewMissing.message;
      return;
    }
    final data = '${Platform.environment['LOCALAPPDATA']}\\TorBoxSTRM\\WebView2';
    await WindowsWebViewController.ensureEnvironment(userDataPath: data);
  } catch (e, st) {
    appLog('WebView2 setup failed: $e\n$st');
    webViewProblem = 'Không khởi tạo được WebView2: $e';
  }
}
