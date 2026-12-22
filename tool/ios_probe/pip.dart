// Picture in Picture probe (test branch only): the app's real player on a simulator, sent to the background and back.
// Host side: host.py.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/mpv_library.dart';
import 'package:torbox_strm_player/player/pip.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/subtitle_style.dart';
import 'package:torbox_strm_player/theme.dart';
import 'package:torbox_strm_player/util/log.dart';

const base = 'http://127.0.0.1:8765';
final _http = HttpClient();
final nav = GlobalKey<NavigatorState>();
late NativePlayer mpv;
late Player player;

Future<void> host(String path, [Map<String, String> q = const {}]) async {
  try {
    final r = await _http.getUrl(Uri.parse('$base/$path').replace(queryParameters: q.isEmpty ? null : q));
    await (await r.close()).drain<void>();
  } catch (e) {
    print('PROBE host error $e');
  }
}

Future<bool> tripDone(String name) async {
  try {
    final r = await (await _http.getUrl(Uri.parse('$base/tripdone?name=$name'))).close();
    await r.drain<void>();
    return r.statusCode == 200;
  } catch (_) {
    return false;
  }
}

Future<void> log(String m) async {
  final line = '${DateTime.now().toUtc().toIso8601String().substring(11, 21)} $m';
  print('PROBE $line');
  await host('log', {'m': line});
}

Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

Future<String> prop(String n) async {
  try {
    return await mpv.getProperty(n);
  } catch (_) {
    return '';
  }
}

Future<String> state() async =>
    'life=${WidgetsBinding.instance.lifecycleState?.name} pip=${Pip.active.value} playing=${player.state.playing} '
    'pos=${await prop('time-pos')} vid=${await prop('vid')} opt=${await prop('options/vid')} vo=${await prop('current-vo')} '
    'hwdec=${await prop('hwdec')}/${await prop('hwdec-current')} out=${await prop('osd-width')}x${await prop('osd-height')} '
    'drops=${await prop('frame-drop-count')} subpos=${await prop('sub-pos')} pan=${await prop('panscan')}';

/// To another app and back, telling what happens every half second.
Future<void> trip(String name) async {
  await log('--- $name: before  ${await state()}');
  unawaited(host('trip', {'name': name}));
  var inPip = 0;
  final sw = Stopwatch()..start();
  while (sw.elapsed < const Duration(seconds: 150)) {
    await wait(500);
    if (Pip.active.value) inPip++;
    await log('$name  ${await state()}');
    if (await tripDone(name)) break;
  }
  await log('$name END  pipTicks=$inPip  ${await state()}');
}

Future<void> open(List<String> files, {Duration start = Duration.zero}) async {
  unawaited(
    nav.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          request: PlayRequest(
            queue: [for (final f in files) QueueItem(key: f, url: Uri.parse('$base/media/$f'), title: f)],
            index: 0,
            start: start,
          ),
          onProgress: (_, _, _) {},
          onClosed: (_) {},
        ),
      ),
    ),
  );
  for (var i = 0; i < 100 && PlayerHost.existing == null; i++) {
    await wait(100);
  }
  player = (await PlayerHost.existing!).player;
  mpv = player.platform as NativePlayer;
  for (var i = 0; i < 200 && player.state.position < start + const Duration(seconds: 2); i++) {
    await wait(100);
  }
  await wait(4500); // controls fade
}

/// Only on the screen: a page that is closed in the background goes away later, over the next film.
Future<void> close() async {
  for (var i = 0; i < 300 && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed; i++) {
    await wait(100);
  }
  nav.currentState!.pop();
  await wait(4000);
}

Future<void> run() async {
  await wait(1500);
  await log('pip available=${Pip.available} next=${MpvLibrary.next}');
  Pip.active.addListener(() => log('EVENT pip=${Pip.active.value}'));

  // the same without the small window: what the simulator itself does to the screen
  PlayerSettings.autoPip = false;
  await open(['wide.mkv'], start: const Duration(seconds: 15));
  await host('shot', {'name': 'n_before'});
  for (final n in ['n_off1', 'n_off2']) {
    await trip(n);
    await player.play();
    await wait(1500);
    await host('shot', {'name': '${n}_play'});
  }
  await close();

  PlayerSettings.autoPip = true;
  await open(['wide.mkv'], start: const Duration(seconds: 15));
  await host('shot', {'name': 'a_before'});
  for (final n in ['a_pip1', 'a_pip2', 'a_pip3']) {
    await trip(n);
    await wait(1500);
    await host('shot', {'name': '${n}_after'});
  }
  await player.pause();
  await wait(800);
  await trip('d_paused');
  await close();

  await open(['hdrlong.mkv']);
  await log('hdr gamma=${await prop('video-params/gamma')} fmt=${await prop('video-params/pixelformat')}');
  await host('shot', {'name': 'e_before'});
  await trip('e_hdr');
  await wait(1500);
  await host('shot', {'name': 'e_hdr_after'});
  await close();
  await log('closed: pip=${Pip.active.value}');

  try {
    final r = await _http.postUrl(Uri.parse('$base/app.log'));
    final data = await File(logFilePath).readAsBytes();
    r.contentLength = data.length;
    r.add(data);
    await (await r.close()).drain<void>();
  } catch (e) {
    await log('upload: $e');
  }
  await host('done');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  androidLogDir = (await getApplicationSupportDirectory()).path;
  await SubtitleStyle.load();
  await PlayerSettings.load();
  MpvLibrary.ensureInitialized();
  await Pip.prepare();
  runApp(
    MaterialApp(navigatorKey: nav, theme: buildTheme(), debugShowCheckedModeBanner: false, home: const Scaffold(backgroundColor: Colors.black)),
  );
  unawaited(run().catchError((Object e, StackTrace s) async {
    await log('FAILED $e\n$s');
    await host('done');
  }));
}
