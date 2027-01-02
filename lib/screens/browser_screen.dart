import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:iconsax_plus/iconsax_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_all/webview_all.dart';
import 'package:webview_all_android/webview_all_android.dart';
import 'package:window_manager/window_manager.dart';

import '../bridge.dart';
import '../cast/dlna/session.dart';
import '../cast/dlna_ui.dart';
import '../download/downloads.dart';
import '../download/downloads_screen.dart';
import '../news/episode_news.dart';
import '../player/mpv_library.dart';
import '../player/page_browser.dart';
import '../player/page_link.dart';
import '../player/playback_controller.dart';
import '../player/multi_view_screen.dart';
import '../player/player_screen.dart';
import '../player/player_settings.dart';
import '../player/player_settings_screen.dart';
import '../player/watch_sync.dart';
import '../connect_code.dart';
import '../settings.dart';
import '../tv/protocol.dart';
import '../tv/remote_screen.dart';
import '../tv/sender.dart';
import '../tv/tv_input.dart';
import '../util/app_channel.dart';
import '../util/fullscreen.dart';
import '../util/quit.dart';
import '../util/snack.dart';
import '../util/tv_mode.dart';
import '../update/update_ui.dart';
import '../update/updater.dart';
import '../util/links.dart';
import '../util/log.dart';
import '../util/start_up.dart';
import 'connect_screen.dart';
import 'qr_scan_screen.dart';
import '../util/win_windows.dart';
import 'role_screen.dart';
import 'web_window.dart';

/// The TorBox STRM web UI inside a WebView. The page itself handles login
/// (session cookie), browsing and search; "▶" buttons call back into the app
/// through the `torboxStrm` handler, which only the server's origin may use.
class BrowserScreen extends StatefulWidget {
  const BrowserScreen({super.key, required this.server});
  final Uri server;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  // Linux (WebKitGTK) keeps cookies only in a named profile; without one the
  // web login is lost on every restart. Android and WebView2 persist by default.
  late final WebViewController _web = WebViewController.fromPlatformCreationParams(
    PlatformWebViewControllerCreationParams(profileName: Platform.isLinux ? 'torbox-strm' : null),
  );
  late final String _origin = widget.server.origin;
  int _progress = 0;
  String? _loadError;
  bool _playerOpen = false;
  String _version = '';
  bool _loaded = false;
  AppLifecycleListener? _lifecycle;

  /// Windows: the web UI runs in its own native window (see web_window.dart).
  WebWindow? _window;
  bool get _external => _window != null;

  /// Which of the two kinds of web view is used is known (until then neither is built).
  bool _decided = !isDesktop;

  /// "Play on TV": the paired TV and the playback running on it (phones / desktop only).
  PairedTv? _tv;
  TvSession? _tvSession;
  bool get _canCast => !isTvDevice;

  static String get _platform => Platform.isAndroid
      ? 'android'
      : Platform.isWindows
      ? 'windows'
      : Platform.isLinux
      ? 'linux'
      : defaultTargetPlatform.name;

  @override
  void initState() {
    super.initState();
    _start();
    // Quiet update check shortly after start and whenever the app comes back
    // to the foreground (GitHub Releases, at most every 30 min).
    Future<void>.delayed(const Duration(seconds: 3), () => _checkUpdate(automatic: true));
    _lifecycle = AppLifecycleListener(onResume: () => _checkUpdate(automatic: true));
    Updater.currentVersion().then((v) => mounted ? setState(() => _version = v) : null);
    if (_canCast) _initTv();
  }

  Future<void> _checkUpdate({bool automatic = false}) async {
    if (!mounted || (automatic && _playerOpen)) return;
    await checkForUpdate(
      context,
      automatic: automatic,
      over: (show) async {
        // a film may have started while the answer was on its way
        if (!automatic || !_playerOpen) await _overPage(show);
      },
      say: _snack,
    );
  }

  // ---------------- Play on TV ----------------

  Future<void> _initTv() async {
    final tv = await PairedTv.load();
    if (mounted) setState(() => _tv = tv);
    if (!Platform.isAndroid && !Platform.isIOS) return;
    // pairing links (torboxstrm://pair?... from the TV's QR page), server
    // codes (torboxstrm://connect?c=... from the server's QR) and TV logins
    // (torboxstrm://device?c=... from a TV's login page) while running
    _links = AppLinks.stream.listen(_onLink);
    for (final l in AppLinks.take((l) => PairLink.parse(l) != null)) {
      await _pairFromLink(l);
    }
    for (final l in AppLinks.take((l) => deviceLoginCode(l) != null)) {
      await _approveDevice(deviceLoginCode(l)!);
    }
    for (final l in AppLinks.take((l) => showFromLink(l) != null)) {
      await _openShow(showFromLink(l)!);
    }
  }

  Future<void> _scanQr() async {
    final raw = await QrScanScreen.scan(context);
    if (raw == null || !mounted) return;
    final link = appLinkFromScan(raw);
    if (link == null) {
      _snack('Mã QR này không phải của TorBox STRM.');
      return;
    }
    await _onLink(link);
  }

  /// A TV (or another device) shows a login QR: open this server's confirmation
  /// page in the signed-in web view, so approving it is a single tap.
  Future<void> _approveDevice(String code) async {
    if (_external || !mounted) return;
    appLog('device login: opening approval');
    await _web.loadRequest(appEntry(widget.server, Uri(path: '/device', queryParameters: {'c': code}).toString()));
  }

  /// A notification about a new episode was tapped. A film that is on goes on.
  Future<void> _openShow(String group) async {
    if (_external || _playerOpen || !mounted) return;
    await _web.loadRequest(appEntry(widget.server, Uri(path: '/', queryParameters: {'g': group}).toString()));
  }

  StreamSubscription<String>? _links;

  Future<void> _onLink(String raw) async {
    if (PairLink.parse(raw) != null) return _pairFromLink(raw);
    final device = deviceLoginCode(raw);
    if (device != null) return _approveDevice(device);
    final show = showFromLink(raw);
    if (show != null) return _openShow(show);
    final code = codeFromLink(raw);
    final server = code == null ? null : decodeServerCode(code);
    if (server == null || !mounted) return;
    if (server.origin == widget.server.origin) {
      await ServerStore.save(widget.server, viaCode: code);
      if (mounted) setState(() {});
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Đổi máy chủ?'),
        content: const Text('Mã vừa quét là của một máy chủ khác. Chuyển sang máy chủ đó?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Không')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Chuyển')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await ServerStore.save(server, viaCode: code);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => BrowserScreen(server: server)));
  }

  Future<void> _pairFromLink(String raw) async {
    final link = PairLink.parse(raw);
    if (link == null) {
      _snack('Liên kết kết nối TV không hợp lệ');
      return;
    }
    await _pair(link);
  }

  Future<void> _pair(PairLink link) async {
    try {
      final tv = await TvClient.pair(link);
      await PairedTv.save(tv);
      // the TV gets this server too (as a server code: its address stays hidden there)
      final c = TvClient(tv);
      try {
        await c.setServer(ServerStore.code ?? encodeServerCode(widget.server));
      } on TvError catch (e) {
        appLog('send server to TV: ${e.message}');
      } finally {
        c.close();
      }
      if (!mounted) return;
      setState(() => _tv = tv);
      _snack('Đã kết nối ${tv.name}. Bấm ▶ trên phim để chọn "Phát trên TV".');
    } on TvError catch (e) {
      if (mounted) _snack(e.message);
    }
  }

  /// Manual pairing: the address and code shown on the TV.
  Future<void> _pairManually() async {
    final address = TextEditingController(text: _tv == null ? '' : '${_tv!.host}:${_tv!.port}');
    final code = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Kết nối TV'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Mở app TorBox STRM trên TV (cùng mạng Wi-Fi), rồi nhập địa chỉ và mã hiện trên TV.'),
            const SizedBox(height: 12),
            _TvFinder(onPick: (tv) => address.text = '${tv.host}:${tv.port}'),
            TextField(
              controller: address,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: 'Địa chỉ TV', hintText: '192.168.1.20:$tvPort'),
            ),
            TextField(
              controller: code,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(labelText: 'Mã 6 số'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Kết nối')),
        ],
      ),
    );
    if (ok != true) return;
    final parts = address.text.trim().split(':');
    final link = PairLink.parse(
      PairLink(
        host: parts.first,
        port: parts.length > 1 ? int.tryParse(parts[1]) ?? tvPort : tvPort,
        code: code.text.trim(),
      ).toUri().toString(),
    );
    if (link == null) {
      _snack('Địa chỉ phải là IP trong mạng nhà (vd 192.168.1.20) và mã gồm 6 số');
      return;
    }
    await _pair(link);
  }

  Future<void> _forgetTv() async {
    _tvSession?.stop();
    await PairedTv.save(null);
    if (mounted) setState(() => _tv = null);
  }

  /// The web window is where it belongs: in the app window, or (when that did not work) a window of its own.
  bool _placed = false;

  /// The page is loaded again after a failure; until it is there nothing of it is shown.
  bool _retrying = false;

  /// Sheets, dialogs and screens of the app open over the page now.
  int _over = 0;

  /// Shows the page or the app, whichever the viewer needs now. One window: what Flutter draws (a sheet, the player,
  /// an error) lies under the page, so the page steps aside for it. Two windows: the app's own one is hidden while the
  /// page is used.
  Future<void> _place() async {
    if (!_external || !_placed) return;
    final page = _over == 0 && !_playerOpen && _loadError == null && !_retrying && _window!.isOpen.value;
    if (WebWindowNative.embedded) {
      final pick = _pick;
      if (page) {
        WebWindowNative.showPage();
      } else if (pick == null) {
        WebWindowNative.hidePage();
      } else if (!_pickable || !WebWindowNative.showPageOut('Chọn phim cho ${pick.what}', pick.closed)) {
        WebWindowNative.hidePage();
        pick.closed();
      }
      return;
    }
    if (_playerOpen) return; // full screen above the web window: _raisePlayerWindow
    try {
      await windowManager.setAlwaysOnTop(false);
      if (page) {
        WebWindowNative.restore();
        await windowManager.hide();
      } else {
        await windowManager.show();
        await windowManager.focus();
      }
    } catch (e) {
      appLog('app window: $e');
    }
  }

  /// Runs [show] (a sheet, a dialog, a screen of the app) with the page out of the way.
  Future<void> _overPage(Future<void> Function() show) async {
    _over++;
    try {
      await _place();
      if (mounted) await show();
    } finally {
      _over--;
      _window?.remember(); // a setting may have changed
      await _place();
      final said = _said;
      _said = null;
      if (said != null && _pageInFront && DateTime.now().difference(said.$2) < const Duration(seconds: 3)) {
        _snack(said.$1);
      }
    }
  }

  bool _routing = false;

  /// Đã ghép TV: hỏi phát ở đâu — nhưng chỉ khi TV đang cùng mạng. 4G / mạng khác: phát luôn trên máy này.
  Future<void> _routePlay(PlayRequest request, Object raw) async {
    _routing = true;
    try {
      final paired = _canCast ? _tv : null;
      if (paired != null && await paired.reachable()) {
        String? where;
        await _overPage(() async => where = await _askWhere(request, paired));
        if (!mounted || where == null) return;
        if (where == 'tv') return await _castToTv(paired, raw);
      } else if (paired != null) {
        appLog('tv: ${paired.name} (${paired.host}) không cùng mạng — phát trên máy này');
      }
      if (!_playerOpen && mounted) await _openPlayer(request);
    } finally {
      _routing = false;
    }
  }

  /// Where to play: this device ('here') or the paired TV ('tv'); null = neither, the sheet was closed.
  Future<String?> _askWhere(PlayRequest request, PairedTv tv) {
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                request.queue[request.index].title,
                style: Theme.of(context).textTheme.titleMedium,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            ListTile(
              leading: Icon(isDesktop ? IconsaxPlusLinear.monitor_mobbile : IconsaxPlusLinear.mobile),
              title: const Text('Phát trên thiết bị này'),
              onTap: () => Navigator.pop(context, 'here'),
            ),
            ListTile(
              leading: const Icon(IconsaxPlusLinear.monitor),
              title: Text('Phát trên ${tv.name}'),
              onTap: () => Navigator.pop(context, 'tv'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _castToTv(PairedTv tv, Object raw) async {
    final old = _tvSession;
    final session = (old != null && old.running && old.client.tv.token == tv.token)
        ? old
        : TvSession(client: TvClient(tv), toPage: _sendEvent);
    try {
      await session.play(widget.server, raw);
    } on TvError catch (e) {
      _snack(e.message);
      return;
    }
    if (old != null && old != session) old.stop();
    _tvSession = session;
    if (!session.running) {
      unawaited(session.start().whenComplete(() => mounted ? setState(() {}) : null));
    }
    if (mounted) setState(() {});
    await _openRemote();
  }

  /// Remote for the paired TV; also when nothing plays there (typing into
  /// the TV's text fields).
  Future<void> _openRemote() async {
    final tv = _tv;
    if (tv == null || !mounted) return;
    var session = _tvSession;
    final own = session == null || !session.running;
    if (own) {
      session = TvSession(client: TvClient(tv), toPage: _sendEvent);
      _tvSession = session;
      unawaited(session.start());
    }
    final shown = session;
    await _overPage(
      () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => TvRemoteScreen(session: shown, tvName: tv.name)),
      ),
    );
    // opened only for the keyboard: stop polling when nothing plays on the TV
    if (own && !shown.state.value.active) shown.stop();
  }

  Future<void> _start() async {
    final window = isDesktop && await WebWindow.enabled();
    if (!mounted) return;
    if (window) {
      await _openWindow();
    } else {
      if (Platform.isWindows) {
        StartUp.dropPage();
        await prepareWindowsWebView();
        if (!mounted) return;
      }
      setState(() => _decided = true);
      await _setup();
    }
  }

  Future<void> _openWindow() async {
    var w = _window;
    if (w == null) {
      w = _window = WebWindow(server: widget.server, onCall: _onBridgeCall)
        ..onExternal = ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication))
        ..onLoaded = _onWindowLoaded
        ..onLoadError = _onWindowLoadError;
      w.isOpen.addListener(_onWindowOpenChanged);
      AppQuit.closeWeb = w.close;
    }
    setState(() {
      _decided = true;
      _retrying = _placed && _loadError != null;
      _loadError = null;
    });
    try {
      await w.open();
      _loaded = true;
      if (_placed) return await _place(); // asked again ("Thử lại", "Về trang chủ")
      // one window: the page fills the app window, the player replaces it while a film plays
      final single = WebWindowNative.adopt(w.handle);
      // two windows: the player is a full-screen layer over the web window (Esc closes it);
      // one window: a normal desktop player (Esc leaves full screen first, the window stays)
      FullscreenHelper.escapeClosesPlayer = !single;
      if (single) {
        await windowManager.maximize();
      } else {
        // the web window is the app's face; the player window comes back for playback
        // main() shows the app window after its first frame; hiding earlier is undone
        await appWindowShown.future.timeout(const Duration(seconds: 10), onTimeout: () {});
        // two windows: a page that did not load is said by the browser's own error page there
        _loadError = null;
      }
      if (!mounted) return;
      setState(() => _placed = true);
      await _place();
    } catch (e, st) {
      appLog('web window failed: $e\n$st');
      WebWindowNative.uncover();
      if (!mounted) return;
      setState(() {
        _retrying = false;
        _loadError = e is WebViewMissing ? WebViewMissing.message : 'Không mở được cửa sổ web: $e';
      });
      await _place();
    }
  }

  /// The page did not load. In the app's own window that is said here, with a way to try again or to change the server;
  /// the browser's error page would also show the server's address.
  void _onWindowLoadError(String message) {
    if (!mounted || (_placed && !WebWindowNative.embedded)) return;
    setState(() {
      _retrying = false;
      _loadError = message;
    });
    unawaited(_place());
  }

  void _onWindowLoaded() {
    StartUp.report();
    Timer(const Duration(seconds: 1), StartUp.loadPlayer);
    _window?.renewMark();
    if (!mounted || (_loadError == null && !_retrying)) return;
    setState(() {
      _retrying = false;
      _loadError = null;
    });
    unawaited(_place());
  }

  /// Web window closed by the user: that is the app's main window, so the app
  /// quits (no leftover "Cửa sổ web đã đóng" window). While a film plays the
  /// player is left alone; the app quits when it closes (see [_openPlayer]).
  void _onWindowOpenChanged() {
    if (_window?.isOpen.value != false) return;
    _placed = false;
    if (_playerOpen) return;
    appLog('web window closed: quitting');
    unawaited(_quitDesktop());
  }

  Future<void> _quitDesktop() => AppQuit.now();

  /// "Thoát app" on phones / TV: stop playback first, then close the task.
  Future<void> _quitMobile() async {
    await PlaybackController.saveAndStop();
    await Downloads.instance.settle();
    await SystemNavigatorPop.pop();
  }

  Future<void> _reload() async {
    if (_external) return _loadError != null ? _openWindow() : _window!.reload();
    await _web.reload();
  }

  Future<void> _home() async {
    if (_external) return _loadError != null || !_window!.isOpen.value ? _openWindow() : _window!.home();
    await _web.loadRequest(appEntry(widget.server));
  }

  Future<void> _goBack() async {
    if (_external) return _window!.back();
    if (await _web.canGoBack()) await _web.goBack();
  }

  /// Each step is independent: one unsupported call on a platform must not
  /// stop the page from loading (that left Windows on a blank screen).
  Future<void> _setup() async {
    if (webViewProblem != null) {
      setState(() => _loadError = webViewProblem);
      return;
    }
    Future<void> step(String name, Future<void> Function() run) async {
      try {
        await run();
      } catch (e, st) {
        appLog('webview $name failed: $e\n$st');
      }
    }

    await step('javascript', () => _web.setJavaScriptMode(JavaScriptMode.unrestricted));
    await step('background', () => _web.setBackgroundColor(const Color(0xFF0B0D12)));
    await step('media', () => _web.setMediaPlaybackRequiresUserGesture(false));
    // Android WebView defaults differ from Chrome: the plugin turns the
    // viewport meta tag off (useWideViewPort=false + overview mode, so a page
    // wider than the screen is zoomed out and gains empty margins) and the
    // WebView multiplies all text by the system font scale. Make it lay the
    // page out like the mobile browser does.
    if (Platform.isAndroid) {
      final android = _web.platform as AndroidWebViewController;
      await step('viewport', () => android.setUseWideViewPort(true));
      await step('text zoom', () => android.setTextZoom(100));
    }
    // Handlers and user scripts must be registered before the first load.
    await step('bridge', () async {
      final ok = await _web.addJavaScriptHandler(
        bridgeHandlerName,
        onCall: _onBridgeCall,
        accessPolicy: WebViewJavaScriptAccessPolicy.origins({_origin}),
      );
      if (ok) return;
      // WebView2 (Windows) cannot enforce an origin policy natively, so the
      // handler is refused. Register it without one; _onBridgeCall checks the
      // caller itself (origin from the URL WebView2 reports for the page).
      appLog('bridge: origin policy unsupported here, checking callers in the app');
      final fallback = await _web.addJavaScriptHandler(
        bridgeHandlerName,
        onCall: _onBridgeCall,
        accessPolicy: const WebViewJavaScriptAccessPolicy.unrestricted(),
      );
      if (!fallback) appLog('bridge handler could not be registered');
    });
    if (isTvDevice) {
      // which text field has focus, so a paired phone can type into it (tv_input.dart)
      await step('tv input', () async {
        await _web.tryAddUserScript(const WebViewUserScript(source: _tvFieldScript));
      });
    }
    await step('script', () async {
      await _web.tryAddUserScript(
        WebViewUserScript(
          source:
              'window.TorBoxStrmApp=Object.freeze({v:$bridgeVersion,platform:${jsonEncode(_platform)},tv:$isTvDevice,dl:${isTvDevice ? 0 : 1},files:${isTvDevice ? 0 : 1},screen:${screenJs()}});',
        ),
      );
    });
    await step('navigation', () async {
      await _web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: _onNavigation,
          onProgress: (p) => mounted ? setState(() => _progress = p) : null,
          onPageStarted: (url) {
            appLog('page started $url');
            // the focused field belonged to the previous page
            if (isTvDevice) TvInput.blur();
            if (mounted) setState(() => _loadError = null);
          },
          onPageFinished: (url) {
            appLog('page finished $url');
            _loaded = true;
            _logViewport();
            if (Uri.tryParse(url)?.path == '/login') unawaited(EpisodeNews.forget());
          },
          onWebResourceError: (e) {
            if (e.isForMainFrame == false || !mounted) return;
            appLog('page error ${e.errorCode}: ${e.description}');
            setState(
              () => _loadError = e.description.isEmpty
                  ? 'Lỗi tải trang (${e.errorCode})'
                  : ServerStore.redact(e.description),
            );
          },
        ),
      );
    });
    // Nothing visible after a while (seen on some Windows PCs): say so instead
    // of leaving an empty window, and point at the log.
    Future<void>.delayed(const Duration(seconds: 20), () {
      if (!mounted || _loaded || _loadError != null) return;
      appLog('page not loaded after 20 s (progress $_progress%)');
      setState(() => _loadError = 'Trang không phản hồi sau 20 giây (tiến độ $_progress%).');
    });
    appLog('load ${widget.server.origin}');
    try {
      await _web.loadRequest(appEntry(widget.server));
    } catch (e, st) {
      appLog('webview load failed: $e\n$st');
      final busy = '$e'.contains('in use by another process');
      if (mounted) {
        setState(
          () => _loadError = busy
              ? 'App đang mở ở một cửa sổ khác (hoặc chưa tắt hẳn). Đóng cửa sổ đó rồi mở lại.'
              : 'Không mở được trang: $e',
        );
      }
    }
  }

  static String? _originOf(String? url) {
    final u = url == null ? null : Uri.tryParse(url);
    if (u == null || (u.scheme != 'https' && u.scheme != 'http') || u.host.isEmpty) return null;
    return u.origin;
  }

  Future<void> _showLog({String? text, String title = 'Nhật ký', String? path}) async {
    final body = text ?? readLogTail();
    final where = path ?? logFilePath;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 720,
          height: 420,
          child: SingleChildScrollView(
            reverse: true,
            child: SelectableText(body, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: '$where\n$body')),
            child: const Text('Chép'),
          ),
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Đóng')),
        ],
      ),
    );
  }

  /// One line in the app log per page: what the page actually sees, to
  /// compare the app with the phone's browser when the layout differs.
  Future<void> _logViewport() async {
    try {
      final r = await _web.runJavaScriptReturningResult(
        "(()=>{const d=document.createElement('div');d.style.cssText='position:fixed;"
        "padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)';"
        "document.body.appendChild(d);const c=getComputedStyle(d);"
        "const s=[c.paddingTop,c.paddingRight,c.paddingBottom,c.paddingLeft].join(' ');d.remove();"
        "return 'w='+innerWidth+' h='+innerHeight+' dpr='+devicePixelRatio+' scroll='+document.documentElement.scrollWidth"
        "+' scale='+(window.visualViewport?visualViewport.scale:1)+' font='+getComputedStyle(document.body).fontSize+' safe='+s})()",
      );
      appLog('viewport $r');
    } catch (e) {
      appLog('viewport metrics failed: $e');
    }
  }

  /// Stay on the configured server; other web pages open in the system
  /// browser, and player links (intent://, vlc://, mpv-handler://…) open the
  /// external app the user picked in the web UI's "▾" menu.
  NavigationDecision _onNavigation(NavigationRequest request) {
    final uri = Uri.tryParse(request.url);
    if (uri == null) return NavigationDecision.prevent;
    final scheme = uri.scheme.toLowerCase();
    if ((scheme == 'http' || scheme == 'https') && uri.origin == _origin) {
      return NavigationDecision.navigate;
    }
    if (scheme == 'about' || scheme == 'blob' || scheme == 'data') return NavigationDecision.navigate;
    if (!request.isMainFrame) return NavigationDecision.prevent;
    if (scheme == 'http' || scheme == 'https') {
      launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (scheme == 'javascript' || scheme == 'file' || scheme == 'content') {
      // never handed to the system
    } else if (scheme == 'intent') {
      if (Platform.isAndroid) _openIntent(request.url);
    } else {
      _openExternal(uri);
    }
    return NavigationDecision.prevent;
  }

  Future<void> _openIntent(String url) async {
    try {
      final ok = await appChannel.invokeMethod<bool>('open', {'uri': url}) ?? false;
      if (!ok && mounted) _snack('Máy chưa cài app này');
    } catch (e) {
      appLog('intent failed: $e');
    }
  }

  Future<void> _openExternal(Uri uri) async {
    try {
      final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && mounted) _snack('Không có app nào mở được liên kết ${uri.scheme}://');
    } catch (e) {
      if (mounted) _snack('Không có app nào mở được liên kết ${uri.scheme}://');
    }
  }

  /// The page is what the viewer sees, in a window Flutter does not draw in.
  bool get _pageInFront => _external && _over == 0 && !_playerOpen && _loadError == null;

  /// The last message Flutter showed: when the page comes back over it, the page says it again.
  (String, DateTime)? _said;

  /// A short message. While the page covers what Flutter draws, the page shows it.
  void _snack(String text) {
    if (!mounted) return;
    if (_pageInFront) {
      unawaited(_sendEvent({'type': 'toast', 'text': text}));
    } else {
      showSnack(context, text);
      _said = (text, DateTime.now());
    }
  }

  /// Subtitle lists and content from the page, for the open player.
  final StreamController<Object> _toPlayer = StreamController.broadcast();

  @override
  void dispose() {
    if (isTvDevice) TvInput.blur();
    _links?.cancel();
    _lifecycle?.dispose();
    final window = _window;
    if (window != null) {
      window.isOpen.removeListener(_onWindowOpenChanged);
      if (AppQuit.closeWeb == window.close) AppQuit.closeWeb = null;
      window.close();
    }
    _toPlayer.close();
    super.dispose();
  }

  Object? _onBridgeCall(WebViewJavaScriptCall call) {
    // Native access policy where the platform has one; always checked here too.
    final origin = call.sourceOrigin ?? _originOf(call.sourceUrl);
    if (call.isMainFrame != true || origin != _origin) {
      appLog('bridge: refused a call from ${origin ?? 'an unknown page'}');
      return {'ok': false, 'error': 'Nguồn lệnh không được phép'};
    }
    final raw = call.arguments.isEmpty ? null : call.arguments.first;
    final type = raw is Map ? raw['type'] : null;
    try {
      // the page answers the player that asked: the TV's while it plays there
      final tv = _tvSession;
      if (!_playerOpen && tv != null && tv.running && isPlayerMessage(type)) {
        tv.client.page(raw!).catchError((Object e) => appLog('tv page relay: $e'));
        return {'ok': true};
      }
      if (type == 'tvField' && isTvDevice) {
        final f = raw is Map && raw['active'] == true ? TvField.fromJson(raw) : null;
        if (f == null) {
          TvInput.blur();
        } else {
          TvInput.focus(f, (action, text) async {
            final r = await _web.runJavaScriptReturningResult(
              'window.__tbsInput?window.__tbsInput(${jsonEncode(action)},${jsonEncode(text)}):false',
            );
            return r == true || r.toString() == 'true' || r.toString() == '1';
          });
        }
        return {'ok': true};
      }
      if (type == 'menu') {
        unawaited(_overPage(_showAppMenu));
        return {'ok': true};
      }
      if (type == 'downloads') {
        unawaited(_overPage(() => DownloadsScreen.open(context)));
        return {'ok': true};
      }
      if (type == 'download') {
        unawaited(_addDownload(raw as Map));
        return {'ok': true};
      }
      if (type == 'saveFile') {
        unawaited(_saveFile(raw as Map));
        return {'ok': true};
      }
      if (type == 'pickFile') {
        unawaited(_pickFile(raw as Map));
        return {'ok': true};
      }
      final forPlayer = raw is Map ? parsePlayerMessage(raw) : null;
      if (forPlayer != null) {
        _toPlayer.add(forPlayer);
        return {'ok': true};
      }
      switch (type) {
        case 'mvList':
          _toPlayer.add(MvList.parse(raw as Map));
          return {'ok': true};
        case 'mvItem':
          _toPlayer.add(MvItem.parse(raw as Map, widget.server));
          return {'ok': true};
      }
      // khả năng hiện tại của app (trang hỏi mỗi lần tải: đổi cài đặt không cần mở lại app)
      if (type == 'caps') {
        return {'ok': true, 'mv': Platform.isWindows ? (PlayerSettings.multiView ? 2 : 1) : 0, 'news': EpisodeNews.available};
      }
      if (type == 'news') {
        final target = WatchTarget.parse((raw as Map)['watch'], widget.server);
        if (target != null) unawaited(EpisodeNews.use(target));
        return {'ok': target != null};
      }
      if (type == 'multiplay') {
        if (!Platform.isWindows) return {'ok': false, 'error': 'Xem nhiều ô chỉ có trên app Windows'};
        final mv = MultiPlayRequest.parse(raw, widget.server);
        appLog('multiview: ${mv.items.length} ô, trình phát đang mở: $_playerOpen');
        final pick = _pick;
        if (pick != null) return {'ok': false, 'error': 'Đang chọn phim cho ${pick.what} — bấm ▶ ở phim muốn xem'};
        if (_playerOpen) {
          if (_external) unawaited(_raisePlayerWindow());
          return {'ok': false, 'error': 'Trình phát đang mở — đóng trình phát rồi bấm lại'};
        }
        unawaited(_openMultiView(mv).catchError((Object e) => appLog('multiview: mở lỗi: $e')));
        return {'ok': true};
      }
      final request = PlayRequest.parse(raw, widget.server);
      final pick = _pick;
      if (pick != null) {
        pick.onPicked(request);
        return {'ok': true};
      }
      if (_routing && !_playerOpen) return {'ok': true}; // pressed twice: the first press is being served
      if (_playerOpen) {
        // Windows: the player may sit behind the web window; bring it back instead of refusing
        if (_external) unawaited(_raisePlayerWindow());
        return {'ok': false, 'error': 'Trình phát đang mở'};
      }
      unawaited(_routePlay(request, raw!));
      return {'ok': true};
    } on FormatException catch (e) {
      return {'ok': false, 'error': e.message};
    }
  }

  /// Web UI in its own window (Windows): the app window plays. Windows does not
  /// let a hidden window simply take the foreground, so it stays above the web
  /// window (always on top) while the player is open, in full screen.
  Future<void> _raisePlayerWindow() async {
    if (WebWindowNative.embedded) {
      // single window: the page steps aside, the player fills the same window
      WebWindowNative.hidePage();
      try {
        await windowManager.show();
        await windowManager.focus();
        await FullscreenHelper.set(true);
      } catch (e) {
        appLog('player in app window: $e');
      }
      return;
    }
    // the web window steps aside (minimized) so nothing can cover the player
    WebWindowNative.minimize();
    try {
      await windowManager.show();
      await windowManager.setAlwaysOnTop(true);
      await windowManager.focus();
      await FullscreenHelper.set(true);
    } catch (e) {
      appLog('raise player window: $e');
    }
  }

  Future<void> _openPlayer(PlayRequest request) {
    final page = PageLink(incoming: _toPlayer.stream, send: _sendEvent, synced: request.watch != null);
    return _openPlayerPage(
      () => PlayerScreen(request: request, page: page, onProgress: page.progress, onClosed: page.closed),
    );
  }

  /// Windows, xem nhiều ô (thử nghiệm): 2–4 video cùng lúc.
  Future<void> _openMultiView(MultiPlayRequest request) {
    MpvLibrary.ensureInitialized();
    final page = PageLink(incoming: _toPlayer.stream, send: _sendEvent);
    return _openPlayerPage(
      () => MultiViewScreen(
        items: request.items,
        page: page,
        browser: _PagePicker(this),
        onProgress: page.progress,
        onClosed: page.closed,
      ),
    );
  }

  /// A player picks a film on the page ([PageBrowser]): what for, and whom to tell.
  _Pick? _pick;

  /// The page can be used beside the player.
  bool get _pickable =>
      _external && WebWindowNative.embedded && _loadError == null && !_retrying && _window?.isOpen.value == true;

  Future<void> _openPlayerPage(Widget Function() page) async {
    _playerOpen = true;
    DlnaSession? cast;
    try {
      await PlayerScreen.closeOpen(); // a downloaded film, in the app window beside the web one
      if (_external) await _raisePlayerWindow();
      if (!mounted) return;
      cast = await Navigator.of(context).push(playerRoute(page));
    } finally {
      _playerOpen = false;
      _pick = null;
      if (cast == null) await _backToPage();
    }
    // the film goes on on a DLNA TV: its remote comes next, then the page
    if (cast != null && mounted) {
      final session = cast;
      await _overPage(() => DlnaRemoteScreen.open(context, session));
      await _backToPage();
    }
  }

  /// The player is gone: the app shows the page again, or quits when the web window was closed meanwhile.
  Future<void> _backToPage() async {
    if (_external && !_window!.isOpen.value) return _quitDesktop();
    await _place();
  }

  Future<void> _sendEvent(Map<String, Object?> event) async {
    if (_external) return _window!.send(event);
    try {
      await _web.runJavaScript('window.TorBoxStrmBridge&&window.TorBoxStrmBridge.event(${jsonEncode(event)})');
    } catch (e) {
      debugPrint('bridge event failed: $e');
    }
  }

  Future<void> _changeServer() async {
    unawaited(EpisodeNews.forget());
    _window?.forget();
    await ServerStore.clear();
    // the web window closes with this screen: from here on the app's own window is all there is
    _over++;
    await _place();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => ConnectScreen(initial: widget.server, initialCode: ServerStore.code),
      ),
    );
  }

  Future<void> _signOut() async {
    unawaited(EpisodeNews.forget());
    if (_external) {
      if (!_window!.isOpen.value) await _window!.open();
      // the server clears its session cookie and shows the login page
      return _window!.go('logout');
    }
    await WebViewCookieManager().clearCookies();
    await _web.clearLocalStorage();
    await _web.loadRequest(appEntry(widget.server));
  }

  /// Android Back / back swipe:
  /// * a detail page, the web player or a dialog is open: back closes it;
  /// * the Home tab ("Trang chủ"): the app menu (reload, TV remote, server, settings…);
  /// * any other tab (Phim, Shows, Khám phá, a search…): back, like the browser's back
  ///   (to the Home tab when there is nothing to go back to).
  Future<void> _onBack() async {
    if (_external) return _window!.back();
    var where = 'home';
    try {
      final r = await _web.runJavaScriptReturningResult(
        '(typeof OVS!=="undefined"&&OVS.length>0)||(typeof topLayer==="function"&&!!topLayer())?"overlay"'
        ':(typeof S!=="undefined"&&(S.type!=="home"||S.q))?"tab":"home"',
      );
      where = r.toString().replaceAll('"', '');
    } catch (_) {}
    if (where == 'overlay' || where == 'tab') {
      if (await _web.canGoBack()) {
        await _web.goBack();
      } else if (where == 'tab') {
        await _home();
      }
      return;
    }
    if (mounted) await _showAppMenu();
  }

  /// Page asked to download a file (only accounts the admin allowed). The link must be on this server.
  Future<void> _addDownload(Map raw) async {
    String s(String k) => raw[k] is String ? raw[k] as String : '';
    final key = s('key');
    final url = Uri.tryParse(s('url'));
    if (!isValidKey(key) || url == null || url.host != widget.server.host || !(url.scheme == 'https' || url.scheme == 'http')) {
      appLog('download: refused ${s('url')}');
      return;
    }
    Uri? subUrl;
    final sub = raw['sub'];
    String subLabel = '', subLang = '';
    if (sub is Map && sub['url'] is String) {
      final u = Uri.tryParse(sub['url'] as String);
      if (u != null && u.host == widget.server.host) subUrl = u;
      subLabel = sub['label'] is String ? sub['label'] as String : '';
      subLang = sub['lang'] is String ? (sub['lang'] as String) : '';
    }
    final poster = Uri.tryParse(s('poster'));
    final msg = await Downloads.instance.add(
      id: key,
      url: url,
      title: s('title').isEmpty ? s('file_name') : s('title'),
      fileName: s('file_name'),
      size: raw['size'] is num ? (raw['size'] as num).toInt() : 0,
      ext: s('ext'),
      poster: poster != null && poster.scheme == 'https' ? poster.toString() : '',
      subUrl: subUrl,
      subLabel: subLabel,
      subLang: subLang.replaceAll(RegExp(r'[^A-Za-z-]'), ''),
    );
    unawaited(_sendEvent({'type': 'toast', 'text': msg}));
  }

  /// Trang muốn lưu một file (CSV xuất, phụ đề…): hộp "Lưu file" của hệ thống — WebView trong app không tải được
  /// link `download` như trình duyệt.
  Future<void> _saveFile(Map raw) async {
    final name = (raw['name'] is String ? raw['name'] as String : 'file').replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
    final mime = raw['mime'] is String ? raw['mime'] as String : 'application/octet-stream';
    try {
      final bytes = base64Decode(raw['b64'] is String ? raw['b64'] as String : '');
      final uri = await FilePicker.saveFile(fileName: name, bytes: bytes, mimeType: mime, dialogTitle: 'Lưu file');
      unawaited(_sendEvent({'type': 'toast', 'text': uri == null ? 'Đã huỷ lưu file' : 'Đã lưu $name'}));
    } catch (e) {
      appLog('saveFile: $e');
      unawaited(_sendEvent({'type': 'toast', 'text': 'Không lưu được file: $e'}));
    }
  }

  /// Trang muốn chọn một file (CSV nhập, phụ đề…): hộp chọn file của hệ thống, gửi nội dung lại cho trang.
  Future<void> _pickFile(Map raw) async {
    final id = raw['id'] is String ? raw['id'] as String : '';
    final accept = raw['accept'] is List
        ? (raw['accept'] as List).whereType<String>().map((e) => e.replaceAll('.', '').toLowerCase()).where((e) => RegExp(r'^[a-z0-9]{1,8}$').hasMatch(e)).toList()
        : <String>[];
    Map<String, Object?> reply = {'type': 'pickedFile', 'id': id};
    try {
      // FileType.any rồi tự kiểm tra đuôi: bộ lọc theo đuôi của Android hay làm mờ file .csv / .srt
      final files = await FilePicker.pickFiles(dialogTitle: 'Chọn file');
      if (files.isNotEmpty) {
        final f = files.first;
        final ext = f.name.contains('.') ? f.name.split('.').last.toLowerCase() : '';
        if (accept.isNotEmpty && !accept.contains(ext)) {
          unawaited(_sendEvent({'type': 'toast', 'text': 'Chọn file ${accept.map((e) => '.$e').join(', ')}'}));
        } else {
          final bytes = await f.readAsBytes();
          if (bytes.length > 20 * 1024 * 1024) {
            unawaited(_sendEvent({'type': 'toast', 'text': 'File lớn quá (tối đa 20 MB)'}));
          } else {
            reply = {...reply, 'name': f.name, 'b64': base64Encode(bytes)};
          }
        }
      }
    } catch (e) {
      appLog('pickFile: $e');
      unawaited(_sendEvent({'type': 'toast', 'text': 'Không mở được file: $e'}));
    }
    await _sendEvent(reply);
  }

  /// "📱 Ứng dụng" in the page's account menu; phones also open it with Back on the page's Home tab.
  Future<void> _showAppMenu() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      // the list is longer than a phone's bottom sheet: let it grow and scroll (the TV items were cut off)
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: Icon(widget.server.scheme == 'https' ? IconsaxPlusLinear.lock_1 : IconsaxPlusLinear.unlock),
                  title: Text(ServerStore.label(widget.server)),
                  subtitle: Text(_version.isEmpty ? 'TorBox STRM' : 'TorBox STRM $_version'),
                ),
                // paired TV first: remote, its log
                if (_canCast) ...[
                  const Divider(height: 1),
                  for (final (value, icon, title, subtitle) in _tvMenu)
                    ListTile(
                      leading: Icon(icon),
                      title: Text(title),
                      subtitle: subtitle == null ? null : Text(subtitle),
                      onTap: () => Navigator.pop(context, value),
                    ),
                ],
                const Divider(height: 1),
                for (final (value, icon, label) in [
                  ('reload', IconsaxPlusLinear.refresh, 'Tải lại trang'),
                  ('home', IconsaxPlusLinear.home_2, 'Về trang chủ'),
                  ('server', IconsaxPlusLinear.global_edit, 'Đổi máy chủ'),
                  ('signout', IconsaxPlusLinear.logout, 'Đăng xuất'),
                  ('player-settings', IconsaxPlusLinear.setting_2, 'Cài đặt trình phát'),
                  if (!isTvDevice) ('downloads', IconsaxPlusLinear.document_download, 'Phim đã tải (xem không cần mạng)'),
                  ('update', IconsaxPlusLinear.refresh_circle, 'Kiểm tra cập nhật'),
                  ('log', IconsaxPlusLinear.document_text, 'Nhật ký'),
                  if (QrScanScreen.available && !isTvDevice)
                    ('scan', IconsaxPlusLinear.scan_barcode, 'Quét mã QR (ghép TV, đăng nhập TV, mã máy chủ)'),
                  if (Platform.isAndroid) ('role', IconsaxPlusLinear.monitor_mobbile, 'Dùng máy này làm TV'),
                  ('quit', IconsaxPlusLinear.close_circle, 'Thoát app'),
                ])
                  ListTile(leading: Icon(icon), title: Text(label), onTap: () => Navigator.pop(context, value)),
              ],
            ),
          ),
        ),
      ),
    );
    await _onMenu(choice);
  }

  /// An entry of the app menu (bottom sheet) or of the desktop toolbar's menu.
  Future<void> _onMenu(String? choice) async {
    switch (choice) {
      case 'reload':
        await _reload();
      case 'home':
        await _home();
      case 'server':
        await _changeServer();
      case 'signout':
        await _signOut();
      case 'update':
        await _checkUpdate();
      case 'player-settings':
        if (mounted) await PlayerSettingsScreen.open(context);
      case 'downloads':
        if (mounted) await DownloadsScreen.open(context);
      case 'log':
        await _showLog();
      case 'role':
        await saveRole(tv: true);
        if (mounted) {
          Navigator.of(context).pushAndRemoveUntil(
            MaterialPageRoute<void>(builder: (_) => RoleScreen.homeFor(widget.server)),
            (_) => false,
          );
        }
      case 'scan':
        await _scanQr();
      case 'quit':
        if (isDesktop) {
          await _quitDesktop();
        } else {
          await _quitMobile();
        }
      case 'web-window':
        _window?.forget();
        await WebWindow.setEnabled(!_external);
        if (mounted) _snack('Đã lưu — mở lại app để áp dụng');
      case 'tv-remote':
        await _openRemote();
      case 'tv-pair':
        await _pairManually();
      case 'tv-forget':
        await _forgetTv();
      case 'tv-log':
        await _showTvLog();
    }
  }

  /// Menu entries for the paired TV: remote, pairing, its log.
  List<(String value, IconData icon, String title, String? subtitle)> get _tvMenu {
    final tv = _tv;
    return [
      if (tv != null) ('tv-remote', IconsaxPlusLinear.monitor_recorder, 'Remote ${tv.name} (điều khiển, gõ chữ)', null),
      (
        'tv-pair',
        IconsaxPlusLinear.monitor,
        tv == null ? 'Kết nối TV' : 'Kết nối TV khác',
        tv == null ? null : 'Đang dùng: ${tv.name} (${tv.host})',
      ),
      if (tv != null) ('tv-log', IconsaxPlusLinear.document_text, 'Xem nhật ký ${tv.name}', null),
      if (tv != null) ('tv-forget', IconsaxPlusLinear.monitor_mobbile, 'Ngắt kết nối TV', null),
    ];
  }

  Future<void> _showTvLog() async {
    final tv = _tv;
    if (tv == null) return;
    final client = TvClient(tv);
    try {
      final text = await client.log();
      if (!mounted) return;
      await _showLog(
        text: text.isEmpty ? 'TV chưa có nhật ký.' : text,
        title: 'Nhật ký ${tv.name}',
        path: 'TV ${tv.name}',
      );
    } on TvError catch (e) {
      if (mounted) _snack(e.message);
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      child: Scaffold(
        // Same colour as the web UI header, so the status bar area blends in.
        backgroundColor: const Color(0xFF0B0D12),
        body: SafeArea(
          child: Column(
            children: [
              // Desktop keeps a compact navigation bar (no system Back button there);
              // on phones the page's own header is the only chrome.
              if (isDesktop) _toolbar(context),
              Expanded(
                child: Stack(
                  children: [
                    if (_external) _windowPanel(context) else if (_decided) _webView(),
                    if (!_external && _decided && _progress < 100)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: LinearProgressIndicator(value: _progress / 100, minHeight: 2),
                      ),
                    if (_loadError != null)
                      ColoredBox(
                        color: scheme.surface,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(IconsaxPlusLinear.wifi_square, size: 48, color: scheme.error),
                                const SizedBox(height: 12),
                                Text(
                                  'Không tải được ${ServerStore.label(widget.server)}',
                                  style: Theme.of(context).textTheme.titleMedium,
                                ),
                                const SizedBox(height: 4),
                                Text(_loadError!, textAlign: TextAlign.center),
                                const SizedBox(height: 16),
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    FilledButton.icon(
                                      onPressed: _external ? _openWindow : () => _web.reload(),
                                      icon: const Icon(IconsaxPlusLinear.refresh),
                                      label: const Text('Thử lại'),
                                    ),
                                    OutlinedButton(onPressed: _changeServer, child: const Text('Đổi máy chủ')),
                                    if (!isTvDevice)
                                      OutlinedButton.icon(
                                        onPressed: () => DownloadsScreen.open(context),
                                        icon: const Icon(IconsaxPlusLinear.document_download),
                                        label: const Text('Phim đã tải'),
                                      ),
                                    if (isDesktop) TextButton(onPressed: _showLog, child: const Text('Nhật ký')),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _webView() => WebViewWidget(controller: _web);

  /// Main window while the web UI is in its own window.
  Widget _windowPanel(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // one window: seen only behind what steps in front of the page, and while the page loads (again). On Windows the
    // page's own window lies over this from the start: nothing may move here, it would only take time from the page
    if (!_placed || WebWindowNative.embedded) {
      return Center(child: _retrying || !_placed && !Platform.isWindows ? const CircularProgressIndicator() : null);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: _window!.isOpen,
      builder: (context, open, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(IconsaxPlusLinear.global, size: 48, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 16),
              Text(open ? 'Trang web đang mở ở cửa sổ riêng' : 'Cửa sổ web đã đóng', style: text.titleLarge),
              const SizedBox(height: 8),
              Text(
                'Duyệt phim trong cửa sổ đó. Bấm ▶ trên phim thì trình phát mở ở cửa sổ này.',
                style: text.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: _home,
                icon: const Icon(IconsaxPlusLinear.export_3),
                label: Text(open ? 'Về trang chủ' : 'Mở lại cửa sổ web'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    return SizedBox(
      height: 40,
      child: Row(
        children: [
          IconButton(
            tooltip: 'Quay lại',
            iconSize: 20,
            onPressed: _goBack,
            icon: const Icon(IconsaxPlusLinear.arrow_left_1),
          ),
          IconButton(tooltip: 'Trang chủ', iconSize: 20, onPressed: _home, icon: const Icon(IconsaxPlusLinear.home_2)),
          IconButton(tooltip: 'Tải lại', iconSize: 20, onPressed: _reload, icon: const Icon(IconsaxPlusLinear.refresh)),
          const SizedBox(width: 8),
          Icon(widget.server.scheme == 'https' ? IconsaxPlusLinear.lock_1 : IconsaxPlusLinear.unlock, size: 16),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              ServerStore.label(widget.server),
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge,
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Tuỳ chọn',
            icon: const Icon(IconsaxPlusLinear.more, size: 20),
            onSelected: _onMenu,
            itemBuilder: (_) => [
              for (final (value, icon, title, subtitle) in [
                ('signout', IconsaxPlusLinear.logout, 'Đăng xuất', null),
                ('server', IconsaxPlusLinear.global_edit, 'Đổi máy chủ', null),
                ('update', IconsaxPlusLinear.refresh_circle, 'Kiểm tra cập nhật', _version.isEmpty ? null : 'Bản $_version'),
                ..._tvMenu,
                if (Platform.isWindows)
                  (
                    'web-window',
                    IconsaxPlusLinear.export_3,
                    _external ? 'Hiện web trong cửa sổ app' : 'Mở web ở cửa sổ riêng',
                    'Áp dụng khi mở lại app',
                  ),
                ('player-settings', IconsaxPlusLinear.setting_2, 'Cài đặt trình phát', null),
                ('log', IconsaxPlusLinear.document_text, 'Nhật ký', null),
              ])
                PopupMenuItem(
                  value: value,
                  child: ListTile(
                    leading: Icon(icon),
                    title: Text(title),
                    subtitle: subtitle == null ? null : Text(subtitle),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Leaves the app on Android. Flutter's `SystemNavigator.pop` only simulates Back on recent Android
/// embeddings, and the main screen intercepts Back (it opens the menu), so the native side closes the
/// task itself; `SystemNavigator.pop` stays as the fallback for older builds of the native code.
class SystemNavigatorPop {
  static Future<void> pop() async {
    if (!Platform.isAndroid) return;
    try {
      final ok = await appChannel.invokeMethod<bool>('quit');
      if (ok == true) return;
    } catch (e) {
      appLog('quit: native: $e');
    }
    await const MethodChannel('flutter/platform').invokeMethod<void>('SystemNavigator.pop');
  }
}

/// "Tìm TV trong mạng": lists TVs answering the LAN broadcast; tapping one
/// fills in its address (the code on the TV is still needed).
class _TvFinder extends StatefulWidget {
  const _TvFinder({required this.onPick});
  final ValueChanged<FoundTv> onPick;

  @override
  State<_TvFinder> createState() => _TvFinderState();
}

class _TvFinderState extends State<_TvFinder> {
  bool _busy = false;
  List<FoundTv>? _found;

  Future<void> _scan() async {
    setState(() => _busy = true);
    final found = await discoverTvs();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _found = found;
    });
    if (found.length == 1) widget.onPick(found.first);
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextButton.icon(
          onPressed: _busy ? null : _scan,
          icon: _busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(IconsaxPlusLinear.search_normal_1, size: 18),
          label: const Text('Tìm TV trong mạng'),
        ),
        if (found != null && found.isEmpty)
          const Text('Không thấy TV nào. TV phải đang mở app, cùng mạng Wi-Fi.', style: TextStyle(fontSize: 12)),
        for (final tv in found ?? const <FoundTv>[])
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(IconsaxPlusLinear.monitor, size: 20),
            title: Text(tv.name),
            subtitle: Text('${tv.host}:${tv.port}'),
            onTap: () => widget.onPick(tv),
          ),
      ],
    );
  }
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

class _Pick {
  _Pick(this.what, this.onPicked, this.closed);
  final String what;
  final void Function(PlayRequest request) onPicked;
  final void Function() closed;
}

class _PagePicker implements PageBrowser {
  _PagePicker(this._s);
  final _BrowserScreenState _s;

  @override
  bool get available => _s.mounted && _s._pickable;

  @override
  void begin(String what, void Function(PlayRequest request) onPicked, void Function() onClosed) {
    _s._pick = _Pick(what, onPicked, () {
      _s._pick = null;
      onClosed();
    });
    unawaited(_s._place());
  }

  @override
  void end() {
    if (_s._pick == null) return;
    _s._pick = null;
    if (_s.mounted) unawaited(_s._place());
  }
}
