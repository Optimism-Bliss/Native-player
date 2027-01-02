import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_all/webview_all.dart';
import 'package:webview_all_android/webview_all_android.dart';

import '../bridge.dart';
import '../news/episode_news.dart';
import '../settings.dart';
import '../util/links.dart';
import '../util/log.dart';
import '../util/start_marks.dart';
import '../util/tv_mode.dart';

/// The screen that shows an [EmbeddedPage]: what the page asks of the app and what happens to it goes there.
abstract interface class PageHost {
  Object? onBridgeCall(WebViewJavaScriptCall call);
  NavigationDecision onNavigation(NavigationRequest request);
  void onPageStarted();
  void onPageFinished(Uri url);
  void onPageError(String message);

  /// The system ended the process that shows the page, mostly to get memory back while the app is in the background, and
  /// the web view went with it. [at]: the path the page was at.
  void onPageGone(String at);
}

/// The web UI in a web view of the app's own window (phones, tablets, Linux, Windows without a web window): how the web
/// view is set up, and its first load.
///
/// On phones main() begins it ([begin]) before Flutter draws anything: most of what follows is waiting for the network,
/// which goes on while the app gets ready. The screen takes it over with [attach]; what the page asks for earlier waits.
class EmbeddedPage {
  EmbeddedPage(this.server);

  final Uri server;
  late final String origin = server.origin;

  // Linux (WebKitGTK) keeps cookies only in a named profile; without one the
  // web login is lost on every restart. Android and WebView2 persist by default.
  late final WebViewController web = WebViewController.fromPlatformCreationParams(
    PlatformWebViewControllerCreationParams(profileName: Platform.isLinux ? 'torbox-strm' : null),
  );

  /// Android 10+, off until tried on real devices: the page is drawn straight into the app's window instead of into a
  /// picture that Flutter puts on the screen. On the emulator a page scrolls with three times the pictures for two thirds
  /// of the work; what Flutter draws over the page costs more, and behind a film the page counts as hidden, so that its
  /// timers run late.
  static bool direct = false;

  static const _directKey = 'page_direct';

  static Future<void> loadDirect() async {
    if (!Platform.isAndroid) return;
    direct = (await SharedPreferences.getInstance()).getBool(_directKey) ?? false;
  }

  /// From the next start.
  static Future<void> setDirect(bool on) async => (await SharedPreferences.getInstance()).setBool(_directKey, on);

  /// The page on the screen.
  Widget view() {
    final platform = web.platform;
    return platform is AndroidWebViewController && direct
        ? WebViewWidget.fromPlatformCreationParams(
            key: ObjectKey(this),
            params: AndroidWebViewWidgetCreationParams(controller: platform, displayWithHybridComposition: true),
          )
        : WebViewWidget(key: ObjectKey(this), controller: web);
  }

  /// How much of the page is there, in percent.
  int progress = 0;

  /// The same for the line at the top, once the page takes its time. One that is on the device already is there before
  /// that, and every step of the line would be one more picture to draw while it comes up.
  final ValueNotifier<int?> line = ValueNotifier(null);
  Timer? _slow;

  void _onProgress(int percent) {
    progress = percent;
    if (percent >= 100) {
      _slow?.cancel();
      _slow = null;
      line.value = null;
    } else if (line.value != null) {
      line.value = percent;
    } else {
      _slow ??= Timer(const Duration(milliseconds: 600), () => line.value = progress);
    }
  }

  /// The page was there once.
  bool loaded = false;

  static EmbeddedPage? _begun;
  static final Completer<void> _opened = Completer(), _settled = Completer();

  /// Opens the page before there is a screen for it. [next]: see [go].
  static void begin(Uri server, {String? next}) {
    final page = _begun = EmbeddedPage(server);
    opened = _opened.future.timeout(const Duration(seconds: 1), onTimeout: () {});
    settled = _settled.future.timeout(const Duration(seconds: 8), onTimeout: () {});
    unawaited(page.start(next));
  }

  /// What [begin] began is on its way to the network. Flutter's first frames take the main thread for a good part of a
  /// second on a slow device; asked for before them, the page loads meanwhile.
  static Future<void> opened = Future.value();

  /// It is there, or will not come soon: what could wait for it goes on.
  static Future<void> settled = Future.value();

  /// The page of [server], begun already or not.
  static EmbeddedPage take(Uri server) {
    final page = _begun;
    _begun = null;
    return page != null && page.server == server ? page : EmbeddedPage(server);
  }

  final Completer<PageHost> _attached = Completer();
  PageHost? _host;
  String? _error;

  void attach(PageHost host) {
    _host = host;
    if (!_attached.isCompleted) _attached.complete(host);
    final error = _error;
    if (error != null) host.onPageError(error);
  }

  /// The screen is gone.
  void detach(PageHost host) {
    if (_host == host) _host = null;
  }

  Future<void>? _started;

  /// Sets the web view up and opens the page, once.
  Future<void> start([String? next]) => _started ??= _start(next);

  /// Each step is independent: one unsupported call on a platform must not stop the page from loading (that left
  /// Windows on a blank screen). They are asked for together; the platform takes them in this order.
  Future<void> _start(String? next) async {
    Future<void> step(String name, Future<void> Function() run) async {
      try {
        await run();
      } catch (e, st) {
        appLog('webview $name failed: $e\n$st');
      }
    }

    final platform = web.platform;
    await Future.wait([
      step('javascript', () => web.setJavaScriptMode(JavaScriptMode.unrestricted)),
      step('background', () => web.setBackgroundColor(const Color(0xFF0B0D12))),
      step('media', () => web.setMediaPlaybackRequiresUserGesture(false)),
      // Android WebView defaults differ from Chrome: the plugin turns the
      // viewport meta tag off (useWideViewPort=false + overview mode, so a page
      // wider than the screen is zoomed out and gains empty margins) and the
      // WebView multiplies all text by the system font scale. Make it lay the
      // page out like the mobile browser does.
      if (platform is AndroidWebViewController) ...[
        step('viewport', () => platform.setUseWideViewPort(true)),
        step('text zoom', () => platform.setTextZoom(100)),
      ],
      // Handlers and user scripts must be registered before the first load.
      step('bridge', _addBridge),
      // which text field has focus, so a paired phone can type into it (tv_input.dart)
      if (isTvDevice) step('tv input', () => web.tryAddUserScript(const WebViewUserScript(source: _tvFieldScript))),
      step(
        'script',
        () => web.tryAddUserScript(
          WebViewUserScript(
            source:
                'window.TorBoxStrmApp=Object.freeze({v:$bridgeVersion,platform:${jsonEncode(_platform)},tv:$isTvDevice,dl:${isTvDevice ? 0 : 1},files:${isTvDevice ? 0 : 1},screen:${screenJs()}});',
          ),
        ),
      ),
      step('navigation', _watchNavigation),
      step('process', _watchProcess),
      if (Platform.isAndroid || Platform.isIOS) step('first page', _askKnown),
    ]);
    StartMarks.add('gọi trang');
    try {
      await go(next);
      if (!_opened.isCompleted) _opened.complete();
    } catch (e, st) {
      if (!_opened.isCompleted) _opened.complete();
      appLog('webview load failed: $e\n$st');
      _fail(
        '$e'.contains('in use by another process')
            ? 'App đang mở ở một cửa sổ khác (hoặc chưa tắt hẳn). Đóng cửa sổ đó rồi mở lại.'
            : 'Không mở được trang: $e',
      );
    }
  }

  static String get _platform => Platform.isAndroid
      ? 'android'
      : Platform.isWindows
      ? 'windows'
      : Platform.isLinux
      ? 'linux'
      : defaultTargetPlatform.name;

  Future<void> _addBridge() async {
    final ok = await web.addJavaScriptHandler(
      bridgeHandlerName,
      onCall: _onCall,
      accessPolicy: WebViewJavaScriptAccessPolicy.origins({origin}),
    );
    if (ok) return;
    // WebView2 (Windows) cannot enforce an origin policy natively, so the
    // handler is refused. Register it without one; onBridgeCall checks the
    // caller itself (origin from the URL WebView2 reports for the page).
    appLog('bridge: origin policy unsupported here, checking callers in the app');
    final fallback = await web.addJavaScriptHandler(
      bridgeHandlerName,
      onCall: _onCall,
      accessPolicy: const WebViewJavaScriptAccessPolicy.unrestricted(),
    );
    if (!fallback) appLog('bridge handler could not be registered');
  }

  FutureOr<Object?> _onCall(WebViewJavaScriptCall call) {
    final host = _host;
    return host == null ? _attached.future.then((h) => h.onBridgeCall(call)) : host.onBridgeCall(call);
  }

  Future<void> _watchNavigation() => web.setNavigationDelegate(
    NavigationDelegate(
      onNavigationRequest: (request) {
        final host = _host;
        return host == null ? _attached.future.then((h) => h.onNavigation(request)) : host.onNavigation(request);
      },
      onProgress: _onProgress,
      onUrlChange: (change) {
        final url = change.url;
        if (url != null && _ours(url)) _at = url.substring(origin.length);
      },
      onPageStarted: (url) {
        StartMarks.add('trang bắt đầu');
        appLog('page started ${_path(url)}');
        _error = null;
        _host?.onPageStarted();
      },
      onPageFinished: (url) {
        StartMarks.add('trang xong');
        appLog('page finished ${_path(url)}');
        loaded = true;
        if (!_settled.isCompleted) _settled.complete();
        final uri = Uri.tryParse(url);
        if (uri == null) return;
        if (_ours(url)) _known = true; // `/app` has been passed
        _host?.onPageFinished(uri);
      },
      onWebResourceError: (e) {
        if (e.isForMainFrame == false) return;
        appLog('page error ${e.errorCode}: ${e.description}');
        _fail(e.description.isEmpty ? 'Lỗi tải trang (${e.errorCode})' : ServerStore.redact(e.description));
      },
    ),
  );

  /// Where on the server the page is now.
  String _at = '/';

  Future<void> _watchProcess() => web.platform.setOnProcessFailed((failure) {
    appLog('page: its process is gone (${failure.didCrash == true ? 'crash' : 'ended by the system'})');
    return switch (failure.recovery) {
      WebViewProcessRecovery.recreate => _host?.onPageGone(_at),
      WebViewProcessRecovery.reload => web.reload(),
      WebViewProcessRecovery.none => null,
    };
  });

  bool _ours(String url) => url.startsWith('$origin/');

  /// For the log: where on the server, never which server.
  String _path(String url) => _ours(url) ? url.substring(origin.length) : '(ngoài máy chủ)';

  void _fail(String message) {
    if (!_settled.isCompleted) _settled.complete();
    _error = message;
    _host?.onPageError(message);
  }

  /// The server knows this web view as the app (its cookie): the page can be opened without going through `/app` first,
  /// which is a round trip to the server and a second navigation.
  bool _known = false;

  /// Asks for the cookie (PageStart.kt, PageStart in AppDelegate.swift).
  Future<void> _askKnown() async =>
      _known = await const MethodChannel('torboxstrm/page').invokeMethod<bool>('known', server.toString()) ?? false;

  /// Opens [next], a path on the server (with its query); without one its start page.
  Future<void> go([String? next]) {
    _onProgress(0);
    return web.loadRequest(address(server, next: next, known: _known));
  }

  @visibleForTesting
  static Uri address(Uri server, {String? next, required bool known}) {
    final entry = appEntry(server, next);
    return known ? server.resolve(entry.queryParameters['next']!) : entry;
  }

  /// Signed out: nothing in this web view is known to the server any more.
  Future<void> forget() async {
    _known = false;
    await WebViewCookieManager().clearCookies();
    await web.clearLocalStorage();
  }
}

/// The path on the server a `torboxstrm://` link leads to: a show with a new episode, or the page that lets a TV in.
/// null for links that are for the app itself.
String? pageOfLink(String link) {
  final show = showFromLink(link);
  if (show != null) return Uri(path: '/', queryParameters: {'g': show}).toString();
  final device = deviceLoginCode(link);
  return device == null ? null : Uri(path: '/device', queryParameters: {'c': device}).toString();
}

/// TV only: reports the focused text field to the app (bridge message
/// `tvField`) and lets the app type into it (`window.__tbsInput`). Values are
/// set through the native setter and announced with input/change events, so
/// the page sees them like typing.
const _tvFieldScript = r'''
(() => {
  if (window.__tbsInput) return;
  const typed = (el) => el && ((el.tagName === 'INPUT' && !['checkbox','radio','button','submit','reset','range','color','file','hidden','image'].includes(el.type)) || el.tagName === 'TEXTAREA' || el.isContentEditable);
  const send = (msg) => { try { window.webviewAll && window.webviewAll.callHandler('torboxStrm', msg); } catch (_) {} };
  const label = (el) => ((el.labels && el.labels[0] && el.labels[0].innerText) || el.getAttribute('aria-label') || el.placeholder || el.name || '').trim().slice(0, 80);
  const report = (el) => typed(el)
    ? send({type: 'tvField', active: true, kind: el.type || 'text', label: label(el), value: el.type === 'password' ? '' : String(el.value || '').slice(0, 500)})
    : send({type: 'tvField', active: false});
  document.addEventListener('focusin', (e) => report(e.target), true);
  document.addEventListener('focusout', () => setTimeout(() => report(document.activeElement), 80), true);
  window.__tbsInput = (action, text) => {
    const el = document.activeElement;
    if (!typed(el)) return false;
    if (action === 'set') {
      const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      const setter = Object.getOwnPropertyDescriptor(proto, 'value').set;
      setter.call(el, text);
      el.dispatchEvent(new Event('input', {bubbles: true}));
      el.dispatchEvent(new Event('change', {bubbles: true}));
    } else if (action === 'enter') {
      const ev = new KeyboardEvent('keydown', {key: 'Enter', code: 'Enter', keyCode: 13, which: 13, bubbles: true, cancelable: true});
      const handled = !el.dispatchEvent(ev);
      if (!handled && el.form) { el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit(); }
    }
    return true;
  };
})();
''';
