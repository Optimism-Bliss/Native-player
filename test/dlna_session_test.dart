import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/cast/dlna/avtransport.dart';
import 'package:torbox_strm_player/cast/dlna/device.dart';
import 'package:torbox_strm_player/cast/dlna/session.dart';
import 'package:torbox_strm_player/player/watch_sync.dart';

/// A TV that answers AVTransport like the real ones: it starts at 0:00, seeks only while playing and takes a moment
/// to get there, and says 0:00 once it has stopped. The same server is the film's server and takes the reports.
class FakeTv {
  late final HttpServer _http;
  final calls = <String>[];
  final reports = <({String state, double pos})>[];

  String state = 'NO_MEDIA_PRESENT';
  int position = 0;

  /// Answers of GetPositionInfo that still say the old place after a seek.
  int slowSeek = 0;
  int? _seekTo;

  Future<void> start() async {
    _http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _http.listen(_handle);
  }

  Future<void> stop() => _http.close(force: true);
  Uri url(String path) => Uri.parse('http://127.0.0.1:${_http.port}$path');

  DlnaRenderer get renderer => DlnaRenderer(
    name: 'TV thử',
    location: url('/dmr'),
    avTransport: url('/av'),
    manufacturer: 'Thử',
    model: '',
    udn: 'uuid:x',
  );

  static String _time(int s) => formatUpnpTime(Duration(seconds: s));

  Future<void> _handle(HttpRequest req) async {
    final body = await utf8.decodeStream(req);
    final res = req.response;
    if (req.uri.path == '/api/watch/report') {
      final j = jsonDecode(body) as Map;
      reports.add((state: j['state'] as String, pos: (j['pos'] as num).toDouble()));
      return res.close();
    }
    if (req.uri.path != '/av') return res.close();
    final action = RegExp('#([A-Za-z]+)"').firstMatch(req.headers.value('soapaction')!)![1]!;
    String arg(String name) => RegExp('<$name>(.*?)</$name>', dotAll: true).firstMatch(body)?[1] ?? '';
    var out = '';
    switch (action) {
      case 'SetAVTransportURI':
        calls.add('open');
        state = 'STOPPED';
        position = 0;
      case 'Play':
        calls.add('play');
        state = 'PLAYING';
      case 'Pause':
        calls.add('pause');
        state = 'PAUSED_PLAYBACK';
      case 'Stop':
        calls.add('stop');
        state = 'STOPPED';
        position = 0;
      case 'Seek':
        calls.add('seek ${arg('Target')}');
        _seekTo = parseUpnpTime(arg('Target'))!.inSeconds;
      case 'GetTransportInfo':
        out = '<CurrentTransportState>$state</CurrentTransportState>';
      case 'GetPositionInfo':
        final to = _seekTo;
        if (to != null && slowSeek-- <= 0) {
          position = to;
          _seekTo = null;
        }
        if (state == 'PLAYING') position++;
        out = '<TrackDuration>01:40:00</TrackDuration><RelTime>${_time(state == 'STOPPED' ? 0 : position)}</RelTime>';
    }
    res.headers.contentType = ContentType('text', 'xml', charset: 'utf-8');
    res.write(
      '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>'
      '<u:${action}Response xmlns:u="urn:schemas-upnp-org:service:AVTransport:1">$out</u:${action}Response></s:Body></s:Envelope>',
    );
    await res.close();
  }
}

void main() {
  late FakeTv tv;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    DlnaSession.pollEvery = const Duration(milliseconds: 100);
    DlnaSession.over = const Duration(milliseconds: 600);
    tv = FakeTv();
    await tv.start();
  });
  tearDown(() => tv.stop());

  DlnaSession session({Duration start = Duration.zero}) => DlnaSession(
    tv.renderer,
    DlnaMedia(
      key: 'a' * 32,
      url: tv.url('/s/film.mp4'),
      title: 'Phim',
      start: start,
      watch: WatchTarget(url: tv.url('/api/watch/report'), token: 't'),
    ),
  );
  Future<void> wait([int ms = 500]) => Future<void>.delayed(Duration(milliseconds: ms));

  test('resumed film: the beginning the TV reports before it has sought never reaches the server', () async {
    tv.slowSeek = 4;
    final s = session(start: const Duration(minutes: 30));
    await s.start();
    await wait(200);
    expect(s.status.value.position, const Duration(minutes: 30));
    await wait(700);
    expect(tv.calls, containsAllInOrder(['open', 'play', 'seek 00:30:00']));
    expect(tv.calls.where((c) => c.startsWith('seek')).length, 1);
    expect(s.status.value.position, greaterThan(const Duration(minutes: 30)));
    await s.close();
    expect(tv.reports.map((r) => r.pos).every((p) => p >= 1800), isTrue, reason: '${tv.reports}');
    expect(tv.reports.last.state, 'stopped');
  });

  test('reports only when something changes, not at every question', () async {
    final s = session();
    await s.start();
    await wait(800);
    expect(tv.reports.length, 1);
    await s.togglePause();
    await wait(300);
    expect(tv.reports.map((r) => r.state), ['playing', 'paused']);
    await s.close();
    expect(tv.calls.last, 'stop');
  });

  test('the film ends on the TV, or somebody closes it there: the session ends and keeps the last place', () async {
    final s = session();
    await s.start();
    tv.position = 3000;
    await wait(300);
    tv.state = 'STOPPED';
    await wait(300);
    expect(s.closed, isFalse, reason: 'a TV may stop for a moment while it opens a link');
    await wait(1000);
    expect(s.closed, isTrue);
    expect(tv.reports.last.state, 'stopped');
    expect(tv.reports.last.pos, greaterThan(3000));
    expect(tv.calls.last, isNot('stop'), reason: 'the TV may be showing something else by now');
  });

  test('seeking: the old place the TV still reports does not make the bar jump back', () async {
    final s = session();
    await s.start();
    await wait(200);
    tv.slowSeek = 3;
    final seen = <Duration>[];
    await s.seekTo(const Duration(hours: 1));
    s.status.addListener(() => seen.add(s.status.value.position));
    await wait(700);
    expect(seen, isNotEmpty);
    expect(seen.every((p) => p >= const Duration(hours: 1)), isTrue, reason: '$seen');
    await s.close();
  });
}
