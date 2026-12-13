import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connect_code.dart';
import 'settings.dart';

/// Kết quả phân tích chuỗi người dùng nhập vào màn hình kết nối:
/// có thể là tên Identity ngắn gọn (`TBS01`, `TBS01#4821`) hoặc token offline `TBID1-...`.
class IdentitySpec {
  const IdentitySpec._({this.name, this.compactToken, this.pin = ''});

  final String? name;
  final String? compactToken;
  final String pin;

  bool get isCompact => compactToken != null;

  /// Trả về `IdentitySpec` nếu [input] là định danh máy chủ hoặc token `TBID1-`, ngược lại trả về `null`.
  static IdentitySpec? parse(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;
    if (looksLikeServerCode(trimmed)) return null;
    if (trimmed.contains('://') || trimmed.contains('/') || trimmed.contains(' ')) return null;

    var left = trimmed;
    var pin = '';
    final hash = trimmed.indexOf('#');
    if (hash >= 0) {
      left = trimmed.substring(0, hash).trim();
      pin = trimmed.substring(hash + 1).trim();
    }

    if (left.toUpperCase().startsWith('TBID1-')) {
      return IdentitySpec._(compactToken: left, pin: pin);
    }

    // Hostname / IP / host:port không phải Identity.
    if (left.contains('.') || left.contains(':')) return null;
    final norm = IdentityCrypto.normalizeName(left);
    if (norm == null || norm == 'localhost') return null;
    return IdentitySpec._(name: norm, pin: pin);
  }
}

/// Bản ghi JSON tĩnh lưu trên registry tại `<lookup_id>.json`.
class IdentityRecord {
  const IdentityRecord({
    required this.v,
    required this.id,
    required this.nonce,
    required this.ct,
    required this.mac,
  });

  final int v;
  final String id;
  final String nonce;
  final String ct;
  final String mac;

  static IdentityRecord? fromJson(Map<String, dynamic> j) {
    final v = (j['v'] as num?)?.toInt();
    final id = j['id'] as String?;
    final nonce = j['nonce'] as String?;
    final ct = j['ct'] as String?;
    final mac = j['mac'] as String?;
    if (v == null || id == null || nonce == null || ct == null || mac == null) return null;
    return IdentityRecord(v: v, id: id, nonce: nonce, ct: ct, mac: mac);
  }
}

class CompactIdentityResult {
  const CompactIdentityResult({
    this.identity,
    this.uri,
    this.needsPin = false,
    this.error,
  });

  final String? identity;
  final Uri? uri;
  final bool needsPin;
  final String? error;
}

/// Tương thích bit-for-bit với `Torbox-Strm/src/identity.rs`:
/// SHA-256-CTR + HMAC-SHA256 dùng hoàn toàn `package:crypto`.
class IdentityCrypto {
  static final _namePattern = RegExp(r'^[a-z0-9][a-z0-9_-]{2,23}$');

  static String? normalizeName(String raw) {
    final s = raw.trim().toLowerCase();
    return _namePattern.hasMatch(s) ? s : null;
  }

  static String displayName(String raw) => raw.trim().toUpperCase();

  static String lookupId(String normalizedName) {
    final bytes = utf8.encode('tbs-id-v1:$normalizedName');
    return sha256.convert(bytes).toString();
  }

  static ({List<int> keyEnc, List<int> keyMac}) _deriveKeys(String normalizedName, String pin) {
    final master = sha256.convert(utf8.encode('tbs-key-v1:$normalizedName|${pin.trim()}')).bytes;
    final keyEnc = sha256.convert([...utf8.encode('enc|'), ...master]).bytes;
    final keyMac = sha256.convert([...utf8.encode('mac|'), ...master]).bytes;
    return (keyEnc: keyEnc, keyMac: keyMac);
  }

  static List<int> _streamXor(List<int> keyEnc, List<int> nonce, List<int> data) {
    final out = List<int>.filled(data.length, 0);
    var counter = 0;
    for (var offset = 0; offset < data.length; offset += 32) {
      final ctr = [
        (counter >> 24) & 0xFF,
        (counter >> 16) & 0xFF,
        (counter >> 8) & 0xFF,
        counter & 0xFF,
      ];
      final block = sha256.convert([...keyEnc, ...nonce, ...ctr]).bytes;
      final end = offset + 32 < data.length ? offset + 32 : data.length;
      for (var i = offset; i < end; i++) {
        out[i] = data[i] ^ block[i - offset];
      }
      counter++;
    }
    return out;
  }

  static List<int> _computeMac(List<int> keyMac, String idHex, List<int> nonce, List<int> ct) {
    final msg = <int>[
      ...utf8.encode('v1|'),
      ...utf8.encode(idHex),
      ...nonce,
      ...ct,
    ];
    return Hmac(sha256, keyMac).convert(msg).bytes;
  }

  static bool _ctEq(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static List<int>? _decodeHex(String s) {
    final clean = s.trim();
    if (clean.length.isOdd) return null;
    final out = <int>[];
    for (var i = 0; i < clean.length; i += 2) {
      final v = int.tryParse(clean.substring(i, i + 2), radix: 16);
      if (v == null) return null;
      out.add(v);
    }
    return out;
  }

  static List<int>? _decodeB64Url(String s) {
    try {
      return base64Url.decode(base64Url.normalize(s.trim()));
    } catch (_) {
      return null;
    }
  }

  static Uri? decodeRecord(String nameRaw, String pin, IdentityRecord rec) {
    if (rec.v != 1) return null;
    final name = normalizeName(nameRaw);
    if (name == null) return null;
    final expectedId = lookupId(name);
    if (rec.id.toLowerCase() != expectedId) return null;

    final nonce = _decodeB64Url(rec.nonce);
    final ct = _decodeB64Url(rec.ct);
    final mac = _decodeHex(rec.mac);
    if (nonce == null || nonce.length != 16 || ct == null || mac == null || mac.length != 32) {
      return null;
    }

    final keys = _deriveKeys(name, pin);
    final expectedMac = _computeMac(keys.keyMac, expectedId, nonce, ct);
    if (!_ctEq(mac, expectedMac)) return null;

    try {
      final pt = _streamXor(keys.keyEnc, nonce, ct);
      final j = jsonDecode(utf8.decode(pt));
      if (j is! Map<String, dynamic>) return null;
      if ((j['v'] as num?)?.toInt() != 1) return null;
      final url = j['url'];
      if (url is! String) return null;
      return ServerStore.normalize(url);
    } catch (_) {
      return null;
    }
  }

  static CompactIdentityResult decodeCompact(String token, {String pin = ''}) {
    final t = token.trim();
    if (t.length < 7 || !t.substring(0, 6).toUpperCase().startsWith('TBID1-')) {
      return const CompactIdentityResult(error: 'Token không bắt đầu bằng TBID1-.');
    }
    final raw = _decodeB64Url(t.substring(6));
    if (raw == null) {
      return const CompactIdentityResult(error: 'Token TBID1 không hợp lệ.');
    }
    try {
      final j = jsonDecode(utf8.decode(raw));
      if (j is! Map<String, dynamic> || (j['v'] as num?)?.toInt() != 1) {
        return const CompactIdentityResult(error: 'Phiên bản TBID1 không được hỗ trợ.');
      }
      final s = j['s'] as String?;
      final n = j['n'] as String?;
      final c = j['c'] as String?;
      final m = j['m'] as String?;
      final hasPin = j['p'] == true;
      if (s == null || n == null || c == null || m == null) {
        return const CompactIdentityResult(error: 'Dữ liệu TBID1 bị thiếu.');
      }
      final name = normalizeName(s);
      if (name == null) {
        return const CompactIdentityResult(error: 'Tên Identity trong TBID1 không hợp lệ.');
      }
      final label = displayName(name);
      if (hasPin && pin.trim().isEmpty) {
        return CompactIdentityResult(
          identity: label,
          needsPin: true,
          error: 'Identity $label có PIN — nhập dạng $label#PIN hoặc TBID1-...#PIN.',
        );
      }
      final rec = IdentityRecord(v: 1, id: lookupId(name), nonce: n, ct: c, mac: m);
      final uri = decodeRecord(name, pin, rec);
      if (uri == null) {
        return CompactIdentityResult(
          identity: label,
          error: hasPin ? 'Sai PIN cho Identity $label.' : 'Không giải mã được token cho $label.',
        );
      }
      return CompactIdentityResult(identity: label, uri: uri);
    } catch (_) {
      return const CompactIdentityResult(error: 'Không đọc được token TBID1.');
    }
  }
}

class IdentityResolveResult {
  const IdentityResolveResult({
    this.identity,
    this.uri,
    this.error,
    this.source,
  });

  final String? identity;
  final Uri? uri;
  final String? error;
  final String? source;
}

/// Lưu URL registry tra cứu `<lookup_id>.json` và các alias thử nghiệm cục bộ (`TBS01 -> URL`).
class IdentityRegistryStore {
  static const _registryKey = 'identity_registry_url';
  static const _aliasesKey = 'identity_local_aliases';

  static Future<String?> loadRegistryUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_registryKey)?.trim();
    return (raw == null || raw.isEmpty) ? null : raw;
  }

  static Future<void> saveRegistryUrl(String? url) async {
    final prefs = await SharedPreferences.getInstance();
    final clean = url?.trim().replaceFirst(RegExp(r'/+$'), '');
    if (clean == null || clean.isEmpty) {
      await prefs.remove(_registryKey);
    } else {
      await prefs.setString(_registryKey, clean);
    }
  }

  static Future<Map<String, String>> loadAliases() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_aliasesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final e in decoded.entries)
          if (e.key is String && e.value is String) (e.key as String).toUpperCase(): e.value as String,
      };
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveAlias(String nameRaw, String urlRaw) async {
    final norm = IdentityCrypto.normalizeName(nameRaw);
    final uri = ServerStore.normalize(urlRaw);
    if (norm == null || uri == null) return;
    final all = await loadAliases();
    all[IdentityCrypto.displayName(norm)] = uri.toString();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_aliasesKey, jsonEncode(all));
  }

  static Future<void> removeAlias(String nameRaw) async {
    final disp = IdentityCrypto.displayName(nameRaw);
    final all = await loadAliases();
    all.remove(disp);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_aliasesKey, jsonEncode(all));
  }

  /// Giải quyết `TBS01`, `TBS01#PIN` hoặc `TBID1-...` thành `Uri` máy chủ.
  static Future<IdentityResolveResult> resolve(IdentitySpec spec) async {
    if (spec.isCompact) {
      final res = IdentityCrypto.decodeCompact(spec.compactToken!, pin: spec.pin);
      if (res.uri == null) {
        return IdentityResolveResult(identity: res.identity, error: res.error);
      }
      return IdentityResolveResult(identity: res.identity, uri: res.uri, source: 'token');
    }

    final norm = spec.name;
    if (norm == null) {
      return const IdentityResolveResult(error: 'Tên Identity không hợp lệ.');
    }
    final disp = IdentityCrypto.displayName(norm);

    // 1. Alias cục bộ (ưu tiên cao nhất khi thử nghiệm server khác không cần registry HTTP).
    final aliases = await loadAliases();
    final localRaw = aliases[disp];
    if (localRaw != null) {
      final localUri = ServerStore.normalize(localRaw);
      if (localUri != null) {
        return IdentityResolveResult(identity: disp, uri: localUri, source: 'local');
      }
    }

    // 2. Registry từ xa: GET <registryUrl>/<lookup_id>.json
    final reg = await loadRegistryUrl();
    if (reg == null || reg.isEmpty) {
      return IdentityResolveResult(
        identity: disp,
        error: 'Chưa có Registry URL hoặc alias cho "$disp". Bấm "Cấu hình Identity" để thêm server "$disp" hoặc dán token TBID1-.',
      );
    }

    final base = ServerStore.normalize(reg);
    if (base == null) {
      return const IdentityResolveResult(error: 'Registry URL không hợp lệ.');
    }
    final idHex = IdentityCrypto.lookupId(norm);
    final recordUri = base.resolve('$idHex.json');

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(recordUri).timeout(const Duration(seconds: 10));
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
      if (res.statusCode == 404) {
        return IdentityResolveResult(
          identity: disp,
          error: 'Không tìm thấy Identity "$disp" trên registry ($idHex.json).',
        );
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return IdentityResolveResult(error: 'Registry trả về lỗi HTTP ${res.statusCode}.');
      }
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        return const IdentityResolveResult(error: 'Bản ghi Identity không phải JSON hợp lệ.');
      }
      final rec = IdentityRecord.fromJson(decoded);
      if (rec == null) {
        return const IdentityResolveResult(error: 'Bản ghi Identity thiếu trường bắt buộc.');
      }
      final uri = IdentityCrypto.decodeRecord(norm, spec.pin, rec);
      if (uri == null) {
        return IdentityResolveResult(
          identity: disp,
          error: spec.pin.isEmpty
              ? 'Không giải mã được "$disp" (có thể cần PIN dạng $disp#PIN).'
              : 'Sai tên "$disp" hoặc PIN.',
        );
      }
      return IdentityResolveResult(identity: disp, uri: uri, source: 'registry');
    } on SocketException catch (e) {
      return IdentityResolveResult(error: 'Không kết nối được tới registry: ${e.message}');
    } catch (e) {
      return IdentityResolveResult(error: 'Lỗi tra cứu Identity "$disp": $e');
    } finally {
      client.close(force: true);
    }
  }
}
