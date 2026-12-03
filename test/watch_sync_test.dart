import 'package:flutter_test/flutter_test.dart';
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
}
