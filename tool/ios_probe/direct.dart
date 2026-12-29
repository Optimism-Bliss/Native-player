// Probe (test branch only) of the iOS output that shows decoded pictures directly. Host side: host.py.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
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

Future<int> host(String path, [Map<String, String> q = const {}]) async {
  try {
    final r = await (await _http.getUrl(Uri.parse('$base/$path').replace(queryParameters: q.isEmpty ? null : q))).close();
    await r.drain<void>();
    return r.statusCode;
  } catch (e) {
    print('PROBE host error $e');
    return 0;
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
    'pos=${await prop('time-pos')} vo=${await prop('current-vo')} hwdec=${await prop('hwdec-current')} '
    'fmt=${await prop('video-params/pixelformat')}/${await prop('video-params/hw-pixelformat')} '
    'gamma=${await prop('video-params/gamma')} osd=${await prop('osd-width')}x${await prop('osd-height')} '
    'margins=${await prop('osd-dimensions/ml')},${await prop('osd-dimensions/mt')} '
    'drops=${await prop('frame-drop-count')}/${await prop('decoder-frame-drop-count')} late=${await prop('vo-delayed-frame-count')}';

Future<void> shot(String n) async {
  await wait(900);
  await host('shot', {'name': n});
  await log('shot $n  ${await state()}');
}

Future<void> trip(String name) async {
  await log('--- $name: before  ${await state()}');
  unawaited(host('trip', {'name': name}));
  var inPip = 0;
  final sw = Stopwatch()..start();
  while (sw.elapsed < const Duration(seconds: 150)) {
    await wait(1000);
    if (Pip.active.value) inPip++;
    await log('$name  ${await state()}');
    if (await host('tripdone', {'name': name}) == 200) break;
  }
  await log('$name END  pipTicks=$inPip  ${await state()}');
}

Future<void> open(String file, {Duration start = Duration.zero}) async {
  await log('=== open $file');
  unawaited(
    nav.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          request: PlayRequest(
            queue: [QueueItem(key: file, url: Uri.parse('$base/media/$file'), title: file)],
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

Future<void> close() async {
  for (var i = 0; i < 300 && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed; i++) {
    await wait(100);
  }
  nav.currentState!.pop();
  await wait(3000);
}

/// Draws subtitles into the picture as in the small window, whose content a simulator cannot show.
Future<void> small(bool on) async =>
    const MethodChannel('media_kit_video/layer').invokeMethod<void>('small', {'handle': '${await player.handle}', 'on': on});

Future<void> upload() async {
  try {
    final r = await _http.postUrl(Uri.parse('$base/app.log'));
    final data = await File(logFilePath).readAsBytes();
    r.contentLength = data.length;
    r.add(data);
    await (await r.close()).drain<void>();
  } catch (e) {
    await log('upload: $e');
  }
}

Future<void> run() async {
  await wait(1500);
  await log('pip available=${Pip.available} hasNext=${MpvLibrary.hasNext} next=${MpvLibrary.next} direct=${MpvLibrary.direct}');
  Pip.active.addListener(() => log('EVENT pip=${Pip.active.value}'));

  const part = String.fromEnvironment('PART', defaultValue: 'all');
  if (part == 'gpu') return drawn();

  await open('scope.mkv', start: const Duration(seconds: 15));
  await shot('a_play');
  await player.pause();
  await player.seek(const Duration(seconds: 31));
  await shot('a_paused_seek');
  await small(true);
  await shot('a_paused_burned');
  await player.play();
  await shot('a_play_burned');
  await small(false);
  await shot('a_play_again');
  await mpv.setProperty('panscan', '1');
  await shot('a_cover');
  await mpv.setProperty('panscan', '0');
  await mpv.setProperty('keepaspect', 'no');
  await shot('a_stretch');
  await mpv.setProperty('keepaspect', 'yes');
  await mpv.setProperty('hwdec', 'no');
  await shot('a_software');
  await small(true);
  await shot('a_software_burned');
  await small(false);
  await mpv.setProperty('hwdec', 'videotoolbox');
  await close();
  await upload();

  await open('ten.mkv');
  await shot('b_10bit');
  await mpv.setProperty('hwdec', 'no');
  await shot('b_10bit_software');
  await mpv.setProperty('hwdec', 'videotoolbox');
  await close();
  await open('hdrlong.mkv');
  await shot('c_hdr');
  await small(true);
  await shot('c_hdr_burned');
  await small(false);
  await close();
  await open('up.mp4');
  await shot('d_turned');
  await close();

  await open('wide.mkv', start: const Duration(seconds: 15));
  await shot('e_before');
  for (final n in ['e_pip1', 'e_pip2']) {
    await trip(n);
    await player.play();
    await shot('${n}_after');
  }
  PlayerSettings.autoPip = false;
  await player.pause();
  await player.play();
  await trip('e_off');
  await shot('e_off_paused');
  await player.play();
  await shot('e_off_play');
  await close();
  await upload();

  await host('done');
}

/// Drawn by mpv through MoltenVK.
Future<void> drawn() async {
  await open('wide.mkv', start: const Duration(seconds: 15));
  await shot('f_before');
  await mpv.setProperty('msg-level', 'all=v');
  await log('gpu-next next');
  await mpv.setProperty('saturation', '-50');
  await PlayerHostProbe.colours(true);
  await shot('f_drawn');
  await mpv.setProperty('saturation', '0');
  await PlayerHostProbe.colours(false);
  await shot('f_direct_again');
  await close();
  await upload();
  await host('done');
}

/// The controller of the page on the screen.
abstract final class PlayerHostProbe {
  static Future<void> colours(bool on) async {
    final c = await (await PlayerHost.existing!).video!.platform.future;
    await (c as dynamic).setVoOverride(on ? 'gpu-next' : null);
  }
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
    await upload();
    await host('done');
  }));
}
