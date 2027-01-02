// Player probe (test branch only): opens the app's real player screen on a generated clip, changes the picture mode /
// rotates / enters PiP through the real buttons, and measures how long the picture stands still each time.
// Host side: host.py. mpv's own log (vo re-creation, seeks, decoder opens) is uploaded at the end.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/renderer.dart';
import 'package:torbox_strm_player/player/pip.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/tv_playback_prefs.dart';
import 'package:torbox_strm_player/player/subtitle_style.dart';
import 'package:torbox_strm_player/theme.dart';
import 'package:torbox_strm_player/util/log.dart';

const base = 'http://127.0.0.1:8765';
final _http = HttpClient();

Future<void> host(String path, [Map<String, String> q = const {}]) async {
  try {
    final r = await _http.getUrl(Uri.parse('$base/$path').replace(queryParameters: q.isEmpty ? null : q));
    await (await r.close()).drain<void>();
  } catch (e) {
    print('PROBE host error $e');
  }
}

Future<void> log(String m) async {
  print('PROBE $m');
  await host('log', {'m': m});
}

Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

final nav = GlobalKey<NavigatorState>();

T? find<T extends Widget>(bool Function(T) test) {
  T? r;
  void visit(Element e) {
    if (r != null) return;
    final w = e.widget;
    if (w is T && test(w)) {
      r = w;
      return;
    }
    e.visitChildren(visit);
  }

  WidgetsBinding.instance.rootElement!.visitChildren(visit);
  return r;
}

bool press(String tooltip) {
  final b = find<IconButton>((b) => b.tooltip?.startsWith(tooltip) ?? false);
  b?.onPressed?.call();
  return b != null;
}

/// Two real fingers on the picture, [factor] further apart at the end, both moved by [move].
Future<void> pinch(double factor, {Offset move = Offset.zero}) async {
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  final mid = (view.physicalSize / view.devicePixelRatio).center(Offset.zero);
  final start = factor >= 1 ? 60.0 : 180.0;
  Offset at(int side, double t) => mid + Offset(side * start * (1 + (factor - 1) * t), 0) + move * t;
  final last = [at(-1, 0), at(1, 0)];
  void send(PointerEvent e) => GestureBinding.instance.handlePointerEvent(e);
  _pointer += 2;
  for (var i = 0; i < 2; i++) {
    send(PointerDownEvent(pointer: _pointer + i, position: last[i], viewId: view.viewId));
  }
  for (var step = 1; step <= 30; step++) {
    await wait(16);
    for (var i = 0; i < 2; i++) {
      final p = at(i * 2 - 1, step / 30);
      send(PointerMoveEvent(pointer: _pointer + i, position: p, delta: p - last[i], viewId: view.viewId));
      last[i] = p;
    }
  }
  for (var i = 0; i < 2; i++) {
    send(PointerUpEvent(pointer: _pointer + i, position: last[i], viewId: view.viewId));
  }
  await wait(1200);
}

int _pointer = 900;

late NativePlayer mpv;
late Player player;

Future<String> prop(String n) async {
  try {
    return await mpv.getProperty(n);
  } catch (_) {
    return '';
  }
}

final results = <String, List<int>>{};
final uiFrames = <int>[];

/// Runs [act] and samples the playback clock for [ms]: longest time it did not move = picture freeze.
Future<void> measure(String name, Future<void> Function() act, {int ms = 1500, bool record = true}) async {
  await mpv.setProperty('user-data/probe', name); // shows up in mpv's log
  final d0 = int.tryParse(await prop('frame-drop-count')) ?? 0;
  final v0 = int.tryParse(await prop('vo-delayed-frame-count')) ?? 0;
  uiFrames.clear();
  final sw = Stopwatch()..start();
  var last = await prop('time-pos'), lastAt = 0, stall = 0, back = 0.0;
  final done = act();
  while (sw.elapsedMilliseconds < ms) {
    await wait(12);
    final t = await prop('time-pos');
    final now = sw.elapsedMilliseconds;
    if (t != last && t.isNotEmpty) {
      final step = (double.tryParse(t) ?? 0) - (double.tryParse(last) ?? 0);
      if (step < back) back = step;
      stall = max(stall, now - lastAt);
      last = t;
      lastAt = now;
    }
  }
  stall = max(stall, sw.elapsedMilliseconds - lastAt);
  await done;
  final drops = (int.tryParse(await prop('frame-drop-count')) ?? 0) - d0;
  final delayed = (int.tryParse(await prop('vo-delayed-frame-count')) ?? 0) - v0;
  final ui = uiFrames.isEmpty ? 0 : uiFrames.reduce(max);
  if (record) (results[name] ??= []).add(stall);
  await log(
    '${name.padRight(22)} freeze=${stall}ms drops=$drops delayed=$delayed back=${back.toStringAsFixed(2)}s '
    'uiMax=${ui}ms osd=${await prop('osd-width')}x${await prop('osd-height')}',
  );
}

Future<void> fit(String label) async {
  if (!press('Tỉ lệ khung hình')) return log('!! no fit button');
  for (var i = 0; i < 40; i++) {
    await wait(25);
    final t = find<ListTile>((t) => t.title is Text && (t.title! as Text).data == label);
    if (t != null) {
      t.onTap!();
      return;
    }
  }
  await log('!! no "$label" row');
}

Future<void> shot(String n) async {
  await wait(500);
  await host('shot', {'name': n});
}

Future<void> openPlayer(List<String> files, {Duration start = Duration.zero}) async {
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
  for (var i = 0; i < 300 && player.state.position < start + const Duration(seconds: 3); i++) {
    await wait(100);
  }
}

/// Size mpv draws at against the picture area in screen pixels: the same = subtitles have the pixels of the screen.
Future<void> size(String n, {bool same = true}) async {
  final v = WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
  final r = (await PlayerHost.existing!).video?.rect.value?.size;
  final ok = r != null && (r.width - v.width).abs() < 0.6 && (r.height - v.height).abs() < 0.6;
  await log('SIZE ${same ? (ok ? 'ok  ' : 'DIFF') : '--  '} $n film=${player.state.width}x${player.state.height} '
      'texture=${r?.width.round()}x${r?.height.round()} osd=${await prop('osd-width')}x${await prop('osd-height')} view=${v.width.round()}x${v.height.round()} pos=${await prop('time-pos')}');
}

/// A film smaller than the screen.
Future<void> small() async {
  await openPlayer(['small.mkv', 'scope.mkv'], start: const Duration(seconds: 15));
  await mpv.setProperty('log-file', '${(await getApplicationSupportDirectory()).path}/mpv.log');
  await wait(4500); // controls fade
  await size('small');
  await shot('small');
  await measure('small steady', () async {}, ms: 4000);
  for (final m in ['Lấp đầy', 'Kéo giãn', 'Vừa màn hình']) {
    await fit(m);
    await wait(700);
    await size('small $m');
  }
  await measure('small portrait', () async => press('Xem dọc'), ms: 2500);
  await size('small portrait');
  await shot('small_portrait');
  await measure('small landscape', () async => press('Xem ngang'), ms: 2500);
  await size('small landscape');
  await measure('small PiP enter', () async => log('pip ${await Pip.enter()}'), ms: 3000);
  await wait(1500);
  await size('small PiP', same: false);
  await shot('small_pip');
  await measure('small PiP leave', () => host('cmd', {'x': 'front'}), ms: 3000);
  await size('small after PiP');
  await player.pause();
  await wait(800);
  press('Xem dọc');
  await wait(1800);
  await size('small paused portrait');
  await shot('small_paused_portrait');
  press('Xem ngang');
  await wait(1800);
  await size('small paused landscape');
  await shot('small_paused');
  await player.play();
  await wait(800);
  if (!press('scope.mkv')) await log('!! no next button');
  await wait(4500);
  await size('small -> next');
  await shot('small_next');
  nav.currentState!.pop();
  await wait(900);
}

Future<void> run() async {
  await wait(1500);
  if (Platform.isAndroid) await small();
  await openPlayer(['wide.mkv', 'scope.mkv'], start: const Duration(seconds: 15));
  final dir = (await getApplicationSupportDirectory()).path;
  await mpv.setProperty('log-file', '$dir/mpv.log');
  await log(
    'mpv ${await prop('mpv-version')} vo=${await prop('current-vo')} hwdec=${await prop('hwdec-current')} '
    'pos=${player.state.position} video=${player.state.width}x${player.state.height}',
  );
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  await log('renderer setting ${PlayerSettings.renderer.name} sid=${await prop('sid')} sub="${await prop('sub-text')}"');
  await log('screen ${view.physicalSize} dpr ${view.devicePixelRatio}');

  await measure('steady', () async {});
  for (var i = 0; i < 2; i++) {
    for (final m in ['Lấp đầy', 'Kéo giãn', if (Platform.isAndroid) 'Tự do', 'Vừa màn hình']) {
      await measure('fit $m', () => fit(m));
      if (i == 0) await shot('play_${const {'Lấp đầy': 'cover', 'Kéo giãn': 'fill', 'Tự do': 'free', 'Vừa màn hình': 'fit'}[m]}');
    }
  }
  if (Platform.isAndroid) {
    Future<void> z(String n) async => log('$n zoom=${await prop('video-zoom')} pan=${await prop('video-pan-x')},${await prop('video-pan-y')} panscan=${await prop('panscan')} ${await prop('osd-dimensions')}');
    await pinch(1.8);
    await z('pinch 1.8');
    await shot('pinch_180');
    await pinch(1, move: const Offset(-120, 0));
    await pinch(1.1, move: const Offset(-150, 60));
    await z('pinch moved');
    await shot('pinch_moved');
    await pinch(0.3);
    await z('pinch back');
    await shot('pinch_back');
    await fit('Lấp đầy');
    await wait(400);
    await pinch(1.5);
    await z('from cover');
    await shot('pinch_from_cover');
    await pinch(0.3);
    await z('back again');
  }
  // fast switching: 12 changes in a row
  await measure('fast x12', () async {
    for (var i = 0; i < 12; i++) {
      await fit(i.isEven ? 'Lấp đầy' : 'Vừa màn hình');
      await wait(60);
    }
  }, ms: 4000);

  if (Platform.isAndroid) {
    for (var i = 0; i < 2; i++) {
      await measure('rotate portrait', () async => press('Xem dọc'), ms: 2500);
      if (i == 0) {
        await shot('portrait_fit');
        await measure('portrait cover', () => fit('Lấp đầy'));
        await shot('portrait_cover');
        await measure('portrait fit', () => fit('Vừa màn hình'));
      }
      await measure('rotate landscape', () async => press('Xem ngang'), ms: 2500);
      if (i == 0) await shot('landscape_again');
    }
    for (var i = 0; i < 2; i++) {
      await measure('PiP enter', () async => log('pip ${await Pip.enter()}'), ms: 3000);
      if (i == 0) await shot('pip');
      await measure('PiP leave', () => host('cmd', {'x': 'front'}), ms: 3000);
      if (i == 0) await shot('pip_after');
    }
  } else {
    for (var i = 0; i < 2; i++) {
      await measure('window 900x800', () => host('cmd', {'x': '900x800'}));
      if (i == 0) await shot('win_900x800');
      await measure('window 1400x700', () => host('cmd', {'x': '1400x700'}));
      if (i == 0) await shot('win_1400x700');
      await measure('window drag', () async {
        for (var w = 1400; w >= 800; w -= 20) {
          await host('cmd', {'x': '${w}x700'});
        }
        for (var w = 800; w <= 1280; w += 20) {
          await host('cmd', {'x': '${w}x720'});
        }
      }, ms: 5000);
      if (i == 0) await shot('win_drag_end');
    }
  }

  // paused: every change must still redraw the still frame
  await player.pause();
  await wait(800);
  await mpv.setProperty('user-data/probe', 'paused');
  final still = await prop('time-pos');
  await shot('paused_fit');
  await fit('Lấp đầy');
  await shot('paused_cover');
  await fit('Kéo giãn');
  await shot('paused_fill');
  await fit('Vừa màn hình');
  await shot('paused_fit2');
  if (Platform.isAndroid) {
    press('Xem dọc');
    await wait(1500);
    await shot('paused_portrait');
    press('Xem ngang');
    await wait(1500);
    await shot('paused_landscape');
  } else {
    await host('cmd', {'x': '800x860'});
    await wait(800);
    await log('paused window 800x860: osd=${await prop('osd-width')}x${await prop('osd-height')}');
    await shot('paused_win_tall');
    await fit('Lấp đầy');
    await shot('paused_win_tall_cover');
    await fit('Vừa màn hình');
    await host('cmd', {'x': '1280x720'});
    await wait(800);
    await shot('paused_win_wide');
  }
  await log('paused: $still -> ${await prop('time-pos')}');
  await player.play();
  await wait(1000);

  if (Platform.isAndroid) {
    // app in the background without PiP (screen paused first, so auto-PiP does not start), then back
    await player.pause();
    await wait(500);
    await host('cmd', {'x': 'home'});
    await wait(3000);
    await host('cmd', {'x': 'front'});
    await wait(2500);
    await shot('background_paused');
    await player.play();
    await measure('after background', () async {});
    await shot('background_play');
  }

  if (Platform.isAndroid) {
    Future<void> sound(String x, int ms) async {
      await host('cmd', {'x': x});
      await wait(ms);
      final a = await prop('time-pos');
      await wait(1000);
      await log('$x: playing=${player.state.playing} pause=${await prop('pause')} pos $a -> ${await prop('time-pos')}');
    }

    await sound('call', 4000);
    await shot('call');
    await sound('hangup', 5000);
    await host('cmd', {'x': 'front'});
    await wait(2500);
    await sound('noisy', 1500);
    await shot('after_noisy');
    await player.play();
    await wait(1500);
    await log('play again: playing=${player.state.playing} pause=${await prop('pause')}');
    // opened and closed again and again
    for (var i = 0; i < 8; i++) {
      nav.currentState!.pop();
      await wait(900);
      await openPlayer(['wide.mkv', 'scope.mkv'], start: Duration(seconds: 10 + i));
      await log('open $i: pos=${player.state.position} vo=${await prop('current-vo')} rss=${ProcessInfo.currentRss >> 20} MB');
    }
    await shot('reopened');
  }

  if (Platform.isAndroid) {
    nav.currentState!.pop();
    await wait(900);
    for (final (name, clip) in [('uhd60', 'uhd60.mp4'), ('uhd60tag', 'uhd60tag.mp4')]) {
    await openPlayer([clip], start: const Duration(seconds: 5));
    await log('$name 4K60: vo=${await prop('current-vo')} hwdec=${await prop('hwdec-current')} osd=${await prop('osd-width')}x${await prop('osd-height')} dscale=${await prop('dscale')} cscale=${await prop('cscale')} prim=${await prop('video-params/primaries')} mat=${await prop('video-params/colormatrix')}');
    await measure('4K60 $name', () async {}, ms: 8000);
    await log('$name 4K60 fps=${await prop('estimated-vf-fps')} drops=${await prop('frame-drop-count')}/${await prop('decoder-frame-drop-count')}');
    await shot(name);
    nav.currentState!.pop();
    await wait(900);
    }
    await openPlayer(['wide.mkv', 'scope.mkv'], start: const Duration(seconds: 15));
    await log('after 4K: hwdec=${await prop('hwdec-current')} dscale=${await prop('dscale')} cscale="${await prop('cscale')}"');
    await shot('after_uhd');
  }

  // next episode with another shape
  await fit('Vừa màn hình');
  await mpv.setProperty('user-data/probe', 'next');
  if (!press('scope.mkv')) await log('!! no next button');
  await wait(4500);
  await log('next: ${player.state.width}x${player.state.height} pos=${player.state.position} osd=${await prop('osd-width')}x${await prop('osd-height')}');
  await shot('next_scope');
  await measure('scope cover', () => fit('Lấp đầy'));
  await shot('next_scope_cover');

  await log('SUMMARY (longest picture freeze per action, ms)');
  for (final e in results.entries) {
    await log('  ${e.key.padRight(22)} ${e.value.join(' ')}');
  }
  await mpv.setProperty('log-file', '');
  for (final f in ['$dir/mpv.log', logFilePath]) {
    try {
      final r = await _http.postUrl(Uri.parse('$base/${f == logFilePath ? 'app.log' : 'mpv.log'}'));
      final data = await File(f).readAsBytes();
      r.contentLength = data.length;
      r.add(data);
      await (await r.close()).drain<void>();
    } catch (e) {
      await log('upload $f: $e');
    }
  }
  await host('done');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (Platform.isAndroid) androidLogDir = (await getApplicationSupportDirectory()).path;
  if (Platform.isLinux || Platform.isWindows) {
    await windowManager.ensureInitialized();
    unawaited(
      windowManager.waitUntilReadyToShow(const WindowOptions(title: 'TorBox STRM', size: Size(1280, 720)), () async {
        await windowManager.show();
      }),
    );
  }
  SchedulerBinding.instance.addTimingsCallback((l) {
    for (final t in l) {
      uiFrames.add(t.totalSpan.inMilliseconds);
    }
  });
  await SubtitleStyle.load();
  await PlayerSettings.load();
  // renderer chosen by the host (work/renderer.txt)
  try {
    final r = await (await _http.getUrl(Uri.parse('$base/renderer.txt'))).close();
    final name = (await utf8.decodeStream(r)).trim();
    await TvPlaybackPrefs.setCompat(name == 'copy');
    PlayerSettings.renderer = VideoRenderer.values.firstWhere((v) => v.name == name, orElse: () => VideoRenderer.auto);
  } catch (_) {}
  runApp(
    MaterialApp(navigatorKey: nav, theme: buildTheme(), debugShowCheckedModeBanner: false, home: const Scaffold(backgroundColor: Colors.black)),
  );
  unawaited(run().catchError((Object e, StackTrace s) async {
    await log('FAILED $e\n$s');
    await host('done');
  }));
}
