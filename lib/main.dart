import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'package:webview_all_windows/webview_all_windows.dart';

import 'mobile_start.dart';
import 'screens/role_screen.dart';
import 'settings.dart';
import 'theme.dart';
import 'util/fullscreen.dart';
import 'util/log.dart';
import 'util/quit.dart';
import 'util/tv_mode.dart';
import 'news/episode_news.dart';
import 'util/window_frame.dart';
import 'player/mpv_library.dart';
import 'player/player_settings.dart';
import 'player/subtitle_style.dart';
import 'player/tv_playback_prefs.dart';

Future<void> main(List<String> args) async {
  runZonedGuarded(() => _start(args), (error, stack) => appLog('uncaught: $error\n$stack'));
}

Future<void> _start(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    appLog('flutter: ${details.exceptionAsString()}\n${details.stack}');
  };
  if (Platform.isAndroid || Platform.isIOS) return runApp(TorboxStrmApp(server: await startMobile(args)));
  appLog('start ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
  if (isDesktop) {
    await windowManager.ensureInitialized();
    await AppQuit.watchCloseButton();
    // Not awaited: the Linux runner only maps the window after Flutter's first
    // frame, so waiting here before runApp() would deadlock.
    unawaited(
      windowManager.waitUntilReadyToShow(
        const WindowOptions(title: 'TorBox STRM', minimumSize: Size(720, 480), size: Size(1280, 800), center: true),
        () async {
          await windowManager.show();
          await windowManager.focus();
          if (!appWindowShown.isCompleted) appWindowShown.complete();
        },
      ),
    );
  }
  if (Platform.isWindows) await prepareWindowsWebView();
  await detectTv();
  await TvPlaybackPrefs.load();
  await SubtitleStyle.load();
  await PlayerSettings.load();
  await EpisodeNews.load();
  MpvLibrary.ensureInitialized();
  final server = await ServerStore.load();
  runApp(TorboxStrmApp(server: server));
}

class TorboxStrmApp extends StatelessWidget {
  const TorboxStrmApp({super.key, this.server});
  final Uri? server;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TorBox STRM',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      builder: (_, child) => WindowFrame(child: child!),
      home: roleUnset ? RoleScreen(server: server) : RoleScreen.homeFor(server),
    );
  }
}

/// WebView2 keeps its profile in a folder we own (not next to the exe, which
/// may be read-only), and a missing runtime is reported instead of a blank page.
Future<void> prepareWindowsWebView() async {
  try {
    final version = await WindowsWebViewController.getWebViewVersion();
    appLog('WebView2 runtime: ${version ?? 'missing'}');
    if (version == null || version.isEmpty) {
      webViewProblem = 'Máy chưa có Microsoft Edge WebView2 Runtime. Tải tại https://go.microsoft.com/fwlink/p/?LinkId=2124703 rồi mở lại app.';
      return;
    }
    final data = '${Platform.environment['LOCALAPPDATA']}\\TorBoxSTRM\\WebView2';
    await WindowsWebViewController.ensureEnvironment(userDataPath: data);
  } catch (e, st) {
    appLog('WebView2 setup failed: $e\n$st');
    webViewProblem = 'Không khởi tạo được WebView2: $e';
  }
}
