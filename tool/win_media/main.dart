// Test branch only: the real player screen on Windows; drive.py presses the buttons from outside.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/mpv_library.dart';
import 'package:torbox_strm_player/player/media_controls.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/subtitle_style.dart';
import 'package:torbox_strm_player/theme.dart';
import 'package:torbox_strm_player/util/log.dart';
import 'package:torbox_strm_player/util/quit.dart';

final nav = GlobalKey<NavigatorState>();
final dir = Platform.environment['PROBE_DIR']!;
void say(String m) => File('$dir/app.txt').writeAsStringSync('${DateTime.now().toIso8601String().substring(11, 23)} $m\n', mode: FileMode.append, flush: true);
Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Future<void> run() async {
  await wait(1500);
  QueueItem item(String f, String t) => QueueItem(key: f, url: Uri.file('$dir/media/$f', windows: true), title: t);
  unawaited(nav.currentState!.push(PageRouteBuilder<void>(
    pageBuilder: (_, _, _) => PlayerScreen(
      request: PlayRequest(queue: [item('a.mkv', 'Tập 1: Mở đầu'), item('b.mkv', 'Tập 2')], index: 0, start: Duration.zero, title: 'Phim thử', poster: '/rCzpDGLbOoPwLjy3OAm5NUPOTrC.jpg'),
      onProgress: (_, _, _) {},
      onClosed: (_) {},
    ),
  )));
  while (PlayerHost.existing == null) {
    await wait(100);
  }
  final p = (await PlayerHost.existing!).player;
  p.stream.playing.listen((v) => say('playing=$v'));
  Timer.periodic(const Duration(milliseconds: 200), (_) {
    final s = p.state;
    try {
      File('$dir/state.json').writeAsStringSync(jsonEncode({'playing': s.playing, 'pos': s.position.inMilliseconds / 1000, 'len': s.duration.inMilliseconds / 1000, 'file': s.playlist.medias.isEmpty ? '' : s.playlist.medias.first.uri.split('/').last}), flush: true);
    } catch (_) {}
  });
  for (;;) {
    await wait(200);
    final f = File('$dir/cmd.txt');
    if (!f.existsSync()) continue;
    final c = f.readAsStringSync().trim();
    if (c.isEmpty) continue;
    f.deleteSync();
    say('cmd $c');
    switch (c) {
      case 'hide-title':
        PlayerSettings.lockControls = LockControls.untitled;
        MediaControls.refresh();
      case 'off':
        PlayerSettings.lockControls = LockControls.off;
        MediaControls.refresh();
      case 'full':
        PlayerSettings.lockControls = LockControls.full;
        MediaControls.refresh();
      case 'close':
        nav.currentState!.pop();
      case 'quit':
        File(logFilePath).copySync('$dir/log.txt');
        await windowManager.destroy();
      case 'x':
        File(logFilePath).copySync('$dir/log.txt');
        await windowManager.close();
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  await SubtitleStyle.load();
  await PlayerSettings.load();
  PlayerSettings.lockControls = Platform.environment['PROBE_OFF'] == '1' ? LockControls.off : LockControls.full;
  await AppQuit.watchCloseButton();
  MpvLibrary.ensureInitialized();
  unawaited(windowManager.waitUntilReadyToShow(const WindowOptions(title: 'TorBox STRM', size: Size(1000, 700), center: true), () async {
    await windowManager.show();
    await windowManager.focus();
  }));
  runApp(MaterialApp(navigatorKey: nav, theme: buildTheme(), home: const Scaffold(backgroundColor: Colors.black)));
  unawaited(run().catchError((Object e, StackTrace s) => say('FAILED $e\n$s')));
}
