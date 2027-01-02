import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/settings.dart';

void main() {
  test('every page message for the player is recognised, others are not', () {
    for (final t in ['subs', 'subText', 'subSearch', 'subTr', 'subSync', 'alts', 'altUrl', 'soon']) {
      expect(isPlayerMessage(t), isTrue, reason: t);
    }
    for (final t in ['play', 'mvList', 'caps', null, 1]) {
      expect(isPlayerMessage(t), isFalse, reason: '$t');
    }
    expect(parsePlayerMessage({'type': 'play'}), isNull);
    expect(parsePlayerMessage({'type': 'alts', 'key': 'abcdefgh1234'}), isA<Alternatives>());
    expect(() => parsePlayerMessage({'type': 'alts', 'key': '?'}), throwsFormatException);
    final ask = AltUrl.parse({'key': 'abcdefgh1234', 'token': 't1', 'error': 'CHƯA được cache', 'confirm': true});
    expect((ask.url, ask.token, ask.confirm, ask.error), (null, 't1', true, 'CHƯA được cache'));
    final link = AltUrl.parse({'key': 'abcdefgh1234', 'url': 'https://s.example/x/1.mkv', 'confirm': true});
    expect((link.confirm, link.token), (false, null), reason: 'a link needs no answer; an older page names no option');
  });

  test('a film likely to be played: asked for, and only through the stable links of the library', () {
    final soon = parsePlayerMessage({'type': 'soon', 'v': 1, 'url': 'https://media.example/s/abcdefgh1234.mkv'});
    expect((soon as FilmSoon).url.path, '/s/abcdefgh1234.mkv');
    for (final bad in ['https://media.example/x/abcdefgh1234.mkv', 'https://media.example/film.mkv', 'file:///s/abcdefgh1234.mkv', null]) {
      expect(() => parsePlayerMessage({'type': 'soon', 'url': bad}), throwsFormatException, reason: '$bad');
    }
  });

  final https = Uri.parse('https://media.example/');
  final key = 'e139a94889b21075dffda2f876fa2690';

  Map<String, Object?> msg({Object? url, Object? sub, Object? index = 0, Object? v = 1}) => {
    'type': 'play',
    'v': v,
    'queue': [
      {'key': key, 'url': url ?? 'https://media.example/s/$key.mkv', 'title': 'Phim', 'subtitle': sub},
    ],
    'index': index,
    'start': 75.5,
  };

  test('accepts a library play message', () {
    final r = PlayRequest.parse(msg(), https);
    expect(r.queue.single.url.path, '/s/$key.mkv');
    expect(r.start, const Duration(milliseconds: 75500));
  });

  test('accepts addon links and a CDN host for STRM_BASE_URL', () {
    final r = PlayRequest.parse(msg(url: 'https://strm.example/x/$key.mp4'), https);
    expect(r.queue.single.url.host, 'strm.example');
  });

  test('rejects anything that is not a stable playback link', () {
    for (final bad in [
      'https://evil.example/download.exe',
      'https://media.example/s/$key.mkv?token=x',
      'https://user:pw@media.example/s/$key.mkv',
      'file:///etc/passwd',
      'http://media.example/s/$key.mkv', // downgrade from https
      'javascript:alert(1)',
    ]) {
      expect(() => PlayRequest.parse(msg(url: bad), https), throwsFormatException, reason: bad);
    }
  });

  test('multiplay: 1 to 4 library links, same checks as play', () {
    Map<String, Object?> it(String u) => {'key': key, 'url': u, 'title': 'A'};
    Map<String, Object?> mp(List<Object?> items) => {'type': 'multiplay', 'v': 1, 'items': items};
    final ok = MultiPlayRequest.parse(mp([for (var i = 0; i < 4; i++) it('https://media.example/s/$key.mkv')]), https);
    expect(ok.items.length, 4);
    expect(() => MultiPlayRequest.parse(mp([for (var i = 0; i < 5; i++) it('https://media.example/s/$key.mkv')]), https), throwsFormatException);
    expect(() => MultiPlayRequest.parse(mp([it('https://evil.example/x.exe')]), https), throwsFormatException);
    expect(() => MultiPlayRequest.parse(mp([]), https), throwsFormatException);
  });

  test('rejects wrong version, empty queue and bad index', () {
    expect(() => PlayRequest.parse(msg(v: 2), https), throwsFormatException);
    expect(() => PlayRequest.parse(msg(index: 3), https), throwsFormatException);
    expect(() => PlayRequest.parse({'type': 'play', 'v': 1, 'queue': [], 'index': 0}, https), throwsFormatException);
    expect(() => PlayRequest.parse('play', https), throwsFormatException);
  });

  test('drops subtitles with unsafe URLs but keeps playback', () {
    final r = PlayRequest.parse(msg(sub: {'url': 'file:///tmp/x.srt', 'lang': 'vi'}), https);
    expect(r.queue.single.subtitle, isNull);
    final ok = PlayRequest.parse(
      msg(sub: {'url': 'https://media.example/sub/a.srt', 'lang': 'vi', 'label': 'VI'}),
      https,
    );
    expect(ok.queue.single.subtitle?.language, 'vi');
  });

  test('normalizes server addresses', () {
    expect(ServerStore.normalize('media.example')?.toString(), 'https://media.example/');
    expect(ServerStore.normalize('http://10.0.0.2:8080')?.toString(), 'http://10.0.0.2:8080/');
    expect(ServerStore.normalize('ftp://x'), isNull);
    expect(ServerStore.normalize('https://u:p@x'), isNull);
  });

  test('accepts addon keys', () {
    final r = PlayRequest.parse({
      'type': 'play',
      'v': 1,
      'queue': [
        {'key': 'x:$key', 'url': 'https://media.example/x/$key.mkv', 'title': 'Addon'},
      ],
      'index': 0,
    }, https);
    expect(r.queue.single.key, 'x:$key');
  });

  test('parses subtitle lists and content from the page', () {
    final list = SubtitleList.parse({
      'type': 'subs',
      'key': 'x:$key',
      'list': [
        {'id': 'addon:1', 'lang': 'vi', 'label': 'Vietnamese', 'src': 'AIOStreams'},
        {'id': '', 'label': 'bad'},
        'junk',
      ],
      'auto': '',
      'prefer': 'addon:1',
    });
    expect(list.list.single.source, 'AIOStreams');
    expect(list.autoId, isNull);
    expect(list.byId(list.preferId)?.language, 'vi');

    final text = SubtitleText.parse({
      'key': key,
      'id': 'up:3',
      'format': 'srt',
      'text': '1\n00:00:01,000 --> 00:00:02,000\nXin chào\n',
    });
    expect(text.label, 'Phụ đề');
    expect(() => SubtitleText.parse({'key': key, 'id': 'a', 'format': 'exe', 'text': 'x'}), throwsFormatException);
    expect(() => SubtitleText.parse({'key': 'bad key!', 'id': 'a', 'text': 'x'}), throwsFormatException);
  });

  test('parses live subtitle translation progress', () {
    final list = SubtitleList.parse({'key': 'x:$key', 'list': [], 'translate': 'vi'});
    expect(list.translateTarget, 'vi');
    expect(SubtitleList.parse({'key': 'x:$key', 'list': []}).translateTarget, isNull);
    final m = SubtitleTranslation.parse({
      'key': 'x:$key',
      'id': 'addon:1',
      'req': 3,
      'total': 1200,
      'done': 80,
      'ready_until_ms': 95000.0,
      'running': true,
      'provider': 'claude',
      'error': '',
      'srt': '1\n00:00:01,000 --> 00:00:02,000\nXin chào\n',
    });
    expect(m.req, 3);
    expect(m.done, 80);
    expect(m.readyUntil, const Duration(seconds: 95));
    expect(m.srt, contains('Xin chào'));
    final e = SubtitleTranslation.parse({'key': 'x:$key', 'error': 'chưa cấu hình', 'srt': null});
    expect(e.srt, isNull);
    expect(e.error, 'chưa cấu hình');
    expect(() => SubtitleTranslation.parse({'key': 'bad key!'}), throwsFormatException);
  });

  test('parses subtitle sync results', () {
    final d = SubtitleSync.parse({
      'key': 'x:$key',
      'id': 'addon:1',
      'req': 2,
      'state': 'done',
      'method': 'audio',
      'scale': 25 / 23.976,
      'offset_ms': -3460,
      'confident': true,
    });
    expect(d.state, 'done');
    expect(d.offset, const Duration(milliseconds: -3460));
    expect(d.scale, closeTo(1.0427, 1e-4));
    expect(d.confident, isTrue);
    final bad = SubtitleSync.parse({'key': 'x:$key', 'state': 'weird', 'scale': 50, 'offset_ms': double.nan});
    expect(bad.state, 'error');
    expect(bad.scale, 1.0);
    expect(bad.offset, Duration.zero);
    final tr = SubtitleTranslation.parse({'key': 'x:$key', 'total': 3, 'done': 3, 'saved': 'up:12'});
    expect(tr.saved, 'up:12');
    expect(SubtitleTranslation.parse({'key': 'x:$key', 'saved': 'x'}).saved, isNull);
  });
}
