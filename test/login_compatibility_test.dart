import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torbox_strm_player/api/torbox_api.dart';
import 'package:torbox_strm_player/settings.dart';

void main() {
  final server = Uri.parse('https://legacy.example:8443/media/');

  setUp(() async {
    SharedPreferences.setMockInitialValues({'flutter.server_url': server.toString()});
    await ServerStore.load();
  });

  test('legacy URL stays usable but is hidden from labels and logs', () async {
    expect(await ServerStore.load(), server);
    expect(ServerStore.hidden, isTrue);
    expect(ServerStore.label(server), 'Máy chủ riêng');
    expect(ServerStore.redact('GET $server LEGACY.EXAMPLE'), isNot(contains('legacy.example')));
    expect(ServerStore.redact('LEGACY.EXAMPLE'), '[máy chủ]');
    await ServerStore.save(server, viaIdentity: 'TBS01');
    expect(ServerStore.label(server), 'TBS01');
    await ServerStore.save(server);
    expect(ServerStore.label(server), 'Máy chủ riêng');
    expect(TorboxApiException(500, 'Failure at $server').message, isNot(contains(server.host)));
  });

  Future<void> check(int status, String response) async {
    final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async {
      await listener.close(force: true);
    });
    listener.listen((request) async {
      expect(request.method, 'POST');
      expect(request.uri.path, '/base/api/app/enroll');
      expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
      expect(await utf8.decoder.bind(request).join(), '{}');
      request.response.statusCode = status;
      request.response.write(response);
      await request.response.close();
    });
    final client = TorboxApiClient(Uri.parse('http://127.0.0.1:${listener.port}/base/'));
    await client.checkLoginApi();
  }

  test('native API validates JSON before checking credentials', () async {
    await check(422, 'missing field user');
    await check(400, 'invalid request');
  });

  test('legacy 401 or absent endpoint identifies unavailable login API', () async {
    for (final status in [401, 403, 404, 405]) {
      await expectLater(check(status, '{"error":"unauthorized"}'), throwsA(isA<TorboxApiException>()
          .having((e) => e.statusCode, 'status', status)
          .having((e) => e.message, 'message', contains('API đăng nhập thiết bị'))));
    }
  });

  test('a web fallback or rate limit is not a credential rejection', () async {
    await expectLater(check(200, '<html>Login</html>'), throwsA(isA<TorboxApiException>()));
    await expectLater(check(429, ''), throwsA(isA<TorboxApiException>()
        .having((e) => e.message, 'message', contains('giới hạn'))));
  });
}
