
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/bridge.dart';
import 'package:torbox_strm_player/connect_code.dart';
import 'package:torbox_strm_player/tv/protocol.dart';
import 'package:torbox_strm_player/tv/receiver.dart';
import 'package:torbox_strm_player/tv/sender.dart';

void main() {
  test('pair links accept only LAN hosts and 6-digit codes', () {
    expect(PairLink.parse('torboxstrm://pair?h=192.168.1.20&p=47800&c=123456&n=TV')?.host, '192.168.1.20');
    expect(PairLink.parse('torboxstrm://pair?h=evil.example&c=123456'), isNull);
    expect(PairLink.parse('torboxstrm://pair?h=8.8.8.8&c=123456'), isNull);
    expect(PairLink.parse('torboxstrm://pair?h=10.0.0.5&c=12'), isNull);
    expect(PairLink.parse('https://pair?h=10.0.0.5&c=123456'), isNull);
    expect(isLanHost('172.16.0.1'), isTrue);
    expect(isLanHost('172.32.0.1'), isFalse);
  });

  test('state survives a JSON round trip', () {
    const s = TvState(
      active: true,
      title: 'Tập 1',
      position: Duration(seconds: 61),
      duration: Duration(minutes: 40),
      playing: true,
      audio: [TvTrack('1', 'Tiếng Anh')],
      serverSubtitleId: 'aio:x',
    );
    final back = TvState.fromJson(s.toJson());
    expect(back.title, 'Tập 1');
    expect(back.position, const Duration(seconds: 61));
    expect(back.audio.single.label, 'Tiếng Anh');
    expect(back.serverSubtitleId, 'aio:x');
  });

  group('receiver over HTTP', () {
    late TvReceiver rx;
    final played = <PlayRequest>[];
    final servers = <Uri>[];
    var homes = 0;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      rx = TvReceiver(
        openPlayer: (r) async => played.add(r),
        name: 'Test TV',
        onServer: (u, code) async => servers.add(u),
        onHome: () => homes++,
      );
      await rx.start();
    });
    tearDown(() => rx.stop());

    test('a phone finds the TV with the LAN broadcast', () async {
      if (rx.pairLink == null) {
        markTestSkipped('no LAN address in this environment');
        return;
      }
      final found = await discoverTvs();
      if (found.isEmpty) {
        markTestSkipped('broadcasts are not delivered in this environment');
        return;
      }
      // other TVs on the network may answer too
      expect(found.any((t) => t.name == 'Test TV' && t.port == rx.port), isTrue, reason: '$found');
    });

    test('pairing, auth, play validation, page relay and poll', () async {
      final link = rx.pairLink;
      if (link == null) {
        markTestSkipped('no LAN address in this environment');
        return;
      }
      // wrong code is refused
      await expectLater(
        TvClient.pair(PairLink(host: link.host, port: link.port, code: '000000')),
        throwsA(isA<TvError>()),
      );
      final tv = await TvClient.pair(link);
      expect(tv.name, 'Test TV');
      // the code is single use
      await expectLater(TvClient.pair(link), throwsA(isA<TvError>()));

      // an unknown token is refused
      final stranger = TvClient(PairedTv(host: tv.host, port: tv.port, token: 'nope', name: 'x'));
      await expectLater(stranger.poll(0), throwsA(isA<TvError>()));
      stranger.close();

      final c = TvClient(tv);
      final server = Uri.parse('https://media.example/');
      // the same checks as a play message inside the app
      await expectLater(c.play(server, {'type': 'play', 'v': bridgeVersion, 'queue': []}), throwsA(isA<TvError>()));
      await c.play(server, {
        'type': 'play',
        'v': bridgeVersion,
        'queue': [
          {'key': 'abcdefgh1234', 'url': 'https://media.example/s/abcdefgh1234.mkv', 'title': 'Phim'},
        ],
        'index': 0,
      });
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(played.single.queue.single.title, 'Phim');

      // page answers reach the player's PageLink
      final got = <Object>[];
      final sub = rx.pageIn.stream.listen(got.add);
      const key = 'abcdefgh1234';
      await c.page({'type': 'subs', 'key': key, 'list': [], 'auto': null});
      // subtitle translation and timing asked by the player on the TV
      await c.page({'type': 'subTr', 'key': key, 'id': 'aio:x', 'req': 1, 'total': 9, 'done': 3, 'running': true});
      await c.page({'type': 'subSync', 'key': key, 'id': 'aio:x', 'req': 1, 'state': 'running'});
      await c.page({'type': 'mvList', 'rid': '1', 'items': []}); // not for a player on the TV
      expect(got, [isA<SubtitleList>(), isA<SubtitleTranslation>(), isA<SubtitleSync>()]);
      await sub.cancel();

      // what the player sends to the page comes back in the poll
      await rx.toPage({'type': 'progress', 'key': 'abcdefgh1234', 'pos': 12.0, 'dur': 100.0});
      final r = await c.poll(0);
      expect(r.events.single['type'], 'progress');
      expect(r.state.active, isTrue);
      final r2 = await c.poll(r.seq);
      expect(r2.events, isEmpty);

      // the phone hands its server to the TV as a server code
      await c.setServer(encodeServerCode(Uri.parse('https://media.example.com/')));
      expect(servers.single, Uri.parse('https://media.example.com/'));
      await expectLater(c.setServer('TBS1-XXXX'), throwsA(isA<TvError>()));

      // commands need an open player
      await expectLater(c.command('toggle'), throwsA(isA<TvError>()));

      // the phone remote works without a player: Home goes back to the TV start screen,
      // other keys are pressed through Android (not available on this test host)
      await c.command('key', {'key': 'home'});
      expect(homes, 1);
      await expectLater(c.command('key', {'key': 'up'}), throwsA(isA<TvError>()));
      c.close();
    });

    test('after five wrong codes even the right one has to wait, on the QR page too', () async {
      final link = rx.pairLink;
      if (link == null) {
        markTestSkipped('no LAN address in this environment');
        return;
      }
      for (var i = 0; i < 5; i++) {
        final wrong = rx.code.value == '111111' ? '222222' : '111111';
        await expectLater(TvClient.pair(PairLink(host: link.host, port: link.port, code: wrong)), throwsA(isA<TvError>()));
      }
      final now = rx.pairLink!;
      expect(now.code, isNot(link.code), reason: 'the code that was being guessed is gone');
      await expectLater(
        TvClient.pair(now),
        throwsA(isA<TvError>().having((e) => e.message, 'message', contains('Đợi một phút'))),
      );
      final http = HttpClient();
      final res = await (await http.getUrl(rx.qrUrl!)).close();
      final page = await res.transform(const SystemEncoding().decoder).join();
      http.close(force: true);
      expect(page, isNot(contains(now.code)));
    });

    test('a phone that takes over starts with what happens from then on', () async {
      final link = rx.pairLink;
      if (link == null) {
        markTestSkipped('no LAN address in this environment');
        return;
      }
      final tv = await TvClient.pair(link);
      Object film(String key) => {
        'type': 'play',
        'v': bridgeVersion,
        'queue': [
          {'key': key, 'url': 'https://media.example/s/$key.mkv', 'title': 'Phim'},
        ],
        'index': 0,
      };
      final server = Uri.parse('https://media.example/');
      final first = TvClient(tv);
      await first.play(server, film('film-one1'));
      await rx.toPage({'type': 'progress', 'key': 'film-one1', 'pos': 100.0});

      // another film: what was said about the first one is not sent again
      final got = <Object?>[];
      final session = TvSession(client: TvClient(tv), toPage: (e) async => got.add(e['key']));
      await session.play(server, film('film-two2'));
      await rx.toPage({'type': 'progress', 'key': 'film-two2', 'pos': 5.0});
      unawaited(session.start());
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(got, ['film-two2']);

      // the remote opened on a phone that did not start the film
      final late = <Object?>[];
      final remote = TvSession(client: TvClient(tv), toPage: (e) async => late.add(e['pos']));
      unawaited(remote.start());
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      expect(late, isEmpty);
      await rx.toPage({'type': 'progress', 'key': 'film-two2', 'pos': 9.0});
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(late, [9.0]);
      for (final s in [session, remote]) {
        s.stop();
        s.client.close();
      }
      first.close();
    });
  });
}
