// Opening probe (test branch only): opens films with the app's real player screen from a server far away (network
// delay made by the host, tool/open_probe/net.sh) and logs how long each takes until the picture moves.
// Compiles against the released code too, so that both can be measured the same way.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/media3_player.dart';
import 'package:torbox_strm_player/player/mpv_library.dart';
import 'package:torbox_strm_player/player/page_link.dart';
import 'package:torbox_strm_player/player/playback_controller.dart';
import 'package:torbox_strm_player/player/player_host.dart';
import 'package:torbox_strm_player/player/player_screen.dart';
import 'package:torbox_strm_player/player/player_settings.dart';
import 'package:torbox_strm_player/player/subtitle_style.dart';
import 'package:torbox_strm_player/player/tv_playback_prefs.dart';
import 'package:torbox_strm_player/theme.dart';
import 'package:torbox_strm_player/util/fullscreen.dart';
import 'package:torbox_strm_player/util/log.dart';
import 'package:torbox_strm_player/util/tv_mode.dart';

const host = String.fromEnvironment('HOST', defaultValue: '10.0.2.2');

class _Trust extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(context)..badCertificateCallback = (_, _, _) => true;
}

final nav = GlobalKey<NavigatorState>();
Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
final _http = HttpClient();

Future<void> say(String m) async {
  print('PROBE $m');
  try {
    await (await (await _http.getUrl(Uri.parse('http://127.0.0.1:8765/log').replace(queryParameters: {'m': m}))).close()).drain<void>();
  } catch (_) {}
}

final results = <String, List<int>>{};

/// How long the app's own thread stood still: a timer that should fire every 10 ms, and the longest waits for it.
final _clock = Stopwatch()..start();
final _gaps = <(int, int)>[];
void watchGaps() {
  var last = _clock.elapsedMilliseconds;
  Timer.periodic(const Duration(milliseconds: 10), (_) {
    final now = _clock.elapsedMilliseconds;
    if (now - last > 40) _gaps.add((last, now - last));
    last = now;
  });
}

String gaps(int from, int to) {
  final v = [for (final (at, ms) in _gaps) if (at + ms > from && at < to) (at, ms)]..sort((a, b) => b.$2 - a.$2);
  return v.isEmpty ? 'không lần nào quá 40 ms' : v.take(6).map((g) => '${g.$2} ms lúc ${g.$1}').join(', ');
}
Future<void> took(String name, int ms, [String more = '']) async {
  (results[name] ??= []).add(ms);
  await say('$name $ms ms $more');
}

class Session {
  Session(this.c, this.remote, this.pressed);
  final PlaybackController c;
  final PlayerRemote remote;
  final Stopwatch pressed;
  Player get player => c.player;
}

QueueItem item(String f, {bool tls = true}) => QueueItem(
  key: '$f-key',
  url: Uri.parse('${tls ? 'https' : 'http'}://$host:${tls ? 8443 : 8081}/s/$f'),
  title: f,
);

/// [name]: what the time from the press to the moving picture is logged as.
Future<Session> open(String name, List<String> files, {int start = 0, bool tls = true}) async {
  final remote = PlayerRemote();
  final incoming = StreamController<Object>.broadcast();
  final watch = Stopwatch()..start();
  unawaited(
    nav.currentState!.push(
      playerRoute(
        () => PlayerScreen(
          remote: remote,
          // a page that answers late, as the real one does
          page: PageLink(
            incoming: incoming.stream,
            send: (e) async {
              if (e['type'] == 'subs') {
                Timer(const Duration(milliseconds: 2500), () => incoming.add(SubtitleList(key: e['key'] as String, list: const [])));
              }
            },
          ),
          request: PlayRequest(queue: [for (final f in files) item(f, tls: tls)], index: 0, start: Duration(seconds: start)),
          onProgress: (_, _, _) {},
          onClosed: (_) {},
        ),
      ),
    ),
  );
  while (remote.controller == null) {
    await wait(5);
  }
  final c = remote.controller!;
  if (tls && !TvPlaybackPrefs.nativePlayer) {
    while (PlayerHost.existing == null) {
      await wait(2);
    }
    // the certificate of the test server is its own
    final p = (await PlayerHost.existing!).player.platform;
    if (p is NativePlayer) {
      unawaited(p.setProperty('tls-verify', 'no'));
      unawaited(p.setProperty('log-file', '${(await getApplicationSupportDirectory()).path}/mpv.log'));
    }
  }
  while (!c.initialized) {
    await wait(5);
  }
  await moving(c, Duration(seconds: start));
  await took(name, watch.elapsedMilliseconds, 'at ${c.player.state.position} ${await c.prop('hwdec-current')} ${await c.prop('current-vo')}');
  return Session(c, remote, watch);
}

/// The film plays from about [from]: mpv is done seeking and its clock moves on (it tells the place asked for long
/// before there is a picture).
Future<void> moving(PlaybackController c, Duration from) async {
  final limit = Stopwatch()..start();
  var last = '';
  while (limit.elapsed < const Duration(seconds: 40)) {
    final s = c.player.state;
    if (c.error.value != null) return say('!! ${c.error.value}');
    final near = s.position > Duration.zero && (s.position - from).inSeconds.abs() < 15;
    if (c.isMedia3) {
      if (!c.opening.value && !s.buffering && near) return;
    } else if (near && await c.prop('seeking') == 'no') {
      final now = await c.prop('time-pos');
      if (last.isNotEmpty && now != last) return;
      last = now;
    }
    await wait(4);
  }
  await say('!! no picture');
}

Future<void> seek(Session s, String name, int to) async {
  final p = s.player.platform;
  final watch = Stopwatch()..start();
  await s.player.seek(Duration(seconds: to));
  if (p is NativePlayer) {
    await wait(10);
    while (await s.c.prop('seeking') != 'no' && watch.elapsedMilliseconds < 30000) {
      await wait(8);
    }
  } else {
    await wait(60);
    while ((s.player.state.buffering || (s.player.state.position.inSeconds - to).abs() > 15) && watch.elapsedMilliseconds < 30000) {
      await wait(8);
    }
  }
  await took(name, watch.elapsedMilliseconds, 'at ${s.player.state.position}');
}

/// The episode ends by itself and the next one follows: from the last picture to the first one.
Future<void> follow(String name) async {
  final s = await open('mở gần hết tập', ['ngan.mkv', 'film2.mkv'], start: 24);
  final end = Completer<void>();
  final watch = Stopwatch();
  final sub = s.player.stream.completed.listen((done) {
    if (!done || end.isCompleted) return;
    watch.start();
    end.complete();
  });
  await end.future.timeout(const Duration(seconds: 60), onTimeout: () => say('!! không thấy hết tập'));
  while (s.c.index.value == 0 && watch.elapsedMilliseconds < 20000) {
    await wait(4);
  }
  await moving(s.c, Duration.zero);
  await took(name, watch.elapsedMilliseconds, 'tập ${s.c.index.value + 1} ${await s.c.prop('filename')}');
  await sub.cancel();
  await wait(2500);
  await say('sau khi sang tập: tại ${s.player.state.position}, tiếng ${await s.c.prop('aid')}, phụ đề ${await s.c.prop('sid')}, track ${await s.c.prop('track-list/count')}');
  await close(s, 'đóng');
}

/// The next episode is open behind this one and not wanted after all: the viewer goes back to an earlier scene, or leaves
/// and opens another film at once.
Future<void> leaveNext() async {
  Future<String> mpv(Session s) async => [
    for (final n in ['filename', 'playlist-count', 'keep-open', 'cache-secs', 'demuxer-readahead-secs', 'prefetch-playlist']) '$n=${await s.c.prop(n)}',
  ].join(' ');
  var s = await open('mở gần hết tập', ['film2.mkv', 'film.mkv'], start: 800);
  for (var i = 0; i < 100 && await s.c.prop('playlist-count') != '2'; i++) {
    await wait(100);
  }
  await say('mở sẵn: còn ${s.player.state.duration - s.player.state.position}, ${await mpv(s)}');
  await seek(s, 'tua lùi khi tập kế đã mở sẵn', 100);
  await wait(1000);
  await say('tua lùi: ${await mpv(s)}');
  await close(s, 'đóng');
  s = await open('mở gần hết tập', ['ngan.mkv', 'film2.mkv'], start: 20);
  for (var i = 0; i < 80 && await s.c.prop('playlist-count') != '2'; i++) {
    await wait(50);
  }
  await say('mở sẵn: còn ${s.player.state.duration - s.player.state.position}, ${await mpv(s)}');
  await s.remote.close?.call();
  s = await open('mở phim khác ngay sau đó', ['film.mkv'], start: 400);
  await wait(1500);
  await say('phim khác: tại ${s.player.state.position}, lỗi ${s.c.error.value}, ${await mpv(s)}');
  await close(s, 'đóng');
}

/// "10 seconds on" pressed six times in a row: where it ends, a minute further on or not.
Future<void> burst(Session s, String name) async {
  final from = s.player.state.position;
  final watch = Stopwatch()..start();
  for (var i = 0; i < 6; i++) {
    unawaited(s.c.seekRelative(const Duration(seconds: 10)));
    await wait(120);
  }
  final p = s.player.platform;
  if (p is NativePlayer) {
    while (await s.c.prop('seeking') != 'no' && watch.elapsedMilliseconds < 30000) {
      await wait(8);
    }
  } else {
    await wait(1500);
  }
  await took(name, (s.player.state.position - from).inMilliseconds, '(mong đợi 60000) sau ${watch.elapsedMilliseconds} ms');
}

Future<void> close(Session s, String name) async {
  final watch = Stopwatch()..start();
  await s.remote.close?.call();
  await took(name, watch.elapsedMilliseconds);
  await wait(900);
}

Future<void> run() async {
  // as long as it takes to find a film on the page
  await wait(20000);
  await say('start ${Platform.operatingSystemVersion} ${ProcessInfo.currentRss >> 20} MB');
  await say('luồng giao diện đứng: lúc khởi động ${gaps(0, 5500)} · lúc tạo sẵn trình phát ${gaps(5500, 20000)}');
  await say(await File(logFilePath).readAsLines().then((l) => l.where((x) => x.contains('player:')).join(' | ')).catchError((Object e) => '$e'));
  var s = await open('mở lần đầu', ['film.mkv']);
  await wait(4000);
  await close(s, 'đóng');
  for (var i = 0; i < 3; i++) {
    s = await open('mở từ đầu', ['film.mkv']);
    await wait(2500);
    await close(s, 'đóng');
    s = await open('xem dở MKV', ['film.mkv', 'film2.mkv'], start: 400);
    await wait(3000);
    await seek(s, 'tua +10s', s.player.state.position.inSeconds + 10);
    await wait(1500);
    await seek(s, 'tua xa', 700);
    await wait(1500);
    await seek(s, 'tua lùi xa', 100);
    if (i == 0) {
      await wait(500);
      final soon = await s.c.prop('cache-secs');
      await wait(11000);
      await say('đọc trước: ngay sau khi tua $soon, 11 giây sau ${await s.c.prop('cache-secs')} giây');
      await seek(s, 'tua xa', 700);
    }
    await wait(400);
    await burst(s, 'bấm +10s sáu lần');
    await wait(1500);
    final watch = Stopwatch()..start();
    unawaited(s.c.next());
    await wait(20);
    await moving(s.c, Duration.zero);
    await took('đổi tập', watch.elapsedMilliseconds);
    await wait(1500);
    await close(s, 'đóng');
    s = await open('xem dở MP4 (moov cuối)', ['film-end.mp4'], start: 400);
    await wait(2500);
    await close(s, 'đóng');
    s = await open('HDR10 HEVC', ['hdr.mkv'], start: 30);
    await wait(3500);
    await say('hdr ${s.c.hdrPlan.value} vo=${await s.c.prop('current-vo')} hwdec=${await s.c.prop('hwdec-current')} gamma=${await s.c.prop('video-params/gamma')}');
    await close(s, 'đóng');
  }
  for (var i = 0; i < 3; i++) {
    await follow('hết tập, sang tập kế');
  }
  await leaveNext();
  if (Platform.isAndroid) {
    isTvDevice = true;
    await TvPlaybackPrefs.load();
    for (var i = 0; i < 3; i++) {
      s = await open('TV xem dở MKV', ['film.mkv', 'film2.mkv'], start: 400, tls: false);
      if (i == 0) await say('player ${s.player.platform is Media3Player ? 'Media3' : 'mpv'}');
      await wait(3000);
      await seek(s, 'TV tua xa', 700);
      await wait(1500);
      await close(s, 'TV đóng');
    }
  }
  for (final e in results.entries) {
    final v = e.value.toList()..sort();
    await say('RESULT ${e.key.padRight(26)} ${v[v.length ~/ 2]} ms  ($v)');
  }
  for (final (name, log) in [('app.log', File(logFilePath)), ('mpv.log', File('${(await getApplicationSupportDirectory()).path}/mpv.log'))]) {
    if (!await log.exists()) continue;
    final req = await _http.postUrl(Uri.parse('http://127.0.0.1:8765/upload?name=$name'));
    req.add(await log.readAsBytes());
    await (await req.close()).drain<void>();
  }
  await say('DONE');
  if (isDesktop) exit(0);
}

Future<void> main() async {
  HttpOverrides.global = _Trust();
  WidgetsFlutterBinding.ensureInitialized();
  if (isDesktop) {
    await windowManager.ensureInitialized();
    unawaited(
      windowManager.waitUntilReadyToShow(const WindowOptions(title: 'TorBox STRM', size: Size(1280, 800)), () async {
        await windowManager.show();
        await windowManager.focus();
        if (!appWindowShown.isCompleted) appWindowShown.complete();
      }),
    );
  } else {
    androidLogDir = (await getApplicationSupportDirectory()).path;
  }
  await detectTv();
  roleUnset = false;
  isTvDevice = false;
  await TvPlaybackPrefs.load();
  await SubtitleStyle.load();
  await PlayerSettings.load();
  MpvLibrary.ensureInitialized();
  runApp(MaterialApp(navigatorKey: nav, theme: buildTheme(), home: const Scaffold(body: Center(child: Text('Trang phim')))));
  watchGaps();
  unawaited(run());
}
