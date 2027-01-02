import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../util/log.dart';

/// Where and how the native player reports playback to the server (`/api/watch/report`), sent by the page
/// in the `play` message. The token only allows writing this account / profile's progress.
class WatchTarget {
  const WatchTarget({required this.url, required this.token});
  final Uri url;
  final String token;

  static WatchTarget? parse(Object? raw, Uri server) {
    if (raw is! Map) return null;
    final u = raw['url'], t = raw['token'];
    if (u is! String || t is! String || t.isEmpty || t.length > 300) return null;
    final uri = Uri.tryParse(u);
    if (uri == null || uri.host != server.host || uri.userInfo.isNotEmpty || !uri.path.endsWith('/api/watch/report')) return null;
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && server.scheme == 'http')) return null;
    return WatchTarget(url: uri, token: t);
  }

  Map<String, Object?> toJson() => {'url': url.toString(), 'token': token};

  /// Kept open while a film plays (it reports every 20 seconds): a report then costs one round trip instead of three.
  static HttpClient _kept = _client();
  static HttpClient _client() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 6)
    ..idleTimeout = const Duration(seconds: 55);

  /// One request with the player's token; [body] = POST. null = network error. Never throws.
  Future<({int status, Object? json})?> call(Uri to, {Object? body, bool read = false}) async {
    final client = _kept;
    final first = await _once(client, to, body: body, read: read).timeout(const Duration(seconds: 4), onTimeout: () => null);
    if (first != null) return first;
    // the connection from before may be dead without anybody having said so; the server knows a report it gets twice
    if (identical(_kept, client)) _kept = _client();
    client.close();
    return _once(_kept, to, body: body, read: read);
  }

  Future<({int status, Object? json})?> _once(HttpClient http, Uri to, {Object? body, required bool read}) async {
    try {
      final req = await (body == null ? http.getUrl(to) : http.postUrl(to)).timeout(const Duration(seconds: 8));
      req.headers.set('X-Watch-Token', token);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(body)));
      }
      final res = await req.close().timeout(const Duration(seconds: 12));
      if (!read || res.statusCode >= 300) {
        await res.drain<void>();
        return (status: res.statusCode, json: null);
      }
      return (status: res.statusCode, json: jsonDecode(await utf8.decodeStream(res).timeout(const Duration(seconds: 12))));
    } catch (_) {
      return null;
    }
  }
}

/// Platform name for the server's statistics.
String watchClient({required bool tv}) {
  if (tv) return 'androidtv';
  if (Platform.isAndroid) return 'android';
  if (Platform.isWindows) return 'windows';
  if (Platform.isLinux) return 'linux';
  if (Platform.isIOS) return 'ios';
  if (Platform.isMacOS) return 'macos';
  return 'web';
}

/// Sends the real player state straight to the server (not through the WebView), so progress syncs from the
/// TV or while the page is gone too.
///
/// - one session id per opened item; `played` = seconds actually played (a stopwatch that runs only while the
///   player is playing — pauses and seeks add nothing), cumulative, so a resend never counts twice;
/// - `at` = device time: the server ignores a position older than the one it has (other device / late resend);
/// - when offline the newest report of each item waits on disk and is sent when the network is back.
class WatchSync {
  WatchSync(this.target, {required this.client, this.title, this.poster});

  final WatchTarget target;
  final String client;
  final String? title;
  final String? poster;

  static const _queueKey = 'watch_report_queue';
  static final _rand = Random.secure();
  static bool _flushing = false;

  final Stopwatch _played = Stopwatch();
  String _sid = '';
  String? _itemKey;
  int _started = 0;

  /// Starts a new session for an item (new file or next episode).
  void begin(String itemKey) {
    _itemKey = itemKey;
    _played
      ..stop()
      ..reset();
    _started = DateTime.now().millisecondsSinceEpoch;
    _sid = 'n${List.generate(9, (_) => _rand.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  }

  /// Player started / stopped playing (buffering counts as not playing).
  void setPlaying(bool playing) {
    if (playing && !_played.isRunning) _played.start();
    if (!playing && _played.isRunning) _played.stop();
  }

  Map<String, Object?> _body({
    required String key,
    String? mid,
    String? spec,
    required Duration pos,
    required Duration dur,
    required String state,
    required String mode,
    required String source,
  }) => {
    if (RegExp(r'^[0-9a-f]{32}$').hasMatch(key)) 'key': key,
    'mid': ?mid,
    'spec': ?spec,
    'pos': pos.inMilliseconds / 1000,
    'dur': dur.inMilliseconds / 1000,
    'state': state,
    'at': DateTime.now().millisecondsSinceEpoch,
    if (_itemKey == key && _sid.isNotEmpty) 'sid': _sid,
    if (_itemKey == key) 'played': (_played.elapsedMilliseconds / 100).round() / 10,
    if (_itemKey == key) 'started': _started,
    'client': client,
    'device': _device,
    'mode': mode,
    'source': source,
    'title': ?title,
    'poster': ?poster,
  };

  static final String _device = () {
    try {
      final h = Platform.localHostname;
      return h.length > 60 ? h.substring(0, 60) : h;
    } catch (_) {
      return '';
    }
  }();

  /// Sends one report; on a network error keeps it for later. Never throws.
  Future<bool> report({
    required String key,
    String? mid,
    String? spec,
    required Duration pos,
    required Duration dur,
    required String state,
    String mode = 'direct',
    String source = 'torbox',
  }) async {
    final body = _body(key: key, mid: mid, spec: spec, pos: pos, dur: dur, state: state, mode: mode, source: source);
    final ok = await _post(target, body);
    if (ok == null) {
      await _enqueue(target, body);
      return false;
    }
    unawaited(flush());
    return ok;
  }

  /// true = accepted, false = rejected (bad token…: dropped), null = network / server error (retry later).
  static Future<bool?> _post(WatchTarget t, Map<String, Object?> body) async {
    final res = await t.call(t.url, body: body);
    if (res == null || res.status >= 500) return null;
    if (res.status >= 400) appLog('watch report: HTTP ${res.status}');
    return res.status < 300;
  }

  static Future<void> _enqueue(WatchTarget t, Map<String, Object?> body) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _load(prefs);
      final id = _viewing(body);
      list.removeWhere((x) => _viewing(x['b'] as Map) == id);
      list.add({'t': t.toJson(), 'b': body});
      while (list.length > 50) {
        list.removeAt(0);
      }
      await prefs.setString(_queueKey, jsonEncode(list));
    } catch (e) {
      appLog('watch queue: $e');
    }
  }

  /// Item + session of a report: only the last one of each is worth keeping.
  static String _viewing(Map<Object?, Object?> body) => '${body['key'] ?? body['spec'] ?? body['mid']}|${body['sid']}';

  static List<Map<String, dynamic>> _load(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_queueKey);
      if (raw == null) return [];
      return [for (final x in jsonDecode(raw) as List) if (x is Map && x['b'] is Map && x['t'] is Map) Map<String, dynamic>.from(x)];
    } catch (_) {
      return [];
    }
  }

  /// Sends reports kept while offline (oldest first). Safe to call any time.
  static Future<void> flush() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = _load(prefs);
      if (list.isEmpty) return;
      String name(Map<String, dynamic> x) => '${_viewing(x['b'] as Map)}|${(x['b'] as Map)['at']}';
      final sent = <String>{};
      for (final x in list) {
        final t = x['t'] as Map;
        final target = WatchTarget(url: Uri.parse('${t['url']}'), token: '${t['token']}');
        final ok = await _post(target, Map<String, Object?>.from(x['b'] as Map));
        if (ok != null) sent.add(name(x));
      }
      if (sent.isEmpty) return;
      // more may have been queued while these went out
      final left = _load(prefs)..removeWhere((x) => sent.contains(name(x)));
      await prefs.setString(_queueKey, jsonEncode(left));
      appLog('watch queue: sent ${sent.length}, waiting ${left.length}');
    } catch (e) {
      appLog('watch flush: $e');
    } finally {
      _flushing = false;
    }
  }
}

/// Resume position on a source whose length differs from the one watched before (cut intro / credits,
/// PAL speed-up…): more than 3 % apart -> keep the same fraction of the film.
Duration scaleResume(Duration pos, Duration oldDur, Duration newDur) {
  if (oldDur <= Duration.zero || newDur <= Duration.zero) return pos;
  final diff = (newDur - oldDur).inMilliseconds.abs() / oldDur.inMilliseconds;
  if (diff <= 0.03) return pos;
  final ms = (pos.inMilliseconds / oldDur.inMilliseconds * newDur.inMilliseconds).round();
  final max = newDur.inMilliseconds - 5000;
  return Duration(milliseconds: ms.clamp(0, max < 0 ? 0 : max));
}
