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
final clock = Stopwatch()..start();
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
  final line = '${(clock.elapsedMilliseconds / 1000).toStringAsFixed(2)} $m';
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
Future<void> trip(String name, {Future<void> Function()? during}) async {
  await log('--- $name: before  ${await state()}');
  unawaited(host('trip', {'name': name}));
  var inPip = 0;
  final sw = Stopwatch()..start();
  while (sw.elapsed < const Duration(seconds: 90)) {
    await wait(500);
    if (Pip.active.value && ++inPip == 5) await during?.call();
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

Future<void> run() async {
  await wait(1500);
  await log('pip available=${Pip.available} next=${MpvLibrary.next}');
  Pip.active.addListener(() => log('EVENT pip=${Pip.active.value}'));

  await open(['wide.mkv', 'scope.mkv'], start: const Duration(seconds: 15));
  await host('shot', {'name': 'a_before'});
  await trip('a_auto');
  // the controls are back and the picture moves again
  await trip('b_again');
  await trip('c_next', during: () async {
    await log('next episode');
    final next = PlayerHost.existing;
    await next; // same player
    nextEpisode();
  });

  await player.pause();
  await wait(800);
  await trip('d_paused');
  await player.play();
  await wait(1000);

  nav.currentState!.pop();
  await wait(1500);
  await open(['hdr10.mkv']);
  await mpv.setProperty('loop-file', 'inf');
  await log('hdr gamma=${await prop('video-params/gamma')} fmt=${await prop('video-params/pixelformat')}');
  await host('shot', {'name': 'e_before'});
  await trip('e_hdr');

  // closed while leaving is allowed again afterwards
  nav.currentState!.pop();
  await wait(1500);
  await log('closed: pip=${Pip.active.value}');
  await open(['scope.mkv']);
  await log('enter by hand: ${await Pip.enter()}');
  await wait(2500);
  await log('by hand  ${await state()}');
  await host('shot', {'name': 'f_by_hand'});
  await trip('f_hand');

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

void nextEpisode() {
  IconButton? found;
  void visit(Element e) {
    final w = e.widget;
    if (w is IconButton && (w.tooltip?.startsWith('scope.mkv') ?? false)) found ??= w;
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  if (found == null) log('!! no next button');
  found?.onPressed?.call();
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
