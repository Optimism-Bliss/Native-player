import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'mobile_start.dart';
import 'screens/role_screen.dart';
import 'settings.dart';
import 'theme.dart';
import 'util/fullscreen.dart';
import 'util/log.dart';
import 'util/quit.dart';
import 'util/start_up.dart';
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
  StartUp.mark('dart');
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    appLog('flutter: ${details.exceptionAsString()}\n${details.stack}');
  };
  if (Platform.isAndroid || Platform.isIOS) return runApp(TorboxStrmApp(server: await startMobile(args)));
  appLog('start ${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
  if (Platform.isWindows) {
    // the runner has made the window, and shown it with the page in it (windows/runner/start_up.cpp)
    await windowManager.ensureInitialized();
    await AppQuit.watchCloseButton();
    await windowManager.setMinimumSize(const Size(720, 480));
    appWindowShown.complete();
  } else if (isDesktop) {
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
  await detectTv();
  await TvPlaybackPrefs.load();
  await SubtitleStyle.load();
  await PlayerSettings.load();
  await EpisodeNews.load();
  if (!Platform.isWindows) MpvLibrary.ensureInitialized(); // there: StartUp.loadPlayer
  final server = await ServerStore.load();
  if (server == null || isTvDevice || roleUnset) StartUp.dropPage();
  runApp(TorboxStrmApp(server: server));
  if (Platform.isWindows) Timer(const Duration(seconds: 15), StartUp.loadPlayer); // should no page come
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
