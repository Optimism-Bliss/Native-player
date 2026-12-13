import 'package:flutter_test/flutter_test.dart';
import 'package:torbox_strm_player/api/torbox_api.dart';
import 'package:torbox_strm_player/auth/auth_store.dart';
import 'package:torbox_strm_player/settings.dart';

void main() {
  test('AuthSession serializes and checks server match and expiration', () {
    final futureExp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    final s = AuthSession(
      server: Uri.parse('https://strm.example.com/'),
      token: '0.123.abc.sig',
      deviceId: 'abc',
      expiresAt: futureExp,
      username: 'admin',
      admin: true,
      accessMode: 'app',
      profileToken: '0.1.sig',
      activeProfileId: 1,
    );

    final round = AuthSession.fromJson(s.toJson());
    expect(round, isNotNull);
    expect(round!.token, '0.123.abc.sig');
    expect(round.deviceId, 'abc');
    expect(round.accessMode, 'app');
    expect(round.profileToken, '0.1.sig');
    expect(round.activeProfileId, 1);
    expect(round.isExpired, isFalse);
    expect(round.matchesServer(Uri.parse('https://strm.example.com/health')), isTrue);
    expect(round.matchesServer(Uri.parse('https://other.example.com/')), isFalse);
  });

  test('AuthSession detects expired token', () {
    final s = AuthSession(
      server: Uri.parse('https://strm.example.com/'),
      token: 'tok',
      deviceId: 'dev',
      expiresAt: 1000,
      username: 'u',
      admin: false,
      accessMode: 'open',
    );
    expect(s.isExpired, isTrue);
  });

  test('TorboxApiException treats 401 and 404 as unauthorized in app-only mode', () {
    expect(TorboxApiException(401, 'unauth').isUnauthorized, isTrue);
    expect(TorboxApiException(404, 'hidden').isUnauthorized, isTrue);
    expect(TorboxApiException(500, 'err').isUnauthorized, isFalse);
  });

  test('ServerStore.normalize normalizes scheme and trailing slash', () {
    expect(ServerStore.normalize('media.example.com')?.toString(), 'https://media.example.com/');
    expect(ServerStore.normalize('http://192.168.1.5:8080')?.toString(), 'http://192.168.1.5:8080/');
    expect(ServerStore.normalize('user:pass@example.com'), isNull);
  });
}
