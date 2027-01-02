import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/player/film_links.dart';

/// A server with stable links that redirect to films of its own, both counted.
class _Cloud {
  _Cloud(this.http);
  static Future<_Cloud> start() async {
    final c = _Cloud(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    c.http.listen(c._answer);
    return c;
  }

  final HttpServer http;
  int asked = 0, fetched = 0, status = 302;
  Duration slow = Duration.zero;
  Uri get base => Uri.parse('http://127.0.0.1:${http.port}');
  Uri stable(String name) => base.resolve('/s/$name');

  Future<void> _answer(HttpRequest r) async {
    if (r.uri.path.startsWith('/s/')) {
      final n = ++asked;
      await Future<void>.delayed(slow);
      r.response.statusCode = status;
      if (status == 302) r.response.headers.set('location', '$base/film$n?sig=a%2fb~c');
      if (status == 206) r.response.write('x');
    } else {
      fetched++;
      r.response.write('film ${r.uri}');
    }
    await r.response.close();
  }
}

void main() {
  late _Cloud cloud;
  late FilmLinks links;
  late HttpClient player;

  setUp(() async {
    cloud = await _Cloud.start();
    links = FilmLinks();
    player = HttpClient();
  });
  tearDown(() async {
    player.close(force: true);
    await links.close();
    await cloud.http.close(force: true);
  });

  /// One connection of the player: where it is sent, and for how long it may remember that.
  Future<(int, String?, String?)> connect(String from) async {
    final req = await player.getUrl(Uri.parse(from));
    req.followRedirects = false;
    final res = await req.close();
    await res.drain<void>();
    return (res.statusCode, res.headers.value('location'), res.headers.value('cache-control'));
  }

  test('the server is asked once, the player as often as it likes', () async {
    final url = cloud.stable('a.mkv');
    links.look(url);
    final from = await links.forPlayer(url);
    expect(from, startsWith('http://127.0.0.1:'));
    expect(from, endsWith('.mkv'), reason: 'the player guesses the format by it');
    for (var i = 0; i < 4; i++) {
      final (status, to, keep) = await connect(from);
      expect((status, to), (302, '${cloud.base}/film1?sig=a%2fb~c'), reason: 'word for word: it is signed');
      expect(keep, matches(r'^max-age=\d{3,}$'));
    }
    expect((cloud.asked, cloud.fetched), (1, 0), reason: 'the film itself is left to the player');
  });

  test('the player can connect before the server has answered', () async {
    cloud.slow = const Duration(milliseconds: 300);
    final watch = Stopwatch()..start();
    final from = await links.forPlayer(cloud.stable('a.mkv'));
    expect(watch.elapsedMilliseconds, lessThan(200));
    expect((await connect(from)).$1, 302);
    expect(cloud.asked, 1);
  });

  test('a link that stopped working is asked for again, one on its way is not', () async {
    final url = cloud.stable('a.mkv');
    final from = await links.forPlayer(url);
    links.forget(url); // still being asked for
    expect((await connect(from)).$2, contains('/film1'));
    links.forget(url);
    expect((await connect(from)).$2, contains('/film2'));
    expect(cloud.asked, 2);
  });

  test('an old answer is asked for again', () async {
    final short = FilmLinks(keep: const Duration(milliseconds: 100));
    addTearDown(short.close);
    final from = await short.forPlayer(cloud.stable('a.mkv'));
    await connect(from);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect((await connect(from)).$2, contains('/film2'));
  });

  test('a refusal reaches the player as it is, and is not remembered', () async {
    cloud.status = 404;
    final from = await links.forPlayer(cloud.stable('a.mkv'));
    expect((await connect(from)).$1, 404);
    cloud.status = 302;
    expect((await connect(from)).$1, 302);
  });

  test('a server that sends the film itself: straight there', () async {
    cloud.status = 206;
    final url = cloud.stable('a.mkv');
    expect((await connect(await links.forPlayer(url))).$2, '$url');
    expect((await links.source(url)).direct, isTrue);
  });

  test('a server that cannot be reached: the player is sent there to see for itself', () async {
    await cloud.http.close(force: true);
    final url = cloud.stable('a.mkv');
    final (status, to, keep) = await connect(await links.forPlayer(url));
    expect((status, to, keep), (302, '$url', 'no-store'));
  });

  test('only the server\'s own links; nothing else on this device gets an answer', () async {
    for (final u in ['file:///tmp/s/a.mkv', 'https://cdn.example/film.mkv']) {
      expect(await links.forPlayer(Uri.parse(u)), u);
    }
    final from = Uri.parse(await links.forPlayer(cloud.stable('a.mkv')));
    expect((await connect('${from.replace(path: '/s/a.mkv')}')).$1, 404);
  });
}
