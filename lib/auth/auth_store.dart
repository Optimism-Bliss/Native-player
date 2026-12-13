import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Phiên đăng nhập thiết bị cho Native App (`Authorization: Bearer <token>`).
class AuthSession {
  const AuthSession({
    required this.server,
    required this.token,
    required this.deviceId,
    required this.expiresAt,
    required this.username,
    required this.admin,
    required this.accessMode,
    this.profileToken,
    this.activeProfileId = 0,
  });

  final Uri server;
  final String token;
  final String deviceId;
  final int expiresAt;
  final String username;
  final bool admin;
  final String accessMode;
  final String? profileToken;
  final int activeProfileId;

  bool get isExpired {
    if (expiresAt <= 0) return false;
    final nowSecs = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return nowSecs >= expiresAt;
  }

  bool matchesServer(Uri target) =>
      server.scheme == target.scheme && server.host == target.host && server.port == target.port;

  AuthSession copyWith({
    String? token,
    String? deviceId,
    int? expiresAt,
    String? username,
    bool? admin,
    String? accessMode,
    String? profileToken,
    bool clearProfileToken = false,
    int? activeProfileId,
  }) {
    return AuthSession(
      server: server,
      token: token ?? this.token,
      deviceId: deviceId ?? this.deviceId,
      expiresAt: expiresAt ?? this.expiresAt,
      username: username ?? this.username,
      admin: admin ?? this.admin,
      accessMode: accessMode ?? this.accessMode,
      profileToken: clearProfileToken ? null : (profileToken ?? this.profileToken),
      activeProfileId: activeProfileId ?? this.activeProfileId,
    );
  }

  Map<String, Object?> toJson() => {
    'server': server.toString(),
    'token': token,
    'deviceId': deviceId,
    'expiresAt': expiresAt,
    'username': username,
    'admin': admin,
    'accessMode': accessMode,
    if (profileToken != null) 'profileToken': profileToken,
    'activeProfileId': activeProfileId,
  };

  static AuthSession? fromJson(Map<String, Object?> map) {
    final rawServer = map['server'] as String?;
    final token = map['token'] as String?;
    final deviceId = map['deviceId'] as String?;
    final server = rawServer == null ? null : Uri.tryParse(rawServer);
    if (server == null || token == null || token.isEmpty || deviceId == null || deviceId.isEmpty) {
      return null;
    }
    return AuthSession(
      server: server,
      token: token,
      deviceId: deviceId,
      expiresAt: (map['expiresAt'] as num?)?.toInt() ?? 0,
      username: (map['username'] as String?) ?? '',
      admin: map['admin'] == true,
      accessMode: (map['accessMode'] as String?) ?? 'open',
      profileToken: map['profileToken'] as String?,
      activeProfileId: (map['activeProfileId'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Lưu phiên đăng nhập thiết bị gắn với máy chủ hiện tại.
class AuthStore {
  static const _key = 'app_auth_session_v1';

  static Future<AuthSession?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final session = AuthSession.fromJson(decoded.map((k, v) => MapEntry(k.toString(), v)));
      if (session == null || session.isExpired) {
        await prefs.remove(_key);
        return null;
      }
      return session;
    } catch (_) {
      return null;
    }
  }

  static Future<AuthSession?> loadFor(Uri server) async {
    final s = await load();
    if (s == null || !s.matchesServer(server)) return null;
    return s;
  }

  static Future<void> save(AuthSession session) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(session.toJson()));
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

  static String defaultDeviceName() {
    final host = Platform.localHostname.trim();
    if (host.isNotEmpty) return host;
    return 'TorBox STRM ${Platform.operatingSystem}';
  }

  static String defaultPlatform() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    if (Platform.isWindows) return 'windows';
    if (Platform.isLinux) return 'linux';
    if (Platform.isMacOS) return 'macos';
    return Platform.operatingSystem;
  }

  static Future<String> appVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return '${info.version}+${info.buildNumber}';
    } catch (_) {
      return 'unknown';
    }
  }
}
