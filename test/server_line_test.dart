import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/player/film_links.dart';
import 'package:torbox_strm_player/player/watch_sync.dart';
import 'package:torbox_strm_player/settings.dart';
import 'package:torbox_strm_player/util/server_line.dart';

/// One connection to the server for everything asked around a film.
void main() {
  late HttpServer http;
  final asked = <String>[];
  final connections = <int>{};
  Uri at(String path) => Uri.parse('http://127.0.0.1:${http.port}$path');

  setUp(() async {
    ServerLine.reset();
    asked.clear();
    connections.clear();
    http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    http.listen((r) async {
      asked.add(r.uri.path);
      connections.add(r.connectionInfo!.remotePort);
      await r.drain<void>();
      if (r.uri.path.startsWith('/s/')) {
        r.response
          ..statusCode = 302
          ..headers.set('location', 'http://127.0.0.1:${http.port}/film');
      }
      await r.response.close();
    });
  });
  tearDown(() async {
    ServerLine.reset();
    await http.close(force: true);
  });

  test('the film, then the reports about it, then the next film', () async {
    final links = FilmLinks();
    final watch = WatchTarget(url: at('/api/watch/report'), token: 't');
    await links.source(at('/s/a.mkv'));
    for (var i = 0; i < 3; i++) {
      expect((await watch.call(watch.url, body: {'pos': i}))?.status, 200);
    }
    await links.source(at('/s/b.mkv'));
    expect(asked, ['/s/a.mkv', '/api/watch/report', '/api/watch/report', '/api/watch/report', '/s/b.mkv']);
    expect(connections, hasLength(1));
    await links.close();
  });

  test('opened before the first film is picked', () async {
    WidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await ServerStore.save(at('/'));
    ServerLine.greet(times: 1);
    for (var i = 0; i < 100 && asked.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final links = FilmLinks();
    await links.source(at('/s/a.mkv'));
    expect(asked, ['/health', '/s/a.mkv']);
    expect(connections, hasLength(1));
    await links.close();
  });

  test('a line that gave no answer is not used again, what goes on over it is left alone', () async {
    final old = ServerLine.client;
    final request = await old.getUrl(at('/slow'));
    ServerLine.drop(old);
    expect(ServerLine.client, isNot(same(old)));
    expect((await request.close()).statusCode, 200);
    final now = ServerLine.client;
    ServerLine.drop(old);
    expect(ServerLine.client, same(now));
  });
}
