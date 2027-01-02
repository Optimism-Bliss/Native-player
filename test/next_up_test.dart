import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/hdr/hdr_service.dart';
import 'package:torbox_strm_player/player/next_up.dart';
import 'package:torbox_strm_player/player/watch_guard.dart';

void main() {
  QueueItem item(int i, {String path = 's'}) => QueueItem(key: 'e$i', url: Uri.parse('https://s.example/$path/ep$i.mkv'), title: 'Tập $i');
  late List<String> warmed, subs;
  late Future<bool> Function() answer;
  late NextUp n;

  setUp(() {
    warmed = [];
    subs = [];
    answer = () async => true;
    WatchGuard.instance.sleepIn(null);
    n = NextUp(subtitles: subs.add, warm: (k, u) => (warmed..add(k)).isEmpty ? answer() : answer());
  });
  Future<void> tell(int left, {double rate = 1, QueueItem? next}) async {
    final i = next ?? item(2);
    n.onProgress(left: Duration(seconds: left), rate: rate, next: i, url: i.url, probeKey: '${i.key}|');
    await pumpEventQueue();
  }

  test('once per episode, in the last three minutes as watched', () async {
    await tell(181);
    expect(warmed, isEmpty);
    await tell(180);
    await tell(160);
    expect((warmed.join(), subs.join()), ('e2|', 'e2'));
    await tell(350, rate: 2, next: item(3));
    expect((warmed.last, subs.last), ('e3|', 'e3'));
  });

  test('tried twice at most, never two at a time', () async {
    final slow = Completer<bool>();
    answer = () => slow.future;
    await tell(170);
    await tell(150);
    expect(warmed, hasLength(1));
    slow.complete(false);
    await pumpEventQueue();
    answer = () async => throw const SocketException('mất mạng');
    await tell(130);
    await tell(110);
    await tell(90);
    expect(warmed, hasLength(2));
    expect(subs, hasLength(1));
  });

  test('not for addon sources and downloaded files, nor when the viewer stops after this episode', () async {
    await tell(100, next: item(2, path: 'x'));
    await tell(100, next: QueueItem(key: 'd', url: Uri.file('/tmp/s/a.mkv'), title: 'Đã tải'));
    WatchGuard.instance.sleepAfterEpisode();
    await tell(100);
    expect((warmed.length, subs.length), (0, 0));
    WatchGuard.instance.sleepIn(null);
  });

  test('over HTTP: the slow look-up is over when the episode is opened', () async {
    HdrService.resetForTest();
    var asked = 0;
    final cdn = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    cdn.listen((r) async {
      if (r.uri.path.startsWith('/s/')) {
        if (asked++ == 0) await Future<void>.delayed(const Duration(milliseconds: 600)); // the cloud's API, then cached
        await r.response.redirect(Uri.parse('http://127.0.0.1:${cdn.port}/file'));
      } else {
        r.response
          ..statusCode = 206
          ..add(List.filled(4096, 7));
        await r.response.close();
      }
    });
    final url = Uri.parse('http://127.0.0.1:${cdn.port}/s/e2.mkv');
    final n = NextUp(subtitles: (_) {});
    n.onProgress(left: const Duration(seconds: 60), rate: 1, next: item(2), url: url, probeKey: 'e2|');
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    expect(asked, 1);
    final watch = Stopwatch()..start();
    await HdrService.probe('e2|', url);
    expect(asked, 1, reason: 'the header is known: nothing to ask before opening');
    expect(watch.elapsedMilliseconds, lessThan(100));
    // another film, asked about by two at once: one question, and both get to know
    final both = await Future.wait([for (var i = 0; i < 2; i++) HdrService.probe('e3|', url.resolve('/s/e3.mkv'))])
        .timeout(const Duration(seconds: 2));
    expect(both, [null, null]);
    expect(asked, 2);
    await cdn.close(force: true);
  });

  group('open behind the current one, in mpv', () {
    late List<String> told;
    late Map<String, String> props;
    late NextInMpv behind;
    setUp(() {
      told = [];
      props = {'demuxer-cache-time': '1200.4', 'demuxer-cache-idle': 'yes'};
      behind = NextInMpv(
        prop: (name) async => props[name]!,
        setAll: (v) async => told.add(v.entries.map((e) => '${e.key}=${e.value}').join(' ')),
        command: (args) async => told.add(args.join(' ')),
      );
    });
    Future<void> at(int left, {bool wanted = true, bool stale = false}) => behind.onPosition(
      left: Duration(seconds: left),
      length: const Duration(seconds: 1200),
      address: wanted ? () async => 'next.mkv' : null,
      stale: () => stale,
    );

    testWidgets('once, in the last two minutes, when mpv has all of this film and nothing else to do', (t) async {
      await at(121);
      await at(119, wanted: false);
      expect(told, isEmpty);
      props['demuxer-cache-idle'] = 'no';
      await at(119);
      props = {'demuxer-cache-time': '1150', 'demuxer-cache-idle': 'yes'};
      await t.pump(const Duration(seconds: 2));
      await at(117);
      expect(told, isEmpty);
      props['demuxer-cache-time'] = '1199.1';
      await at(116);
      expect(told, isEmpty, reason: 'not asked with every picture');
      await t.pump(const Duration(seconds: 2));
      await at(110, stale: true);
      expect(told, isEmpty);
      await t.pump(const Duration(seconds: 2));
      await at(100);
      await at(90);
      expect(told.first, allOf(contains('keep-open=always'), contains('prefetch-playlist=yes'), contains('cache-secs=10')));
      expect(told.skip(1), ['loadfile next.mkv append']);
      await t.pump(const Duration(seconds: 2));
    });

    testWidgets('gone back to an earlier scene: nothing follows by itself, and it is opened again at the end', (t) async {
      await at(100);
      await t.pump(const Duration(seconds: 2));
      told.clear();
      await at(200);
      expect(told, isEmpty);
      await at(241);
      expect(told.first, 'playlist-clear');
      expect(told.last, allOf(contains('keep-open=yes'), contains('prefetch-playlist=no'), contains('cache-secs=300')));
      told.clear();
      await at(100);
      expect(told.last, 'loadfile next.mkv append');
      await t.pump(const Duration(seconds: 2));
    });

    testWidgets('mpv reads as before once the film is over, and lets go of a film nobody goes on to', (t) async {
      await behind.release();
      await behind.drop();
      expect(told, isEmpty);
      await at(100);
      told.clear();
      await behind.release();
      expect(told.single, contains('keep-open=yes'));
      await t.pump(const Duration(seconds: 2));
      await at(100);
      told.clear();
      await behind.drop();
      expect(told.first, startsWith('loadfile memory://'));
      expect(told.last, contains('keep-open=yes'));
      await t.pump(const Duration(seconds: 2));
    });
  });
}
