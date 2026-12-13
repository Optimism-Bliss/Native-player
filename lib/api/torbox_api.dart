import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../auth/auth_store.dart';
import '../settings.dart';
import 'models.dart';

class TorboxApiException implements Exception {
  TorboxApiException(this.statusCode, String message) : message = ServerStore.redact(message);

  final int statusCode;
  final String message;

  bool get isUnauthorized => statusCode == 401 || statusCode == 404;

  @override
  String toString() => message;
}

class DeviceLoginChallenge {
  const DeviceLoginChallenge({
    required this.deviceCode,
    required this.userCode,
    required this.expiresIn,
  });

  final String deviceCode;
  final String userCode;
  final int expiresIn;
}

class ProfileInfo {
  const ProfileInfo({
    required this.pid,
    required this.name,
    required this.hasPin,
    required this.hideJav,
    required this.color,
    required this.current,
  });

  final int pid;
  final String name;
  final bool hasPin;
  final bool hideJav;
  final int color;
  final bool current;

  static ProfileInfo fromMap(Map<String, Object?> m) => ProfileInfo(
    pid: (m['pid'] as num?)?.toInt() ?? 0,
    name: (m['name'] as String?) ?? 'Chính',
    hasPin: m['pin'] == true,
    hideJav: m['hide_jav'] == true,
    color: (m['color'] as num?)?.toInt() ?? 0,
    current: m['current'] == true,
  );
}

class AppDeviceInfo {
  const AppDeviceInfo({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.appVersion,
    required this.ip,
    required this.createdAt,
    required this.lastSeen,
    required this.current,
    required this.active,
  });

  final String deviceId;
  final String deviceName;
  final String platform;
  final String? appVersion;
  final String? ip;
  final int createdAt;
  final int lastSeen;
  final bool current;
  final bool active;

  static AppDeviceInfo fromMap(Map<String, Object?> m) => AppDeviceInfo(
    deviceId: (m['device_id'] as String?) ?? '',
    deviceName: (m['device_name'] as String?) ?? 'Thiết bị',
    platform: (m['platform'] as String?) ?? 'app',
    appVersion: m['app_version'] as String?,
    ip: m['ip'] as String?,
    createdAt: (m['created_at'] as num?)?.toInt() ?? 0,
    lastSeen: (m['last_seen'] as num?)?.toInt() ?? 0,
    current: m['current'] == true,
    active: m['active'] == true,
  );
}

class BootstrapData {
  const BootstrapData({
    required this.username,
    required this.admin,
    required this.deviceId,
    required this.profileNeeded,
    required this.profiles,
    required this.devices,
    required this.serverVersion,
    required this.accessMode,
    required this.appOnly,
    required this.disableWebUi,
    this.serverIdentity,
    required this.playLinkAuth,
    required this.catalogEnabled,
  });

  final String username;
  final bool admin;
  final String? deviceId;
  final bool profileNeeded;
  final List<ProfileInfo> profiles;
  final List<AppDeviceInfo> devices;
  final String serverVersion;
  final String accessMode;
  final bool appOnly;
  final bool disableWebUi;
  final String? serverIdentity;
  final bool playLinkAuth;
  final bool catalogEnabled;
}

/// Client HTTP JSON nói chuyện trực tiếp với server TorBox STRM bằng Bearer token
/// của thiết bị (không phụ thuộc WebView / cookie trình duyệt).
class TorboxApiClient {
  TorboxApiClient(this.server, {this._session});

  final Uri server;
  AuthSession? _session;

  AuthSession? get session => _session;

  /// Header dùng cho `Image.network` khi tải ảnh proxy `/api/img/` hoặc `/api/jav-img` ở `ACCESS_MODE=app`.
  Map<String, String> get authHeaders {
    final s = _session;
    if (s == null) return const {};
    return {
      'Authorization': 'Bearer ${s.token}',
      if (s.profileToken != null && s.profileToken!.isNotEmpty) 'x-profile-token': s.profileToken!,
    };
  }

  Uri? imageUrl(String? raw, {String width = 'w342'}) => resolveMediaImageUrl(server, raw, width: width);

  Uri _endpoint(String path, [Map<String, String>? query]) {
    final clean = path.startsWith('/') ? path.substring(1) : path;
    final u = server.resolve(clean);
    if (query == null || query.isEmpty) return u;
    return u.replace(queryParameters: query);
  }

  Future<Map<String, Object?>> _requestJson(
    String method,
    String path, {
    Map<String, String>? query,
    Object? body,
    bool authenticated = true,
  }) async {
    final s = authenticated ? (_session ?? await AuthStore.loadFor(server)) : null;
    _session ??= s;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      final req = await client.openUrl(method, _endpoint(path, query)).timeout(const Duration(seconds: 15));
      if (!authenticated) req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (s != null) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${s.token}');
        if (s.profileToken != null && s.profileToken!.isNotEmpty) {
          req.headers.set('x-profile-token', s.profileToken!);
        }
      }
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode(body));
      }
      final res = await req.close().timeout(const Duration(seconds: 25));
      final raw = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 25));

      Map<String, Object?>? parsed;
      if (raw.trim().isNotEmpty) {
        try {
          final dec = jsonDecode(raw);
          if (dec is Map) {
            parsed = dec.map((k, v) => MapEntry(k.toString(), v));
          }
        } catch (_) {}
      }

      if (res.statusCode < 200 || res.statusCode >= 300) {
        final msg = (parsed?['error'] as String?) ??
            (res.statusCode == 404
                ? 'Không xác thực được hoặc máy chủ từ chối (HTTP 404).'
                : raw.trim().isNotEmpty
                ? raw.trim()
                : 'Lỗi máy chủ (HTTP ${res.statusCode})');
        throw TorboxApiException(res.statusCode, msg);
      }
      return parsed ?? const {};
    } on TorboxApiException {
      rethrow;
    } on HandshakeException {
      throw TorboxApiException(0, 'Chứng chỉ HTTPS của máy chủ không hợp lệ.');
    } on SocketException {
      throw TorboxApiException(0, 'Không kết nối được tới máy chủ. Kiểm tra mạng và thử lại.');
    } on TimeoutException {
      throw TorboxApiException(0, 'Máy chủ phản hồi quá chậm.');
    } finally {
      client.close(force: true);
    }
  }

  /// The native server rejects {} during JSON validation, before checking
  /// credentials or counting login attempts. Legacy middleware returns 401.
  Future<void> checkLoginApi() async {
    try {
      await _requestJson('POST', '/api/app/enroll', authenticated: false, body: const <String, Object?>{});
    } on TorboxApiException catch (e) {
      switch (e.statusCode) {
        case 400:
        case 422:
          return;
        case 0:
          rethrow;
        case 429:
          throw TorboxApiException(429, 'Máy chủ đang giới hạn yêu cầu. Vui lòng thử lại sau.');
        case 401:
        case 403:
        case 404:
        case 405:
          throw TorboxApiException(e.statusCode,
            'Máy chủ chưa hỗ trợ hoặc đang chặn API đăng nhập thiết bị (HTTP ${e.statusCode}). '
            'Hãy cập nhật máy chủ lên bản Browserless hoặc chọn Đổi máy chủ.');
        default:
          throw TorboxApiException(e.statusCode,
            'Không kiểm tra được API đăng nhập (HTTP ${e.statusCode}). Vui lòng thử lại sau.');
      }
    }
    // A legacy web fallback can return a 200 HTML login page.
    throw TorboxApiException(200, 'Máy chủ không trả về phản hồi đăng nhập thiết bị hợp lệ. '
        'Hãy kiểm tra phiên bản máy chủ hoặc chọn Đổi máy chủ.');
  }

  /// Đăng ký thiết bị mới bằng tài khoản + mật khẩu -> lưu Bearer token vào [AuthStore].
  Future<AuthSession> enroll({
    required String user,
    required String password,
    String? deviceName,
    String? platform,
  }) async {
    final ver = await AuthStore.appVersion();
    final data = await _requestJson(
      'POST',
      '/api/app/enroll',
      authenticated: false,
      body: {
        'user': user.trim(),
        'password': password,
        'device_name': deviceName ?? AuthStore.defaultDeviceName(),
        'platform': platform ?? AuthStore.defaultPlatform(),
        'app_version': ver,
      },
    );
    final session = _parseSessionFromAuthPayload(data, fallbackUser: user.trim());
    _session = session;
    await AuthStore.save(session);
    return session;
  }

  /// Bắt đầu phiên đăng nhập QR / mã 8 ký tự cho TV hoặc máy không tiện gõ.
  Future<DeviceLoginChallenge> startDeviceLogin() async {
    final data = await _requestJson('POST', '/api/app/device/start', authenticated: false);
    return DeviceLoginChallenge(
      deviceCode: (data['device_code'] as String?) ?? '',
      userCode: (data['user_code'] as String?) ?? '',
      expiresIn: (data['expires_in'] as num?)?.toInt() ?? 600,
    );
  }

  /// Kiểm tra trạng thái mã thiết bị: trả về [AuthSession] khi được duyệt, `null` khi chờ/hết hạn.
  /// Ném [TorboxApiException] nếu mã hết hạn hẳn (`state == 'expired'`).
  Future<AuthSession?> pollDeviceLogin(String deviceCode, {String? deviceName, String? platform}) async {
    final ver = await AuthStore.appVersion();
    final data = await _requestJson(
      'POST',
      '/api/app/device/poll',
      authenticated: false,
      body: {
        'device_code': deviceCode,
        'device_name': deviceName ?? AuthStore.defaultDeviceName(),
        'platform': platform ?? AuthStore.defaultPlatform(),
        'app_version': ver,
      },
    );
    final state = data['state'] as String?;
    if (state == 'expired') {
      throw TorboxApiException(410, 'Mã đăng nhập đã hết hạn.');
    }
    if (state != 'approved') return null;
    final session = _parseSessionFromAuthPayload(data);
    _session = session;
    await AuthStore.save(session);
    return session;
  }

  Future<void> approveDeviceCode(String code) async {
    await _requestJson('POST', '/api/app/device/approve', body: {'code': code});
  }

  Future<BootstrapData> bootstrap() async {
    final data = await _requestJson('GET', '/api/app/bootstrap');
    final meRaw = data['me'];
    final me = meRaw is Map ? meRaw.map((k, v) => MapEntry(k.toString(), v)) : const <String, Object?>{};
    final srvRaw = data['server'];
    final srv = srvRaw is Map ? srvRaw.map((k, v) => MapEntry(k.toString(), v)) : const <String, Object?>{};

    final profiles = <ProfileInfo>[];
    if (data['profiles'] is List) {
      for (final item in (data['profiles'] as List)) {
        if (item is Map) {
          profiles.add(ProfileInfo.fromMap(item.map((k, v) => MapEntry(k.toString(), v))));
        }
      }
    }

    final devices = <AppDeviceInfo>[];
    if (data['devices'] is List) {
      for (final item in (data['devices'] as List)) {
        if (item is Map) {
          devices.add(AppDeviceInfo.fromMap(item.map((k, v) => MapEntry(k.toString(), v))));
        }
      }
    }

    return BootstrapData(
      username: (me['name'] as String?) ?? (_session?.username ?? ''),
      admin: me['admin'] == true,
      deviceId: data['device_id'] as String?,
      profileNeeded: data['profile_needed'] == true,
      profiles: profiles,
      devices: devices,
      serverVersion: (srv['version'] as String?) ?? '',
      accessMode: (srv['access_mode'] as String?) ?? 'open',
      appOnly: srv['app_only'] == true,
      disableWebUi: srv['disable_web_ui'] == true,
      serverIdentity: srv['identity'] as String?,
      playLinkAuth: srv['play_link_auth'] == true,
      catalogEnabled: srv['catalog'] == true,
    );
  }

  Future<List<AppDeviceInfo>> listDevices() async {
    final data = await _requestJson('GET', '/api/app/devices');
    final out = <AppDeviceInfo>[];
    if (data['devices'] is List) {
      for (final item in (data['devices'] as List)) {
        if (item is Map) {
          out.add(AppDeviceInfo.fromMap(item.map((k, v) => MapEntry(k.toString(), v))));
        }
      }
    }
    return out;
  }

  Future<int> revokeDevice({String? deviceId, bool others = false}) async {
    final data = await _requestJson(
      'POST',
      '/api/app/devices/revoke',
      body: {
        'device_id': ?deviceId,
        if (others) 'others': true,
      },
    );
    return (data['revoked'] as num?)?.toInt() ?? (data['ok'] == true ? 1 : 0);
  }

  Future<void> selectProfile(int pid, {String pin = ''}) async {
    final data = await _requestJson(
      'POST',
      '/api/profiles/select',
      body: {'pid': pid, if (pin.isNotEmpty) 'pin': pin},
    );
    final tok = data['profile_token'] as String?;
    final current = _session ?? await AuthStore.loadFor(server);
    if (current != null && tok != null && tok.isNotEmpty) {
      final updated = current.copyWith(profileToken: tok, activeProfileId: pid);
      _session = updated;
      await AuthStore.save(updated);
    }
  }

  Future<void> logout() async {
    try {
      await _requestJson('POST', '/api/app/logout');
    } catch (_) {
      // Thu hồi local kể cả khi server offline hoặc phiên đã bị thu hồi trước đó.
    } finally {
      _session = null;
      await AuthStore.clear();
    }
  }

  // ---- Pha 2: Home, Thư viện, Chi tiết, Phát trực tiếp ----

  Future<HomeData> fetchHome() async {
    final data = await _requestJson('GET', '/api/home');
    return HomeData.fromMap(data);
  }

  Future<LibraryPage> fetchLibrary({
    required String mediaType,
    String q = '',
    String genre = '',
    String sort = 'recent',
    int page = 0,
    int limit = 40,
  }) async {
    final data = await _requestJson(
      'GET',
      '/api/library',
      query: {
        'type': mediaType,
        if (q.trim().isNotEmpty) 'q': q.trim(),
        if (genre.trim().isNotEmpty) 'genre': genre.trim(),
        'sort': sort,
        'page': '$page',
        'limit': '$limit',
      },
    );
    return LibraryPage.fromMap(data);
  }

  Future<List<String>> fetchGenres(String mediaType) async {
    final data = await _requestJson('GET', '/api/facets', query: {'type': mediaType});
    final raw = data['genres'];
    if (raw is! List) return const [];
    final out = <String>[];
    for (final g in raw) {
      if (g is Map && g['value'] is String && (g['value'] as String).isNotEmpty) {
        out.add(g['value'] as String);
      }
    }
    return out;
  }

  Future<MediaGroupDetail> fetchGroup(String key) async {
    final data = await _requestJson('GET', '/api/group', query: {'key': key});
    return MediaGroupDetail.fromMap(data);
  }

  Future<void> prewarm(String key) async {
    try {
      await _requestJson('POST', '/api/prewarm', query: {'key': key});
    } catch (_) {}
  }

  Future<void> markWatched({String? key, String? mid, bool watched = true}) async {
    await _requestJson(
      'POST',
      '/api/watch/mark',
      body: {
        if (key != null && key.isNotEmpty) 'key': key,
        if (mid != null && mid.isNotEmpty) 'mid': mid,
        'watched': watched,
      },
    );
  }

  // ---- Pha 3: Discover, Addon Play, MyList, Follows, History, Profiles ----

  Future<DiscoverPage> fetchDiscover({
    String section = 'trending',
    String kind = 'movie',
    String q = '',
    String sort = 'popular',
    int page = 1,
  }) async {
    final data = await _requestJson(
      'GET',
      '/api/discover',
      query: {
        'section': q.trim().isNotEmpty ? 'search' : section,
        'kind': kind,
        'sort': sort,
        'page': '$page',
        if (q.trim().isNotEmpty) 'q': q.trim(),
      },
    );
    return DiscoverPage.fromMap(data);
  }

  Future<DiscoverDetail> fetchDiscoverItem(String kind, int id) async {
    final data = await _requestJson(
      'GET',
      '/api/discover/item',
      query: {'kind': kind, 'id': '$id'},
    );
    return DiscoverDetail.fromMap(data);
  }

  Future<PlayOptionsResult> fetchPlayOptions({
    required String kind,
    required int id,
    int? season,
    int? episode,
    int? screen,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/play/options',
      body: {
        'kind': kind,
        'id': id,
        'season': ?season,
        'episode': ?episode,
        if (screen != null && screen > 0) 'screen': screen,
      },
    );
    return PlayOptionsResult.fromMap(data);
  }

  Future<({String key, String url})> selectSource({
    required String token,
    String action = 'play',
    bool confirm = false,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/sources/select',
      body: {'token': token, 'action': action, if (confirm) 'confirm': true},
    );
    final url = data['url'] as String?;
    final key = (data['key'] as String?) ?? 'x:${DateTime.now().millisecondsSinceEpoch}';
    if (url == null || url.isEmpty) {
      throw TorboxApiException(502, (data['message'] as String?) ?? 'Nguồn không trả link phát');
    }
    return (key: key, url: url);
  }

  Future<bool> setMyList(String groupKey, {required bool on}) async {
    final data = await _requestJson('POST', '/api/mylist', body: {'group': groupKey, 'on': on});
    return data['on'] == true;
  }

  Future<List<DiscoverItem>> listFollows() async {
    final data = await _requestJson('GET', '/api/follows');
    final out = <DiscoverItem>[];
    if (data['items'] is List) {
      for (final raw in (data['items'] as List)) {
        if (raw is Map) {
          final parsed = DiscoverItem.fromMap(raw.map((k, v) => MapEntry(k.toString(), v)));
          if (parsed != null) out.add(parsed);
        }
      }
    }
    return out;
  }

  Future<void> setFollow({required String kind, required int id, required String status}) async {
    await _requestJson(
      'POST',
      '/api/follows',
      body: {'kind': kind, 'id': id, 'status': status},
    );
  }

  Future<({List<WatchHistoryEntry> items, bool hasMore})> fetchWatchHistory({
    int page = 0,
    String q = '',
  }) async {
    final data = await _requestJson(
      'GET',
      '/api/watch/history',
      query: {'page': '$page', if (q.trim().isNotEmpty) 'q': q.trim()},
    );
    final items = <WatchHistoryEntry>[];
    if (data['items'] is List) {
      for (final raw in (data['items'] as List)) {
        if (raw is Map) {
          items.add(WatchHistoryEntry.fromMap(raw.map((k, v) => MapEntry(k.toString(), v))));
        }
      }
    }
    return (items: items, hasMore: data['has_more'] == true);
  }

  Future<void> deleteWatchHistory({String? show, bool all = false, bool resetState = false}) async {
    await _requestJson(
      'POST',
      '/api/watch/history/delete',
      body: {
        'show': ?show,
        if (all) 'all': true,
        if (resetState) 'reset_state': true,
      },
    );
  }

  Future<void> saveProfile({
    int? pid,
    required String name,
    String? pin,
    bool hideJav = false,
  }) async {
    await _requestJson(
      'POST',
      '/api/profiles/save',
      body: {
        'pid': ?pid,
        'name': name.trim(),
        'pin': ?pin,
        'hide_jav': hideJav,
      },
    );
  }

  Future<void> deleteProfile(int pid) async {
    await _requestJson('POST', '/api/profiles/delete', body: {'pid': pid});
  }

  Future<void> changePassword({required String oldPassword, required String newPassword}) async {
    await _requestJson(
      'POST',
      '/api/me/password',
      body: {'old': oldPassword, 'new': newPassword},
    );
  }

  // ---- Phụ đề & Tiến độ (DirectApiPageLink) ----

  Future<Map<String, Object?>> subsList(String key) =>
      _requestJson('GET', '/api/subs', query: {'key': key});

  Future<Map<String, Object?>> subGet(String key, String id, {String? lang}) =>
      _requestJson('GET', '/api/subs/get', query: {'key': key, 'id': id, 'lang': ?lang});

  Future<Map<String, Object?>> subsSearch(String key, String langs) =>
      _requestJson('GET', '/api/subs/search', query: {'key': key, 'langs': langs});

  Future<void> postProgress(String key, double positionSeconds, double durationSeconds) async {
    await _requestJson(
      'POST',
      '/api/progress',
      body: {'key': key, 'pos': positionSeconds, 'dur': durationSeconds},
    );
  }

  AuthSession _parseSessionFromAuthPayload(Map<String, Object?> data, {String fallbackUser = ''}) {
    final token = data['token'] as String?;
    final deviceId = data['device_id'] as String?;
    if (token == null || token.isEmpty || deviceId == null || deviceId.isEmpty) {
      throw TorboxApiException(500, 'Phản hồi đăng nhập thiếu token thiết bị.');
    }
    final userRaw = data['user'];
    final userMap = userRaw is Map ? userRaw.map((k, v) => MapEntry(k.toString(), v)) : const <String, Object?>{};
    return AuthSession(
      server: server,
      token: token,
      deviceId: deviceId,
      expiresAt: (data['expires_at'] as num?)?.toInt() ?? 0,
      username: (userMap['name'] as String?) ?? fallbackUser,
      admin: userMap['admin'] == true,
      accessMode: (data['access_mode'] as String?) ?? 'open',
    );
  }
}
