// Player probe on Windows (test branch only): the app's real player screen on generated clips. Host side: host.py.
// PROBE_RENDERER = auto | gpuNext | legacy.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/mpv_library.dart';
import 'package:torbox_strm_player/player/hdr/renderer.dart';
import 'package:torbox_strm_player/player/picture_tuning.dart';
import 'package:torbox_strm_player/player/pip.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/subtitle_style.dart';
import 'package:torbox_strm_player/theme.dart';
import 'package:torbox_strm_player/util/fullscreen.dart';
import 'package:torbox_strm_player/util/log.dart';
import 'package:torbox_strm_player/util/quit.dart';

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

Future<void> open(String file, {Duration start = Duration.zero, int settle = 4500}) async {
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
  await wait(settle); // controls fade
}

Future<void> close([int settle = 3000]) async {
  for (var i = 0; i < 300 && WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed; i++) {
    await wait(100);
  }
  nav.currentState!.pop();
  await wait(settle);
}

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


String get mb => '${ProcessInfo.currentRss >> 20} MB';

/// Size mpv draws at against the picture area in screen pixels: the same = subtitles have the pixels of the screen.
Future<void> size(String n) async {
  final v = WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
  final r = (await PlayerHost.existing!).video?.rect.value?.size;
  final ok = r != null && (r.width - v.width).abs() < 0.6 && (r.height - v.height).abs() < 0.6;
  await log('SIZE ${ok ? 'ok  ' : 'DIFF'} $n film=${player.state.width}x${player.state.height} texture=${r?.width.round()}x${r?.height.round()} '
      'osd=${await prop('osd-width')}x${await prop('osd-height')} view=${v.width.round()}x${v.height.round()}');
}

Future<void> run() async {
  await wait(1500);
  await log('renderer=${PlayerSettings.renderer.name} $mb');

  // a film smaller than the window, without sharpening
  await open('small.mkv', start: const Duration(seconds: 15));
  await size('small');
  await shot('s_window');
  await windowManager.setFullScreen(true);
  await wait(1500);
  await size('small fullscreen');
  await shot('s_fullscreen');
  await windowManager.setFullScreen(false);
  await wait(1500);
  await size('small windowed');
  for (var i = 0; i < 150; i++) {
    await windowManager.setSize(Size(1160.0 - (i % 50) * 8, 760.0 - (i % 50) * 5));
    await wait(40);
  }
  await wait(1500);
  await size('small dragged');
  await shot('s_dragged');
  await windowManager.setSize(const Size(1101, 741));
  await wait(1500);
  await size('small odd');
  await shot('s_odd');
  await player.pause();
  await windowManager.setSize(const Size(1000, 700));
  await wait(1500);
  await size('small paused');
  await shot('s_paused');
  await close();

  await open('scope.mkv', start: const Duration(seconds: 15));
  await log('request=${await prop('user-data/torbox/renderer-request')} got=${await prop('user-data/torbox/renderer')} note=${await prop('user-data/torbox/renderer-note')} ${await prop('mpv-version')}');
  await shot('a_play');
  await player.pause();
  await player.seek(const Duration(seconds: 31));
  await shot('a_paused_seek');
  for (final (w, h) in [(900.0, 800.0), (1240.0, 560.0), (720.0, 480.0), (1280.0, 720.0)]) {
    await windowManager.setSize(Size(w, h));
    await wait(700);
  }
  await shot('a_paused_resized');
  await player.play();
  // dragging a window edge
  for (var i = 0; i < 60; i++) {
    await windowManager.setSize(Size(760.0 + i * 8, 500.0 + i * 3));
    await wait(16);
  }
  await shot('a_dragged');
  await windowManager.setFullScreen(true);
  await shot('a_fullscreen');
  await windowManager.setFullScreen(false);
  await shot('a_windowed');
  await windowManager.minimize();
  await wait(2500);
  await windowManager.restore();
  await shot('a_restored');
  final group = PictureTuning(sharpen: Sharpen.film);
  await group.save('scope.mkv');
  await close();
  await upload();

  await open('scope.mkv', start: const Duration(seconds: 15));
  await shot('b_sharp_film');
  // sharpening follows the window size: a new texture for every step
  for (var i = 0; i < 150; i++) {
    await windowManager.setSize(Size(1160.0 - (i % 50) * 8, 760.0 - (i % 50) * 5));
    await wait(40);
  }
  await wait(1500);
  await shot('b_sharp_dragged');
  await close();
  await const PictureTuning(sharpen: Sharpen.animeLight, saturation: 30).save('wide.mkv');
  await open('wide.mkv', start: const Duration(seconds: 15));
  await shot('b_sharp_anime');
  await log('shaders=${await prop('glsl-shaders')}');
  await close();
  await const PictureTuning().save('wide.mkv');

  await open('ten.mkv');
  await shot('c_10bit');
  await close();
  await open('hdrlong.mkv');
  await shot('c_hdr');
  await close();
  await open('up.mp4');
  await shot('c_turned');
  await close();

  final before = ProcessInfo.currentRss;
  for (var i = 0; i < 40; i++) {
    await open(const ['wide.mkv', 'scope.mkv', 'up.mp4', 'ten.mkv'][i % 4], start: Duration(seconds: 5 + i % 9), settle: 300);
    await close(500);
    await log('open/close $i $mb');
  }
  await log('growth over 40 films: ${(ProcessInfo.currentRss - before) >> 20} MB');
  await open('wide.mkv');
  await shot('d_last');
  // the window closes while a film plays, as with the X button
  await upload();
  await host('done');
  await wait(500);
  await windowManager.close();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await windowManager.ensureInitialized();
  await AppQuit.watchCloseButton();
  await SubtitleStyle.load();
  await PlayerSettings.load();
  PlayerSettings.renderer = VideoRenderer.parse(Platform.environment['PROBE_RENDERER']);
  MpvLibrary.ensureInitialized();
  unawaited(windowManager.waitUntilReadyToShow(const WindowOptions(title: 'TorBox STRM', size: Size(1000, 700), center: true), () async {
    await windowManager.show();
    await windowManager.focus();
    if (!appWindowShown.isCompleted) appWindowShown.complete();
  }));
  runApp(
    MaterialApp(navigatorKey: nav, theme: buildTheme(), debugShowCheckedModeBanner: false, home: const Scaffold(backgroundColor: Colors.black)),
  );
  unawaited(run().catchError((Object e, StackTrace s) async {
    await log('FAILED $e\n$s');
    await upload();
    await host('done');
  }));
}
