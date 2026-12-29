import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/player/watch_sync.dart';

void main() {
  final server = Uri.parse('https://media.example.test');

  test('resume position scales only when the source length differs > 3 %', () {
    const pos = Duration(minutes: 30);
    expect(scaleResume(pos, const Duration(minutes: 100), const Duration(minutes: 101)), pos);
    expect(scaleResume(pos, const Duration(minutes: 100), const Duration(minutes: 96)), const Duration(seconds: 1728));
    expect(scaleResume(pos, Duration.zero, const Duration(minutes: 90)), pos);
    expect(scaleResume(const Duration(minutes: 99), const Duration(minutes: 100), const Duration(minutes: 10)) <= const Duration(minutes: 10), true);
  });

  test('watch target must be the same server and the report path', () {
    expect(WatchTarget.parse({'url': 'https://media.example.test/api/watch/report', 'token': 'w1.1.0.9.ab'}, server)?.token, 'w1.1.0.9.ab');
    expect(WatchTarget.parse({'url': 'https://evil.test/api/watch/report', 'token': 't'}, server), isNull);
    expect(WatchTarget.parse({'url': 'http://media.example.test/api/watch/report', 'token': 't'}, server), isNull);
    expect(WatchTarget.parse({'url': 'https://media.example.test/api/other', 'token': 't'}, server), isNull);
    expect(WatchTarget.parse(null, server), isNull);
  });

  test('play message carries media id, spec, token and saved length', () {
    final r = PlayRequest.parse({
      'type': 'play',
      'v': bridgeVersion,
      'queue': [
        {'key': '0123456789abcdef0123456789abcdef', 'url': 'https://media.example.test/s/0123456789abcdef0123456789abcdef.mkv', 'title': 'A', 'mid': 'tmdb|tv|55|s1e3'},
        {'key': 'x:abcdef12', 'url': 'https://media.example.test/x/abcdef12.mkv', 'title': 'B', 'spec': 'tv:55:1:4'},
      ],
      'index': 0,
      'start': 600,
      'startDur': 2400,
      'watch': {'url': 'https://media.example.test/api/watch/report', 'token': 'w1.1.0.9.ab'},
      'meta': {'title': 'Phim', 'poster': '/p.jpg'},
    }, server);
    expect(r.queue[0].mid, 'tmdb|tv|55|s1e3');
    expect(r.queue[1].spec, 'tv:55:1:4');
    expect(r.startDur, const Duration(seconds: 2400));
    expect(r.watch?.url.path, '/api/watch/report');
    expect(r.title, 'Phim');
    // spec lạ bị bỏ
    final bad = PlayRequest.parse({
      'type': 'play',
      'v': bridgeVersion,
      'queue': [
        {'key': 'x:abcdef12', 'url': 'https://media.example.test/x/abcdef12.mkv', 'title': 'B', 'spec': 'drop table'},
      ],
      'index': 0,
      'start': 0,
    }, server);
    expect(bad.queue[0].spec, isNull);
    expect(bad.watch, isNull);
  });

  group('reports', () {
    late HttpServer http;
    late WatchTarget target;
    final got = <Map<String, dynamic>>[];
    var up = true;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      got.clear();
      up = true;
      http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http.listen((req) async {
        final body = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
        if (up) got.add(body);
        req.response.statusCode = up ? 200 : 503;
        await req.response.close();
      });
      target = WatchTarget(url: Uri.parse('http://127.0.0.1:${http.port}/api/watch/report'), token: 't');
    });
    tearDown(() => http.close(force: true));

    Future<bool> report(WatchSync s, String key, int pos) => s.report(
      key: key,
      pos: Duration(seconds: pos),
      dur: const Duration(minutes: 90),
      state: 'playing',
    );
    final a = 'a' * 32, b = 'b' * 32, c = 'c' * 32;

    test('without the server only the last report of each viewing waits, then goes out oldest first', () async {
      final s = WatchSync(target, client: 'android');
      up = false;
      s.begin(a);
      expect(await report(s, a, 10), isFalse);
      expect(await report(s, a, 20), isFalse);
      s.begin(b);
      expect(await report(s, b, 5), isFalse);
      up = true;
      await WatchSync.flush();
      expect([for (final r in got) (r['key'], r['pos'])], [(a, 20.0), (b, 5.0)]);
      got.clear();
      await WatchSync.flush();
      expect(got, isEmpty, reason: 'sent once');
    });

    test('a report kept while others are being sent is not lost', () async {
      final s = WatchSync(target, client: 'android');
      up = false;
      s.begin(a);
      await report(s, a, 10);
      s.begin(b);
      await report(s, b, 10);
      // the server comes back for the kept ones, a new report still fails to reach it
      up = true;
      final gone = WatchTarget(url: Uri.parse('http://127.0.0.1:1/api/watch/report'), token: 't');
      final other = WatchSync(gone, client: 'android')..begin(c);
      await Future.wait([WatchSync.flush(), report(other, c, 33)]);
      expect(got.length, 2);
      final left = (await SharedPreferences.getInstance()).getString('watch_report_queue')!;
      expect([for (final x in jsonDecode(left) as List) ((x as Map)['b'] as Map)['key']], [c]);
    });
  });
}
